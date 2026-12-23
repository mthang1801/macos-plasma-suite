import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest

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
            if (typeof node.acceptPage === "function" && node.settledChunks !== undefined)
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

            // Task 3 replaces all drawn 6x6 rotated sparkle diamonds with the mockup's
            // "✦ Gemini" Text label in every assistant delegate (code, diff, table, prose, error, preview).
            const diamonds = findAll(chat, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false)
            compare(diamonds.length, 0, "Expected 0 visible drawn diamonds after Task 3, got " + diamonds.length)
            const geminiLabels = findAll(chat, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)
            verify(geminiLabels.length >= 2, "Expected >= 2 visible '✦ Gemini' labels (code, preview), got " + geminiLabels.length)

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
        // With maxChunkChars=2048 (settledChunks + activeChunk), ceil(6000/2048)=3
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

        // (f) settledChunks + activeChunk preserve UTF-16 surrogates, Vietnamese NFD
        // combining marks, and CRLF without splitting across chunk boundaries, enforce
        // the 64 KiB cap, and clear on interruption/finalisation/reset.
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
            let chunks = panel.settledChunks.concat([panel.activeChunk])
            compare(chunks.join(""), sSurr)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], emoji + "Z")

            // Vietnamese NFD combining marks (e + circumflex + dot below) straddling 2047-2048.
            const sViet = "a".repeat(2047) + "e\u0302\u0323 tail"
            panel.clearAll()
            panel.appendPreview(sViet)
            chunks = panel.settledChunks.concat([panel.activeChunk])
            compare(chunks.join(""), sViet)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], "e\u0302\u0323 tail")

            // CRLF straddling 2047-2048.
            const sCrlf = "x".repeat(2047) + "\r\nnext"
            panel.clearAll()
            panel.appendPreview(sCrlf)
            chunks = panel.settledChunks.concat([panel.activeChunk])
            compare(chunks.join(""), sCrlf)
            compare(chunks.length, 2)
            compare(chunks[0].length, 2047)
            compare(chunks[1], "\r\nnext")

            // 64 KiB cap (32 * 2048 = 65536 UTF-16 units) drops oldest chunks.
            panel.clearAll()
            for (let k = 0; k < 40; ++k)
                panel.appendPreview(("[" + k + "]" + "z".repeat(2048)).slice(0, 2048))
            chunks = panel.settledChunks.concat([panel.activeChunk])
            const totalChars = chunks.reduce((acc, s) => acc + s.length, 0)
            verify(panel.settledChunks.length <= 31 && totalChars <= 65536,
                "Preview must stay <= 64 KiB (32 chunks), got " + chunks.length + " chunks / " + totalChars + " chars")
            verify(panel.activeChunk.indexOf("[39]") === 0, "Newest chunk must remain after cap trim")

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
            compare(panel.settledChunks.length, 0)
            compare(panel.activeChunk, "")
            verifyNoTimers()
        }
    }
}
