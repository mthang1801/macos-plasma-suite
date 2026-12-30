import QtQuick
import QtTest
import "AiDraft.js" as AiDraft

TestCase {
    id: tc
    name: "AnswerModel"
    width: 440
    height: 620
    visible: true
    when: windowShown

    AiTheme { id: theme }

    Item {
        id: panelHost
        x: 12
        y: 12
        width: 342
        height: 560

        AgentPanel {
            id: panel
            anchors.fill: parent
            desktop: true
            theme: theme
            notice: "Chạy trong môi trường cách ly, không dùng công cụ."
        }
    }

    Loader {
        id: chatLoader
        x: 12
        y: 12
        width: 366
        height: 560
        visible: false
    }

    function init() {
        AiDraft.clear()
        chatLoader.setSource("")
        chatLoader.visible = false
        panelHost.visible = true
        theme.dark = false
        theme.panelWidth = 366
        panelHost.width = 342
        panelHost.height = 560
        panel.desktop = true
        panel.clearAll()
    }

    function cleanup() {
        chatLoader.setSource("")
        chatLoader.visible = false
        panel.clearAll()
        AiDraft.clear()
    }

    function findAll(root, pred, out, seen) {
        if (!root || seen.indexOf(root) >= 0)
            return out
        seen.push(root)
        if (pred(root))
            out.push(root)
        if (root.contentItem)
            findAll(root.contentItem, pred, out, seen)
        if (root.headerItem)
            findAll(root.headerItem, pred, out, seen)
        if (root.footerItem)
            findAll(root.footerItem, pred, out, seen)
        if (root.item)
            findAll(root.item, pred, out, seen)
        for (let i = 0; root.children && i < root.children.length; ++i)
            findAll(root.children[i], pred, out, seen)
        for (let i = 0; root.data && i < root.data.length; ++i)
            findAll(root.data[i], pred, out, seen)
        return out
    }

    function findByName(root, name) {
        const list = findAll(root, n => n.objectName === name, [], [])
        return list.length > 0 ? list[0] : null
    }

    function renderedHeaders(root) {
        return findAll(root, n => n.objectName === "assistantLabel" && n.visible, [], [])
            .sort((a, b) => a.mapToItem(root, 0, 0).y - b.mapToItem(root, 0, 0).y)
    }

    function headerAtRow(root, rowIndex, polishTarget) {
        const list = findByName(root, "transcript")
        verify(list !== null, "transcript ListView must exist")
        list.positionViewAtIndex(rowIndex, ListView.Contain)
        flush(polishTarget || root)
        const item = list.itemAtIndex(rowIndex)
        verify(item !== null, "row " + rowIndex + " must instantiate")
        return findByName(item, "assistantLabel")
    }

    function footerHeader(root) {
        const list = findByName(root, "transcript")
        verify(list !== null && list.footerItem !== null, "transcript footer must exist")
        return findByName(list.footerItem, "assistantLabel")
    }

    function headerInfo(hdr) {
        const g = findByName(hdr, "aiGlyph")
        const lbl = findByName(hdr, "assistantLabelText")
        const st = findByName(hdr, "assistantStatus")
        return {
            glyph: g ? String(g.name) : "",
            label: lbl ? String(lbl.text) : "",
            status: st && st.visible ? String(st.text) : "",
            glyphItem: g,
            labelItem: lbl,
            statusItem: st
        }
    }

    function flush(target) {
        waitForPolish(target || panelHost)
        wait(40)
    }

    function familyCatalog(current) {
        return [
            { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: current === "gemini-4-hydrogen" },
            { Value: "gemini-4-neon", Name: "Gemini 4 Neon", Current: current === "gemini-4-neon" },
            { Value: "claude-sonnet-4.6", Name: "Claude Sonnet 4.6", Current: current === "claude-sonnet-4.6" },
            { Value: "claude-opus-5.1", Name: "Claude Opus 5.1", Current: current === "claude-opus-5.1" }
        ]
    }

    function verifyGeminiNeon(info, tag) {
        verify(info.label !== "Gemini" && info.label.indexOf("Gemini") !== -1
            && info.label.indexOf("Neon") !== -1 && info.label.indexOf("-") === -1,
            tag + " expected human-readable Gemini Neon label, got: " + info.label)
        compare(info.glyph, "spark", tag + " Gemini Neon must use spark")
    }

    function verifyOrchestrator(info, tag) {
        verify(info.label.indexOf("Orchestrator") !== -1 && info.label.indexOf("Gemini") === -1
            && info.label.indexOf("-") === -1,
            tag + " expected human-readable Orchestrator label, got: " + info.label)
        compare(info.glyph, "modelOrchestrator", tag + " Orchestrator must use modelOrchestrator")
    }

    function test_mixed_conversation_headers_and_picker_stability() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        const ended = Date.now()
        const blocks = [
            { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ" },
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp cũ",
              Message: 2, Ended: ended, Millis: 1000, Status: "done" },
            { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Claude" },
            { ID: 4, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Mục Claude",
              Model: "claude-sonnet-4.6" },
            { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đoạn trả lời." },
            { ID: 4, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: "println(1)",
              Message: 4, Ended: ended, Millis: 2000, Status: "done" },
            { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Neon" },
            { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp Neon",
              Model: "gemini-4-neon", Message: 6, Ended: ended, Millis: 1500, Status: "done" },
            { ID: 7, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Orchestrator" },
            { ID: 8, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp Orchestrator",
              Model: "orchestrator-neon", Message: 8, Ended: ended, Millis: 1200, Status: "done" }
        ]
        // Picker is Claude Opus, distinct from all four historical answers.
        panel.acceptPage({ Desktop: true, State: "ready", Model: "claude-opus-5.1",
            Next: blocks.length + ":0", More: false, Blocks: blocks }, true)
        flush(panelHost)

        const checkFirstFour = tag => {
            const h0 = headerInfo(headerAtRow(panel, 1, panelHost))
            compare(h0.label, "Gemini", tag + " legacy missing Model must remain Gemini")
            compare(h0.glyph, "spark", tag + " legacy missing Model must keep spark")

            const h1 = headerInfo(headerAtRow(panel, 3, panelHost))
            compare(h1.label, "Claude Sonnet 4.6", tag + " claude-sonnet-4.6 must render human-readable label")
            compare(h1.glyph, "modelClaude", tag + " claude-sonnet-4.6 must use modelClaude")
            compare(headerAtRow(panel, 4, panelHost), null, tag + " prose continuation block must not render a header")
            compare(headerAtRow(panel, 5, panelHost), null, tag + " code continuation block must not render a header")

            verifyGeminiNeon(headerInfo(headerAtRow(panel, 7, panelHost)), tag + " answer[2]")
            verifyOrchestrator(headerInfo(headerAtRow(panel, 9, panelHost)), tag + " answer[3]")
        }

        checkFirstFour("initial")

        // Picker switches to Gemini Hydrogen and a later Claude Opus answer arrives; history must not relabel.
        const added = [
            { ID: 9, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Opus" },
            { ID: 10, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp Opus",
              Model: "claude-opus-5.1", Message: 10, Ended: ended, Millis: 1800, Status: "done" }
        ]
        panel.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-hydrogen",
            Next: (blocks.length + added.length) + ":0", More: false, Blocks: added }, false)
        flush(panelHost)

        checkFirstFour("after-picker-change")
        const h4 = headerInfo(headerAtRow(panel, 11, panelHost))
        compare(h4.label, "Claude Opus 5.1")
        compare(h4.glyph, "modelClaude")
    }

    function test_live_preview_streaming_and_picker_in_chat() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        panelHost.visible = false
        chatLoader.visible = true
        chatLoader.setSource("TrialChat.qml", { transportEnabled: false })
        tryVerify(() => chatLoader.status === Loader.Ready, 2000)
        const chat = chatLoader.item
        chat.availableHeight = 560
        flush(chatLoader)

        const efforts = [
            { Value: "medium", Name: "Medium", Current: true },
            { Value: "high", Name: "High", Current: false }
        ]
        chat.acceptPage({ Desktop: true, State: "ready", Model: "claude-sonnet-4.6",
            Models: familyCatalog("claude-sonnet-4.6"), Efforts: efforts,
            Chat: "c1", Next: "0:0", More: false, Blocks: [] }, true)
        flush(chatLoader)

        // Thinking preview via page.Model before any answer block arrives.
        const u1 = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Claude", Message: 1 }
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "1:0", More: false, Blocks: [u1] }, true)
        flush(chatLoader)
        let headers = renderedHeaders(chat)
        compare(headers.length, 1, "thinking must render one preview header")
        let h = headerInfo(headers[0])
        compare(h.label, "Claude Sonnet 4.6", "thinking preview must reflect confirmed Claude model")
        compare(h.glyph, "modelClaude")
        compare(h.status, "Đang suy luận…")

        // Delta live preview.
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "1:10", More: false, Delta: "Đang viết.", Blocks: [] }, false)
        flush(chatLoader)
        headers = renderedHeaders(chat)
        compare(headers.length, 1)
        h = headerInfo(headers[0])
        compare(h.label, "Claude Sonnet 4.6", "delta preview must reflect confirmed Claude model")
        compare(h.glyph, "modelClaude")
        compare(h.status, "Đang trả lời…")

        // Formatted markdown streaming via Tail, then active finish.
        const a1Head = { ID: 2, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Kết quả",
            Model: "claude-sonnet-4.6" }
        const a1Code = { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: "println(1)" }
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "1:20", More: false, Tail: { Keep: 0, Blocks: [a1Head, a1Code] }, Blocks: [] }, false)
        flush(chatLoader)
        headers = renderedHeaders(chat)
        compare(headers.length, 1, "streaming markdown must render one live header")
        h = headerInfo(headers[0])
        compare(h.label, "Claude Sonnet 4.6")
        compare(h.glyph, "modelClaude")
        compare(h.status, "Đang trả lời…")

        const a1DoneCode = Object.assign({}, a1Code, { Message: 2, Ended: Date.now(), Millis: 2000, Status: "done" })
        chat.acceptPage({ Desktop: true, State: "ready", Model: "claude-sonnet-4.6",
            Chat: "c1", Next: "3:0", More: false, Blocks: [a1Head, a1DoneCode] }, false)
        flush(chatLoader)
        headers = renderedHeaders(chat)
        compare(headers.length, 1)
        h = headerInfo(headers[0])
        compare(h.label, "Claude Sonnet 4.6")
        compare(h.glyph, "modelClaude")
        compare(h.status, "")

        // Switch picker to Gemini Neon and stream Turn 2: Turn 1 stays Claude, Turn 2 preview uses Gemini Neon.
        chat.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-neon",
            Models: familyCatalog("gemini-4-neon"), Efforts: efforts,
            Chat: "c1", Next: "3:0", More: false, Blocks: [] }, false)
        const u2 = { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi tiếp", Message: 3 }
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "gemini-4-neon",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "4:7", More: false, Delta: "Câu hai", Blocks: [u2] }, false)
        flush(chatLoader)

        const firstHdr = headerAtRow(chat, 1, chatLoader)
        verify(firstHdr !== null, "finished Turn 1 header must exist")
        const first = headerInfo(firstHdr)
        compare(first.label, "Claude Sonnet 4.6", "picker switch must not relabel finished Turn 1")
        compare(first.glyph, "modelClaude")
        compare(first.status, "")

        const secondHdr = footerHeader(chat)
        verify(secondHdr !== null && secondHdr.visible, "live Turn 2 preview header must be visible")
        const second = headerInfo(secondHdr)
        verifyGeminiNeon(second, "live Turn 2 preview")
        compare(second.status, "Đang trả lời…")
    }

    function test_narrow_header_status_not_clipped() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        theme.panelWidth = 260
        panelHost.width = 236
        panelHost.height = 520
        const ended = Date.now()
        const blocks = [
            { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi 1" },
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần bị ngắt",
              Model: "claude-opus-5.1-thinking", Message: 2, Ended: ended, Millis: 3000, Status: "interrupted" },
            { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi 2" },
            { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần đã dừng",
              Model: "claude-sonnet-4.6", Message: 4, Ended: ended, Millis: 2000, Status: "stopped" },
            { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi 3" }
        ]
        panel.acceptPage({ Desktop: true, State: "streaming", Model: "claude-opus-5.1-thinking",
            Next: blocks.length + ":9", More: false, Delta: "Đang viết", Blocks: blocks }, true)
        flush(panelHost)

        const cases = [
            { getHdr: () => headerAtRow(panel, 1, panelHost), wantLabel: "Claude Opus 5.1 Thinking", wantStatus: "Lượt bị ngắt.", tag: "interrupted" },
            { getHdr: () => headerAtRow(panel, 3, panelHost), wantLabel: "Claude Sonnet 4.6", wantStatus: "Đã dừng.", tag: "stopped" },
            { getHdr: () => footerHeader(panel), wantLabel: "Claude Opus 5.1 Thinking", wantStatus: "Đang trả lời…", tag: "live" }
        ]
        for (let i = 0; i < cases.length; ++i) {
            const c = cases[i]
            const hdr = c.getHdr()
            verify(hdr !== null && hdr.visible, c.tag + " header must be visible")
            const info = headerInfo(hdr)
            compare(info.label, c.wantLabel, c.tag + " label")
            compare(info.glyph, "modelClaude", c.tag + " glyph")
            compare(info.status, c.wantStatus, c.tag + " status text")
            verify(info.statusItem !== null && info.statusItem.visible, c.tag + " status must be visible")
            compare(info.statusItem.truncated, false, c.tag + " status must not truncate")
            verify(info.statusItem.width >= info.statusItem.implicitWidth - 0.5,
                c.tag + " status width " + info.statusItem.width + " < implicitWidth " + info.statusItem.implicitWidth)

            const gBox = info.glyphItem.mapToItem(hdr, 0, 0, info.glyphItem.width, info.glyphItem.height)
            const lBox = info.labelItem.mapToItem(hdr, 0, 0, info.labelItem.width, info.labelItem.height)
            const sBox = info.statusItem.mapToItem(hdr, 0, 0, info.statusItem.width, info.statusItem.height)
            const sPanel = info.statusItem.mapToItem(panel, 0, 0, info.statusItem.width, info.statusItem.height)
            verify(lBox.width > 0, c.tag + " model label must stay visible")
            verify(gBox.x + gBox.width <= lBox.x + 0.5, c.tag + " glyph overlaps model label")
            verify(lBox.x + lBox.width <= sBox.x + 0.5,
                c.tag + " model label (" + (lBox.x + lBox.width) + ") overlaps status (" + sBox.x + ")")
            verify(sBox.x + sBox.width <= hdr.width + 0.5,
                c.tag + " status (" + (sBox.x + sBox.width) + ") clips past header width (" + hdr.width + ")")
            verify(sPanel.x + sPanel.width <= panel.width - theme.gutter + 0.5,
                c.tag + " status (" + (sPanel.x + sPanel.width) + ") clips past panel content edge")
        }
    }

    function test_claude_status_accessibility_and_gemini_preserved() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        const ended = Date.now()
        const mixed = [
            { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi cũ" },
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Không thể",
              Message: 2, Ended: ended, Millis: 1000, Status: "refused" },
            { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Neon" },
            { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Không thể",
              Model: "gemini-4-neon", Message: 4, Ended: ended, Millis: 1000, Status: "refused" },
            { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Claude" },
            { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "Tôi không thể",
              Model: "claude-sonnet-4.6", Message: 6, Ended: ended, Millis: 1000, Status: "refused" }
        ]
        panel.acceptPage({ Desktop: true, State: "ready", Model: "claude-opus-5.1",
            Next: mixed.length + ":0", More: false, Blocks: mixed }, true)
        flush(panelHost)

        const checkRefused = tag => {
            const h0 = headerInfo(headerAtRow(panel, 1, panelHost))
            compare(h0.label, "Gemini", tag + " legacy refused label")
            compare(h0.status, "Gemini từ chối trả lời.", tag + " legacy refused status")

            const h1 = headerInfo(headerAtRow(panel, 3, panelHost))
            verifyGeminiNeon(h1, tag + " neon refused")
            compare(h1.status, "Gemini từ chối trả lời.", tag + " neon refused status")

            const h2 = headerInfo(headerAtRow(panel, 5, panelHost))
            compare(h2.label, "Claude Sonnet 4.6", tag + " claude refused label")
            compare(h2.glyph, "modelClaude", tag + " claude refused glyph")
            compare(h2.status, "Claude từ chối trả lời.", tag + " claude refused status must not attribute to Gemini")
        }
        checkRefused("initial")

        // Switching picker to Gemini must not relabel historical Claude refused header/status.
        panel.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-hydrogen",
            Next: mixed.length + ":0", More: false, Blocks: [] }, false)
        flush(panelHost)
        checkRefused("after-picker-change")

        // Accessibility completion and refusal announcements on Claude vs Gemini.
        const runSayCase = (modelId, answerBlock, wantSaid, tag) => {
            panel.clearAll()
            panel.said = ""
            const u = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + tag }
            panel.acceptPage({ Desktop: true, State: "streaming", Model: modelId, Chat: "c1", Live: "c1",
                Turn: { State: "sent" }, Next: "1:0", More: false, Blocks: [u] }, true)
            flush(panelHost)
            panel.said = ""
            panel.acceptPage({ Desktop: true, State: "ready", Model: modelId, Chat: "c1",
                Next: "2:0", More: false, Blocks: [u, answerBlock] }, false)
            flush(panelHost)
            compare(panel.said, wantSaid, tag + " accessibility announcement")
        }

        runSayCase("claude-sonnet-4.6",
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Xong",
              Model: "claude-sonnet-4.6", Message: 2, Ended: ended, Millis: 1000, Status: "done" },
            "Claude đã trả lời xong", "claude-done")
        runSayCase("claude-sonnet-4.6",
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Không thể",
              Model: "claude-sonnet-4.6", Message: 2, Ended: ended, Millis: 1000, Status: "refused" },
            "Claude từ chối trả lời.", "claude-refused-with-text")
        runSayCase("claude-sonnet-4.6",
            { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "[Claude từ chối trả lời.]",
              Message: 2, Ended: ended, Millis: 1000, Status: "refused" },
            "Claude từ chối trả lời.", "claude-refused-notice")
        runSayCase("gemini-4-hydrogen",
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Xong",
              Model: "gemini-4-hydrogen", Message: 2, Ended: ended, Millis: 1000, Status: "done" },
            "Gemini đã trả lời xong", "gemini-done")
        runSayCase("gemini-4-hydrogen",
            { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "[Gemini từ chối trả lời.]",
              Message: 2, Ended: ended, Millis: 1000, Status: "refused" },
            "Gemini từ chối trả lời.", "gemini-refused-notice")
    }

    function test_live_tail_without_block_model_and_untrusted_ids() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        const ended = Date.now()
        const u1 = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ" }
        const a1 = { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp cũ",
            Message: 2, Ended: ended, Millis: 1000, Status: "done" }
        const u2 = { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi Claude" }
        // Live formatted Tail where Go omits Model on both Tail and published streaming blocks.
        const a2HeadNoModel = { ID: 4, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Kết quả" }
        const a2CodeNoModel = { ID: 4, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: "println(1)" }
        const a2CodeDone = Object.assign({}, a2CodeNoModel, { Message: 4, Ended: ended, Millis: 1500, Status: "done" })

        panel.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "3:1", More: false, Blocks: [u1, a1, u2],
            Tail: { Keep: 0, Blocks: [a2HeadNoModel] } }, true)
        flush(panelHost)
        let hOld = headerInfo(headerAtRow(panel, 1, panelHost))
        compare(hOld.label, "Gemini", "legacy answer must stay Gemini during live Claude Tail")
        let hLive = headerInfo(headerAtRow(panel, 3, panelHost))
        compare(hLive.label, "Claude Sonnet 4.6", "live Tail without block Model must use confirmed page.Model")
        compare(hLive.glyph, "modelClaude")
        compare(hLive.status, "Đang trả lời…")

        // Streaming promotion into Blocks (still without Model, matching Go mdStream.Published).
        panel.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Chat: "c1", Live: "c1", Turn: { State: "sent" },
            Next: "4:2", More: false, Blocks: [a2HeadNoModel],
            Tail: { Keep: 0, Blocks: [a2CodeNoModel] } }, false)
        flush(panelHost)
        hLive = headerInfo(headerAtRow(panel, 3, panelHost))
        compare(hLive.label, "Claude Sonnet 4.6", "published live row without block Model must keep Claude")
        compare(hLive.glyph, "modelClaude")
        compare(hLive.status, "Đang trả lời…")

        // A status-only ack switches picker to Gemini Neon before the final poll arrives.
        panel.said = ""
        panel.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-neon" }, false)
        panel.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-neon",
            Chat: "c1", Next: "5:0", More: false, Blocks: [a2CodeDone] }, false)
        flush(panelHost)
        hLive = headerInfo(headerAtRow(panel, 3, panelHost))
        compare(hLive.label, "Claude Sonnet 4.6", "finished live row must keep confirmed Claude model, not new picker")
        compare(hLive.glyph, "modelClaude")
        compare(hLive.status, "")
        compare(panel.said, "Claude đã trả lời xong", "completion announcement must match confirmed Claude model")
        hOld = headerInfo(headerAtRow(panel, 1, panelHost))
        compare(hOld.label, "Gemini", "legacy answer must never relabel")

        // Arbitrary/malformed IDs must never be echoed or treated as Claude.
        const bad = ["evil-model", "claude-haiku-4.5", "gemini-", "claude-sonnet-4.6\n"]
        const badBlocks = []
        for (let i = 0; i < bad.length; ++i) {
            badBlocks.push({ ID: i * 2 + 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q" + i })
            badBlocks.push({ ID: i * 2 + 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "A" + i,
                Model: bad[i], Message: i * 2 + 2, Ended: ended, Millis: 500, Status: "refused" })
        }
        panel.acceptPage({ Desktop: true, State: "ready", Model: "evil-model",
            Next: badBlocks.length + ":0", More: false, Blocks: badBlocks }, true)
        flush(panelHost)
        for (let i = 0; i < bad.length; ++i) {
            const info = headerInfo(headerAtRow(panel, i * 2 + 1, panelHost))
            compare(info.label, "Gemini", "untrusted ID " + bad[i] + " must fall back to Gemini")
            compare(info.glyph, "spark", "untrusted ID " + bad[i] + " must keep spark")
            compare(info.status, "Gemini từ chối trả lời.", "untrusted ID " + bad[i] + " must not use Claude status")
        }
    }

    function test_trial_chat_claude_waiting_chip_audio_edit_and_gemini_preserved() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        panelHost.visible = false
        chatLoader.visible = true
        chatLoader.setSource("TrialChat.qml", { transportEnabled: false })
        tryVerify(() => chatLoader.status === Loader.Ready, 2000)
        const chat = chatLoader.item
        chat.availableHeight = 560
        flush(chatLoader)

        const efforts = [
            { Value: "medium", Name: "Medium", Current: true },
            { Value: "high", Name: "High", Current: false }
        ]
        const u1 = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi", Message: 1 }

        // 1. Claude: other chat waiting, busy chip, no audio, edit wait.
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "claude-sonnet-4.6",
            Models: familyCatalog("claude-sonnet-4.6"), Efforts: efforts,
            Chat: "c2", Live: "c1", Next: "1:0", More: false, Blocks: [u1] }, true)
        chat.viewedChat = "c2"
        chat.liveChat = "c1"
        flush(chatLoader)
        verify(chat.waitingStripSpec !== null, "Claude waitingElsewhere strip must exist")
        compare(chat.waitingStripSpec.text, "Claude đang trả lời ở cuộc khác")

        compare(chat.modelLockReason, "Chờ Claude trả lời xong để đổi mô hình.")
        chat.activateModelChip()
        compare(chat.dockNoticeLines[0], "Chờ Claude trả lời xong để đổi mô hình.")

        chat.viewedChat = "c1"
        chat.liveChat = "c1"
        chat.editingMessage = 1
        chat.editLoadedMessage = 1
        chat.editLoadedChat = "c1"
        flush(chatLoader)
        chat.submit()
        compare(chat.dockNoticeLines[0], "Chờ Claude trả lời xong để gửi bản sửa.")
        chat.editingMessage = 0
        chat.editLoadedMessage = 0
        chat.editLoadedChat = ""

        chat.acceptPage({ Desktop: true, State: "ready", Model: "claude-sonnet-4.6",
            Models: familyCatalog("claude-sonnet-4.6"), Efforts: efforts,
            VoiceNotice: "audio", Chat: "c1", Next: "1:0", More: false, Blocks: [] }, false)
        chat.refusedReason = "audio"
        flush(chatLoader)
        compare(chat.dockNoticeLines[0], "Claude không nhận ghi âm. Bỏ đoạn ghi rồi gửi.")
        compare(chat.stripSpec.text, "Claude không nhận ghi âm. Tin nhắn chưa được gửi và vẫn còn ở dưới.")

        // 2. Gemini / legacy: all existing Gemini texts preserved.
        chat.refusedReason = ""
        chat.clearDockNotice()
        AiDraft.voiceNotice = ""
        chat.acceptPage({ Desktop: true, State: "streaming", Model: "gemini-4-hydrogen",
            Models: familyCatalog("gemini-4-hydrogen"), Efforts: efforts,
            Chat: "c2", Live: "c1", Next: "1:0", More: false, Blocks: [] }, false)
        chat.viewedChat = "c2"
        chat.liveChat = "c1"
        flush(chatLoader)
        compare(chat.waitingStripSpec.text, "Gemini đang trả lời ở cuộc khác")
        compare(chat.modelLockReason, "Chờ Gemini trả lời xong để đổi mô hình.")

        chat.viewedChat = "c1"
        chat.liveChat = "c1"
        chat.editingMessage = 1
        chat.editLoadedMessage = 1
        chat.editLoadedChat = "c1"
        flush(chatLoader)
        chat.submit()
        compare(chat.dockNoticeLines[0], "Chờ Gemini trả lời xong để gửi bản sửa.")
        chat.editingMessage = 0
        chat.editLoadedMessage = 0
        chat.editLoadedChat = ""

        chat.acceptPage({ Desktop: true, State: "ready", Model: "gemini-4-hydrogen",
            Models: familyCatalog("gemini-4-hydrogen"), Efforts: efforts,
            VoiceNotice: "audio", Chat: "c1", Next: "1:0", More: false, Blocks: [] }, false)
        chat.refusedReason = "audio"
        flush(chatLoader)
        compare(chat.dockNoticeLines[0], "Gemini này không nhận ghi âm. Bỏ đoạn ghi rồi gửi.")
        compare(chat.stripSpec.text, "Gemini này không nhận ghi âm. Tin nhắn chưa được gửi và vẫn còn ở dưới.")
    }
}
