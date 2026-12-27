import QtQuick
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// End-to-end tab tests for the message queue while answering, opening, held,
// cancelled, recovered on helper loss, guarded against swap misfires, and
// older-helper fallback.
Item {
    id: scene
    width: 660
    height: 540

    property var sent: []
    property var held: []
    property bool hold: false
    property var holdWhen: null
    property var override: null

    // Stateful fake broker matching queue.go, panel.go, and compose.go.
    property bool legacyBroker: false
    property bool canQueueServer: true
    property bool canEditServer: true
    property bool desktopMode: true
    property string brokerState: "ready"
    property int viewNo: 1
    property string chatId: "a".repeat(32)
    property string otherChatId: "b".repeat(32)
    property string liveChatId: ""
    property string chatAccess: "open"
    property string runId: "1".repeat(32)
    property bool shareAccepted: true
    property bool canRecordServer: false
    property var recordingState: null
    property var blocks: []
    property var messageTexts: ({})
    property var staged: []
    property var aside: []
    property var draftsByChat: ({})
    property var editing: null
    property var turnStatus: null
    property var queueMsgs: []
    property string queueChat: ""
    property int queueView: 0
    property bool queueHeld: false
    property bool queueDirty: false
    property bool queueStarting: false
    property bool stripQueueText: false
    property var openingItemIds: []
    property int nextMsgId: 10
    property int nextBlockId: 10

    Loader {
        id: tab
        width: 366
        height: 350
    }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    function resetBroker() {
        sent = []
        held = []
        hold = false
        holdWhen = null
        override = null
        legacyBroker = false
        canQueueServer = true
        canEditServer = true
        desktopMode = true
        brokerState = "ready"
        viewNo = 1
        chatId = "a".repeat(32)
        liveChatId = ""
        chatAccess = "open"
        runId = "1".repeat(32)
        shareAccepted = true
        canRecordServer = false
        recordingState = null
        staged = []
        aside = []
        draftsByChat = ({})
        editing = null
        turnStatus = null
        queueMsgs = []
        queueChat = ""
        queueView = 0
        queueHeld = false
        queueDirty = false
        queueStarting = false
        stripQueueText = false
        openingItemIds = []
        nextMsgId = 10
        nextBlockId = 10
        blocks = [
            { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu đầu", Message: 2, Editable: true },
            { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời đầu", Message: 3, Status: "done" }
        ]
        messageTexts = { 2: "Câu đầu" }
    }

    function makeItem(id, name, warn) {
        return { ID: id, Kind: "text", Name: name, Bytes: 12, Warn: warn || "" }
    }

    function cloneItems(list) {
        return (list || []).map(it => Object.assign({}, it))
    }

    function queueHere() {
        return queueChat === chatId && (queueChat !== "" || queueView === viewNo)
    }

    function queueRows(full) {
        return queueMsgs.map(m => {
            const r = { Token: m.token }
            if (m.items.length > 0)
                r.Files = m.items.length
            if (full && !stripQueueText) {
                if (m.text)
                    r.Text = m.text
                if (m.items.length > 0)
                    r.Names = m.items.map(it => it.Name)
            }
            return r
        })
    }

    function queueableStaged() {
        if (openingItemIds.length === 0)
            return staged.slice()
        const owned = {}
        for (const id of openingItemIds)
            owned[id] = true
        return staged.filter(s => !owned[s.ID])
    }

    function viewPayload(extra) {
        const v = {
            State: brokerState,
            Used: 0,
            Model: "gemini-4-hydrogen",
            View: viewNo,
            Chat: chatId,
            Access: chatAccess,
            Rev: 1,
            Run: runId,
            Lazy: true,
            Unlimited: true,
            Desktop: desktopMode,
            ShareAccepted: shareAccepted,
            CanRecord: canRecordServer,
            Items: cloneItems(staged)
        }
        if (canQueueServer && !legacyBroker)
            v.CanQueue = true
        if (liveChatId)
            v.Live = liveChatId
        if (queueHeld && queueMsgs.length > 0 && queueHere())
            v.QueueHeld = true
        if (editing)
            v.Editing = { Message: editing.Message, Files: Boolean(editing.Files) }
        if (recordingState)
            v.Recording = Object.assign({}, recordingState)
        if (turnStatus)
            v.Turn = Object.assign({}, turnStatus)
        return Object.assign(v, extra || {})
    }

    function endBrokerEdit() {
        if (aside.length > 0)
            staged = aside.concat(staged)
        aside = []
        editing = null
    }

    function startAnswering(tok = "turnA", text = "Câu hỏi A") {
        const msgNo = nextMsgId++
        blocks = blocks.concat([{ ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: text, Message: msgNo, Editable: true }])
        messageTexts[msgNo] = text
        brokerState = "streaming"
        liveChatId = chatId
        turnStatus = { Token: tok, State: "sent" }
    }

    function handleRequest(req) {
        if (override) {
            const custom = override(req)
            if (custom !== undefined)
                return custom
        }
        if (req.indexOf("poll:") === 0) {
            const asksEdit = req.indexOf("poll:edit:") === 0
            if (asksEdit && legacyBroker)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const raw = asksEdit ? req.slice("poll:edit:".length) : req.slice("poll:".length)
            const parts = raw.split(":")
            const reqView = parts.length === 3 ? Number(parts[0]) : -1
            const from = reqView >= 0 && reqView !== viewNo ? 0 : Number(parts[parts.length - 2])
            const outBlocks = blocks.slice(from).map(b => {
                const copy = Object.assign({}, b)
                if (!asksEdit)
                    delete copy.Editable
                return copy
            })
            const extra = { Next: blocks.length + ":0", More: false, Blocks: outBlocks }
            if (asksEdit)
                extra.CanEdit = canEditServer && chatAccess === "open" && chatId.length > 0
            if (queueHere() && (queueDirty || (queueMsgs.length > 0 && from === 0))) {
                extra.Queue = queueRows(true)
                queueDirty = false
            }
            const payload = viewPayload(extra)
            if (!asksEdit)
                delete payload.CanQueue
            return { value: JSON.stringify(payload) }
        }
        if (req.indexOf("queue:") === 0) {
            if (!canQueueServer || legacyBroker)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const body = JSON.parse(req.slice(6))
            const qItems = queueableStaged()
            const reqItems = Array.isArray(body.Items) ? body.Items : []
            if (reqItems.length !== qItems.length)
                return { error: "com.macosglass.IslandAI1.Error.ItemsChanged" }
            for (let i = 0; i < reqItems.length; ++i) {
                if (reqItems[i] !== qItems[i].ID)
                    return { error: "com.macosglass.IslandAI1.Error.ItemsChanged" }
            }
            if (qItems.length > 0 && !shareAccepted)
                return { error: "com.macosglass.IslandAI1.Error.ConsentRequired" }
            if (!body.Confirm && qItems.some(s => s.Warn === "secret"))
                return { error: "com.macosglass.IslandAI1.Error.SecretWarning" }
            if (queueMsgs.length >= 5)
                return { error: "com.macosglass.IslandAI1.Error.QueueFull" }
            if (!body.After || (turnStatus && body.After !== turnStatus.Token))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (queueMsgs.length === 0) {
                queueChat = chatId
                queueView = viewNo
            }
            queueMsgs = queueMsgs.concat([{ token: body.Token, text: body.Text || "", items: qItems }])
            queueDirty = false
            if (qItems.length > 0) {
                const taken = {}
                for (const s of qItems)
                    taken[s.ID] = true
                staged = staged.filter(s => !taken[s.ID])
            }
            return { value: JSON.stringify(viewPayload({ Queue: queueRows(true) })) }
        }
        if (req.indexOf("queue-drop:") === 0) {
            const tok = req.slice("queue-drop:".length)
            if (!queueHere())
                return { error: "com.macosglass.IslandAI1.Error.QueueGone" }
            const idx = queueMsgs.findIndex(m => m.token === tok)
            if (idx === -1 || (idx === 0 && queueStarting))
                return { error: "com.macosglass.IslandAI1.Error.QueueGone" }
            const m = queueMsgs[idx]
            if (editing || staged.length + m.items.length > 5)
                return { error: "com.macosglass.IslandAI1.Error.QueueNoRoom" }
            staged = staged.concat(m.items)
            queueMsgs = queueMsgs.filter((_, i) => i !== idx)
            if (queueMsgs.length === 0)
                queueHeld = false
            queueDirty = false
            return { value: JSON.stringify(viewPayload({
                Queue: queueRows(true),
                Dropped: { Token: tok, Text: m.text }
            })) }
        }
        if (req === "queue-send") {
            if (!queueHere() || !queueHeld || queueStarting || queueMsgs.length === 0 || editing || brokerState !== "ready")
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            const head = queueMsgs[0]
            queueMsgs = queueMsgs.slice(1)
            queueHeld = false
            queueDirty = true
            const msgNo = nextMsgId++
            let bodyText = head.text
            for (const it of head.items)
                bodyText += (bodyText ? "\n" : "") + "📎 " + it.Name
            blocks = blocks.concat([{ ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: bodyText, Message: msgNo, Editable: true }])
            brokerState = "streaming"
            liveChatId = chatId
            turnStatus = { Token: head.token, State: "sent" }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "cancel") {
            if (brokerState === "streaming") {
                brokerState = "ready"
                liveChatId = ""
                if (queueMsgs.length > 0)
                    queueHeld = true
            }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("edit:") === 0) {
            if (legacyBroker)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const body = JSON.parse(req.slice(5))
            const text = messageTexts[body.Message]
            if (!text || body.Chat !== chatId)
                return { error: "com.macosglass.IslandAI1.Error.InvalidEdit" }
            if (!editing) {
                aside = staged
                staged = []
            }
            editing = { Message: body.Message, Files: false }
            const v = viewPayload()
            v.Editing = { Message: editing.Message, Text: text, Files: false }
            return { value: JSON.stringify(v) }
        }
        if (req === "edit-end") {
            endBrokerEdit()
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "share-accept") {
            shareAccepted = true
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("attach:") === 0) {
            const urls = JSON.parse(req.slice(7))
            for (const u of urls) {
                const name = String(u).split("/").pop() || "file.txt"
                staged = staged.concat([makeItem("att-" + staged.length + "-" + name, name)])
            }
            return { value: JSON.stringify(viewPayload({ Rejected: [] })) }
        }
        if (req.indexOf("chat-open:") === 0) {
            const target = req.slice("chat-open:".length)
            if (target !== chatId) {
                endBrokerEdit()
                draftsByChat[chatId] = staged
                chatId = target
                staged = draftsByChat[target] || []
                delete draftsByChat[target]
                viewNo += 1
                if (queueHere() && queueMsgs.length > 0)
                    queueDirty = true
            }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("chat-delete:") === 0) {
            const body = JSON.parse(req.slice("chat-delete:".length))
            for (const id of (body.IDs || [])) {
                if (queueChat === id) {
                    queueMsgs = []
                    queueHeld = false
                }
            }
            endBrokerEdit()
            staged = []
            chatId = ""
            viewNo += 1
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "logout") {
            endBrokerEdit()
            staged = []
            queueMsgs = []
            queueHeld = false
            draftsByChat = ({})
            chatId = ""
            viewNo += 1
            brokerState = desktopMode ? "disconnected" : "closed"
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "rec-start") {
            recordingState = { Seconds: 1, Level: 0.3 }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "rec-stop" || req === "rec-cancel") {
            recordingState = null
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "rec-check") {
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("turn:") === 0) {
            const body = JSON.parse(req.slice(5))
            const target = editing ? editing.Message : 0
            if ((body.Edits || 0) !== target)
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            const msgNo = nextMsgId++
            const b = { ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: body.Text, Message: msgNo, Editable: true }
            blocks = blocks.concat([b])
            messageTexts[msgNo] = body.Text
            staged = []
            endBrokerEdit()
            brokerState = "streaming"
            liveChatId = chatId
            turnStatus = { Token: body.Token, State: "sent" }
            return { value: JSON.stringify(viewPayload()) }
        }
        return { value: JSON.stringify(viewPayload()) }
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

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sent.push(req)
            const deliver = () => {
                const res = scene.handleRequest(req)
                if (res && res.error) {
                    const call = replyObj.createObject(scene, { isError: true, error: { name: res.error } })
                    reject(call)
                    return
                }
                const call = replyObj.createObject(scene, { value: res.value })
                resolve(call)
            }
            if (scene.hold || (scene.holdWhen && scene.holdWhen(req)))
                scene.held.push(deliver)
            else
                Qt.callLater(deliver)
        }
    })

    TestCase {
        id: tc
        name: "Queue"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.resetBroker()
            tab.width = 366
            tab.height = 350
        }

        function cleanup() {
            scene.hold = false
            scene.holdWhen = null
            scene.override = null
            scene.held = []
            tab.source = ""
            tab.visible = true
            wait(0)
            AiDraft.clear()
        }

        function loadTab(width = 366, height = 350, dark = false) {
            tab.width = width
            tab.height = height
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            const chat = tab.item
            chat.availableHeight = tab.height
            chat.palette.window = dark ? "#161a22" : "#f5f7fa"
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
            waitForPolish(chat)
            return chat
        }

        function findAll(node, name, visibleOnly = true, out = null, seen = null) {
            out = out || []
            seen = seen || new Set()
            if (!node || seen.has(node))
                return out
            seen.add(node)
            if (visibleOnly && node.visible === false)
                return out
            if (node.objectName === name)
                out.push(node)
            const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
            for (const list of lists) {
                if (!list)
                    continue
                for (let i = 0; i < list.length; ++i) {
                    if (list[i])
                        findAll(list[i], name, visibleOnly, out, seen)
                }
            }
            return out
        }

        function find(node, name, visibleOnly = true) {
            const list = findAll(node, name, visibleOnly)
            return list.length > 0 ? list[0] : null
        }

        function composerOf(chat) {
            const box = find(chat, "aiComposer", false)
            const stack = [box]
            while (stack.length > 0) {
                const cur = stack.pop()
                if (!cur)
                    continue
                if (cur.cursorPosition !== undefined && cur.textFormat !== undefined && cur.readOnly !== undefined)
                    return cur
                for (const list of [cur.children, cur.contentItem ? [cur.contentItem] : null]) {
                    for (let i = 0; list && i < list.length; ++i)
                        stack.push(list[i])
                }
            }
            return null
        }

        function panelOf(chat) {
            const list = find(chat, "transcript", false)
            let p = list ? list.parent : null
            while (p && p.blockCount === undefined)
                p = p.parent
            return p
        }

        function requests(prefix) {
            return scene.sent.filter(r => r.indexOf(prefix) === 0)
        }

        function waitSwapGuard(chat) {
            const g = find(chat, "aiSwapGuard", false)
            if (g && g.enabled)
                tryCompare(g, "enabled", false, 1500)
        }

        function sizesThemes() {
            const out = []
            for (const w of [366, 600])
                for (const dark of [false, true])
                    out.push({ tag: w + "-" + (dark ? "dark" : "light"), w: w, h: w >= 520 ? 472 : 350, dark: dark })
            return out
        }

        function boxIn(item, root) {
            return item.mapToItem(root, 0, 0, item.width, item.height)
        }

        function textsIn(node) {
            const out = []
            const seen = new Set()
            const walk = n => {
                if (!n || seen.has(n) || n.visible === false)
                    return
                seen.add(n)
                if (n.text !== undefined && n.textFormat !== undefined && n.cursorPosition === undefined)
                    out.push(String(n.text))
                for (const list of [n.children, n.data, n.contentItem ? [n.contentItem] : null]) {
                    for (let i = 0; list && i < list.length; ++i)
                        walk(list[i])
                }
            }
            walk(node)
            return out
        }

        function clickQueuedAction(chat, index, actionName) {
            const panel = panelOf(chat)
            panel.scrollToLatest()
            waitForPolish(chat)
            const rows = findAll(chat, "queuedMessage", true)
            verify(index < rows.length, "queuedMessage index out of range")
            const btn = find(rows[index], actionName, true)
            verify(btn !== null, actionName + " not found")
            panel.ensureItemVisible(btn)
            waitForPolish(chat)
            mouseClick(btn)
        }

        function clickPencil(chat, index) {
            const bubbles = findAll(chat, "userBubble", true)
            verify(index < bubbles.length, "userBubble index out of range")
            const bubble = bubbles[index]
            panelOf(chat).ensureItemVisible(bubble)
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            mouseMove(bubble, Math.floor(bubble.width / 2), Math.floor(bubble.height / 2))
            const row = bubble.parent ? bubble.parent.parent : chat
            tryVerify(() => findAll(row, "editMessage", true).length === 1, 500)
            mouseClick(findAll(row, "editMessage", true)[0])
        }

        // 1. Enter, keypad Enter, and Send queue while answering; optimistic bubble before reply;
        //    refusal restores text; immediate Turn reply when A just finished.
        function test_enter_and_send_queue_while_answering_data() { return sizesThemes() }
        function test_enter_and_send_queue_while_answering(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(d.w, d.h, d.dark)
            const c = composerOf(chat)
            const panel = panelOf(chat)

            // Optimistic bubble shows and composer clears at press, before broker replies.
            scene.hold = true
            c.forceActiveFocus()
            c.text = "Tin B"
            scene.sent = []
            keyClick(Qt.Key_Return)
            compare(c.text, "", "composer clears at press before reply")
            compare(AiDraft.sent, null, "queued message never enters AiDraft.sent")
            compare(findAll(chat, "queuedMessage", true).length, 1, "queued bubble shows before reply")
            waitForPolish(chat)
            const row0 = findAll(chat, "queuedMessage", true)[0]
            verify(textsIn(row0).indexOf("Tin B") !== -1)
            verify(textsIn(row0).indexOf("Đang chờ gửi") !== -1)
            compare(findAll(row0, "queueCancel", true).length, 1)
            compare(findAll(row0, "queueSend", true).length, 0)
            const rb = boxIn(row0, panel)
            verify(rb.x >= 0 && rb.x + rb.width <= panel.width + 1, "queued row fits panel width")

            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && requests("queue:").length === 1, 1000)
            const q1 = JSON.parse(requests("queue:")[0].slice(6))
            compare(q1.Text, "Tin B")
            compare(q1.After, "turnA")
            compare(requests("turn:").length, 0)

            // Keypad Enter queues second message.
            c.forceActiveFocus()
            c.text = "Tin C"
            keyClick(Qt.Key_Enter)
            tryVerify(() => !chat.pending && requests("queue:").length === 2, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 2)

            // Clicking aiSend queues third message.
            c.forceActiveFocus()
            c.text = "Tin D"
            waitSwapGuard(chat)
            const sendBtn = find(chat, "aiSend", true)
            compare(sendBtn.enabled, true)
            mouseClick(sendBtn)
            tryVerify(() => !chat.pending && requests("queue:").length === 3, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 3)

            // Refusal on queue: restores text before any newly typed draft and drops optimistic bubble.
            scene.override = req => req.indexOf("queue:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidTurn" } : undefined
            scene.hold = true
            c.forceActiveFocus()
            c.text = "Tin bị từ chối"
            keyClick(Qt.Key_Return)
            compare(c.text, "")
            compare(findAll(chat, "queuedMessage", true).length, 4)
            c.text = "đang gõ tiếp"
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 3, 1000)
            compare(c.text, "Tin bị từ chối\n\nđang gõ tiếp")

            // Immediate Turn of E without Queue in queue: reply when A just finished.
            scene.override = req => {
                if (req.indexOf("queue:") === 0) {
                    const body = JSON.parse(req.slice(6))
                    scene.queueMsgs = []
                    scene.brokerState = "streaming"
                    scene.liveChatId = scene.chatId
                    scene.turnStatus = { Token: body.Token, State: "sent" }
                    const msgNo = scene.nextMsgId++
                    scene.blocks = scene.blocks.concat([{ ID: scene.nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: body.Text, Message: msgNo, Editable: true }])
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            c.forceActiveFocus()
            c.text = "Tin E ngay lập tức"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && panel.countText("Tin E ngay lập tức") === 1, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 0)
            compare(findAll(chat, "pendingUserBubble", true).length, 0)
            compare(panel.countText("Tin E ngay lập tức"), 1)
        }

        // 2. Queueing while A is opening (no conversation ID yet, A's files still staged).
        function test_queue_while_opening() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.chatId = ""
            scene.blocks = []
            scene.staged = [scene.makeItem("id-a1", "a.txt")]
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const panel = panelOf(chat)

            let tokA = ""
            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    const body = JSON.parse(req.slice(5))
                    tokA = body.Token
                    scene.brokerState = "connecting"
                    scene.liveChatId = ""
                    scene.turnStatus = { Token: tokA, State: "opening" }
                    scene.openingItemIds = body.Items.slice()
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            c.forceActiveFocus()
            c.text = "Tin A mở phiên"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && chat.openingTurn && chat.viewedChat === "", 1000)
            verify(tokA.length > 0)
            // A's file is still staged on the broker; empty composer must not treat A's file as queueable.
            compare(find(chat, "aiSend", true).enabled, false, "A's opening file must not enable empty queue send")

            // Stage a later file b.txt alongside still-staged a.txt: queue: must exclude ONLY a.txt.
            scene.staged = [scene.makeItem("id-a1", "a.txt"), scene.makeItem("id-b1", "b.txt")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 2, 1000)

            scene.override = null
            scene.sent = []
            c.forceActiveFocus()
            c.text = "Tin B khi đang mở"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("queue:").length === 1, 1000)
            const qb = JSON.parse(requests("queue:")[0].slice(6))
            compare(qb.After, tokA)
            compare(qb.Chat, "")
            compare(qb.Items, ["id-b1"], "queue: must exclude only A's opening file ID")
            compare(findAll(chat, "queuedMessage", true).length, 1)
            const bTexts = textsIn(findAll(chat, "queuedMessage", true)[0]).join("\n")
            verify(bTexts.indexOf("b.txt") !== -1)
            verify(bTexts.indexOf("a.txt") === -1, "B bubble must not carry A's file")

            // A gets its conversation ID and is delivered: a.txt is consumed; B stays on the numbered chat.
            const newChat = "c".repeat(32)
            scene.chatId = newChat
            scene.liveChatId = newChat
            scene.queueChat = newChat
            scene.brokerState = "streaming"
            scene.turnStatus = { Token: tokA, State: "sent" }
            scene.openingItemIds = []
            scene.staged = []
            scene.blocks = [{ ID: 10, Conversation: 1, Role: "user", Kind: "text", Text: "Tin A mở phiên\n📎 a.txt", Message: 10, Editable: true }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === newChat, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 1)
            compare(AiDraft.queued.length, 1)
            compare(AiDraft.queued[0].chat, newChat)
        }

        // 3. Order preserved, omitted/stripped Queue fields handled, no double bubble on start,
        //    opening refusal leaves held, cancel-vs-start race, and reopen after hidden finishes.
        function test_order_and_no_double_bubble() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const panel = panelOf(chat)

            for (const word of ["Tin B", "Tin C"]) {
                c.forceActiveFocus()
                c.text = word
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending, 1000)
            }
            const rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            verify(textsIn(rows[0]).indexOf("Tin B") !== -1)
            verify(textsIn(rows[1]).indexOf("Tin C") !== -1)
            const tokB = scene.queueMsgs[0].token
            const tokC = scene.queueMsgs[1].token

            // Unchanged poll omits Queue; stripped Queue omits Text/Names: UI keeps order and text.
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 2)
            scene.stripQueueText = true
            scene.queueDirty = true
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).indexOf("Tin B") !== -1)
            scene.stripQueueText = false

            // B starts opening while still head of Queue; refusal leaves it held without duplicating or dropping.
            scene.brokerState = "connecting"
            scene.queueStarting = true
            scene.turnStatus = { Token: tokB, State: "opening" }
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.openingTurn, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 2)
            compare(panel.countText("Tin B"), 0)

            // Cancel-vs-start race: queue-drop during opening gets QueueGone -> text NOT put in composer.
            scene.sent = []
            chat.cancelQueued(tokB)
            tryVerify(() => !chat.pending && requests("queue-drop:").length === 1, 1000)
            compare(c.text, "", "QueueGone must not duplicate text into composer")

            // Opening B fails -> broker holds B at head.
            scene.queueStarting = false
            scene.queueHeld = true
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.turnStatus = { Token: tokB, State: "refused", Reason: "cancelled" }
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.queueHeld, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 2)
            compare(c.text, "")

            // B starts and is delivered via status-only queue-send reply, then poll brings user block: never 2 bubbles!
            clickQueuedAction(chat, 0, "queueSend")
            tryVerify(() => !chat.pending && chat.phase === "streaming", 1000)
            compare(findAll(chat, "queuedMessage", true).length, 1, "B leaves queued rows once sent")
            compare(findAll(chat, "pendingUserBubble", true).length + panel.countText("Tin B"), 1, "B appears once before poll")
            tryVerify(() => !chat.pending && panel.countText("Tin B") === 1, 1000)
            compare(findAll(chat, "pendingUserBubble", true).length, 0, "pending bubble clears once committed")
            compare(findAll(chat, "queuedMessage", true).length, 1)
            compare(panel.countText("Tin B"), 1, "B appears once as ordinary user block")
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).indexOf("Tin C") !== -1)

            // Hide tab; C starts and finishes while hidden, AND another poll already cleared queueDirty (Queue omitted!).
            tab.visible = false
            wait(20)
            scene.queueMsgs = []
            scene.queueHeld = false
            scene.queueDirty = false
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.turnStatus = { Token: tokC, State: "sent" }
            scene.blocks = scene.blocks.concat([
                { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp B", Message: scene.nextMsgId++, Status: "done" },
                { ID: scene.nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: "Tin C", Message: scene.nextMsgId++, Editable: true },
                { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp C", Message: scene.nextMsgId++, Status: "done" }
            ])
            tab.visible = true
            tryVerify(() => !chat.pending && chat.phase === "ready" && panel.countText("Tin C") === 1, 1500)
            compare(findAll(chat, "queuedMessage", true).length, 0, "no stale queued bubble after hidden finish")
            compare(panel.countText("Tin B"), 1)
            compare(panel.countText("Tin C"), 1)
        }

        // 4. Cancel returns text before current draft and restores files; QueueNoRoom leaves item queued.
        function test_cancel_returns_text_before_draft() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            scene.staged = [scene.makeItem("f-b", "b.txt")]
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            c.forceActiveFocus()
            c.text = "Tin B chờ"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && chat.stagedCount === 0 && findAll(chat, "queuedMessage", true).length === 1, 1000)

            c.text = "Tin C chờ"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 2, 1000)

            // Type a new draft and attach a new file before cancelling B.
            scene.staged = [scene.makeItem("f-d", "d.txt")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 1000)
            c.text = "nháp đang gõ"

            clickQueuedAction(chat, 0, "queueCancel")
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1000)
            compare(c.text, "Tin B chờ\n\nnháp đang gõ", "cancelled text returns before current draft")
            compare(chat.stagedCount, 2, "cancelled file returns alongside draft file")
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).indexOf("Tin C chờ") !== -1)

            // QueueNoRoom leaves C in the queue and notifies without altering composer.
            scene.override = req => req.indexOf("queue-drop:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.QueueNoRoom" } : undefined
            clickQueuedAction(chat, 0, "queueCancel")
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length > 0, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 1)
            compare(c.text, "Tin B chờ\n\nnháp đang gõ")
        }

        // 5. Held after stop: "Chưa gửi", first has "Gửi" + "Hủy", others only "Hủy";
        //    new message goes at once while held stay held; "Gửi" sends first.
        function test_held_after_stop_data() { return sizesThemes() }
        function test_held_after_stop(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(d.w, d.h, d.dark)
            const c = composerOf(chat)
            const panel = panelOf(chat)

            for (const word of ["Tin B", "Tin C"]) {
                c.forceActiveFocus()
                c.text = word
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending, 1000)
            }
            compare(findAll(chat, "queuedMessage", true).length, 2)

            // Stop the running answer -> queue becomes held, nothing auto-sent.
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => !chat.pending && chat.phase === "ready" && chat.queueHeld, 1000)
            waitForPolish(chat)
            const rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            verify(textsIn(rows[0]).indexOf("Chưa gửi") !== -1)
            verify(textsIn(rows[1]).indexOf("Chưa gửi") !== -1)
            compare(findAll(rows[0], "queueSend", true).length, 1, "first held message has Gửi")
            compare(findAll(rows[0], "queueCancel", true).length, 1, "first held message has Hủy")
            compare(findAll(rows[1], "queueSend", true).length, 0, "later held messages have no Gửi")
            compare(findAll(rows[1], "queueCancel", true).length, 1, "later held messages have Hủy")
            const sendAction = find(rows[0], "queueSend", true)
            const cancelAction = find(rows[0], "queueCancel", true)
            compare(sendAction.text, "Gửi")
            compare(cancelAction.text, "Hủy")
            const sb = boxIn(sendAction, panel), cb = boxIn(cancelAction, panel)
            verify(sb.x + sb.width <= cb.x + 0.5, "Gửi and Hủy do not overlap")
            verify(cb.x + cb.width <= panel.width + 1, "actions stay inside panel")

            // A new message while held goes out immediately via turn:, leaving held queue held.
            scene.sent = []
            c.forceActiveFocus()
            c.text = "Tin mới D"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("turn:").length === 1, 1000)
            compare(requests("queue-send").length, 0)
            compare(findAll(chat, "queuedMessage", true).length, 2)

            // End D normally while held stays held, then press Gửi to send B.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready" && chat.queueHeld, 1000)
            scene.sent = []
            clickQueuedAction(chat, 0, "queueSend")
            tryVerify(() => !chat.pending && requests("queue-send").length === 1, 1000)
            compare(findAll(chat, "queuedMessage", true).length, 1)
        }

        // 6. Sixth message stays in composer with exact notice "Hàng đợi đã đủ 5 tin.".
        function test_sixth_stays_in_composer() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            for (let i = 1; i <= 5; ++i) {
                c.forceActiveFocus()
                c.text = "Tin " + i
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === i, 1000)
            }
            scene.sent = []
            c.forceActiveFocus()
            c.text = "Tin thứ 6"
            keyClick(Qt.Key_Return)
            wait(50)
            compare(c.text, "Tin thứ 6", "6th message stays in composer")
            compare(findAll(chat, "queuedMessage", true).length, 5)
            compare(chat.dockNoticeLines, ["Hàng đợi đã đủ 5 tin."])
            const notice = find(chat, "aiDockNotice", true)
            verify(notice !== null && textsIn(notice).indexOf("Hàng đợi đã đủ 5 tin.") !== -1)

            // Broker QueueFull error (e.g. another tab filled the 5th slot) also restores text and shows exact notice.
            clickQueuedAction(chat, 4, "queueCancel")
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 4, 1000)
            scene.override = req => req.indexOf("queue:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.QueueFull" } : undefined
            c.forceActiveFocus()
            c.text = "Tin đua chỗ"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length === 1, 1000)
            compare(c.text, "Tin đua chỗ")
            compare(chat.dockNoticeLines, ["Hàng đợi đã đủ 5 tin."])
            compare(findAll(chat, "queuedMessage", true).length, 4)
        }

        // 7. Stop stays in reach: round Stop when empty, aiStopBeside in mic's spot when text/files present.
        function test_stop_stays_in_reach_data() {
            const out = []
            for (const desktop of [true, false])
                for (const st of sizesThemes())
                    for (const mic of [false, true])
                        out.push(Object.assign({}, st, {
                            tag: st.tag + (mic ? "-mic" : "-nomic") + (desktop ? "-desktop" : "-nondesktop"),
                            mic: mic,
                            desktop: desktop
                        }))
            return out
        }
        function test_stop_stays_in_reach(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = d.desktop
            scene.canRecordServer = d.mic
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(d.w, d.h, d.dark)
            compare(chat.desktop, d.desktop)
            const c = composerOf(chat)
            const attachBtn = find(chat, "aiAttach", true)
            const modelChip = find(chat, "aiModelChip", true)
            const sendBtn = find(chat, "aiSend", true)
            verify(attachBtn !== null && attachBtn.width > 0 && attachBtn.height > 0, "aiAttach visible")
            verify(modelChip !== null && modelChip.width > 0 && modelChip.height > 0, "aiModelChip visible")
            verify(sendBtn !== null && sendBtn.width > 0 && sendBtn.height > 0, "aiSend visible")
            // Desktop replaces the simulated review selector with the scope bar above the composer.
            const review = find(chat, "aiReviewMode", true)
            if (d.desktop) {
                compare(review, null, "review mode invisible on desktop")
                const hiddenReview = find(chat, "aiReviewMode", false)
                verify(!hiddenReview || !hiddenReview.visible, "aiReviewMode stays hidden on desktop")
            } else {
                verify(review !== null && review.width > 0 && review.height > 0, "review mode visible off desktop")
            }

            // Empty composer: round Stop, no aiStopBeside.
            compare(sendBtn.showStopButton, true)
            compare(sendBtn.Accessible.name, "Dừng trả lời")
            compare(find(chat, "aiStopBeside", true), null)
            const micBtn = d.mic ? find(chat, "aiMic", true) : null
            if (d.mic)
                verify(micBtn !== null && micBtn.width > 0 && micBtn.height > 0, "aiMic visible when mic is available")
            const sendBoxEmpty = boxIn(sendBtn, chat)
            const micX = d.mic ? boxIn(micBtn, chat).x : (sendBoxEmpty.x - chat.theme.step - chat.theme.control)
            const stopEdgeEmpty = d.mic ? micX : sendBoxEmpty.x
            const mbEmpty = boxIn(modelChip, chat)
            if (d.desktop) {
                verify(mbEmpty.x + mbEmpty.width <= stopEdgeEmpty + 0.5, "model chip does not overlap Stop controls")
            } else {
                const rbEmpty = boxIn(review, chat)
                verify(mbEmpty.x + mbEmpty.width <= rbEmpty.x + 0.5, "model chip does not overlap review mode")
                verify(rbEmpty.x + rbEmpty.width <= stopEdgeEmpty + 0.5, "review mode does not overlap Stop controls")
            }

            // With text: round button is Send, aiStopBeside sits in mic's spot, mic hidden.
            c.forceActiveFocus()
            c.text = "Câu tiếp"
            waitForPolish(chat)
            compare(sendBtn.showStopButton, false)
            compare(sendBtn.Accessible.name, "Gửi")
            compare(sendBtn.enabled, true)
            const stopBeside = find(chat, "aiStopBeside", true)
            verify(stopBeside !== null && stopBeside.width > 0 && stopBeside.height > 0,
                "aiStopBeside visible when composer has text during streaming")
            compare(stopBeside.Accessible.name, "Dừng trả lời")
            compare(find(chat, "aiMic", true), null, "mic hidden while aiStopBeside takes its place")
            const liveAttach = find(chat, "aiAttach", true)
            const liveModelChip = find(chat, "aiModelChip", true)
            verify(liveAttach !== null && liveAttach.width > 0 && liveAttach.height > 0, "aiAttach remains visible")
            verify(liveModelChip !== null && liveModelChip.width > 0 && liveModelChip.height > 0,
                "aiModelChip remains visible alongside aiStopBeside")
            const ab = boxIn(liveAttach, chat), mb = boxIn(liveModelChip, chat)
            const sb = boxIn(stopBeside, chat), sendBox = boxIn(sendBtn, chat)
            fuzzyCompare(sb.x, micX, 1)
            verify(ab.x + ab.width <= mb.x + 0.5, "aiAttach does not overlap aiModelChip")
            if (d.desktop) {
                compare(find(chat, "aiReviewMode", true), null, "review mode stays invisible on desktop")
                verify(mb.x + mb.width <= sb.x + 0.5, "model chip does not overlap aiStopBeside")
            } else {
                const liveReview = find(chat, "aiReviewMode", true)
                verify(liveReview !== null && liveReview.width > 0 && liveReview.height > 0,
                    "review mode remains visible off desktop")
                const rb = boxIn(liveReview, chat)
                verify(mb.x + mb.width <= rb.x + 0.5, "model chip does not overlap review mode")
                verify(rb.x + rb.width <= sb.x + 0.5, "review mode does not overlap aiStopBeside")
            }
            verify(sb.x + sb.width <= sendBox.x + 0.5, "aiStopBeside does not overlap aiSend")

            // Clicking aiStopBeside stops the answer.
            scene.sent = []
            mouseClick(stopBeside)
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1000)
            compare(chat.phase, "ready")
            compare(find(chat, "aiStopBeside", true), null)
        }

        // 8. Button swap never misfires: pressedOn + aiSwapGuard protect Stop -> Send, Stop -> Mic, Send -> Stop.
        function test_swap_does_not_misfire() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.canRecordServer = true
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const sendBtn = find(chat, "aiSend", true)
            const guard = find(chat, "aiSwapGuard", false)
            verify(guard !== null)

            // (a) pressedOn: press on Stop (aiSend), then composer gets text (swaps to Send) before release.
            scene.sent = []
            compare(sendBtn.showStopButton, true)
            mousePress(sendBtn)
            compare(chat.pressedOn, "stop")
            c.text = "Không gửi nhầm"
            waitForPolish(chat)
            compare(sendBtn.showStopButton, false)
            mouseRelease(sendBtn)
            wait(40)
            compare(requests("queue:").length, 0, "pressedOn prevented Stop->Send misfire")
            compare(requests("cancel").length, 0)
            compare(c.text, "Không gửi nhầm")

            // (b) aiSwapGuard: aiStopBeside swaps to aiMic when answer finishes -> click does NOT start recording.
            waitSwapGuard(chat)
            const stopBeside = find(chat, "aiStopBeside", true)
            verify(stopBeside !== null)
            mouseMove(stopBeside, stopBeside.width / 2, stopBeside.height / 2)
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1000)
            compare(guard.enabled, true, "aiSwapGuard arms when aiStopBeside swaps to aiMic")
            const micBtn = find(chat, "aiMic", true)
            verify(micBtn !== null && micBtn.enabled)
            scene.sent = []
            mouseClick(micBtn)
            wait(40)
            compare(requests("rec-start").length, 0, "aiSwapGuard prevented Stop->Mic misfire")

            // After guard expires, mic works normally.
            waitSwapGuard(chat)
            mouseClick(micBtn)
            tryVerify(() => !chat.pending && requests("rec-start").length === 1, 1000)
            chat.endRecording("rec-cancel")
            tryVerify(() => !chat.pending && !chat.recording, 1000)
            waitSwapGuard(chat)

            // (c) aiSwapGuard: clicking Send to queue swaps Send -> Stop -> immediate 2nd click must not cancel!
            scene.startAnswering("turnB", "Câu B")
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 1000)
            c.text = "Tin nhanh"
            waitSwapGuard(chat)
            scene.sent = []
            mouseClick(sendBtn)
            compare(guard.enabled, true, "aiSwapGuard arms when Send swaps back to Stop")
            mouseClick(sendBtn)
            tryVerify(() => !chat.pending && requests("queue:").length === 1, 1000)
            wait(40)
            compare(requests("cancel").length, 0, "double-click on Send must not hit Stop")

            // (d) aiSwapGuard: hovering round Stop when text arrives swaps Stop -> Send -> immediate click swallowed!
            waitSwapGuard(chat)
            compare(sendBtn.showStopButton, true)
            mouseMove(sendBtn, sendBtn.width / 2, sendBtn.height / 2)
            tryCompare(sendBtn, "hovered", true, 500)
            c.text = "Chữ mới hiện"
            compare(sendBtn.showStopButton, false)
            compare(guard.enabled, true, "aiSwapGuard arms when hovered Stop swaps to Send")
            scene.sent = []
            mouseClick(sendBtn)
            wait(40)
            compare(requests("queue:").length, 0, "aiSwapGuard prevented hovered Stop->Send misfire")
            compare(c.text, "Chữ mới hiện")
        }

        // 9. Correcting a sent message during an answer waits and shows exact notice on Enter.
        function test_correction_waits_with_words() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1000)
            compare(find(chat, "aiSend", true).showStopButton, true, "edit during streaming keeps round Stop")
            compare(find(chat, "aiStopBeside", true), null)

            c.forceActiveFocus()
            c.text = "Câu đầu đã sửa"
            scene.sent = []
            keyClick(Qt.Key_Return)
            wait(40)
            compare(requests("turn:").length, 0)
            compare(requests("queue:").length, 0)
            compare(c.text, "Câu đầu đã sửa")
            compare(chat.dockNoticeLines, ["Chờ Gemini trả lời xong để gửi bản sửa."])

            // Once answer finishes, Enter sends the correction normally.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1000)
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("turn:").length === 1, 1000)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
        }

        // 10. Helper gone recovers queued texts to the right chat, preserves typing/preedit;
        //     logout and delete clear queued texts without restoring.
        function test_helper_gone_gives_text_back() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            for (const word of ["Tin 1", "Tin 2"]) {
                c.forceActiveFocus()
                c.text = word
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending, 1000)
            }
            compare(findAll(chat, "queuedMessage", true).length, 2)

            // Switch to chat B, then lose the helper: texts must recover to chat A, not chat B!
            c.text = "nháp A"
            chat.openChat(scene.otherChatId)
            tryVerify(() => !chat.pending && chat.viewedChat === scene.otherChatId, 1000)
            c.text = "nháp B"
            chat.serviceChanged(false)
            compare(c.text, "nháp B", "chat B draft untouched")
            compare(AiDraft.get(scene.otherChatId).text, "nháp B")
            compare(AiDraft.get("a".repeat(32)).text, "Tin 1\n\nTin 2\n\nnháp A", "recovered to chat A in order before draft")
            compare(AiDraft.queued.length, 0)

            // Revive helper, queue again, test logout and chat-delete drop queued without restoring.
            // Broker queue lives in memory only: a restarted helper starts with an empty queue.
            scene.runId = "2".repeat(32)
            scene.queueMsgs = []
            scene.queueChat = ""
            scene.queueView = 0
            scene.queueHeld = false
            scene.queueDirty = false
            scene.queueStarting = false
            scene.chatId = scene.otherChatId
            scene.startAnswering("turn2", "Câu 2")
            scene.liveChatId = "a".repeat(32)
            chat.serviceChanged(true)
            chat.openChat("a".repeat(32))
            tryVerify(() => !chat.pending && chat.viewedChat === "a".repeat(32) && chat.phase === "streaming", 1500)
            c.forceActiveFocus()
            c.text = "Xóa cuộc này"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1000)
            chat.enqueue("chat-delete:" + JSON.stringify({ IDs: ["a".repeat(32)], Run: scene.runId }))
            tryVerify(() => !chat.pending && AiDraft.queued.length === 0, 1000)
            compare(AiDraft.get("a".repeat(32)).text, "", "delete drops queued text")

            scene.liveChatId = "a".repeat(32)
            scene.turnStatus = { Token: "turn3", State: "sent" }
            scene.brokerState = "streaming"
            chat.openChat("a".repeat(32))
            tryVerify(() => !chat.pending && chat.viewedChat === "a".repeat(32) && chat.phase === "streaming", 1000)
            c.forceActiveFocus()
            c.text = "Đăng xuất xóa"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1000)
            chat.enqueue("logout")
            tryVerify(() => !chat.pending && AiDraft.queued.length === 0, 1000)
            compare(AiDraft.get("a".repeat(32)).text, "", "logout drops queued text")
        }

        // 11. Older helper without CanQueue blocks as today (both edit-capable old helper and legacy poll).
        function test_old_helper_blocks_as_today_data() {
            return [{ tag: "old-with-edit", legacy: false }, { tag: "legacy-poll", legacy: true }]
        }
        function test_old_helper_blocks_as_today(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.canQueueServer = false
            scene.legacyBroker = d.legacy
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const sendBtn = find(chat, "aiSend", true)

            c.forceActiveFocus()
            c.text = "Không vào hàng đợi"
            waitForPolish(chat)
            compare(sendBtn.showStopButton, true, "old helper keeps round Stop")
            compare(find(chat, "aiStopBeside", true), null)
            scene.sent = []
            keyClick(Qt.Key_Return)
            wait(40)
            compare(requests("queue:").length, 0)
            compare(requests("turn:").length, 0)
            compare(c.text, "Không vào hàng đợi")
            compare(findAll(chat, "queuedMessage", true).length, 0)
        }

        // 12. Keyboard navigation, objectNames, and Accessible.name.
        function test_keyboard_and_names() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            c.forceActiveFocus()
            c.text = "Tin phím 1"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1000)

            c.text = "Đang gõ"
            waitForPolish(chat)
            const stopBeside = find(chat, "aiStopBeside", true)
            verify(stopBeside !== null)
            compare(stopBeside.Accessible.name, "Dừng trả lời")
            compare(stopBeside.activeFocusOnTab, true)

            // Activate aiStopBeside with Return -> holds queue.
            stopBeside.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && chat.phase === "ready" && chat.queueHeld, 1000)

            const row = findAll(chat, "queuedMessage", true)[0]
            const sendAction = find(row, "queueSend", true)
            const cancelAction = find(row, "queueCancel", true)
            verify(sendAction !== null && cancelAction !== null)
            compare(sendAction.Accessible.name, "Gửi")
            compare(cancelAction.Accessible.name, "Hủy")
            compare(sendAction.activeFocusOnTab, true)
            compare(cancelAction.activeFocusOnTab, true)

            // Cancel via keyboard Return moves text back and returns focus to composer.
            cancelAction.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 0, 1000)
            compare(c.text, "Tin phím 1\n\nĐang gõ")
            tryCompare(c, "activeFocus", true, 500)
        }

        // 13. Share consent and secret confirmation are asked BEFORE a message enters the queue.
        function test_questions_before_queue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.shareAccepted = false
            scene.staged = [scene.makeItem("sec-1", "secret.env", "secret")]
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            c.forceActiveFocus()
            c.text = "Kiểm tra tệp"
            keyClick(Qt.Key_Return)
            tryCompare(chat, "shareNoticeMode", "consent", 1000)
            compare(findAll(chat, "queuedMessage", true).length, 0, "must not enter queue before consent")
            compare(scene.queueMsgs.length, 0)
            compare(c.text, "Kiểm tra tệp")

            // Cancelling consent keeps text & file out of queue.
            chat.closeShareNotice(true, false)
            compare(chat.shareNoticeOpen, false)
            compare(findAll(chat, "queuedMessage", true).length, 0)
            compare(c.text, "Kiểm tra tệp")
            compare(chat.stagedCount, 1)

            // Accepting consent then triggers secret confirmation before entering queue.
            tryCompare(c, "activeFocus", true, 500)
            keyClick(Qt.Key_Return)
            tryCompare(chat, "shareNoticeMode", "consent", 1000)
            chat.acceptShareNotice(false)
            tryCompare(chat, "shareNoticeMode", "secret", 1000)
            compare(findAll(chat, "queuedMessage", true).length, 0, "must not enter queue before secret confirm")
            compare(scene.queueMsgs.length, 0)

            // Accepting secret confirm finally queues the message with Confirm: true.
            scene.sent = []
            chat.acceptShareNotice(false)
            tryVerify(() => !chat.pending && requests("queue:").length === 1 && findAll(chat, "queuedMessage", true).length === 1, 1000)
            const q = JSON.parse(requests("queue:")[0].slice(6))
            compare(q.Confirm, true)
            compare(q.Items, ["sec-1"])
            compare(c.text, "")
            compare(chat.stagedCount, 0)
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).join("\n").indexOf("secret.env") !== -1)
        }

        // 14. Unchanged polls must never destroy Hủy/Gửi under a mouse press or keyboard focus.
        function test_queue_button_survives_unchanged_poll() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const panel = panelOf(chat)

            for (const word of ["Tin B", "Tin C"]) {
                c.forceActiveFocus()
                c.text = word
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending, 1000)
            }
            const tokB = scene.queueMsgs[0].token
            const tokC = scene.queueMsgs[1].token

            // Press Hủy on Tin C, poll identical state (both omitted Queue and identical Queue), then release.
            panel.scrollToLatest()
            waitForPolish(chat)
            const rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            const cancelC = find(rows[1], "queueCancel", true)
            verify(cancelC !== null)
            panel.ensureItemVisible(cancelC)
            waitForPolish(chat)

            scene.sent = []
            tryVerify(() => !chat.pending, 1000)
            mousePress(cancelC)
            compare(cancelC.down, true)
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            scene.queueDirty = true
            chat.pollNow()
            tryVerify(() => !chat.pending && !scene.queueDirty, 1000)
            compare(find(findAll(chat, "queuedMessage", true)[1], "queueCancel", true), cancelC,
                "unchanged polls must keep the pressed Hủy button alive")
            compare(cancelC.down, true)

            mouseRelease(cancelC)
            tryVerify(() => !chat.pending && requests("queue-drop:").length === 1, 1000)
            compare(requests("queue-drop:"), ["queue-drop:" + tokC], "only Tin C cancelled once")
            compare(findAll(chat, "queuedMessage", true).length, 1)
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).indexOf("Tin B") !== -1)
            compare(c.text, "Tin C")
            compare(scene.queueMsgs.length, 1)
            compare(scene.queueMsgs[0].token, tokB)

            // Hold Tin B and verify keyboard focus stays on Gửi and Hủy across unchanged polls.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.queueHeld = true
            tryVerify(() => !chat.pending, 1000)
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready" && chat.queueHeld, 1000)
            panel.scrollToLatest()
            waitForPolish(chat)

            const heldRow = findAll(chat, "queuedMessage", true)[0]
            const sendBtn = find(heldRow, "queueSend", true)
            const cancelBtn = find(heldRow, "queueCancel", true)
            verify(sendBtn !== null && cancelBtn !== null)

            sendBtn.forceActiveFocus(Qt.TabFocusReason)
            compare(sendBtn.activeFocus, true)
            compare(sendBtn.visualFocus, true)
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            scene.queueDirty = true
            chat.pollNow()
            tryVerify(() => !chat.pending && !scene.queueDirty, 1000)
            compare(find(findAll(chat, "queuedMessage", true)[0], "queueSend", true), sendBtn)
            compare(sendBtn.activeFocus, true, "Gửi keeps focus across unchanged polls")
            compare(sendBtn.visualFocus, true)

            cancelBtn.forceActiveFocus(Qt.TabFocusReason)
            compare(cancelBtn.activeFocus, true)
            compare(cancelBtn.visualFocus, true)
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            scene.queueDirty = true
            chat.pollNow()
            tryVerify(() => !chat.pending && !scene.queueDirty, 1000)
            compare(find(findAll(chat, "queuedMessage", true)[0], "queueCancel", true), cancelBtn)
            compare(cancelBtn.activeFocus, true, "Hủy keeps focus across unchanged polls")
            compare(cancelBtn.visualFocus, true)
        }

        // 15. Closing a tab while queue: is pending behind a poll restores unsent text;
        //     an already-dispatched B that was sent stays sent once without duplication.
        function test_close_during_pending_queue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // (a) Queue behind an in-flight poll (never dispatched), then close tab.
            scene.startAnswering("turnA", "Câu A")
            let chat = loadTab(366, 350, false)
            let c = composerOf(chat)

            scene.sent = []
            tryVerify(() => !chat.pending, 1000)
            scene.holdWhen = req => req.indexOf("poll:") === 0
            chat.pollNow()
            compare(chat.pending, true)

            c.forceActiveFocus()
            c.text = "Tin chưa gửi B"
            keyClick(Qt.Key_Return)
            compare(c.text, "")
            c.text = "Tin chưa gửi C"
            keyClick(Qt.Key_Return)
            compare(c.text, "")
            c.text = "nháp cuối"
            compare(requests("queue:").length, 0, "neither queue: dispatched behind held poll")
            compare(findAll(chat, "queuedMessage", true).length, 2)

            tab.source = ""
            wait(0)
            scene.holdWhen = null
            scene.flushHeld()
            compare(AiDraft.queued.length, 0, "destruction clears never-dispatched entries")
            compare(AiDraft.get(scene.chatId).text, "Tin chưa gửi B\n\nTin chưa gửi C\n\nnháp cuối")

            chat = loadTab(366, 350, false)
            compare(composerOf(chat).text, "Tin chưa gửi B\n\nTin chưa gửi C\n\nnháp cuối")
            compare(findAll(chat, "queuedMessage", true).length, 0)
            compare(panelOf(chat).countText("Tin chưa gửi B"), 0)

            // (b) B actually dispatched and sent immediately by broker while C waits in requestQueue.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.startAnswering("turnA", "Câu A")
            chat = loadTab(366, 350, false)
            c = composerOf(chat)

            scene.override = req => {
                if (req.indexOf("queue:") === 0) {
                    const body = JSON.parse(req.slice(6))
                    const msgNo = scene.nextMsgId++
                    scene.queueMsgs = []
                    scene.brokerState = "streaming"
                    scene.liveChatId = scene.chatId
                    scene.turnStatus = { Token: body.Token, State: "sent" }
                    scene.blocks = scene.blocks.concat([{ ID: scene.nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: body.Text, Message: msgNo, Editable: true }])
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            scene.sent = []
            tryVerify(() => !chat.pending, 1000)
            scene.holdWhen = req => req.indexOf("queue:") === 0
            c.forceActiveFocus()
            c.text = "Tin B đã gửi"
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("queue:").length === 1, 1000)
            c.text = "Tin C chưa gửi"
            keyClick(Qt.Key_Return)
            compare(requests("queue:").length, 1, "C waits behind B and is not dispatched")

            tab.source = ""
            wait(0)
            scene.holdWhen = null
            scene.flushHeld()
            compare(AiDraft.queued.length, 0)

            chat = loadTab(366, 350, false)
            compare(panelOf(chat).countText("Tin B đã gửi"), 1, "actually sent B appears once")
            compare(composerOf(chat).text, "Tin C chưa gửi", "only unsent C restored; B not duplicated")
            compare(findAll(chat, "queuedMessage", true).length, 0)

            // (c) B dispatched and committed on broker, but its reply is lost before reopen.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.startAnswering("turnA", "Câu A")
            chat = loadTab(366, 350, false)
            c = composerOf(chat)

            tryVerify(() => !chat.pending, 1000)
            scene.holdWhen = req => req.indexOf("queue:") === 0
            c.forceActiveFocus()
            c.text = "Tin B mất phản hồi"
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("queue:").length === 1, 1000)

            tab.source = ""
            wait(0)
            scene.held = []
            scene.holdWhen = null
            scene.blocks = scene.blocks.concat([
                { ID: scene.nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: "Tin B mất phản hồi", Message: scene.nextMsgId++, Editable: true },
                { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp B", Message: scene.nextMsgId++, Status: "done" }
            ])
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.turnStatus = { Token: "otherTurn", State: "sent" }

            chat = loadTab(366, 350, false)
            compare(panelOf(chat).countText("Tin B mất phản hồi"), 1, "committed B appears once")
            compare(composerOf(chat).text, "", "committed B must not duplicate into composer")
            compare(findAll(chat, "queuedMessage", true).length, 0)
            compare(AiDraft.queued.length, 0)

            // (d) B dispatched, reply lost, and broker never stored B -> reopen restores B.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.startAnswering("turnA", "Câu A")
            chat = loadTab(366, 350, false)
            c = composerOf(chat)

            tryVerify(() => !chat.pending, 1000)
            scene.holdWhen = req => req.indexOf("queue:") === 0
            c.forceActiveFocus()
            c.text = "Tin B mất mạng"
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("queue:").length === 1, 1000)

            tab.source = ""
            wait(0)
            scene.held = []
            scene.holdWhen = null

            chat = loadTab(366, 350, false)
            compare(composerOf(chat).text, "Tin B mất mạng", "unsent lost-reply B restored on reopen")
            compare(findAll(chat, "queuedMessage", true).length, 0)
            compare(AiDraft.queued.length, 0)
        }

        // 16. Rapidly queueing B and C before B acks preserves staged files on B and order [B, C].
        function test_rapid_queue_without_waiting() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.startAnswering("turnA", "Câu A")
            scene.staged = [scene.makeItem("f-b1", "b1.txt")]
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            scene.sent = []
            tryVerify(() => !chat.pending, 1000)
            scene.holdWhen = req => req.indexOf("queue:") === 0
            c.forceActiveFocus()
            c.text = "Tin nhanh B"
            keyClick(Qt.Key_Return)
            compare(c.text, "")
            tryVerify(() => requests("queue:").length === 1, 1000)

            // Queue C right away before B acks: B's staged file stays claimed by B, never leaks to C.
            c.text = "Tin nhanh C"
            keyClick(Qt.Key_Return)
            compare(c.text, "")
            compare(requests("queue:").length, 1, "C queued behind in-flight B")

            let rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            verify(textsIn(rows[0]).join("\n").indexOf("Tin nhanh B") !== -1)
            verify(textsIn(rows[0]).join("\n").indexOf("b1.txt") !== -1)
            verify(textsIn(rows[1]).join("\n").indexOf("Tin nhanh C") !== -1)
            verify(textsIn(rows[1]).join("\n").indexOf("b1.txt") === -1, "B's file must not attach to C")

            const reqB = JSON.parse(requests("queue:")[0].slice(6))
            compare(reqB.Text, "Tin nhanh B")
            compare(reqB.Items, ["f-b1"])

            // Flush B: B becomes confirmed with b1.txt, staged files clear, C dispatches with Items:[].
            verify(scene.flushOne())
            tryVerify(() => requests("queue:").length === 2, 1000)
            const reqC = JSON.parse(requests("queue:")[1].slice(6))
            compare(reqC.Text, "Tin nhanh C")
            compare(reqC.Items, [])
            compare(chat.stagedCount, 0)
            rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            verify(textsIn(rows[0]).join("\n").indexOf("Tin nhanh B") !== -1)
            verify(textsIn(rows[1]).join("\n").indexOf("Tin nhanh C") !== -1)

            // Flush C: both confirmed in exact [B, C] order with b1.txt preserved only on B.
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && scene.queueMsgs.length === 2, 1000)
            compare(scene.queueMsgs[0].text, "Tin nhanh B")
            compare(scene.queueMsgs[0].items.map(it => it.ID), ["f-b1"])
            compare(scene.queueMsgs[1].text, "Tin nhanh C")
            compare(scene.queueMsgs[1].items.length, 0)
            rows = findAll(chat, "queuedMessage", true)
            compare(rows.length, 2)
            verify(textsIn(rows[0]).join("\n").indexOf("Tin nhanh B") !== -1)
            verify(textsIn(rows[0]).join("\n").indexOf("b1.txt") !== -1)
            verify(textsIn(rows[1]).join("\n").indexOf("Tin nhanh C") !== -1)
            verify(textsIn(rows[1]).join("\n").indexOf("b1.txt") === -1)
        }
    }
}
