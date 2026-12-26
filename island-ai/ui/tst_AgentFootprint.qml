import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "codeBlock.js" as CodeBlock

Item {
    id: scene
    width: 440
    height: 600
    readonly property var chat: loader.item

    T.Control {
        id: host
        width: 368
        height: popupLayout.implicitHeight
        padding: 0
        background: Rectangle { color: "#ffffff" }
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader { id: loader; Layout.fillWidth: true }
        }
    }

    TestCase {
        id: footTest
        name: "AgentFootprint"
        when: windowShown

        function isTextNode(n) { return n instanceof Text || n instanceof TextEdit }

        function findAll(node, pred, out, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                findAll(node.contentItem, pred, out, seen, includeHidden)
            if (node.footerItem)
                findAll(node.footerItem, pred, out, seen, includeHidden)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen, includeHidden)
            return out
        }

        function findTimers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            // Styled scroll bars own their fade timers (org.kde.desktop).
            if (node instanceof T.ScrollBar) return out
            if (node instanceof Timer)
                out.push(node)
            if (node.contentItem)
                findTimers(node.contentItem, out, seen)
            if (node.footerItem)
                findTimers(node.footerItem, out, seen)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findTimers(node.data[i], out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findTimers(node.children[i], out, seen)
            return out
        }

        function verifyNoTimers() {
            const ts = findTimers(chat, [], [])
            for (let i = 0; i < ts.length; ++i) {
                if (ts[i].objectName === "tailLayout")
                    tryCompare(ts[i], "running", false, 500)
                else
                    verify(!ts[i].running, "Polling timer must not run when transportEnabled is false")
            }
        }

        function loadChat(availH) {
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            chat.availableHeight = availH
            waitForPolish(popupLayout)
            wait(50)
            verifyNoTimers()
        }

        function findTranscript() {
            const lists = findAll(chat, n => n instanceof ListView && n.objectName === "transcript", [], [], false)
            compare(lists.length, 1, "Expected one visible transcript ListView")
            return lists[0]
        }

        function findAgentPanel(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (typeof node.acceptPage === "function" && node.settled !== undefined)
                return node
            if (node.contentItem) {
                const hit = findAgentPanel(node.contentItem, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findAgentPanel(node.data[i], seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findAgentPanel(node.children[i], seen)
                if (hit)
                    return hit
            }
            return null
        }

        function forbiddenHits(root) {
            // Include AbstractButton so Breeze (org.kde.desktop) ToolButton/Button
            // labels drawn via StyleItem are scanned too.
            const nodes = findAll(root, n => isTextNode(n) || n instanceof T.AbstractButton, [], [], false)
            const hits = []
            // U+2726 ("✦") and U+FF0B ("＋") are allowed by the spec mockup;
            // keep banning U+2193 ("↓").
            const bad = ["\u2193"]
            for (let i = 0; i < nodes.length; ++i) {
                const s = nodes[i].text !== undefined ? String(nodes[i].text) : ""
                for (let b = 0; b < bad.length; ++b) {
                    if (s.indexOf(bad[b]) !== -1)
                        hits.push("U+" + bad[b].charCodeAt(0).toString(16).toUpperCase() + " in '" + s + "'")
                }
            }
            return hits
        }

        function previewBodyTexts(list) {
            if (!list || !list.footerItem)
                return []
            const cols = findAll(list.footerItem, n => n.objectName === "previewBody", [], [], false)
            if (cols.length !== 1)
                return []
            const out = []
            for (let i = 0; cols[0].children && i < cols[0].children.length; ++i) {
                const c = cols[0].children[i]
                if (c instanceof Text && c.visible)
                    out.push(c)
            }
            return out
        }

        function cleanup() {
            loader.setSource("")
        }

        // (a) No visible Text/TextEdit/AbstractButton in TrialChat + AgentPanel may
        // contain U+2193 ("↓"). U+FF0B ("＋") and U+2726 ("✦") are allowed per the
        // spec mockup. Scan small batches and verify every expected delegate is
        // actually instantiated (guarding against vacuous passes when cacheBuffer is 64).
        function test_no_fallback_glyphs() {
            host.width = 368
            loadChat(350)
            const list = findTranscript()

            // Batch 1: user, notice, assistant/error (visible Gemini header), prose.
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "4:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "GLYPH_USR", Language: "" },
                    { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "GLYPH_NTC", Language: "" },
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "error", Text: "GLYPH_AERR", Language: "" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "GLYPH_PRS", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)
            // Ensure top and bottom of batch 1 are both scanned even under cacheBuffer=64.
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            const seenBatch1 = {}
            findAll(list, n => n.objectName === "blockText", [], [], false).forEach(n => { seenBatch1[String(n.text)] = true })
            let hits = forbiddenHits(chat)
            verify(hits.length === 0, "Forbidden fallback glyphs visible (batch 1 top): " + hits.join("; "))
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            findAll(list, n => n.objectName === "blockText", [], [], false).forEach(n => { seenBatch1[String(n.text)] = true })
            hits = forbiddenHits(chat)
            verify(hits.length === 0, "Forbidden fallback glyphs visible (batch 1 end): " + hits.join("; "))
            verify(seenBatch1["GLYPH_USR"] && seenBatch1["GLYPH_NTC"] && seenBatch1["GLYPH_AERR"] && seenBatch1["GLYPH_PRS"],
                "All batch 1 delegates must be instantiated and scanned")

            // Batch 2: code delegate + streaming preview footer.
            chat.acceptPage({
                State: "streaming",
                Model: "gemini",
                Used: 1,
                Next: "1:16",
                More: false,
                Delta: "Đang trả lời mẫu",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: "fmt.Println(1)", Language: "go" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)
            const codeNodes = findAll(list, n => n.objectName === "blockText" && String(n.text) === "fmt.Println(1)", [], [], false)
            compare(codeNodes.length, 1, "Code delegate must be instantiated and scanned")
            verify(previewBodyTexts(list).some(n => String(n.text) === "Đang trả lời mẫu"),
                "Preview footer must be instantiated and scanned")
            hits = forbiddenHits(chat)
            verify(hits.length === 0, "Forbidden fallback glyphs visible (code + preview): " + hits.join("; "))

            // Assistant headers use AiGlyph "spark" plus a "Gemini" Text label instead of drawn diamonds.
            const diamonds = findAll(chat, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false)
            compare(diamonds.length, 0, "Expected 0 visible drawn diamonds, got " + diamonds.length)
            const geminiLabels = findAll(chat, n => n.objectName === "assistantLabel", [], [], false)
            verify(geminiLabels.length >= 2, "Expected >= 2 visible assistantLabel rows (code, preview), got " + geminiLabels.length)

            // The attach button shows the drawn icon and keeps its Accessible.name.
            const attachBtns = findAll(chat, n => n.objectName === "aiAttach", [], [], false)
            compare(attachBtns.length, 1, "Expected attach button with objectName 'aiAttach'")
            compare(attachBtns[0].Accessible.name, "Thêm tệp", "Attach button must keep its Accessible.name")
            const attachIcons = findAll(attachBtns[0], n => n.objectName === "aiGlyph", [], [], false)
            compare(attachIcons.length, 1, "Attach button must show one drawn icon")
            compare(attachIcons[0].name, "plus")

            // Now overflow, scroll up and append a turn so "Tin mới" is visible and scanned.
            const more = []
            for (let k = 2; k <= 20; ++k)
                more.push({ ID: k, Conversation: 1, Role: k % 2 ? "user" : "assistant", Kind: "text", Text: "Overflow line " + k, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "20:0", More: false, Delta: "", Blocks: more })
            waitForPolish(popupLayout)
            wait(50)
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            for (let s = 0; s < 6 && list.contentY > list.originY + 20; ++s)
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
            tryVerify(() => !list.moving && !list.atYEnd, 1000, "Must scroll up away from bottom")

            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 3,
                Next: "21:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 21, Conversation: 1, Role: "assistant", Kind: "text", Text: "Lượt mới", Language: "" }]
            })
            waitForPolish(popupLayout)
            wait(50)

            const ind = findAll(chat, n => n.objectName === "newMessages", [], [], false)
            compare(ind.length, 1, "Expected visible newMessages button")
            compare(ind[0].text, "Tin mới", "newMessages button must read 'Tin mới' without arrow")
            compare(ind[0].Accessible.name, "Tin mới", "newMessages Accessible.name must stay 'Tin mới'")

            hits = forbiddenHits(chat)
            verify(hits.length === 0, "Forbidden fallback glyphs visible (with newMessages): " + hits.join("; "))

            mouseClick(ind[0])
            tryVerify(() => list.atYEnd, 500, "Clicking Tin mới must jump to bottom")
            tryVerify(() => findAll(chat, n => n.objectName === "newMessages", [], [], false).length === 0, 500)
            verifyNoTimers()
        }

        // (b) user/notice/error rows render as Text (no duplicate hidden measurement Text);
        // code/diff/table rows keep a selectable read-only TextEdit and copy buttons stay intact.
        function test_delegate_types_and_no_user_measure() {
            host.width = 368
            loadChat(350)
            const list = findTranscript()

            // Batch 1: user, notice, error, prose.
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "4:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "USR_ROW_TXT", Language: "" },
                    { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "NTC_ROW_TXT", Language: "" },
                    { ID: 3, Conversation: 1, Role: "notice", Kind: "error", Text: "ERR_ROW_TXT", Language: "" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "PRS_ROW_TXT", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)

            const expectedText = ["USR_ROW_TXT", "NTC_ROW_TXT", "ERR_ROW_TXT", "PRS_ROW_TXT"]
            for (let i = 0; i < expectedText.length; ++i) {
                const needle = expectedText[i]
                const nodes = findAll(list, n => n.objectName === "blockText" && String(n.text) === needle, [], [], false)
                compare(nodes.length, 1, "Expected one visible blockText for " + needle)
                verify(nodes[0] instanceof Text && !(nodes[0] instanceof TextEdit),
                    needle + " must render as Text, not TextEdit")
            }

            // Guard against duplicate hidden measurement Text (e.g. userMeasure).
            const hiddenMeasure = findAll(list.contentItem, n => !n.visible && isTextNode(n) && String(n.text) === "USR_ROW_TXT", [], [], true)
            compare(hiddenMeasure.length, 0, "Expected no hidden duplicate measurement Text for user bubble")

            // Batch 2: code, diff, table.
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 2,
                Next: "3:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 5, Conversation: 1, Role: "assistant", Kind: "code", Text: "COD_ROW_TXT", Language: "go" },
                    { ID: 6, Conversation: 1, Role: "assistant", Kind: "diff", Text: "+DIF_ROW_TXT", Language: "diff" },
                    { ID: 7, Conversation: 1, Role: "assistant", Kind: "table", Text: "a | b\n1 | 2", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)

            const expectedEdit = ["COD_ROW_TXT", "+DIF_ROW_TXT", "a | b\n1 | 2"]
            for (let i = 0; i < expectedEdit.length; ++i) {
                const needle = expectedEdit[i]
                const nodes = findAll(list, n => n.objectName === "blockText" && String(n.text) === needle, [], [], false)
                compare(nodes.length, 1, "Expected one visible blockText for " + needle)
                verify(nodes[0] instanceof TextEdit, needle + " must render as TextEdit")
                compare(nodes[0].readOnly, true, needle + " TextEdit must be readOnly")
                compare(nodes[0].selectByMouse, true, needle + " TextEdit must allow selectByMouse")
            }

            const copyCode = findAll(list, n => n.objectName === "copyCode", [], [], false)
            const copyDiff = findAll(list, n => n.objectName === "copyDiff", [], [], false)
            compare(copyCode.length, 1, "Expected one visible copyCode button")
            compare(copyDiff.length, 1, "Expected one visible copyDiff button")
            compare(copyCode[0].text, "Sao chép")
            compare(copyDiff[0].text, "Sao chép")
            verifyNoTimers()
        }

        // (c) cacheBuffer: 64 (~1 row above/below the ~185-240 px viewport) keeps
        // wheel-scrolling smooth while cutting Qt's 320 px default by 5x.
        function test_transcript_cache_buffer() {
            host.width = 368
            loadChat(350)
            const list = findTranscript()
            verify(list.cacheBuffer <= 64, "transcript cacheBuffer must be <= 64, got " + list.cacheBuffer)
        }

        // (d) 100-chunk x 60-char synthetic stream (6000 chars, no newlines).
        // With maxChunkChars=2048 (settled chunks + activeChunk), ceil(6000/2048)=3
        // live preview rows (at most 4 created even if Repeater recreates settled items);
        // with the old 512-char ListModel, ceil(6000/512)=12 preview rows are created.
        function test_streaming_preview_row_bound() {
            host.width = 368
            loadChat(350)
            const list = findTranscript()
            const chunk = "This bounded synthetic text tests UI streaming. 0123456789. "
            compare(chunk.length, 60)

            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Stream test", Language: "" }]
            }, true)

            const seenNodes = []
            let lastPage = null
            for (let i = 1; i <= 100; ++i) {
                lastPage = {
                    State: "streaming",
                    Model: "gemini",
                    Used: 1,
                    Next: "1:" + (i * chunk.length),
                    More: false,
                    Delta: chunk
                }
                chat.acceptPage(lastPage, false)
                wait(0)
                const rows = previewBodyTexts(list)
                for (let j = 0; j < rows.length; ++j) {
                    if (seenNodes.indexOf(rows[j]) === -1)
                        seenNodes.push(rows[j])
                }
            }
            waitForPolish(popupLayout)
            tryVerify(() => list.atYEnd, 800, "Tail must follow the 100-chunk streaming footer")

            const finalRows = previewBodyTexts(list)
            const combined = finalRows.map(r => String(r.text)).join("")
            const expected = chunk.repeat(100)
            compare(combined, expected, "Preview rows must concatenate to exact streamed text")

            // Duplicate delivery of last page must not duplicate text.
            chat.acceptPage(lastPage, false)
            waitForPolish(popupLayout)
            const afterDup = previewBodyTexts(list).map(r => String(r.text)).join("")
            compare(afterDup, expected, "Duplicate streaming page must not append duplicate text")

            verify(finalRows.length <= 4,
                "Expected <= 4 live preview rows for 6000-char stream, got " + finalRows.length)
            verify(seenNodes.length <= 4,
                "Expected <= 4 preview Text nodes created across 100-chunk stream, got " + seenNodes.length)
            verifyNoTimers()
        }

        // (e) Regression: overflowing transcript keeps followTail on multi-line first
        // streaming chunk, and tall code blocks (> viewport) followed by closing text
        // settle without spinning contentY or dropping followTail.
        function test_overflow_stream_and_tall_code_follow_tail() {
            host.width = 368
            loadChat(350)
            const list = findTranscript()
            const panel = findAgentPanel(chat, [])
            verify(panel !== null)

            const intro = []
            for (let k = 1; k <= 10; ++k)
                intro.push({ ID: k, Conversation: 1, Role: k % 2 ? "user" : "assistant", Kind: "text", Text: "Overflow message " + k, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 5, Next: "10:0", More: false, Delta: "", Blocks: intro }, true)
            waitForPolish(popupLayout)
            wait(80)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Overflowing transcript must start atYEnd")

            const multiLineChunk = "Streaming response line that wraps onto multiple lines inside the Quick Chat panel. ".repeat(3).slice(0, 250)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 5, Next: "10:250", More: false, Delta: multiLineChunk }, false)
            waitForPolish(popupLayout)
            wait(80)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "First multi-line streaming chunk on overflowing transcript must keep followTail")
            compare(panel.hasNewMessages, false)

            const lines = []
            for (let i = 1; i <= 50; ++i)
                lines.push("func line" + i + "() { fmt.Println(" + i + ") }")
            const tallBody = lines.join("\n")

            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 5,
                Next: "12:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 11, Conversation: 1, Role: "assistant", Kind: "code", Text: tallBody, Language: "go" },
                    { ID: 12, Conversation: 1, Role: "assistant", Kind: "text", Text: "Closing summary.", Language: "" }
                ]
            }, false)
            waitForPolish(popupLayout)
            wait(80)
            const y1 = list.contentY
            wait(120)
            const y2 = list.contentY
            verify(list.atYEnd && panel.followTail, "Tall code block + closing text must remain atYEnd with followTail")
            verify(Math.abs(y2 - y1) < 1, "Tall code block layout must not spin contentY: " + y1 + " -> " + y2)

            // Finalize another tall code block after streaming.
            for (let i = 1; i <= 10; ++i)
                chat.acceptPage({ State: "streaming", Model: "gemini", Used: 6, Next: "12:" + (i * 100), More: false, Delta: "A".repeat(100) }, false)
            waitForPolish(popupLayout)
            wait(60)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Streaming after tall code block must keep followTail")
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 6,
                Next: "13:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 13, Conversation: 1, Role: "assistant", Kind: "code", Text: tallBody, Language: "go" }]
            }, false)
            waitForPolish(popupLayout)
            wait(80)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Finalizing tall code block must stay atYEnd")
            verifyNoTimers()
        }

        function previewChunks(panel) {
            const chunks = []
            for (let i = 0; i < panel.settled.count; ++i)
                chunks.push(panel.settled.get(i).chunk)
            chunks.push(panel.activeChunk)
            return chunks
        }

        // (f) the settled chunks + activeChunk preserve UTF-16 surrogates, Vietnamese NFD
        // combining marks, and CRLF without splitting across chunk boundaries, keep
        // all of a long answer, and clear on interruption/finalisation/reset.
        function test_preview_chunk_boundaries_and_cap() {
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            verify(panel !== null)

            // Surrogate pair straddling 2047-2048.
            const emoji = "\uD83D\uDE00"
            const sSurr = "a".repeat(2047) + emoji + "Z"
            panel.clearAll()
            panel.appendPreview(sSurr)
            let chunks = previewChunks(panel)
            compare(chunks.join(""), sSurr)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], emoji + "Z")

            // Vietnamese NFD combining marks (e + circumflex + dot below) straddling 2047-2048.
            const sViet = "a".repeat(2047) + "e\u0302\u0323 tail"
            panel.clearAll()
            panel.appendPreview(sViet)
            chunks = previewChunks(panel)
            compare(chunks.join(""), sViet)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], "e\u0302\u0323 tail")

            // CRLF straddling 2047-2048.
            const sCrlf = "x".repeat(2047) + "\r\nnext"
            panel.clearAll()
            panel.appendPreview(sCrlf)
            chunks = previewChunks(panel)
            compare(chunks.join(""), sCrlf)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], "\r\nnext")

            // Nothing is dropped, however long the answer: chunks only add up.
            panel.clearAll()
            for (let k = 0; k < 40; ++k)
                panel.appendPreview(("[" + k + "]" + "z".repeat(2048)).slice(0, 2048))
            chunks = previewChunks(panel)
            compare(chunks.length, 40)
            verify(chunks[0].indexOf("[0]") === 0 && chunks[39].indexOf("[39]") === 0, "Oldest and newest chunk remain")
            compare(chunks.join("").length, 40 * 2048)

            // Clear on interruption.
            chat.acceptPage({
                State: "interrupted",
                Model: "gemini",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "notice", Kind: "error", Text: "interrupted", Language: "" }]
            }, false)
            compare(panel.hasPreview, false)
            compare(panel.settled.count, 0)
            compare(panel.activeChunk, "")
            verifyNoTimers()
        }

        function test_continuation_headers_are_lazy() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const list = findTranscript()

            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "5:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "First", Language: "" },
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Second", Language: "" },
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "list", Text: "Item", Language: "" },
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go" },
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "error", Text: "Err", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            let allLabels = findAll(list.contentItem, n => n.objectName === "assistantLabel", [], [], true)
            compare(allLabels.length, 1, "Only the first block of an assistant message may instantiate assistantLabel")
            let allGlyphs = findAll(list.contentItem, n => n.objectName === "aiGlyph", [], [], true)
            compare(allGlyphs.length, 2, "Only header spark and copyCode glyphs should exist on the visible top blocks")
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            const errShown = findAll(list, n => n.objectName === "blockText" && String(n.text) === "Err", [], [], false)
            compare(errShown.length, 1, "Error continuation block must be instantiated at end")
            allLabels = findAll(list.contentItem, n => n.objectName === "assistantLabel", [], [], true)
            verify(allLabels.length <= 1, "Continuation blocks must not instantiate hidden assistantLabel")
            allGlyphs = findAll(list.contentItem, n => n.objectName === "aiGlyph", [], [], true)
            verify(allGlyphs.every(g => g.visible), "No hidden AiGlyph shapes may be instantiated on continuation blocks")
        }

        function test_long_code_and_elided_lang() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const list = findTranscript()

            const longLine = "const value = \"" + "x".repeat(400) + "\";"
            const longLang = "typescript-with-a-very-long-language-label-".repeat(3)
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: longLine, Language: longLang }]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            const codeFlick = findAll(list, n => n.objectName === "codeText", [], [], false)[0]
            const codeEdit = findAll(codeFlick, n => n instanceof TextEdit, [], [], false)[0]
            const codeLang = findAll(list, n => n.objectName === "codeLang", [], [], false)[0]
            const copyBtn = findAll(list, n => n.objectName === "copyCode", [], [], false)[0]
            verify(codeFlick && codeEdit && codeLang && copyBtn)
            verify(codeFlick.contentWidth > codeFlick.width, "Long code line must scroll horizontally")
            let hbar = null
            for (let i = 0; codeFlick.children && i < codeFlick.children.length; ++i) {
                const c = codeFlick.children[i]
                if (c instanceof T.ScrollBar && c.orientation === Qt.Horizontal)
                    hbar = c
            }
            verify(hbar !== null && hbar.size < 1, "Horizontal scrollbar must engage for long code line")
            verify(codeFlick.height >= codeEdit.y + codeEdit.implicitHeight + hbar.implicitHeight,
                "Horizontal scrollbar must not overlap code line: h=" + codeFlick.height + " need>=" + (codeEdit.y + codeEdit.implicitHeight + hbar.implicitHeight))
            const copyX = copyBtn.mapToItem(codeLang.parent, 0, 0).x
            verify(codeLang.x + codeLang.width <= copyX - 4,
                "Long code language label must not overlap copyCode: right=" + (codeLang.x + codeLang.width) + " copyX=" + copyX)
            codeEdit.selectAll()
            compare(codeEdit.selectedText, longLine, "Long code line must remain selectable")
            codeEdit.deselect()
        }

        function test_thumb_growth_and_2000_rows() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel !== null)

            const initial = []
            for (let i = 1; i <= 14; ++i)
                initial.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "14:0", More: false, Delta: "", Blocks: initial }, true)
            waitForPolish(popupLayout)
            wait(50)
            const thumb = findAll(panel, n => n.objectName === "aiScrollThumb", [], [], true)[0]
            const frame = findAll(panel, n => n.objectName === "scrollFrame", [], [], false)[0]
            verify(thumb && frame)
            list.contentY = list.originY + (list.contentHeight - list.height) / 2
            waitForPolish(popupLayout)
            wait(20)
            const beforeH = thumb.height
            const beforeY = thumb.y
            const extra = []
            for (let i = 15; i <= 34; ++i)
                extra.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 3, Next: "34:0", More: false, Delta: "", Blocks: extra }, false)
            waitForPolish(popupLayout)
            wait(50)
            verify(thumb.height < beforeH, "Thumb must shrink when content grows")
            verify(thumb.y < beforeY, "Thumb must shift up when content grows below a scrolled-up position")

            panel.scrollToLatest()
            waitForPolish(popupLayout)
            wait(30)
            compare(panel.followTail, true)
            const heldY = list.contentY
            mousePress(frame, frame.width / 2, thumb.y + thumb.height / 2)
            compare(panel.followTail, false, "Pressing the thumb must hold the position while streaming")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 3, Next: "34:80", More: false, Delta: "stream ".repeat(12), Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            fuzzyCompare(list.contentY, heldY, 1, "Streaming must not jump while the thumb is held")
            mouseRelease(frame, frame.width / 2, thumb.y + thumb.height / 2)

            const huge = []
            for (let i = 1; i <= 2000; ++i)
                huge.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: i % 10 === 0 ? "code" : "text", Text: "Line " + i, Language: i % 10 === 0 ? "py" : "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 4, Next: "2000:0", More: false, Delta: "", Blocks: huge }, true)
            waitForPolish(popupLayout)
            wait(80)
            compare(panel.blockCount, 2000)
            compare(thumb.visible, true)
            compare(thumb.height, 32)
            fuzzyCompare(thumb.y + thumb.height, list.height, 1, "Thumb bottom at end of 2,000 rows")
            const headerLine = findAll(chat, n => n.objectName === "aiHeaderLine", [], [], true)[0]
            verify(headerLine !== null)
            compare(headerLine.visible, true, "Header line must show when scrolled to end of 2,000 rows")
            const hugeGlyphs = findAll(list.contentItem, n => n.objectName === "aiGlyph", [], [], true)
            verify(hugeGlyphs.length < 40, "2,000 rows must stay virtualized, got " + hugeGlyphs.length + " glyphs")
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            wait(40)
            fuzzyCompare(thumb.y, 0, 1, "Thumb at top of 2,000 rows")
            compare(headerLine.visible, false, "Header line must hide at top of 2,000 rows")
            verifyNoTimers()
        }

        function test_follow_tail_at_350_and_200_heights_data() {
            return [
                { tag: "350", availH: 350 },
                { tag: "200", availH: 200 }
            ]
        }

        function test_follow_tail_at_350_and_200_heights(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(d.availH)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel !== null)

            // Fresh panel keeps followTail even after aiTopNotice mounts at height 0.
            compare(panel.followTail, true, "Fresh panel must start with followTail=true at " + d.availH)
            compare(panel.hasNewMessages, false)

            // A note appearing on the fresh panel scrolls cleanly into view.
            chat.note = "Lỗi kết nối."
            waitForPolish(popupLayout)
            wait(50)
            compare(panel.followTail, true, "Note on fresh panel must keep followTail=true at " + d.availH)
            compare(panel.hasNewMessages, false, "Note on fresh panel must not show Tin mới at " + d.availH)
            const strip = findAll(list.footerItem, n => n.objectName === "liveNotice", [], [], false)[0]
            verify(strip !== undefined, "Expected visible liveNotice at " + d.availH)
            tryVerify(() => list.atYEnd, 500, "Transcript must scroll to end when note appears at " + d.availH)
            const stripBottom = strip.mapToItem(list, 0, strip.height).y
            verify(stripBottom <= list.height + 1, "Error strip must not clip below viewport at " + d.availH + ": bottom=" + stripBottom + " listH=" + list.height)

            // New conversation after a long scrolled-up conversation resets followTail cleanly.
            chat.note = ""
            waitForPolish(popupLayout)
            const longBlocks = []
            for (let i = 1; i <= 20; ++i)
                longBlocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Long row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "20:0", More: false, Delta: "", Blocks: longBlocks }, true)
            waitForPolish(popupLayout)
            wait(50)
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            wait(20)
            compare(panel.followTail, false, "Scrolled-up long conversation must clear followTail")

            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "0:0", More: false, Delta: "", Blocks: [] }, true)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.followTail, true, "New empty conversation after long one must restore followTail=true at " + d.availH)
            compare(panel.hasNewMessages, false)

            chat.note = "Lỗi mới."
            waitForPolish(popupLayout)
            wait(50)
            compare(panel.followTail, true, "Note on new conversation must keep followTail=true at " + d.availH)
            tryVerify(() => list.atYEnd, 500, "Note on new conversation must scroll to end at " + d.availH)
            const strip2 = findAll(list.footerItem, n => n.objectName === "liveNotice", [], [], false)[0]
            verify(strip2 !== undefined && strip2.mapToItem(list, 0, strip2.height).y <= list.height + 1,
                "Note on new conversation must stay visible at " + d.availH)

            // Switching to an empty conversation while a note is already shown keeps followTail and scrolls to end.
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 3, Next: "20:0", More: false, Delta: "", Blocks: longBlocks }, true)
            waitForPolish(popupLayout)
            wait(50)
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            wait(20)
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 3, Next: "0:0", More: false, Delta: "", Blocks: [] }, true)
            waitForPolish(popupLayout)
            wait(50)
            compare(panel.followTail, true, "New empty conversation with active note must restore followTail=true at " + d.availH)
            tryVerify(() => list.atYEnd, 500, "New empty conversation with active note must scroll to end at " + d.availH)
            verifyNoTimers()
        }

        function test_code_selection_pauses_follow_tail() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel !== null)

            const codeBody = [
                "line one alpha beta",
                "line two gamma delta",
                "line three epsilon",
                "line four zeta",
                "line five eta",
                "line six theta"
            ].join("\n")
            const blocks = []
            for (let i = 1; i <= 6; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Intro " + i, Language: "" })
            blocks.push({ ID: 7, Conversation: 1, Role: "assistant", Kind: "code", Text: codeBody, Language: "txt" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "7:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Must start at end with followTail=true")

            const findCodeEdit = () => {
                const flick = findAll(list, n => n.objectName === "codeText", [], [], false)[0]
                return flick ? findAll(flick, n => n instanceof TextEdit, [], [], false)[0] : null
            }
            const codeEdit = findCodeEdit()
            verify(codeEdit !== null)
            const lineH = codeEdit.implicitHeight / 6
            const heldY = list.contentY

            CodeBlock.waitPlaced(footTest, codeEdit)
            // Horizontal drag on line 1 during streaming must hold position and keep selection on line 1.
            mousePress(codeEdit, 10, lineH * 0.5)
            mouseMove(codeEdit, 110, lineH * 0.5)
            wait(20)
            verify(codeEdit.selectedText.length > 0, "Expected selection on line 1")
            compare(codeEdit.selectedText.indexOf("\n"), -1, "Selection must stay on line 1 before streaming")
            compare(panel.followTail, false, "Dragging selection must pause followTail")

            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 2, Next: "7:180", More: false, Delta: "Streaming chunk 1\n".repeat(10), Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            fuzzyCompare(list.contentY, heldY, 1, "Streaming must not jump while dragging selection")
            compare(codeEdit.selectedText.indexOf("\n"), -1, "Streaming must not stretch line-1 selection onto line 2")

            // Releasing the mouse while keeping the selection still pauses following.
            mouseRelease(codeEdit, 110, lineH * 0.5)
            wait(20)
            compare(panel.followTail, false, "Held selection after release must keep followTail=false")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 2, Next: "7:360", More: false, Delta: "Streaming chunk 2\n".repeat(10), Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            fuzzyCompare(list.contentY, heldY, 1, "Streaming must not jump while selection remains held")
            compare(panel.hasNewMessages, true, "Streaming past held selection must show Tin mới")

            // Clearing the selection while NOT at the end keeps followTail=false.
            mouseClick(codeEdit, 10, lineH * 0.5)
            wait(20)
            compare(codeEdit.selectionStart, codeEdit.selectionEnd)
            compare(panel.followTail, false, "Clearing selection away from end must not resume followTail")
            compare(panel.hasNewMessages, true)

            // Selecting and clearing while still at the end resumes followTail.
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 3, Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 8, Conversation: 1, Role: "assistant", Kind: "code", Text: codeBody, Language: "txt" }]
            }, true)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500)
            const codeEdit2 = findCodeEdit()
            verify(codeEdit2 !== null)
            const lineH2 = codeEdit2.implicitHeight / 6
            CodeBlock.waitPlaced(footTest, codeEdit2)
            mousePress(codeEdit2, 10, lineH2 * 0.5)
            mouseMove(codeEdit2, 110, lineH2 * 0.5)
            mouseRelease(codeEdit2, 110, lineH2 * 0.5)
            wait(20)
            verify(codeEdit2.selectedText.length > 0)
            compare(panel.followTail, false)
            verify(panel.isNearEnd(), "Still at end while selection is held")
            mouseClick(codeEdit2, 10, lineH2 * 0.5)
            wait(20)
            compare(panel.followTail, true, "Letting go of selection while still at end must resume followTail")
            compare(panel.hasNewMessages, false)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 3, Next: "1:180", More: false, Delta: "After release\n".repeat(10), Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Streaming must follow again after selection is cleared at end")

            // Clicking copyCode while following must leave followTail=true.
            const copyBtn = findAll(list, n => n.objectName === "copyCode", [], [], false)[0]
            verify(copyBtn !== null)
            CodeBlock.waitPlaced(footTest, copyBtn)
            mouseClick(copyBtn)
            wait(20)
            compare(panel.followTail, true, "Clicking copyCode must not break followTail")
            verifyNoTimers()
        }

        function focusRingBox(btn) {
            const bg = btn.background
            if (bg && bg.border && bg.border.width > 0 && bg.border.color.a > 0
                    && !(bg.border.width === 1 && String(bg.border.color) === "#000000")) {
                return { x: bg.mapToItem(btn, 0, 0).x, y: bg.mapToItem(btn, 0, 0).y,
                         w: bg.width, h: bg.height, bw: bg.border.width }
            }
            for (let i = 0; bg && bg.children && i < bg.children.length; ++i) {
                const c = bg.children[i]
                if (c.visible && c.border && c.border.width > 0 && c.border.color.a > 0) {
                    const p = c.mapToItem(btn, 0, 0)
                    return { x: p.x, y: p.y, w: c.width, h: c.height, bw: c.border.width }
                }
            }
            return null
        }

        function test_focus_and_return_on_new_messages_and_copy() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            const transcriptFocus = findAll(panel, n => n.objectName === "transcriptFocus", [], [], false)[0]
            verify(panel && list && transcriptFocus)

            const blocks = []
            for (let i = 1; i <= 18; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Row " + i, Language: "" })
            blocks.push({ ID: 19, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go" })
            blocks.push({ ID: 20, Conversation: 1, Role: "assistant", Kind: "diff", Text: "+a\n-b", Language: "diff" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "20:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(50)

            // Test copyCode and copyDiff Return/Enter activation and focus ring clearance.
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            wait(30)
            const copyCode = findAll(list, n => n.objectName === "copyCode", [], [], false)[0]
            const copyDiff = findAll(list, n => n.objectName === "copyDiff", [], [], false)[0]
            verify(copyCode && copyDiff)
            copyCode.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(copyCode, "visualFocus", true, 500)
            const ring = focusRingBox(copyCode)
            verify(ring !== null, "copyCode must show a focus ring")
            const cPos = copyCode.contentItem.mapToItem(copyCode, 0, 0)
            verify(ring.x + ring.bw <= cPos.x - 1,
                "copyCode focus ring overlaps icon left: innerLeft=" + (ring.x + ring.bw) + " contentX=" + cPos.x)
            verify(ring.x + ring.w - ring.bw >= cPos.x + copyCode.contentItem.width + 1,
                "copyCode focus ring overlaps text right: innerRight=" + (ring.x + ring.w - ring.bw) + " contentRight=" + (cPos.x + copyCode.contentItem.width))
            keyClick(Qt.Key_Return)
            tryCompare(copyCode, "text", "Đã sao chép", 500)
            copyDiff.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(copyDiff, "visualFocus", true, 500)
            keyClick(Qt.Key_Enter)
            tryCompare(copyDiff, "text", "Đã sao chép", 500)
        }

        function test_new_messages_focus_and_return() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            const transcriptFocus = findAll(panel, n => n.objectName === "transcriptFocus", [], [], false)[0]
            verify(panel && list && transcriptFocus)

            const blocks = []
            for (let i = 1; i <= 18; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "18:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(50)

            const showNewMsg = () => {
                list.positionViewAtBeginning()
                waitForPolish(popupLayout)
                wait(30)
                const n = panel.blockCount + 1
                chat.acceptPage({
                    State: "ready", Model: "gemini", Used: 3, Next: n + ":0", More: false, Delta: "",
                    Blocks: [{ ID: n, Conversation: 1, Role: "assistant", Kind: "text", Text: "New " + n, Language: "" }]
                }, false)
                waitForPolish(popupLayout)
                wait(30)
                const btn = findAll(panel, n => n.objectName === "newMessages", [], [], false)[0]
                verify(btn !== undefined, "Expected visible newMessages button")
                return btn
            }

            let btn = showNewMsg()
            btn.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(btn, "visualFocus", true, 500)
            compare(btn.background.border.width, chat.theme.focus, "newMessages focus ring width")
            compare(String(btn.background.border.color), String(chat.theme.text), "newMessages focus ring color")
            keyClick(Qt.Key_Return)
            tryCompare(panel, "hasNewMessages", false, 500)
            verify(list.atYEnd, "Return on newMessages must scroll to end")
            verify(transcriptFocus.activeFocus, "Focus must return to transcriptHost when newMessages hides after Return")

            btn = showNewMsg()
            btn.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(btn, "visualFocus", true, 500)
            keyClick(Qt.Key_Enter)
            tryCompare(panel, "hasNewMessages", false, 500)
            verify(list.atYEnd, "Enter on newMessages must scroll to end")
            verify(transcriptFocus.activeFocus, "Focus must return to transcriptHost when newMessages hides after Enter")

            // Scrolling to bottom while newMessages is focused also returns focus to transcriptHost.
            btn = showNewMsg()
            btn.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(btn, "visualFocus", true, 500)
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            tryCompare(panel, "hasNewMessages", false, 500)
            verify(transcriptFocus.activeFocus, "Focus must return to transcriptHost when newMessages hides on scroll")
        }

        function test_scroll_thumb_hidden_at_zero_height() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(200)
            const panel0 = findAgentPanel(chat, [])
            const blocks0 = []
            for (let i = 1; i <= 20; ++i)
                blocks0.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "20:0", More: false, Delta: "", Blocks: blocks0 }, true)
            chat.showDockNotice(["Thông báo dòng 1", "Thông báo dòng 2", "Thông báo dòng 3"], false)
            waitForPolish(popupLayout)
            wait(50)
            compare(panel0.height, 0, "Panel height must collapse to 0 at 200 with dockNotice")
            const frame0 = findAll(panel0, n => n.objectName === "scrollFrame", [], [], true)[0]
            const thumb0 = findAll(panel0, n => n.objectName === "aiScrollThumb", [], [], true)[0]
            compare(frame0.visible, false, "scrollFrame must hide at zero height")
            compare(thumb0.visible, false, "scrollThumb must hide at zero height")
        }

        function test_mixed_height_thumb_drag() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            const tallCode = Array.from({ length: 25 }, (_, k) => "const line_" + (k + 1) + " = " + k + ";").join("\n")
            const mixed = []
            // Short rows at the top and tall code blocks below shift contentHeight sharply mid-drag.
            for (let i = 1; i <= 14; ++i)
                mixed.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Short row " + i, Language: "" })
            for (let i = 15; i <= 24; ++i)
                mixed.push({ ID: i, Conversation: 1, Role: "assistant", Kind: "code", Text: tallCode, Language: "js" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "24:0", More: false, Delta: "", Blocks: mixed }, true)
            waitForPolish(popupLayout)
            wait(60)
            const frame = findAll(panel, n => n.objectName === "scrollFrame", [], [], false)[0]
            const thumb = findAll(panel, n => n.objectName === "aiScrollThumb", [], [], true)[0]
            verify(frame && thumb && thumb.visible)

            // Drag from bottom (tall code) to top (short rows): must keep thumb under pointer and reach row 0.
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            wait(30)
            let startY = thumb.y + thumb.height / 2
            let grabOff = startY - thumb.y
            mousePress(frame, frame.width / 2, startY)
            for (let y = startY - 12; y >= 0; y -= 12) {
                mouseMove(frame, frame.width / 2, y)
                waitForPolish(popupLayout)
                wait(10)
                if (y > grabOff && y < frame.height - thumb.height / 2) {
                    verify(thumb.y <= y + 2 && y <= thumb.y + thumb.height + 2,
                        "Thumb ran away from pointer going up: pointer=" + y + " thumb=[" + thumb.y + "," + (thumb.y + thumb.height) + "] ch=" + list.contentHeight + " oy=" + list.originY + " cy=" + list.contentY)
                }
            }
            mouseMove(frame, frame.width / 2, 0)
            waitForPolish(popupLayout)
            wait(30)
            mouseRelease(frame, frame.width / 2, 0)
            waitForPolish(popupLayout)
            wait(30)
            verify(list.contentY <= list.originY + 1, "Dragging thumb to top must reach originY: cy=" + list.contentY + " oy=" + list.originY)
            verify(findAll(list, n => n.objectName === "blockText" && String(n.text) === "Short row 1", [], [], false).length === 1,
                "Dragging thumb to top must show the first row")
            fuzzyCompare(thumb.y, 0, 1, "Thumb must sit at top after drag to 0")

            // Press near the bottom of the big top thumb, then drag down into tall code blocks.
            startY = thumb.y + thumb.height - 4
            grabOff = startY - thumb.y
            mousePress(frame, frame.width / 2, startY)
            for (let y = startY + 12; y < frame.height; y += 12) {
                mouseMove(frame, frame.width / 2, y)
                waitForPolish(popupLayout)
                wait(10)
                if (y > grabOff && y < frame.height - 4) {
                    verify(thumb.y <= y + 2 && y <= thumb.y + thumb.height + 2,
                        "Thumb ran away from pointer going down: pointer=" + y + " thumb=[" + thumb.y + "," + (thumb.y + thumb.height) + "] ch=" + list.contentHeight + " oy=" + list.originY + " cy=" + list.contentY)
                }
            }
            mouseMove(frame, frame.width / 2, frame.height)
            waitForPolish(popupLayout)
            wait(30)
            mouseRelease(frame, frame.width / 2, frame.height)
            waitForPolish(popupLayout)
            wait(30)
            verify(list.atYEnd, "Dragging thumb to bottom must reach end: cy=" + list.contentY + " oy=" + list.originY + " ch=" + list.contentHeight + " h=" + list.height)
            const lastCode = findAll(list, n => n instanceof TextEdit && String(n.text).indexOf("line_25") !== -1, [], [], false)
            verify(lastCode.length >= 1, "Dragging thumb to bottom must show the last row")
            fuzzyCompare(thumb.y + thumb.height, list.height, 1, "Thumb must sit at bottom after drag to end")
            verifyNoTimers()
        }

        function test_empty_state_at_low_height_data() {
            return [
                { tag: "366x200", w: 366, h: 200 },
                { tag: "260x200", w: 260, h: 200 },
                { tag: "366x230", w: 366, h: 230 },
                { tag: "366x350", w: 366, h: 350 }
            ]
        }

        function test_empty_state_at_low_height(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = d.w
            loadChat(d.h)
            chat.phase = "ready"
            waitForPolish(popupLayout)
            wait(40)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            const title = findAll(panel, n => n.objectName === "aiEmptyTitle", [], [], true)[0]
            const body = findAll(panel, n => n.objectName === "aiEmptyText", [], [], true)[0]
            const topNotice = findAll(list.headerItem, n => n.objectName === "aiTopNotice", [], [], true)[0]
            verify(panel && title && body && topNotice)
            compare(title.visible, true, "Title must stay visible at " + d.tag)
            compare(title.truncated, false, "Title must not truncate at " + d.tag)
            const tTop = title.mapToItem(panel, 0, 0).y
            const tBot = tTop + title.height
            verify(tTop >= -0.5 && tBot <= panel.height + 0.5,
                "Title must not clip at " + d.tag + ": y=" + tTop + ".." + tBot + " panelH=" + panel.height)
            verify(title.height >= title.implicitHeight - 0.5, "Title must be whole at " + d.tag)
            if (topNotice.visible && list.headerItem.visible) {
                const nBot = topNotice.mapToItem(panel, 0, topNotice.height).y
                verify(tTop >= nBot - 0.5, "Title must not overlap top notice at " + d.tag + ": tTop=" + tTop + " nBot=" + nBot)
            }
            if (d.h >= 350) {
                compare(body.visible, true, "Subtitle must stay visible at " + d.tag)
                compare(topNotice.visible, true, "Top notice must stay visible at " + d.tag)
                const bBot = body.mapToItem(panel, 0, body.height).y
                verify(bBot <= panel.height + 0.5, "Subtitle must not clip at " + d.tag)
            } else if (body.visible) {
                const bBot = body.mapToItem(panel, 0, body.height).y
                verify(bBot <= panel.height + 0.5, "Visible subtitle must not clip at " + d.tag + ": bBot=" + bBot + " panelH=" + panel.height)
            }
        }

        function test_copied_timer_stops_when_hidden_and_table_has_no_copy_button() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "table", Text: "a | b\n1 | 2", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            const codeBlocks = findAll(list, n => n.objectName === "codeBlock", [], [], false)
            compare(codeBlocks.length, 2)
            // Table row has no copy button, no AiGlyph, and no Timer.
            const tableBlock = codeBlocks[0]
            compare(findTimers(tableBlock, [], []).length, 0, "Table block must not instantiate a copiedReset Timer")
            compare(findAll(tableBlock, n => n.objectName === "aiGlyph", [], [], true).length, 0, "Table block must not instantiate a copy AiGlyph")

            const copyBtn = findAll(list, n => n.objectName === "copyCode", [], [], false)[0]
            verify(copyBtn !== null)
            CodeBlock.waitPlaced(footTest, copyBtn)
            mouseClick(copyBtn)
            tryCompare(copyBtn, "text", "Đã sao chép", 500)
            const activeTimers = findTimers(codeBlocks[1], [], []).filter(t => t.running)
            compare(activeTimers.length, 1, "copiedReset timer must run after clicking copyCode")
            panel.visible = false
            wait(20)
            compare(activeTimers[0].running, false, "copiedReset timer must stop when panel hides")
            panel.visible = true
            wait(20)
            compare(activeTimers[0].running, false, "copiedReset timer must stay stopped when panel reopens")
            compare(copyBtn.text, "Sao chép", "copyBtn must reset label after hiding")
        }

        function test_drop_overlay_subtitle_line_height() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            chat.dragActive = true
            waitForPolish(popupLayout)
            const subs = findAll(chat, n => n instanceof Text && String(n.text) === "Tệp sẽ được thêm vào bản nháp.", [], [], true)
            compare(subs.length, 1, "Expected drop overlay subtitle text")
            compare(subs[0].font.pixelSize, chat.theme.labelSize)
            compare(subs[0].lineHeight, chat.theme.labelLine, "dropOverlay subtitle must use labelLine (20), not metaLine (18)")
            chat.dragActive = false
        }

        function test_code_selection_cleared_on_replace_25_rows() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const codeBody = "alpha beta gamma\ndelta epsilon zeta\neta theta iota"
            const oldBlocks = []
            for (let i = 1; i <= 10; ++i)
                oldBlocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Old row " + i, Language: "" })
            oldBlocks.push({ ID: 11, Conversation: 1, Role: "assistant", Kind: "code", Text: codeBody, Language: "txt" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "11:0", More: false, Delta: "", Blocks: oldBlocks }, true)
            // What a busy computer can do: the panel's tail layout runs before the next frame.
            const tail = findTimers(chat, [], []).find(t => t.objectName === "tailLayout")
            tail.stop()
            panel.settle()
            verifyNoTimers()
            verify(!panel.needsLayoutPass)
            verify(panel.endShown())
            const codeEdit = findAll(list, n => n instanceof TextEdit, [], [], false)[0]
            verify(codeEdit !== null)
            const lineH = codeEdit.implicitHeight / 3
            CodeBlock.waitPlaced(footTest, codeEdit)
            const lineY = codeEdit.mapToItem(list, 8, lineH * 0.5).y
            verify(lineY >= 0 && lineY <= list.height, "the first line is outside the view: " + lineY)
            mousePress(codeEdit, 8, lineH * 0.5)
            mouseMove(codeEdit, 90, lineH * 0.5)
            tryVerify(() => codeEdit.selectedText.length > 0 && panel.holdingCode, 500, "the drag selected nothing")
            mouseRelease(codeEdit, 90, lineH * 0.5)
            wait(20)
            verify(codeEdit.selectedText.length > 0, "Expected held code selection before replace")
            verify(codeEdit.activeFocus, "Expected codeEdit activeFocus before replace")
            compare(panel.followTail, false)
            const rows25 = []
            for (let i = 1; i <= 25; ++i)
                rows25.push({ ID: 100 + i, Conversation: 2, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "New conversation row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "25:0", More: false, Delta: "", Blocks: rows25 }, true)
            compare(panel.holdingCode, false, "Replacing conversation must immediately clear holdingCode")
            compare(panel.followTail, true, "New 25-row conversation must immediately start with followTail=true")
            compare(panel.hasNewMessages, false, "New 25-row conversation must not show Tin mới")
            waitForPolish(popupLayout)
            wait(60)
            tryVerify(() => list.atYEnd, 500, "New 25-row conversation must start at its end, not row 0")
            verifyNoTimers()
        }

        function test_code_selection_scrolled_out_by_wheel() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const codeBody = "line one alpha\nline two beta\nline three gamma"
            const blocks = []
            for (let i = 1; i <= 18; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Filler row " + i, Language: "" })
            blocks.push({ ID: 19, Conversation: 1, Role: "assistant", Kind: "code", Text: codeBody, Language: "txt" })

            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "19:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            tryVerify(() => list.atYEnd, 500)
            const codeEdit = findAll(list, n => n instanceof TextEdit, [], [], false)[0]
            verify(codeEdit !== null)
            const lineH = codeEdit.implicitHeight / 3
            CodeBlock.waitPlaced(footTest, codeEdit)
            mousePress(codeEdit, 8, lineH * 0.5)
            mouseMove(codeEdit, 90, lineH * 0.5)
            mouseRelease(codeEdit, 90, lineH * 0.5)
            wait(20)
            verify(codeEdit.selectedText.length > 0 && panel.holdingCode)

            for (let s = 0; s < 14 && codeEdit.rowItem.mapToItem(list, 0, 0).y < list.height; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
                wait(40)
            }
            tryVerify(() => !list.moving, 1000)
            verify(codeEdit.rowItem.mapToItem(list, 0, 0).y >= list.height, "Code row must be scrolled below viewport by wheel")
            compare(panel.holdingCode, false, "Wheel-scrolling selected code row out of view must release hold")

            for (let s = 0; s < 35 && !list.atYEnd; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, -240)
                if (s < 5)
                    chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "19:" + ((s + 1) * 12), More: false, Delta: "Wheel " + s + "\n", Blocks: [] }, false)
                wait(30)
            }
            tryVerify(() => !list.moving && list.atYEnd, 1000, "Must return to end by wheel")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "19:900", More: false, Delta: "After wheel back\n", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.followTail, true, "Streaming after wheeling selection off-screen and returning must follow")
            compare(panel.hasNewMessages, false, "Must not show Tin mới after wheeling back to end")
            tryVerify(() => list.atYEnd, 500)
            verifyNoTimers()
        }

        function test_code_selection_scrolled_out_by_thumb() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const codeBody = "line one alpha\nline two beta\nline three gamma"
            const blocks = []
            blocks.push({ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: codeBody, Language: "txt" })
            for (let i = 2; i <= 19; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Filler row " + i, Language: "" })

            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "19:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            wait(30)
            const codeEdit = findAll(list, n => n instanceof TextEdit, [], [], false)[0]
            verify(codeEdit !== null)
            const lineH = codeEdit.implicitHeight / 3
            CodeBlock.waitPlaced(footTest, codeEdit)
            mousePress(codeEdit, 8, lineH * 0.5)
            mouseMove(codeEdit, 90, lineH * 0.5)
            mouseRelease(codeEdit, 90, lineH * 0.5)
            wait(20)
            verify(codeEdit.selectedText.length > 0 && panel.holdingCode)

            const frame = findAll(panel, n => n.objectName === "scrollFrame", [], [], false)[0]
            const thumb = findAll(panel, n => n.objectName === "aiScrollThumb", [], [], true)[0]
            verify(frame && thumb && thumb.visible)
            mousePress(frame, frame.width / 2, thumb.y + thumb.height / 2)
            mouseMove(frame, frame.width / 2, frame.height)
            mouseRelease(frame, frame.width / 2, frame.height)
            waitForPolish(popupLayout)
            wait(30)
            compare(panel.holdingCode, false, "Thumb-scrolling selected code row out of view must release hold")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 2, Next: "19:50", More: false, Delta: "Thumb after\n", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.followTail, true, "Streaming after thumb-scrolling selection off-screen and back to end must follow")
            compare(panel.hasNewMessages, false, "Must not show Tin mới after thumb drag back to end")
            tryVerify(() => list.atYEnd, 500)
            verifyNoTimers()
        }

        function test_code_selection_released_21px_above_end() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const blocks = []
            for (let i = 1; i <= 6; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Intro " + i, Language: "" })
            blocks.push({ ID: 7, Conversation: 1, Role: "assistant", Kind: "code", Text: "line one alpha\nline two beta\nline three gamma\nline four delta", Language: "txt" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "7:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(50)
            // Start the streaming preview so adding one more line grows height by exactly 21 px.
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "7:6", More: false, Delta: "Line 1", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500)

            const codeEdit = findAll(list, n => n instanceof TextEdit, [], [], false)[0]
            verify(codeEdit !== null)
            const lineH = codeEdit.implicitHeight / 4
            CodeBlock.waitPlaced(footTest, codeEdit)
            mousePress(codeEdit, 8, lineH * 0.5)
            mouseMove(codeEdit, 90, lineH * 0.5)
            mouseRelease(codeEdit, 90, lineH * 0.5)
            wait(20)
            verify(codeEdit.selectedText.length > 0 && !panel.followTail)
            const heldY = list.contentY

            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "7:13", More: false, Delta: "\nLine 2", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            const dist = panel.maxContentY() - list.contentY
            fuzzyCompare(dist, 21, 1, "One streamed line should leave 21 px below viewport")
            fuzzyCompare(list.contentY, heldY, 1)
            compare(panel.hasNewMessages, true)

            mouseClick(codeEdit, 8, lineH * 0.5)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.followTail, true, "Releasing selection 21 px above end must resume followTail")
            compare(panel.hasNewMessages, false, "Releasing selection 21 px above end must hide Tin mới")
            tryVerify(() => list.atYEnd, 500, "Releasing selection 21 px above end must scroll those 21 px into view")
            verifyNoTimers()
        }

        function test_wheel_notch_up_and_small_step_while_streaming() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const blocks = []
            for (let i = 1; i <= 20; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Stream row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "20:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(50)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "20:5", More: false, Delta: "Start", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500)
            const startY = list.contentY

            // One upward wheel notch while chunks arrive every 40 ms must not be yanked back down.
            mouseWheel(list, list.width / 2, list.height / 2, 0, 120)
            let off = 5
            for (let k = 0; k < 5; ++k) {
                wait(40)
                const chunk = " p" + k
                off += chunk.length
                chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "20:" + off, More: false, Delta: chunk, Blocks: [] }, false)
                compare(panel.followTail, false, "One wheel notch up must keep followTail=false during 40 ms poll " + k)
            }
            tryVerify(() => !list.moving, 1000)
            verify(!list.atYEnd && list.contentY < startY - 20,
                "One wheel notch up must stay scrolled up while streaming: startY=" + startY + " cy=" + list.contentY)

            // Return to end by wheel down: must resume following.
            for (let s = 0; s < 6 && !list.atYEnd; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, -120)
                wait(40)
            }
            tryVerify(() => !list.moving && list.atYEnd, 1000, "Wheeling back down must reach end")
            compare(panel.followTail, true, "Returning to end must resume followTail")
            compare(panel.hasNewMessages, false, "Returning to end must hide Tin mới")
            off += 20
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "20:" + off, More: false, Delta: "\nBack at end line 1\n", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Streaming after returning to end must follow")
            verifyNoTimers()
        }

        function test_small_step_up_and_back_to_end() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const blocks = []
            for (let i = 1; i <= 20; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Stream row " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "20:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(50)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "20:5", More: false, Delta: "Start", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(50)
            tryVerify(() => list.atYEnd && panel.followTail, 500)

            // A step smaller than 28 px (15 px up) must immediately stop following and stay stopped.
            const beforeSmall = list.contentY
            list.contentY = beforeSmall - 15
            waitForPolish(popupLayout)
            compare(panel.followTail, false, "A 15 px upward step (< 28 px) must end followTail at once")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "20:13", More: false, Delta: " more...", Blocks: [] }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.followTail, false, "Streaming must not re-enable followTail after a 15 px upward step")
            fuzzyCompare(list.contentY, beforeSmall - 15, 1, "15 px upward step must not jump back to end")

            // Stepping down 15 px back to end resumes following.
            list.contentY = panel.maxContentY()
            waitForPolish(popupLayout)
            compare(panel.followTail, true, "Coming back down to the end must resume followTail")
            compare(panel.hasNewMessages, false)
            verifyNoTimers()
        }

        function test_empty_error_note_position_view_at_beginning() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            const parts = []
            for (let i = 1; i <= 40; ++i)
                parts.push("Lỗi dài số " + i + " mô tả chi tiết nguyên nhân kết nối bị gián đoạn.")
            chat.note = parts.join(" ")
            waitForPolish(popupLayout)
            wait(60)
            verify(list.contentHeight > list.height + 20, "Error note must overflow empty list at 350 px: ch=" + list.contentHeight + " h=" + list.height)
            tryVerify(() => list.atYEnd, 500, "Initial overflowing error note must show at end")
            compare(panel.emptyFooterRetry, false, "emptyFooterRetry must be disarmed after initial settle")

            list.positionViewAtBeginning()
            list.forceLayout()
            waitForPolish(popupLayout)
            wait(60)
            verify(list.contentY <= list.originY + 1,
                "positionViewAtBeginning with empty-list error note must not bounce back to bottom: cy=" + list.contentY + " oy=" + list.originY)
            compare(panel.followTail, false, "positionViewAtBeginning must clear followTail")
            verifyNoTimers()
        }

        function test_later_block_without_status_keeps_answer_status() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const list = findTranscript()
            verify(list)

            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 10, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần đầu", Language: "", Status: "stopped" },
                    { ID: 10, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần sau", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            const statuses = findAll(list, n => n.objectName === "assistantStatus", [], [], true)
            compare(statuses.length, 1)
            compare(statuses[0].text, "Đã dừng.", "A later block without Status must not wipe the answer status")
            verifyNoTimers()
        }

        function textRows(from, count) {
            const rows = []
            for (let i = from; i < from + count; ++i)
                rows.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Follow row " + i, Language: "" })
            return rows
        }

        function codeRow(id, lines) {
            const body = []
            for (let i = 0; i < lines; ++i)
                body.push("code line " + i)
            return { ID: id, Conversation: 1, Role: "assistant", Kind: "code", Text: body.join("\n"), Language: "txt" }
        }

        function openRows(rows) {
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: rows.length + ":0", More: false, Delta: "", Blocks: rows }, true)
            waitForPolish(popupLayout)
            wait(80)
            tryVerify(() => list.atYEnd && panel.followTail, 500, "Must start at the end")
            return { panel: panel, list: list, offset: 0 }
        }

        function stream(v, rows, text) {
            v.offset += text.length
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: rows + ":" + v.offset, More: false, Delta: text, Blocks: [] }, false)
        }

        function wheel(list, delta) {
            mouseWheel(list, list.width / 2, list.height / 2, 0, delta)
            wait(30)
            tryVerify(() => !list.moving, 1500)
            wait(30)
        }

        function distanceToEnd(v) { return v.panel.maxContentY() - v.list.contentY }

        function tinMoi() { return findAll(chat, n => n.objectName === "newMessages", [], [], false).length }

        function test_wheel_up_into_tall_code_block_stays_up() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 8).concat([codeRow(9, 30)], textRows(10, 6)))
            const firstOrigin = v.list.originY
            let shifted = false
            for (let s = 0; s < 8; ++s) {
                wheel(v.list, 240)
                shifted = shifted || Math.abs(v.list.originY - firstOrigin) > 500
                compare(v.panel.followTail, false, "Notch " + s + " up must leave followTail=false")
                verify(distanceToEnd(v) > 20, "Notch " + s + " up must not be yanked back: dist=" + distanceToEnd(v))
            }
            verify(shifted, "Scenario needs an originY shift from the tall block: " + firstOrigin + " -> " + v.list.originY)
            const heldY = v.list.contentY
            stream(v, 15, "after wheel\n")
            waitForPolish(popupLayout)
            wait(60)
            fuzzyCompare(v.list.contentY, heldY, 1, "Streaming must not move a user who wheeled into the tall block")
            compare(v.panel.hasNewMessages, true)
            compare(tinMoi(), 1)
            verifyNoTimers()
        }

        // One move that reaches the block, as a touchpad or a fling can: the originY
        // estimate changes in the same step as contentY.
        function test_step_up_into_tall_code_block_stays_up() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 6).concat([codeRow(7, 30)], textRows(8, 5)))
            v.list.contentY -= 120
            compare(v.panel.followTail, false, "A step up into the block must end followTail at once")
            waitForPolish(popupLayout)
            wait(80)
            compare(v.panel.followTail, false, "The idle user must stay where the step left them")
            verify(distanceToEnd(v) > 60, "Must not be yanked back: dist=" + distanceToEnd(v))
            verifyNoTimers()
        }

        function test_return_to_end_across_origin_shift_resumes() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 6).concat([codeRow(7, 30)], textRows(8, 6)))
            const codeInView = () => {
                const row = v.list.itemAtIndex(6)
                return row !== null && row.y + row.height - v.list.contentY > 60
            }
            for (let s = 0; s < 20 && !codeInView(); ++s)
                wheel(v.list, 240)
            for (let s = 0; s < 3; ++s)
                wheel(v.list, 240)
            compare(v.panel.followTail, false)
            const firstOrigin = v.list.originY
            v.list.contentY = v.panel.maxContentY()
            waitForPolish(popupLayout)
            wait(80)
            verify(v.list.originY > firstOrigin + 100, "Scenario needs a positive originY shift: " + firstOrigin + " -> " + v.list.originY)
            verify(distanceToEnd(v) <= 0.5, "Must be at the end: dist=" + distanceToEnd(v))
            compare(v.panel.followTail, true, "Scrolled down to the end must resume followTail")
            compare(v.panel.hasNewMessages, false)
            compare(tinMoi(), 0)
            stream(v, 13, "more\nand more\n")
            waitForPolish(popupLayout)
            tryVerify(() => distanceToEnd(v) <= 0.5 && v.panel.followTail, 500, "Streaming after returning must follow")
            verifyNoTimers()
        }

        function test_growing_panel_until_end_shows_resumes_data() {
            return [
                { tag: "end comes into view", rows: 20, availH: 440, fits: false },
                { tag: "everything fits", rows: 6, availH: 600, fits: true }
            ]
        }

        function test_growing_panel_until_end_shows_resumes(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, d.rows))
            wheel(v.list, 120)
            compare(v.panel.followTail, false)
            verify(distanceToEnd(v) > 10 && distanceToEnd(v) < 60, "One notch up: dist=" + distanceToEnd(v))
            stream(v, d.rows, "new\n")
            waitForPolish(popupLayout)
            wait(60)
            compare(tinMoi(), 1)
            // The popup is dragged taller.
            const before = v.list.height
            chat.implicitHeight = d.availH
            waitForPolish(popupLayout)
            wait(80)
            verify(v.list.height > before + 60, "Panel must grow: " + before + " -> " + v.list.height)
            verify(distanceToEnd(v) <= 0.5, "Growing must show the end: dist=" + distanceToEnd(v))
            compare(findAll(v.panel, n => n.objectName === "scrollFrame", [], [], false).length, d.fits ? 0 : 1)
            compare(v.panel.followTail, true, "End in view after growing must resume followTail")
            compare(v.panel.hasNewMessages, false)
            compare(tinMoi(), 0)
            stream(v, d.rows, "one\ntwo\nthree\nfour\nfive\nsix\nseven\neight\nnine\nten\neleven\ntwelve\n".repeat(2))
            waitForPolish(popupLayout)
            tryVerify(() => distanceToEnd(v) <= 0.5 && v.panel.followTail, 500, "Streaming after growing must follow")
            compare(tinMoi(), 0)
            verifyNoTimers()
        }

        function test_wheel_up_while_a_jump_is_pending() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 20))
            const startY = v.list.contentY
            stream(v, 20, "a\nb\nc\n")
            // The notch arrives before the queued jump to the new end has run.
            wheel(v.list, 120)
            compare(v.panel.followTail, false, "A notch during a pending jump must end followTail")
            verify(v.list.contentY < startY - 20, "The notch must not be cancelled: start=" + startY + " cy=" + v.list.contentY)
            verifyNoTimers()
        }

        function test_touch_drag_up_while_streaming() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 20))
            const startY = v.list.contentY
            const x = v.list.width / 2
            const y = v.list.height / 2
            const touch = touchEvent(v.list)
            touch.press(1, v.list, x, y).commit()
            for (let i = 1; i <= 6; ++i) {
                wait(20)
                touch.move(1, v.list, x, y + i * 12).commit()
                stream(v, 20, "t" + i + "\n")
            }
            compare(v.panel.followTail, false, "A finger dragging up must end followTail")
            touch.release(1, v.list, x, y + 72).commit()
            tryVerify(() => !v.list.moving, 1500)
            wait(60)
            compare(v.panel.followTail, false)
            verify(v.list.contentY < startY - 20, "The drag must not be pulled back: start=" + startY + " cy=" + v.list.contentY)
            compare(tinMoi(), 1)
            verifyNoTimers()
        }

        function test_resizing_width_while_following_keeps_following() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const rows = textRows(1, 30)
            for (let i = 0; i < rows.length; ++i)
                rows[i].Text += " a longer sentence that wraps differently at other widths".repeat(1 + i % 3)
            const v = openRows(rows)
            const widths = [300, 420, 260, 440, 368]
            for (let i = 0; i < widths.length; ++i) {
                host.width = widths[i]
                waitForPolish(popupLayout)
                wait(80)
                compare(v.panel.followTail, true, "Width " + widths[i] + " must keep followTail")
                stream(v, 30, "w" + i + "\n")
                waitForPolish(popupLayout)
                tryVerify(() => distanceToEnd(v) <= 0.5, 500, "Width " + widths[i] + " must stay at the end")
                compare(tinMoi(), 0)
            }
            host.width = 368
            verifyNoTimers()
        }

        function selectFirstLine(codeEdit, lines) {
            const y = codeEdit.implicitHeight / lines / 2
            CodeBlock.waitPlaced(footTest, codeEdit)
            mousePress(codeEdit, 8, y)
            mouseMove(codeEdit, 90, y)
            mouseRelease(codeEdit, 90, y)
            wait(20)
            verify(codeEdit.selectedText.length > 0)
        }

        function test_select_and_clear_after_small_step_up_does_not_jump() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 6).concat([codeRow(7, 4)]))
            v.list.contentY -= 15
            waitForPolish(popupLayout)
            compare(v.panel.followTail, false)
            const heldY = v.list.contentY
            const codeEdit = findAll(v.list, n => n instanceof TextEdit, [], [], false)[0]
            selectFirstLine(codeEdit, 4)
            mouseClick(codeEdit, 8, codeEdit.implicitHeight / 8)
            waitForPolish(popupLayout)
            wait(60)
            compare(v.panel.holdingCode, false)
            compare(v.panel.followTail, false, "Letting go of a selection must not undo a step up")
            fuzzyCompare(v.list.contentY, heldY, 1, "Letting go of a selection must not move a user who stepped up")
            verifyNoTimers()
        }

        function test_tin_moi_leaves_a_held_selection_behind() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 6).concat([codeRow(7, 4)]))
            const codeEdit = findAll(v.list, n => n instanceof TextEdit, [], [], false)[0]
            selectFirstLine(codeEdit, 4)
            stream(v, 7, "line\n".repeat(30))
            waitForPolish(popupLayout)
            wait(60)
            compare(tinMoi(), 1)
            mouseClick(findAll(chat, n => n.objectName === "newMessages", [], [], false)[0])
            waitForPolish(popupLayout)
            wait(60)
            compare(v.panel.holdingCode, false, "A selection whose row left the view must not be held")
            stream(v, 7, "tail\n".repeat(5))
            waitForPolish(popupLayout)
            tryVerify(() => distanceToEnd(v) <= 0.5 && v.panel.followTail, 500, "Streaming after Tin mới must follow")
            compare(tinMoi(), 0)
            verifyNoTimers()
        }

        property var sent: []
        property var replies: []

        Component {
            id: replyObj
            QtObject {
                property bool isError: false
                property var value: ""
                property var error: ({ name: "" })
            }
        }

        // Answers each queued reply once; with none queued the call stays open.
        function fakeBus() {
            const test = this
            return {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    test.sent.push(req)
                    const queued = test.replies.shift()
                    if (!queued)
                        return
                    const next = typeof queued.fn === "function" ? queued.fn(req) : queued
                    const reply = replyObj.createObject(scene, next)
                    Qt.callLater(() => reply.isError ? reject(reply) : resolve(reply))
                }
            }
        }

        function test_sending_while_scrolled_up_data() {
            const ok = { fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { value: JSON.stringify({ State: "streaming", Model: "gemini", Used: 2, Turn: { Token: tok, State: "sent" } }) }
            } }
            return [
                { tag: "sent", reply: ok, goes: true },
                { tag: "consent", reply: { isError: true, error: { name: "com.macosglass.IslandAI1.Error.ConsentRequired" } }, goes: false },
                { tag: "secret", reply: { isError: true, error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } }, goes: false }
            ]
        }

        function test_sending_while_scrolled_up(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 20))
            wheel(v.list, 600)
            compare(v.panel.followTail, false)
            const heldY = v.list.contentY
            sent = []
            replies = [d.reply]
            chat.sessionBus = fakeBus()
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findAll(chat, n => n instanceof TextEdit && !n.readOnly, [], [], false)[0]
            composer.text = "Gửi khi đang đọc lại"
            chat.submit()
            tryCompare(chat, "pending", false, 500)
            wait(80)
            verify(sent[0].indexOf("turn:") === 0, "submit must send turn:")
            const payload = JSON.parse(sent[0].slice(5))
            compare(payload.Text, "Gửi khi đang đọc lại")
            compare(payload.Items, [])
            compare(payload.Confirm, false)
            compare(payload.Chat, "")
            verify(typeof payload.Token === "string" && payload.Token.length > 0)
            if (d.goes) {
                tryVerify(() => distanceToEnd(v) <= 0.5 && v.panel.followTail, 500, "A sent turn must bring the list to its end")
            } else {
                compare(chat.shareNoticeOpen, true)
                compare(v.panel.followTail, false, "Opening a notice must not move the list to its end")
                verify(distanceToEnd(v) > 20)
                if (d.tag === "consent")
                    fuzzyCompare(v.list.contentY, heldY, 1)
            }
            chat.transportEnabled = false
        }

        function test_live_formatted_streaming_blocks_and_tail() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            loadChat(350)
            const panel = findAgentPanel(chat, [])
            const list = findTranscript()
            verify(panel && list)

            // User question committed.
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "1:0", More: false,
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Mấy giờ rồi?" }]
            }, true)
            waitForPolish(popupLayout)
            compare(panel.blockCount, 1)

            // Live formatted list + bold arrives in Tail.
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "1:1", More: false,
                Tail: { Keep: 0, Blocks: [
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Thờ</b>" }
                ] }
            }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.blockCount, 2, "live tail row must be rendered in blockModel")
            compare(previewBodyTexts(list).length, 0, "formatted streaming must not render raw previewBody")
            const listNodes = findAll(list, n => n.objectName === "blockText" && String(n.text) === "<b>Thờ</b>", [], [], false)
            compare(listNodes.length, 1, "formatted bold list item must be visible during streaming")
            compare(listNodes[0].textFormat, Text.StyledText)
            const bullets = findAll(list, n => n instanceof Text && String(n.text) === "•", [], [], false)
            compare(bullets.length, 1, "list bullet must be visible during streaming")
            const liveStatuses = findAll(list, n => n.objectName === "assistantStatus", [], [], false)
            compare(liveStatuses.length, 1, "live answer header must show status")
            compare(liveStatuses[0].text, "Đang trả lời…")
            verify(Qt.colorEqual(liveStatuses[0].color, chat.theme.accent), "live status must use accent color")
            tryVerify(() => list.atYEnd && panel.followTail, 500)

            // Published list row + Tail code block, then incremental Append.
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "2:2", More: false,
                Blocks: [{ ID: 2, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Thời gian:</b> 03:06" }],
                Tail: { Keep: 0, Blocks: [
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: "fmt.Println(1)" }
                ] }
            }, false)
            waitForPolish(popupLayout)
            compare(panel.blockCount, 3)
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "2:3", More: false,
                Tail: { Keep: 1, Append: "\nfmt.Println(2)" }
            }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.blockCount, 3)
            const codeNodes = findAll(list, n => n instanceof TextEdit && String(n.text) === "fmt.Println(1)\nfmt.Println(2)", [], [], false)
            compare(codeNodes.length, 1, "Tail.Append must update live code block in place")
            compare(findAll(list, n => n.objectName === "assistantLabel", [], [], false).length, 1, "single Gemini header per answer")
            compare(findAll(list, n => n.objectName === "assistantStatus", [], [], false)[0].text, "Đang trả lời…")
            tryVerify(() => list.atYEnd && panel.followTail, 500)

            // Answer finishes: Tail clears, final committed block brings actions & clears live status.
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "3:0", More: false,
                Blocks: [{
                    ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Language: "go",
                    Text: "fmt.Println(1)\nfmt.Println(2)", Message: 2, Ended: 1700000000000, Millis: 420, Status: "done"
                }]
            }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.blockCount, 3)
            compare(findAll(list, n => n.objectName === "assistantStatus", [], [], false).length, 0, "live status must clear when done")
            const actions = findAll(list, n => n.objectName === "answerActionsLoader" && n.active, [], [], false)
            compare(actions.length, 1, "finished answer must show actions")
            tryVerify(() => list.atYEnd && panel.followTail, 500)

            // Stopped answer keeps formatted rows and sets header status to "Đã dừng.".
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 2, Next: "4:1", More: false,
                Blocks: [{ ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Dừng giữa chừng" }],
                Tail: { Keep: 0, Blocks: [
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Tiêu đề" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Phần đầu</b>" }
                ] }
            }, false)
            waitForPolish(popupLayout)
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 2, Next: "6:0", More: false,
                Blocks: [
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Tiêu đề", Message: 4 },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Phần đầu</b>", Message: 4, Ended: 1700000001000, Millis: 100, Status: "stopped" }
                ]
            }, false)
            waitForPolish(popupLayout)
            wait(40)
            compare(panel.blockCount, 6)
            const stoppedStatuses = findAll(list, n => n.objectName === "assistantStatus" && String(n.text) === "Đã dừng.", [], [], false)
            compare(stoppedStatuses.length, 1, "stopped answer must keep formatted rows and show Đã dừng.")
            verifyNoTimers()
        }

        function test_live_formatted_streaming_scrolled_up_stays_put_at_end() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const v = openRows(textRows(1, 16))
            // Start streaming formatted answer on row 17+.
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 2, Next: "17:1", More: false,
                Blocks: [{ ID: 17, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi dài" }],
                Tail: { Keep: 0, Blocks: [
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Phần mở đầu" },
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đoạn một rất dài để cuộn xuống cuối danh sách." }
                ] }
            }, false)
            waitForPolish(popupLayout)
            wait(60)
            compare(v.panel.blockCount, 19, "live formatted rows must be in blockModel before scrolling")
            tryVerify(() => distanceToEnd(v) <= 0.5 && v.panel.followTail, 500)

            // User scrolls up into older messages while streaming.
            wheel(v.list, 480)
            wheel(v.list, 480)
            compare(v.panel.followTail, false)
            const heldY = v.list.contentY
            verify(distanceToEnd(v) > 80, "must be clearly scrolled up: dist=" + distanceToEnd(v))

            // More formatted rows arrive while scrolled up.
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 2, Next: "19:2", More: false,
                Blocks: [
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Phần mở đầu" },
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đoạn một rất dài để cuộn xuống cuối danh sách." }
                ],
                Tail: { Keep: 0, Blocks: [
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Mục một</b> trong câu trả lời" },
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Mục hai</b> đang viết" }
                ] }
            }, false)
            waitForPolish(popupLayout)
            wait(60)
            compare(v.panel.followTail, false)
            fuzzyCompare(v.list.contentY, heldY, 1, "scrolling up must hold exact position during formatted streaming")
            compare(tinMoi(), 1)

            // Answer ends: view must NOT jump up or down!
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 2, Next: "21:0", More: false,
                Blocks: [
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Mục một</b> trong câu trả lời", Message: 18 },
                    { ID: 18, Conversation: 1, Role: "assistant", Kind: "list", Text: "<b>Mục hai</b> đã hoàn tất", Message: 18, Ended: 1700000002000, Millis: 900, Status: "done" }
                ]
            }, false)
            waitForPolish(popupLayout)
            wait(80)
            compare(v.panel.followTail, false, "ending a formatted answer must keep followTail=false when scrolled up")
            fuzzyCompare(v.list.contentY, heldY, 1, "ending a formatted answer must NOT jump contentY when scrolled up")
            compare(tinMoi(), 1, "Tin mới must remain visible after answer ends while scrolled up")
            verifyNoTimers()
        }
    }
}
