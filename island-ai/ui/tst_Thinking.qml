import QtQuick
import QtTest
import "AiDraft.js" as AiDraft

TestCase {
    id: tc
    name: "Thinking"
    width: 620
    height: 480
    visible: true
    when: windowShown

    AiTheme { id: colors }
    AgentPanel { id: p; theme: colors; width: colors.width - 24; height: 230 }

    property var saidLog: []
    property int thinkingTrueCount: 0

    Connections {
        target: p
        function onSaidChanged() {
            if (p.said.length > 0)
                tc.saidLog.push(p.said)
        }
        function onThinkingChanged() {
            if (p.thinking)
                tc.thinkingTrueCount += 1
        }
    }

    Loader { id: tab; width: 366; height: 420; visible: false }

    property var sent: []
    property var world: ({})
    property var turns: ({})
    property bool hold: false
    property var held: []

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    function flushOne() {
        if (held.length === 0)
            return false
        const fn = held.shift()
        fn()
        return true
    }

    function flushHeld() {
        while (flushOne()) {}
    }

    function busReply(req) {
        if (turns[req]) {
            const patch = typeof turns[req] === "function" ? turns[req](req) : turns[req]
            if (patch)
                world = Object.assign({}, world, patch)
        } else if (req.indexOf("turn:") === 0 && turns["turn:"]) {
            const patch = typeof turns["turn:"] === "function" ? turns["turn:"](req) : turns["turn:"]
            if (patch)
                world = Object.assign({}, world, patch)
        } else if (req.indexOf("chat-open:") === 0 && turns["chat-open:"]) {
            const patch = typeof turns["chat-open:"] === "function" ? turns["chat-open:"](req) : turns["chat-open:"]
            if (patch)
                world = Object.assign({}, world, patch)
        }
        const state = Object.assign({ State: "ready", Used: 0, Model: "gemini", View: 1, Rev: 0,
            Run: "a".repeat(32), Lazy: true, Unlimited: true, Desktop: true, Items: [] }, world)
        const blocks = state.Blocks || []
        const tail = state.Tail
        const delta = state.Delta
        const more = state.More === true
        const reset = state.Reset === true
        const nextOverride = state.NextOverride
        delete state.Blocks
        delete state.Tail
        delete state.Delta
        delete state.More
        delete state.Reset
        delete state.NextOverride
        if (req.indexOf("poll:") === 0) {
            const parts = req.replace(/^poll:(?:edit:)?/, "").split(":")
            const from = parts.length === 3 && Number(parts[0]) !== state.View ? 0 : Number(parts[parts.length - 2])
            const pageBlocks = reset ? blocks : blocks.slice(from)
            state.Next = nextOverride !== undefined ? nextOverride
                : (blocks.length + ":" + (tail || delta ? Number(parts[parts.length - 1]) + 1 : 0))
            state.More = more
            if (reset)
                state.Reset = true
            state.Blocks = pageBlocks
            if (tail)
                state.Tail = tail
            if (delta)
                state.Delta = delta
        }
        return JSON.stringify(state)
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            tc.sent.push(req)
            const deliver = () => {
                const call = replyObj.createObject(tc, { value: tc.busReply(req) })
                resolve(call)
            }
            if (tc.hold)
                tc.held.push(deliver)
            else
                Qt.callLater(deliver)
        }
    })

    function init() {
        AiDraft.clear()
        tab.source = ""
        tab.visible = false
        tab.width = 366
        tab.height = 420
        sent = []
        world = ({})
        turns = ({})
        hold = false
        held = []
        p.visible = true
        p.clearAll()
        p.pendingBody = ""
        p.pendingTaken = false
        p.stopping = false
        p.said = ""
        colors.dark = false
        colors.panelWidth = 366
        saidLog = []
        thinkingTrueCount = 0
    }

    function cleanup() {
        hold = false
        held = []
        tab.source = ""
        tab.visible = false
        wait(0)
        AiDraft.clear()
    }

    function resetSpy() {
        p.said = ""
        saidLog = []
        thinkingTrueCount = 0
    }

    function thinkingAnnouncements() {
        return saidLog.filter(s => s === "Đang suy luận…").length
    }

    function page(extra = {}, isReplay = false) {
        p.acceptPage(Object.assign({ Chat: "a", Live: "a", Turn: { State: "sent", Token: "one" },
            State: "streaming", Next: "1:0", Blocks: [
                { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "A" }
            ] }, extra), isReplay)
        wait(35)
    }

    function status(root = p, where = "") {
        const s = findVisible(root, "assistantStatus")
        verify(s && s.visible, where)
        return s
    }

    function findVisible(node, name) {
        if (!node || node.visible === false)
            return null
        if (node.objectName === name)
            return node
        const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
        const seen = []
        for (const list of lists) {
            for (let i = 0; list && i < list.length; ++i) {
                if (seen.indexOf(list[i]) !== -1 || list[i] === node)
                    continue
                seen.push(list[i])
                const hit = findVisible(list[i], name)
                if (hit)
                    return hit
            }
        }
        return null
    }

    function findPanel(node) {
        if (!node)
            return null
        if (typeof node.acceptPage === "function" && typeof node.countText === "function")
            return node
        const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
        const seen = []
        for (const list of lists) {
            for (let i = 0; list && i < list.length; ++i) {
                if (seen.indexOf(list[i]) !== -1 || list[i] === node)
                    continue
                seen.push(list[i])
                const hit = findPanel(list[i])
                if (hit)
                    return hit
            }
        }
        return null
    }

    function findComposer(node, seen = new Set()) {
        if (!node || seen.has(node))
            return null
        seen.add(node)
        if (node instanceof TextEdit && !node.readOnly)
            return node
        for (const list of [node.data, node.contentItem ? [node.contentItem] : null]) {
            for (let i = 0; list && i < list.length; ++i) {
                const hit = findComposer(list[i], seen)
                if (hit)
                    return hit
            }
        }
        return null
    }

    function loadTrialChat(initialWorld, w = 366) {
        p.visible = false
        tab.width = w
        tab.visible = true
        world = Object.assign({}, initialWorld)
        tab.setSource("TrialChat.qml", { sessionBus: tc.fakeBus })
        tryVerify(() => tab.status === Loader.Ready && tab.item !== null, 2000)
        const chat = tab.item
        tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
        chat.serviceOwned = true
        chat.warmedAt = Date.now()
        return chat
    }

    function test_thinking_from_taken_to_first_words() {
        page()
        compare(status().text, "Đang suy luận…")
        page({ Next: "1:1", Delta: "B" })
        compare(status().text, "Đang trả lời…")
        compare(p.thinking, false)
    }
    function test_not_while_sending() {
        p.pendingBody = "A"
        page({ State: "connecting", Turn: { State: "opening" }, Next: "0:0", Blocks: [] })
        compare(p.thinking, false)
        p.pendingTaken = true
        page({ Next: undefined })
        compare(p.thinking, true)
    }
    function test_not_for_another_conversation() {
        page({ Live: "b" })
        compare(p.thinking, false)
    }
    function test_gone_after_stop_error_empty() {
        for (let state of ["stopping", "interrupted", "ready", "failed"]) {
            page()
            compare(p.thinking, true)
            page({ State: state })
            compare(p.thinking, false)
        }
    }
    function test_shown_after_reopening() {
        p.visible = false
        page()
        p.visible = true
        compare(status().text, "Đang suy luận…")
    }
    function test_no_jump_when_words_come_data() {
        const rows = []
        for (let w of [366, 600])
            for (let d of [false, true])
                rows.push({ tag: w + "-" + d, w, d })
        return rows
    }
    function test_no_jump_when_words_come(data) {
        colors.dark = data.d
        colors.panelWidth = data.w
        page()
        const label = status()
        const y = label.mapToItem(p, 0, 0).y
        verify(Qt.colorEqual(label.color, colors.accent))
        verify(label.mapToItem(p, 0, 0).x + label.width <= p.width)
        page({ Next: "1:1", Delta: "B" })
        compare(status(), label)
        compare(label.mapToItem(p, 0, 0).y, y)
        verify(Qt.colorEqual(label.color, colors.accent))

        // First words arriving via formatted Tail also keep the same header y.
        p.clearAll()
        page()
        const beforeTailY = status().mapToItem(p, 0, 0).y
        page({ Next: "1:1", Tail: { Keep: 0, Blocks: [
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "B" }
        ] } })
        const tailLabel = status()
        compare(tailLabel.text, "Đang trả lời…")
        compare(tailLabel.mapToItem(p, 0, 0).y, beforeTailY)
        verify(Qt.colorEqual(tailLabel.color, colors.accent))
    }
    function test_follow_up_and_correction() {
        page({ State: "ready" })
        for (let edit of [false, true]) {
            page({ Next: "2:0", Blocks: [
                { ID: 2, Message: 2, Conversation: 1, Role: "user", Kind: "text", Text: "B", Edited: edit }
            ] })
            compare(p.thinking, true)
            page({ State: "ready", Next: "2:0" })
        }
    }
    function test_reader_scrolled_up_is_not_moved() {
        page({ State: "ready", Blocks: [
            { ID: 1, Message: 1, Conversation: 1, Role: "user", Kind: "text", Text: "line\n".repeat(80) }
        ] })
        p.cancelSending(50)
        const y = p.readingY()
        page()
        compare(p.thinking, true)
        compare(p.readingY(), y)
    }
    function test_said_once_to_the_screen_reader() {
        page()
        compare(p.said, "Đang suy luận…")
        p.said = ""
        page()
        compare(p.said, "")
    }

    function test_thinking_not_reannounced_on_first_committed_words_data() {
        return [
            { tag: "live-committed" },
            { tag: "live-committed-reset" },
            { tag: "live-tail-to-ready" },
            { tag: "preview-to-committed-streaming" },
            { tag: "preview-to-committed-only" },
            { tag: "preview-to-ready" },
            { tag: "preview-to-reset-replay" },
            { tag: "reset-while-still-thinking" },
            { tag: "incomplete-replay" }
        ]
    }

    function test_thinking_not_reannounced_on_first_committed_words(d) {
        const userRow = { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "A" }
        const liveRow = { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "B" }
        const doneRow = { ID: 2, Conversation: 1, Message: 2, Role: "assistant", Kind: "text", Text: "B", Status: "done" }

        if (d.tag === "incomplete-replay") {
            page({ More: true, Next: "1:0", Blocks: [userRow] }, true)
            compare(p.thinking, false)
            compare(thinkingAnnouncements(), 0)
            page({ More: false, Next: "2:0", Blocks: [liveRow] }, false)
            compare(p.thinking, false)
            compare(thinkingAnnouncements(), 0)
            return
        }

        page()
        compare(p.thinking, true)
        compare(thinkingAnnouncements(), 1)
        resetSpy()

        if (d.tag === "live-committed") {
            page({ Next: "2:0", More: false, Blocks: [liveRow] })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
            compare(status().text, "Đang trả lời…")
            page({ State: "ready", Next: "2:0", More: false, Blocks: [doneRow] })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "live-committed-reset") {
            page({ Reset: true, Next: "2:0", More: false, Blocks: [userRow, liveRow] }, true)
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
            compare(status().text, "Đang trả lời…")
        } else if (d.tag === "live-tail-to-ready") {
            page({ Next: "1:1", More: false, Tail: { Keep: 0, Blocks: [liveRow] } })
            compare(p.thinking, false)
            compare(status().text, "Đang trả lời…")
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
            page({ State: "ready", Next: "2:0", More: false, Blocks: [doneRow] })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "preview-to-committed-streaming") {
            page({ Next: "1:1", Delta: "B" })
            compare(p.thinking, false)
            page({ Next: "2:1", More: false, Blocks: [liveRow],
                Tail: { Keep: 0, Blocks: [{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "C" }] } })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "preview-to-committed-only") {
            page({ Next: "1:1", Delta: "B" })
            compare(p.thinking, false)
            page({ Next: "2:0", More: false, Blocks: [liveRow] })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "preview-to-ready") {
            page({ Next: "1:1", Delta: "B" })
            compare(p.thinking, false)
            page({ State: "ready", Next: "2:0", More: false, Blocks: [doneRow] })
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "preview-to-reset-replay") {
            page({ Next: "1:1", Delta: "B" })
            compare(p.thinking, false)
            page({ Reset: true, Next: "2:0", More: false, Blocks: [userRow, liveRow] }, true)
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
            page({ State: "ready", Reset: true, Next: "2:0", More: false, Blocks: [userRow, doneRow] }, true)
            compare(p.thinking, false)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        } else if (d.tag === "reset-while-still-thinking") {
            page({ Reset: true, Next: "1:0", More: false, Blocks: [userRow] }, true)
            compare(p.thinking, true)
            compare(thinkingTrueCount, 0)
            compare(thinkingAnnouncements(), 0)
        }
    }

    function test_trialchat_stopping() {
        const userRow = { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "A" }
        const chat = loadTrialChat({
            State: "streaming", View: 1, Chat: "c1", Live: "c1",
            Turn: { Token: "t1", State: "sent" }, Blocks: [userRow]
        })
        const panel = findPanel(chat)
        verify(panel !== null)
        tryCompare(panel, "thinking", true, 1000)
        compare(status(panel).text, "Đang suy luận…")
        compare(panel.said, "Đang suy luận…")
        panel.said = ""

        const heard = []
        const onSaid = () => { if (panel.said.length > 0) heard.push(panel.said) }
        panel.saidChanged.connect(onSaid)
        try {
            hold = true
            chat.requestStop()
            // Gone at once on Stop, even before the broker replies to cancel.
            compare(chat.stopQueued, true)
            compare(panel.thinking, false)
            compare(findVisible(panel, "assistantStatus"), null)

            // Broker acks cancel with a status-only reply while State is still streaming.
            flushOne()
            tryVerify(() => !chat.pending, 1000)
            compare(chat.phase, "streaming")
            compare(chat.stopQueued, true)
            compare(panel.thinking, false)

            // Worker finishes stopping on the next poll.
            world = Object.assign({}, world, {
                State: "ready", Live: "",
                Blocks: [userRow, { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "Đã dừng." }]
            })
            hold = false
            flushHeld()
            chat.pollNow()
            tryCompare(chat, "phase", "ready", 1000)
            compare(panel.thinking, false)
            compare(heard.filter(s => s === "Đang suy luận…").length, 0)
        } finally {
            panel.saidChanged.disconnect(onSaid)
        }
    }

    function test_trialchat_reopening() {
        const u1 = { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "Câu cũ" }
        let chat = loadTrialChat({ State: "ready", View: 1, Chat: "c1", Blocks: [u1] })
        let panel = findPanel(chat)
        verify(panel !== null)

        // Hide while sending ("Đang gửi…"); CLI takes it while closed; reopen shows "Đang suy luận…".
        let tok = ""
        turns["turn:"] = req => {
            tok = JSON.parse(req.slice(5)).Token
            return { State: "connecting", View: 1, Chat: "c1", Live: "c1", Turn: { Token: tok, State: "opening" } }
        }
        findComposer(chat).text = "Câu hai"
        chat.submit()
        tryVerify(() => !chat.pending && chat.phase === "connecting", 1000)
        compare(panel.thinking, false)
        compare(findVisible(panel, "sendingStatus").text, "Đang gửi…")

        tab.visible = false
        wait(20)
        const u2 = { ID: 2, Conversation: 1, Message: 2, Role: "user", Kind: "text", Text: "Câu hai" }
        world = { State: "streaming", View: 1, Chat: "c1", Live: "c1", Turn: { Token: tok, State: "sent" }, Blocks: [u1, u2] }
        tab.visible = true
        tryCompare(panel, "thinking", true, 1000)
        compare(status(panel).text, "Đang suy luận…")
        compare(panel.said, "Đang suy luận…")

        // Hiding and reopening again while still waiting keeps the sign without re-announcing.
        panel.said = ""
        tab.visible = false
        wait(20)
        tab.visible = true
        tryVerify(() => !chat.pending, 1000)
        wait(40)
        compare(panel.thinking, true)
        compare(status(panel).text, "Đang suy luận…")
        compare(panel.said, "")

        // Cold reload with multi-page replay: never shown while More is true, shown once caught up.
        tab.source = ""
        wait(0)
        hold = true
        world = { State: "streaming", View: 1, Chat: "c1", Live: "c1", Turn: { Token: tok, State: "sent" },
            Blocks: [u1], More: true }
        tab.setSource("TrialChat.qml", { sessionBus: tc.fakeBus })
        tryVerify(() => tab.status === Loader.Ready && tab.item !== null, 2000)
        chat = tab.item
        panel = findPanel(chat)
        flushOne() // page 1 (More: true)
        tryVerify(() => chat.morePending === true, 1000)
        compare(panel.thinking, false)
        compare(panel.said, "")

        world = Object.assign({}, world, { Blocks: [u1, u2], More: false })
        hold = false
        flushHeld()
        tryCompare(panel, "thinking", true, 1000)
        compare(status(panel).text, "Đang suy luận…")
        compare(panel.said, "Đang suy luận…")
    }

    function test_trialchat_status_only_replies_data() {
        return [
            { tag: "chat-open-before-poll" },
            { tag: "during-incomplete-replay" },
            { tag: "status-only-clears-thinking" }
        ]
    }

    function test_trialchat_status_only_replies(d) {
        const u1 = { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "A" }
        const a1 = { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đã có chữ" }

        if (d.tag === "chat-open-before-poll") {
            // Switching to a streaming chat via status-only chat-open: must not flash thinking before first poll.
            const chat = loadTrialChat({
                State: "streaming", View: 1, Chat: "c2", Live: "c1",
                Turn: { Token: "t1", State: "sent" }, Blocks: [u1]
            })
            const panel = findPanel(chat)
            compare(panel.thinking, false)
            panel.said = ""

            const heard = []
            const onSaid = () => { if (panel.said.length > 0) heard.push(panel.said) }
            panel.saidChanged.connect(onSaid)
            try {
                hold = true
                turns["chat-open:"] = () => ({
                    State: "streaming", View: 2, Chat: "c1", Live: "c1",
                    Turn: { Token: "t1", State: "sent" }, Blocks: [u1], Tail: { Keep: 0, Blocks: [a1] }
                })
                chat.openChat("c1")
                flushOne() // status-only chat-open:c1 reply (no Next)
                tryVerify(() => chat.viewedChat === "c1", 1000)
                compare(panel.thinking, false, "status-only chat-open must not show thinking before hydrating")
                compare(heard.filter(s => s === "Đang suy luận…").length, 0)

                hold = false
                flushHeld() // first poll brings Tail words
                tryVerify(() => !chat.pending && panel.blockCount === 2, 1000)
                wait(35)
                compare(panel.thinking, false)
                compare(status(panel, "chat-open-tail").text, "Đang trả lời…")
                compare(heard.filter(s => s === "Đang suy luận…").length, 0)
            } finally {
                panel.saidChanged.disconnect(onSaid)
            }
            return
        }

        if (d.tag === "during-incomplete-replay") {
            // Status-only reply during an incomplete replay (More: true) must not show thinking.
            hold = true
            world = { State: "streaming", View: 1, Chat: "c3", Live: "c3",
                Turn: { Token: "t3", State: "sent" }, Blocks: [u1], More: true }
            p.visible = false
            tab.visible = true
            tab.setSource("TrialChat.qml", { sessionBus: tc.fakeBus })
            tryVerify(() => tab.status === Loader.Ready && tab.item !== null, 2000)
            const chat = tab.item
            const panel = findPanel(chat)
            flushOne() // page 1 with More: true
            tryVerify(() => chat.morePending === true, 1000)
            compare(panel.thinking, false)
            panel.said = ""

            const heard = []
            const onSaid = () => { if (panel.said.length > 0) heard.push(panel.said) }
            panel.saidChanged.connect(onSaid)
            try {
                chat.acceptPage({ State: "streaming", View: 1, Chat: "c3", Live: "c3",
                    Turn: { Token: "t3", State: "sent" } }, false)
                compare(panel.thinking, false, "status-only reply during incomplete replay must not show thinking")
                compare(heard.filter(s => s === "Đang suy luận…").length, 0)
            } finally {
                panel.saidChanged.disconnect(onSaid)
            }
            return
        }

        // Status-only reply ending streaming or moving Live away clears thinking immediately.
        const chat = loadTrialChat({
            State: "streaming", View: 1, Chat: "c3", Live: "c3",
            Turn: { Token: "t3", State: "sent" }, Blocks: [u1], More: false
        })
        const panel = findPanel(chat)
        tryCompare(panel, "thinking", true, 1000)
        chat.acceptPage({ State: "ready", View: 1, Chat: "c3", Live: "" }, false)
        compare(panel.thinking, false)
    }

    function test_trialchat_new_conversation_before_number() {
        // Brand-new conversation has no number yet (Chat: "").
        const chat = loadTrialChat({ State: "ready", View: 1, Chat: "", Blocks: [] })
        const panel = findPanel(chat)
        compare(chat.viewedChat, "")
        compare(panel.thinking, false)

        let tok = ""
        hold = true
        turns["turn:"] = req => {
            const body = JSON.parse(req.slice(5))
            compare(body.Chat, "")
            tok = body.Token
            return { State: "connecting", View: 1, Chat: "", Live: "", Turn: { Token: tok, State: "opening" } }
        }
        findComposer(chat).text = "Hà Nội ở đâu?"
        chat.submit()
        compare(panel.thinking, false)
        compare(findVisible(panel, "sendingStatus").text, "Đang gửi…")

        // Status-only turn: reply while opening (still no conversation number).
        flushOne()
        tryVerify(() => !chat.pending && chat.phase === "connecting", 1000)
        compare(chat.viewedChat, "")
        compare(panel.thinking, false)
        compare(findVisible(panel, "sendingStatus").text, "Đang gửi…")

        const heard = []
        panel.said = ""
        const onSaid = () => { if (panel.said.length > 0) heard.push(panel.said) }
        panel.saidChanged.connect(onSaid)
        try {
            // CLI takes the message and assigns "c1": status-only reply arrives before poll.
            world = { State: "streaming", View: 1, Chat: "c1", Live: "c1", Turn: { Token: tok, State: "sent" },
                Blocks: [{ ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "Hà Nội ở đâu?" }] }
            chat.enqueue("folders")
            flushOne() // status-only reply for folders carries State/Chat/Live/Turn, no Next
            tryVerify(() => chat.viewedChat === "c1" && panel.pendingTaken, 1000)
            compare(findVisible(panel, "sendingStatus"), null)
            compare(panel.thinking, true)
            compare(status(panel, "after-taken-status").text, "Đang suy luận…")
            compare(heard.filter(s => s === "Đang suy luận…").length, 1)

            // Poll commits user block; sendingTurn clears; thinking stays without re-announcing.
            hold = false
            flushHeld()
            chat.pollNow()
            tryVerify(() => chat.sendingTurn === null && panel.blockCount === 1 && !chat.pending, 1000)
            compare(panel.thinking, true)
            compare(status(panel, "after-user-poll").text, "Đang suy luận…")
            compare(heard.filter(s => s === "Đang suy luận…").length, 1)
            const beforeY = status(panel, "before-tail").mapToItem(panel, 0, 0).y

            // First words arrive via Tail -> "Đang trả lời…" without jump or re-announcement.
            world = Object.assign({}, world, {
                Tail: { Keep: 0, Blocks: [{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Hà Nội nằm ở miền Bắc." }] }
            })
            chat.pollNow()
            tryVerify(() => !chat.pending && panel.blockCount === 2, 1000)
            wait(35)
            compare(panel.thinking, false)
            const liveLabel = status(panel, "after-tail")
            compare(liveLabel.text, "Đang trả lời…")
            compare(liveLabel.mapToItem(panel, 0, 0).y, beforeY)
            compare(heard.filter(s => s === "Đang suy luận…").length, 1)

            // Answer finishes -> ready without false re-announcement.
            world = {
                State: "ready", View: 1, Chat: "c1", Live: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "Hà Nội ở đâu?" },
                    { ID: 2, Conversation: 1, Message: 2, Role: "assistant", Kind: "text", Text: "Hà Nội nằm ở miền Bắc.", Status: "done" }
                ]
            }
            chat.pollNow()
            tryCompare(chat, "phase", "ready", 1000)
            compare(panel.thinking, false)
            compare(heard.filter(s => s === "Đang suy luận…").length, 1)

            // Sending right after chat-new (unhydrated new conversation, no number yet) with synchronous taken reply.
            hold = true
            turns["chat-new"] = () => ({ State: "ready", View: 2, Chat: "", Live: "", Blocks: [] })
            chat.newChat(false)
            flushOne() // status-only chat-new reply; poll for View 2 is still held
            tryVerify(() => chat.viewNo === 2 && chat.viewedChat === "" && !chat.hasHydrated, 1000)
            turns["turn:"] = req => {
                const body = JSON.parse(req.slice(5))
                compare(body.Chat, "")
                return { State: "streaming", View: 2, Chat: "c2", Live: "c2", Turn: { Token: body.Token, State: "sent" },
                    Blocks: [{ ID: 1, Conversation: 1, Message: 1, Role: "user", Kind: "text", Text: "Tin mới" }] }
            }
            findComposer(chat).text = "Tin mới"
            chat.submit()
            flushOne() // status-only turn: reply with taken=true while hasHydrated is still false
            tryVerify(() => chat.viewedChat === "c2" && panel.pendingTaken, 1000)
            compare(panel.thinking, true)
            compare(status(panel, "after-chat-new-taken").text, "Đang suy luận…")
            compare(heard.filter(s => s === "Đang suy luận…").length, 2)

            // Switching away before a new conversation has its number must not show thinking on the other chat.
            hold = false
            flushHeld()
            world = { State: "ready", View: 3, Chat: "", Live: "", Blocks: [] }
            turns["chat-new"] = () => ({ State: "ready", View: 3, Chat: "", Live: "", Blocks: [] })
            chat.newChat(false)
            tryVerify(() => chat.viewNo === 3 && chat.viewedChat === "" && !chat.pending, 1000)
            hold = true
            let tok3 = ""
            turns["turn:"] = req => {
                const body = JSON.parse(req.slice(5))
                tok3 = body.Token
                return { State: "connecting", View: 3, Chat: "", Live: "", Turn: { Token: tok3, State: "opening" } }
            }
            findComposer(chat).text = "Chuyển sang cuộc khác"
            chat.submit()
            flushOne() // turn: opening
            tryVerify(() => !chat.pending && chat.phase === "connecting", 1000)
            turns["chat-open:"] = () => ({ State: "streaming", View: 4, Chat: "c9", Live: "c3",
                Turn: { Token: tok3, State: "sent" }, Blocks: [] })
            chat.openChat("c9")
            hold = false
            flushHeld()
            tryVerify(() => chat.viewedChat === "c9" && !chat.pending, 1000)
            compare(panel.thinking, false)
            compare(heard.filter(s => s === "Đang suy luận…").length, 2)
        } finally {
            panel.saidChanged.disconnect(onSaid)
        }
    }
}
