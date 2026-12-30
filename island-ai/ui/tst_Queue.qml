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
    property var messageFiles: ({})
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
    property bool delayedCancel: false
    property string streamText: ""
    property string troubleWord: ""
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
        delayedCancel = false
        streamText = ""
        troubleWord = ""
        nextMsgId = 10
        nextBlockId = 10
        blocks = [
            { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu đầu", Message: 2, Editable: true },
            { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời đầu", Message: 3, Status: "done" }
        ]
        messageTexts = { 2: "Câu đầu" }
        messageFiles = ({})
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
        if (troubleWord)
            v.Trouble = troubleWord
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

    // Completes a delayed cancel like broker finishTurnEvent (cancelled -> ready/other).
    function finishDelayedCancel(nextState = "ready", noticeText = "[Đã dừng.]") {
        streamText = ""
        brokerState = nextState
        liveChatId = ""
        if (queueMsgs.length > 0)
            queueHeld = true
        if (noticeText)
            blocks = blocks.concat([{ ID: nextBlockId++, Conversation: 1, Role: "notice", Kind: "text", Text: noticeText }])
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
            const fromK = reqView >= 0 && reqView !== viewNo ? 0 : Number(parts[parts.length - 1])
            const outBlocks = blocks.slice(from).map(b => {
                const copy = Object.assign({}, b)
                if (!asksEdit)
                    delete copy.Editable
                return copy
            })
            const hasStreamTail = brokerState === "streaming" && streamText.length > 0
            const extra = { Next: blocks.length + ":" + (hasStreamTail ? 1 : 0), More: false, Blocks: outBlocks }
            if (hasStreamTail && fromK < 1) {
                extra.Tail = {
                    Keep: 0,
                    Blocks: [{ ID: nextBlockId + 1000, Conversation: 1, Role: "assistant", Kind: "text", Text: streamText }]
                }
            }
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
            if (brokerState === "streaming" && !delayedCancel) {
                streamText = ""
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
            editing = { Message: body.Message, Files: Boolean(messageFiles[body.Message]) }
            const v = viewPayload()
            v.Editing = { Message: editing.Message, Text: text, Files: editing.Files }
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
            if (brokerState !== "ready" && brokerState !== "idle")
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            const reqItems = Array.isArray(body.Items) ? body.Items : []
            if (reqItems.length !== staged.length)
                return { error: "com.macosglass.IslandAI1.Error.ItemsChanged" }
            for (let i = 0; i < reqItems.length; ++i) {
                if (reqItems[i] !== staged[i].ID)
                    return { error: "com.macosglass.IslandAI1.Error.ItemsChanged" }
            }
            if (staged.length > 0 && !shareAccepted)
                return { error: "com.macosglass.IslandAI1.Error.ConsentRequired" }
            if (!body.Confirm && staged.some(s => s.Warn === "secret"))
                return { error: "com.macosglass.IslandAI1.Error.SecretWarning" }
            const msgNo = nextMsgId++
            const b = { ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: body.Text, Message: msgNo, Editable: true }
            if (target > 0) {
                b.Edits = target
                for (let i = blocks.length - 1; i >= 0; --i) {
                    if (blocks[i].Role === "user" && blocks[i].Message === target) {
                        blocks[i] = Object.assign({}, blocks[i], { Edited: true })
                        break
                    }
                }
            }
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

        // Wait for Qt Quick polish on child Layouts before geometry assertions
        // (waitForPolish(chat) only inspects the outer Item, whose polishScheduled stays false).
        function waitForLayout(chat) {
            const findDirty = () => {
                const stack = [chat]
                const seen = new Set()
                while (stack.length > 0) {
                    const cur = stack.pop()
                    if (!cur || seen.has(cur) || cur.visible === false)
                        continue
                    seen.add(cur)
                    if (cur instanceof Item && isPolishScheduled(cur))
                        return cur
                    for (const list of [cur.children, cur.contentItem ? [cur.contentItem] : null]) {
                        for (let i = 0; list && i < list.length; ++i)
                            stack.push(list[i])
                    }
                }
                return null
            }
            for (let pass = 0; pass < 4; ++pass) {
                const dirty = findDirty()
                if (!dirty)
                    break
                waitForPolish(dirty)
            }
            compare(findDirty(), null, "child items must finish polishing before layout assertions")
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
            waitForLayout(chat)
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

        function isAncestorOrSelf(a, b) {
            for (let p = b; p; p = p.parent) {
                if (p === a)
                    return true
            }
            for (let p = a; p; p = p.parent) {
                if (p === b)
                    return true
            }
            return false
        }

        function rectsOverlap(a, b) {
            return a.x < b.x + b.width - 0.5 && b.x < a.x + a.width - 0.5
                && a.y < b.y + b.height - 0.5 && b.y < a.y + a.height - 0.5
        }

        // Finds visible clickable action controls by rendered label without coupling to internal objectNames.
        function findActionButtons(root, label, excludeItems = null) {
            const out = []
            const seen = new Set()
            const excluded = excludeItems || []
            const walk = n => {
                if (!n || seen.has(n) || n.visible === false || (n.opacity !== undefined && n.opacity <= 0))
                    return
                seen.add(n)
                const isButton = n.down !== undefined && typeof n.clicked === "function"
                if (isButton && excluded.indexOf(n) === -1 && n.width > 0 && n.height > 0) {
                    const labels = textsIn(n).map(t => t.trim()).filter(t => t.length > 0)
                    const matched = labels.length > 0
                        ? labels.indexOf(label) !== -1
                        : String(n.text || "").trim() === label
                    if (matched)
                        out.push(n)
                }
                for (const list of [n.children, n.data, n.contentItem ? [n.contentItem] : null]) {
                    for (let i = 0; list && i < list.length; ++i)
                        walk(list[i])
                }
            }
            walk(root)
            return out
        }

        function findEditAction(chat, label) {
            const strip = find(chat, "aiEditStrip", true)
            if (!strip)
                return null
            const list = findActionButtons(strip, label)
            return list.length > 0 ? list[0] : null
        }

        function findStopTextAction(chat) {
            const sendBtn = find(chat, "aiSend", false)
            const stopBeside = find(chat, "aiStopBeside", false)
            const list = findActionButtons(chat, "Dừng", [sendBtn, stopBeside])
            return list.length > 0 ? list[0] : null
        }

        function verifyNoOverlap(chat, items, tag) {
            const live = items.filter(it => it !== null && it !== undefined && it.visible !== false && it.width > 0 && it.height > 0)
            for (let i = 0; i < live.length; ++i) {
                const bi = boxIn(live[i], chat)
                verify(bi.x >= -0.5 && bi.y >= -0.5 && bi.x + bi.width <= chat.width + 0.5 && bi.y + bi.height <= chat.height + 0.5,
                    tag + ": item out of bounds (" + live[i].objectName + " / " + (live[i].text || "") + ") "
                    + JSON.stringify(bi) + " in " + chat.width + "x" + chat.height)
            }
            for (let i = 0; i < live.length; ++i) {
                const bi = boxIn(live[i], chat)
                for (let j = i + 1; j < live.length; ++j) {
                    if (isAncestorOrSelf(live[i], live[j]))
                        continue
                    const bj = boxIn(live[j], chat)
                    verify(!rectsOverlap(bi, bj),
                        tag + ": layout overlap between (" + live[i].objectName + " / " + (live[i].text || "") + " " + JSON.stringify(bi)
                        + ") and (" + live[j].objectName + " / " + (live[j].text || "") + " " + JSON.stringify(bj) + ")")
                }
            }
        }

        function verifyRenderedPrompt(chat, promptText) {
            const panel = panelOf(chat)
            compare(panel.countText(promptText), 1, "rendered prompt must appear once in transcript")
            panel.scrollToLatest()
            waitForPolish(chat)
            const bubbles = findAll(chat, "userBubble", true)
            verify(bubbles.some(b => textsIn(b).join("\n").indexOf(promptText) !== -1),
                "new prompt must render in a visible userBubble: " + promptText)
        }

        Component {
            id: inputEvents
            QtObject {
                property bool inputMethodComposing: true
                property string preeditText: ""
                property int commits: 0
                required property var editor
                property int cursorPosition: editor.cursorPosition
                onCursorPositionChanged: {
                    if (cursorPosition !== editor.cursorPosition) {
                        editor.cursorPosition = cursorPosition
                        preeditText = ""
                    }
                }
            }
        }

        function installInput(chat, c, underlined, synchronous) {
            const ime = inputEvents.createObject(chat, { editor: c })
            chat.composerInput = ime
            chat.commitInput = () => {
                ++ime.commits
                if (!synchronous)
                    return
                const word = ime.preeditText
                ime.preeditText = ""
                c.insert(c.cursorPosition, word)
            }
            c.forceActiveFocus()
            c.text = underlined ? "xin  nhé" : "xin chào nhé"
            c.cursorPosition = underlined ? 4 : 8
            ime.preeditText = underlined ? "chào" : ""
            return ime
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

        function desktopReviewControls(chat) {
            const compBox = find(chat, "aiComposer", true)
            const modelChip = compBox ? find(compBox, "aiModelChip", true) : null
            if (!modelChip || !modelChip.parent)
                return []
            const known = chat.desktop
                ? ["aiAttach", "aiModelChip", "aiQuickActionBtn", "aiMic", "aiStopBeside", "aiSend"]
                : ["aiAttach", "aiModelChip", "aiMic", "aiStopBeside", "aiSend"]
            const out = []
            const kids = modelChip.parent.children
            for (let i = 0; i < kids.length; ++i) {
                const c = kids[i]
                if (c && c.visible === true && c.width > 0 && c.height > 0
                        && known.indexOf(c.objectName) === -1)
                    out.push(c)
            }
            return out
        }

        function verifyNoIdleBlankRow(chat, tag) {
            compare(find(chat, "aiScopeBar", true), null, tag + ": idle desktop must not show aiScopeBar")
            compare(findStopTextAction(chat), null, tag + ": idle desktop must not show Dừng text button")
            const compBox = find(chat, "aiComposer", true)
            verify(compBox !== null, tag + ": expected visible aiComposer")
            const attachStrip = find(chat, "aiStrip", true)
            const above = find(chat, "aiEditStrip", true)
                || find(chat, "aiStatusStrip", true)
                || find(chat, "aiDockNotice", true)
                || (attachStrip && attachStrip.height > 0 ? attachStrip : null)
                || panelOf(chat)
            verify(above !== null, tag + ": expected layout item above aiComposer")
            const ra = boxIn(above, chat), rc = boxIn(compBox, chat)
            const gap = rc.y - (ra.y + ra.height)
            verify(gap >= -0.5 && gap <= chat.theme.gap + 4,
                tag + ": idle desktop must not leave a blank row above aiComposer (gap=" + gap.toFixed(1) + ")")
        }

        function verifyDesktopPureChat(chat, tag, expectStreaming) {
            compare(desktopReviewControls(chat).length, 0,
                tag + ": desktop must not show any locked Auto / Ask Review control beside aiModelChip")
            const compBox = find(chat, "aiComposer", true)
            if (compBox) {
                const quickBtn = find(compBox, "aiQuickActionBtn", true)
                verify(quickBtn !== null && quickBtn.width > 0 && quickBtn.height > 0,
                    tag + ": desktop must expose visible aiQuickActionBtn")
                verify(String(quickBtn.Accessible.name || "").indexOf("Tác vụ") !== -1,
                    tag + ": aiQuickActionBtn must expose accessible 'Tác vụ' name, got '" + quickBtn.Accessible.name + "'")
                const modelChip = find(compBox, "aiModelChip", true)
                const rightBtn = find(compBox, "aiStopBeside", true)
                    || find(compBox, "aiMic", true)
                    || find(compBox, "aiSend", true)
                if (modelChip && rightBtn) {
                    const rm = boxIn(modelChip, compBox)
                    const rq = boxIn(quickBtn, compBox)
                    const rr = boxIn(rightBtn, compBox)
                    verify(rm.x + rm.width <= rq.x + 0.5 && rq.x + rq.width <= rr.x + 0.5,
                        tag + ": aiQuickActionBtn must sit between aiModelChip and right buttons without overlap")
                }
            }
            compare(find(chat, "aiDesktopReviewLock", true), null, tag + ": desktop must not show aiDesktopReviewLock")
            compare(chat.autoDemo, false, tag + ": desktop must never activate simulated Auto mode")
            const hiddenReview = find(chat, "aiReviewMode", false)
            if (hiddenReview) {
                compare(hiddenReview.visible, false, tag + ": simulated aiReviewMode stays hidden on desktop")
                compare(hiddenReview.enabled, false, tag + ": simulated aiReviewMode stays disabled on desktop")
                compare(hiddenReview.width, 0, tag + ": simulated aiReviewMode takes zero width on desktop")
                compare(hiddenReview.activeFocusOnTab, false, tag + ": simulated aiReviewMode must not take Tab focus")
                compare(hiddenReview.focusPolicy, Qt.NoFocus, tag + ": simulated aiReviewMode focusPolicy must be Qt.NoFocus")
                verify(!hiddenReview.popup.opened && !hiddenReview.popup.visible, tag + ": simulated aiReviewMode popup stays closed")
            }
            compare(find(chat, "aiScopeMachine", true), null, tag + ": Máy này control must be absent")
            compare(find(chat, "aiScopeProject", true), null, tag + ": Project control must be absent")
            compare(find(chat, "aiScopeRemote", true), null, tag + ": Remote control must be absent")
            const scopePopup = find(chat, "aiScopePopup", false)
            if (scopePopup)
                verify(!scopePopup.opened && !scopePopup.visible, tag + ": scope popup must never open")
            compare(find(chat, "aiScopeExplanation", true), null, tag + ": scope explanation must be absent")

            const forbidden = ["Máy này", "Project", "Remote", "Chat cách ly", "Agent đang tắt", "Auto / Ask", "Ask Review"]
            const shownTexts = textsIn(chat).map(s => s.trim())
            for (const s of shownTexts) {
                verify(s !== "·", tag + ": stray scope separator dot must not appear")
                for (const word of forbidden)
                    verify(s.indexOf(word) === -1, tag + ": removed text '" + word + "' must not appear, got '" + s + "'")
                verify(!/\bAuto\b/.test(s), tag + ": removed Auto label must not appear on desktop, got '" + s + "'")
            }
            if (!expectStreaming)
                verifyNoIdleBlankRow(chat, tag)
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
            out.push({ tag: "442-light-mic-desktop", w: 442, h: 350, dark: false, mic: true, desktop: true })
            out.push({ tag: "442-dark-nomic-desktop", w: 442, h: 350, dark: true, mic: false, desktop: true })
            out.push({ tag: "544-dark-mic-desktop", w: 544, h: 472, dark: true, mic: true, desktop: true })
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
            // Desktop is pure chat (no review or scope controls); non-desktop keeps aiReviewMode.
            let review = null
            if (d.desktop) {
                verifyDesktopPureChat(chat, d.tag + "-empty", true)
            } else {
                review = find(chat, "aiReviewMode", true)
                verify(review !== null && review.width > 0 && review.height > 0, "review mode visible off desktop")
                compare(desktopReviewControls(chat), [review], "non-desktop shows only aiReviewMode")
                compare(find(chat, "aiScopeMachine", true), null, "scope controls stay absent off desktop")
            }

            // Empty composer: round Stop, no aiStopBeside.
            compare(sendBtn.showStopButton, true)
            compare(sendBtn.Accessible.name, "Dừng trả lời")
            verify(find(sendBtn, "aiStopGlyph", true) !== null, "stop icon visible on aiSend")
            compare(find(chat, "aiStopBeside", true), null)
            const micBtn = d.mic ? find(chat, "aiMic", true) : null
            if (d.mic)
                verify(micBtn !== null && micBtn.width > 0 && micBtn.height > 0, "aiMic visible when mic is available")
            const sendBoxEmpty = boxIn(sendBtn, chat)
            const micX = d.mic ? boxIn(micBtn, chat).x : (sendBoxEmpty.x - chat.theme.step - chat.theme.control)
            const stopEdgeEmpty = d.mic ? micX : sendBoxEmpty.x
            const abEmpty = boxIn(attachBtn, chat)
            const mbEmpty = boxIn(modelChip, chat)
            verify(abEmpty.x + abEmpty.width <= mbEmpty.x + 0.5, "aiAttach does not overlap aiModelChip")
            if (review) {
                const rbEmpty = boxIn(review, chat)
                verify(mbEmpty.x + mbEmpty.width <= rbEmpty.x + 0.5, "model chip does not overlap review control")
                verify(rbEmpty.x + rbEmpty.width <= stopEdgeEmpty + 0.5, "review control does not overlap Stop/mic controls")
            } else {
                verify(mbEmpty.x + mbEmpty.width <= stopEdgeEmpty + 0.5, "model chip does not overlap Stop/mic controls")
            }
            const modelNameEmpty = find(modelChip, "aiModelName", true)
            verify(modelNameEmpty !== null && modelNameEmpty.width >= 40,
                d.tag + ": aiModelName must keep usable width (>=40px) when empty")

            // With text: round button is Send, aiStopBeside sits in mic's spot, mic hidden.
            c.forceActiveFocus()
            c.text = "Câu tiếp"
            waitForLayout(chat)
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
                verifyDesktopPureChat(chat, d.tag + "-typing", true)
                verify(mb.x + mb.width <= sb.x + 0.5, "model chip does not overlap aiStopBeside")
            } else {
                const liveReview = find(chat, "aiReviewMode", true)
                verify(liveReview !== null && liveReview.width > 0 && liveReview.height > 0,
                    "review mode remains visible off desktop")
                const rb = boxIn(liveReview, chat)
                verify(mb.x + mb.width <= rb.x + 0.5, "model chip does not overlap review control")
                verify(rb.x + rb.width <= sb.x + 0.5, "review control does not overlap aiStopBeside")
            }
            verify(sb.x + sb.width <= sendBox.x + 0.5, "aiStopBeside does not overlap aiSend")
            const modelNameLive = find(liveModelChip, "aiModelName", true)
            verify(modelNameLive !== null && modelNameLive.width >= 40,
                d.tag + ": aiModelName must keep usable width (>=40px) beside aiStopBeside")

            // Clicking aiStopBeside stops the answer and returns desktop to idle pure chat without a blank row.
            scene.sent = []
            mouseClick(stopBeside)
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1000)
            compare(chat.phase, "ready")
            compare(find(chat, "aiStopBeside", true), null)
            if (d.desktop) {
                waitForLayout(chat)
                verifyDesktopPureChat(chat, d.tag + "-after-stop", false)
            }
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

        // 9. Editing during thinking/streaming: opening or typing alone never stops;
        //    Return or edit strip "Gửi lại" sends ONE cancel then ONE edited turn (not queue)
        //    once broker is ready, with round Stop kept available and new prompt rendered.
        function test_streaming_edit_resend_data() {
            return [
                { tag: "366-light-thinking-return", w: 366, h: 350, dark: false, mode: "thinking", trigger: "return" },
                { tag: "366-dark-thinking-button", w: 366, h: 350, dark: true, mode: "thinking", trigger: "button" },
                { tag: "366-light-streaming-button", w: 366, h: 350, dark: false, mode: "streaming", trigger: "button" },
                { tag: "600-dark-streaming-return", w: 600, h: 472, dark: true, mode: "streaming", trigger: "return" }
            ]
        }
        function test_streaming_edit_resend(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            scene.startAnswering("turnA", "Câu A")
            if (d.mode === "streaming")
                scene.streamText = "Đang viết câu trả lời..."
            const chat = loadTab(d.w, d.h, d.dark)
            const c = composerOf(chat)
            const panel = panelOf(chat)
            compare(chat.desktop, true)
            if (d.mode === "thinking")
                compare(panel.thinking, true, "setup must be in thinking state")
            else
                verify(!panel.thinking && panel.tailCount > 0, "setup must be actively streaming")

            c.text = "Nháp giữ"
            scene.sent = []
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            waitForPolish(chat)

            // Opening editor alone never stops the active stream and keeps round Stop available.
            compare(requests("cancel").length, 0, "opening editor must not cancel active stream")
            compare(requests("turn:").length, 0)
            compare(requests("queue:").length, 0)
            compare(find(chat, "aiSend", true).showStopButton, true, "edit during streaming keeps round Stop")
            compare(find(chat, "aiStopBeside", true), null)

            const resendBtn = findEditAction(chat, "Gửi lại")
            const cancelEditBtn = findEditAction(chat, "Hủy sửa")
            verify(resendBtn !== null && resendBtn.enabled, "edit strip must show enabled Gửi lại action")
            verify(cancelEditBtn !== null && cancelEditBtn.enabled, "edit strip must show enabled Hủy sửa action")
            compare(findEditAction(chat, "Hủy"), null, "edit strip must not show bare Hủy")

            // Typing a correction alone never cancels or sends.
            c.forceActiveFocus()
            c.text = "Câu đầu đã sửa"
            wait(40)
            compare(requests("cancel").length, 0, "typing alone must never cancel")
            compare(requests("turn:").length, 0, "typing alone must never send")
            compare(requests("queue:").length, 0)
            compare(chat.phase, "streaming")

            // Trigger via Return or visible "Gửi lại": ONE cancel then ONE edited turn, no second user action.
            scene.sent = []
            if (d.trigger === "return")
                keyClick(Qt.Key_Return)
            else
                mouseClick(findEditAction(chat, "Gửi lại"))

            tryVerify(() => !chat.pending && requests("turn:").length === 1 && panel.countText("Câu đầu đã sửa") === 1, 2000)
            compare(requests("cancel").length, 1, "must send exactly one cancel for active stream")
            compare(requests("queue:").length, 0, "streaming edit resend must not queue")
            const cancelIdx = scene.sent.indexOf("cancel")
            const turnIdx = scene.sent.findIndex(r => r.indexOf("turn:") === 0)
            verify(cancelIdx !== -1 && turnIdx > cancelIdx, "cancel must precede edited turn")
            const payload = JSON.parse(requests("turn:")[0].slice(5))
            compare(payload.Text, "Câu đầu đã sửa")
            compare(payload.Edits, 2)
            verifyRenderedPrompt(chat, "Câu đầu đã sửa")
            compare(find(chat, "aiEditStrip", true), null)
            compare(c.text, "Nháp giữ", "aside draft returns after edited turn is sent")
        }

        // 9b. Normal ready edit works via "Gửi lại" and Return; mere edit or "Hủy sửa" never sends.
        function test_ready_edit_resend_button_and_mere_edit() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const panel = panelOf(chat)
            c.text = "Nháp ban đầu"

            // Mere edit and typing send nothing; Hủy sửa restores draft.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            waitForPolish(chat)
            const resendBtn = findEditAction(chat, "Gửi lại")
            const cancelEditBtn = findEditAction(chat, "Hủy sửa")
            verify(resendBtn !== null && resendBtn.enabled, "ready edit strip must offer Gửi lại")
            verify(cancelEditBtn !== null && cancelEditBtn.enabled, "ready edit strip must offer Hủy sửa")
            c.forceActiveFocus()
            c.text = "Chỉ gõ thử"
            scene.sent = []
            wait(40)
            compare(requests("cancel").length, 0)
            compare(requests("turn:").length, 0)
            compare(requests("queue:").length, 0)

            mouseClick(cancelEditBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 1500)
            compare(requests("edit-end").length, 1)
            compare(requests("cancel").length, 0)
            compare(requests("turn:").length, 0)
            compare(c.text, "Nháp ban đầu")

            // Normal ready edit submitted by clicking "Gửi lại" in edit strip.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Sửa lúc rảnh bằng nút"
            scene.sent = []
            mouseClick(findEditAction(chat, "Gửi lại"))
            tryVerify(() => !chat.pending && requests("turn:").length === 1 && panel.countText("Sửa lúc rảnh bằng nút") === 1, 2000)
            compare(requests("cancel").length, 0, "ready edit must not send cancel")
            compare(requests("queue:").length, 0)
            const p1 = JSON.parse(requests("turn:")[0].slice(5))
            compare(p1.Text, "Sửa lúc rảnh bằng nút")
            compare(p1.Edits, 2)
            verifyRenderedPrompt(chat, "Sửa lúc rảnh bằng nút")
            compare(find(chat, "aiEditStrip", true), null)
            compare(c.text, "Nháp ban đầu")

            // Normal ready edit submitted via Return still works.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Sửa lúc rảnh bằng phím"
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("turn:").length === 1 && panel.countText("Sửa lúc rảnh bằng phím") === 1, 2000)
            compare(requests("cancel").length, 0)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
            verifyRenderedPrompt(chat, "Sửa lúc rảnh bằng phím")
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

        // 17. Delayed cancel (broker replies still streaming before ready as in production):
        //     waits for ready without early turn, deduplicates repeated submits, handles multi-page stop.
        function test_delayed_cancel_edit_resend_and_no_duplicates_data() {
            return [
                { tag: "return", trigger: "return", multipage: false, activePrompt: false, inflightPoll: false },
                { tag: "button", trigger: "button", multipage: false, activePrompt: false, inflightPoll: false },
                { tag: "return-multipage", trigger: "return", multipage: true, activePrompt: false, inflightPoll: false },
                { tag: "latest-active-return", trigger: "return", multipage: false, activePrompt: true, inflightPoll: false },
                { tag: "latest-active-button-inflight-poll", trigger: "button", multipage: false, activePrompt: true, inflightPoll: true }
            ]
        }
        function test_delayed_cancel_edit_resend_and_no_duplicates(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            scene.delayedCancel = true
            scene.startAnswering("turnA", "Câu A")
            scene.streamText = "Đang trả lời..."
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const panel = panelOf(chat)
            c.text = "Nháp riêng"

            const targetIdx = d.activePrompt ? 1 : 0, targetMsg = d.activePrompt ? 10 : 2
            clickPencil(chat, targetIdx)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            compare(chat.editingMessage, targetMsg)
            if (d.activePrompt)
                compare(c.text, "Câu A")
            c.forceActiveFocus()
            c.text = "Sửa khi dừng chậm"

            scene.sent = []
            if (d.trigger === "return")
                keyClick(Qt.Key_Return)
            else {
                const resendBtn = findEditAction(chat, "Gửi lại")
                verify(resendBtn !== null && resendBtn.enabled, "Gửi lại button must be visible and enabled")
                if (d.inflightPoll) {
                    scene.holdWhen = r => r.indexOf("poll:") === 0
                    chat.pollNow()
                    tryVerify(() => chat.pending && scene.held.length === 1, 1000)
                    mousePress(resendBtn)
                    scene.streamText += " tiếp"
                    scene.holdWhen = null
                    scene.flushHeld()
                    tryVerify(() => !chat.pending, 1000)
                    mouseRelease(resendBtn)
                } else
                    mouseClick(resendBtn)
            }
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500)
            compare(chat.phase, "streaming", "broker must still report streaming after delayed cancel")
            compare(requests("turn:").length, 0, "must not send turn before broker returns ready")
            compare(requests("queue:").length, 0)
            compare(c.text, "Sửa khi dừng chậm", "edited draft must stay intact while waiting")

            // Intermediate streaming polls + repeated Return/button clicks must not duplicate cancel or turn.
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            c.forceActiveFocus()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            const resendAgain = findEditAction(chat, "Gửi lại")
            if (resendAgain && resendAgain.enabled)
                mouseClick(resendAgain)
            wait(60)
            compare(requests("cancel").length, 1, "repeated submit must not duplicate cancel")
            compare(requests("turn:").length, 0, "repeated submit must not send turn while still streaming")
            compare(requests("queue:").length, 0)
            compare(c.text, "Sửa khi dừng chậm")

            // Now broker completes the cancel (optionally across a More: true -> More: false ready page).
            if (d.multipage) {
                const baseLen = scene.blocks.length
                const b1 = { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần đã dừng", Message: scene.nextMsgId++, Status: "stopped" }
                const b2 = { ID: scene.nextBlockId++, Conversation: 1, Role: "notice", Kind: "text", Text: "[Đã dừng.]" }
                scene.streamText = ""
                scene.brokerState = "ready"
                scene.liveChatId = ""
                scene.blocks = scene.blocks.concat([b1, b2])
                let readyPolls = 0
                scene.override = req => {
                    if (req.indexOf("poll:") === 0 && readyPolls < 2) {
                        readyPolls += 1
                        const extra = {
                            Next: (baseLen + readyPolls) + ":0",
                            More: readyPolls === 1,
                            Blocks: [readyPolls === 1 ? b1 : b2],
                            CanEdit: true
                        }
                        return { value: JSON.stringify(scene.viewPayload(extra)) }
                    }
                    return undefined
                }
            } else {
                scene.finishDelayedCancel("ready", "[Đã dừng.]")
            }

            // No second user action: tab auto-sends once ready & hydrated and renders the new prompt.
            tryVerify(() => !chat.pending && requests("turn:").length === 1 && panel.countText("Sửa khi dừng chậm") === 1, 2500)
            scene.override = null
            wait(80)
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)
            compare(requests("cancel").length, 1, "exactly one cancel in total")
            compare(requests("turn:").length, 1, "exactly one edited turn in total")
            compare(requests("queue:").length, 0)
            const payload = JSON.parse(requests("turn:")[0].slice(5))
            compare(payload.Text, "Sửa khi dừng chậm")
            compare(payload.Edits, targetMsg)
            verifyRenderedPrompt(chat, "Sửa khi dừng chậm")
            if (d.activePrompt)
                compare(findAll(chat, "editedMark", true).length, 1, "latest active prompt must get Đã sửa mark")
            compare(find(chat, "aiEditStrip", true), null)
            compare(c.text, "Nháp riêng")
        }

        // 18. Safety races while waiting for delayed cancel: no auto-send if draft changes,
        //     edit target changes, editing is canceled, view/chat changes, queued items would be
        //     overtaken, or stream ends non-ready. Always preserve draft.
        function test_delayed_cancel_safety_races_data() {
            return [
                { tag: "draft-changed" },
                { tag: "target-changed" },
                { tag: "edit-canceled-button" },
                { tag: "edit-canceled-escape" },
                { tag: "chat-changed" },
                { tag: "queue-arrived" },
                { tag: "queue-already-present" },
                { tag: "ended-interrupted" },
                { tag: "stop-failed-desktop-idle" },
                { tag: "stop-failed-slow-bypass" }
            ]
        }
        function test_delayed_cancel_safety_races(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            scene.delayedCancel = true
            scene.startAnswering("turnA", "Câu A")
            scene.streamText = "Đang trả lời..."
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            if (d.tag === "queue-already-present") {
                c.forceActiveFocus()
                c.text = "Tin chờ trước"
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1500)
            }

            c.text = "Nháp ban đầu"
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Sửa gốc"

            if (d.tag === "stop-failed-slow-bypass") {
                scene.holdWhen = r => r.indexOf("poll:") === 0
                chat.pollNow()
                tryVerify(() => chat.pending && scene.held.length === 1, 1000)
                verify(chat.enqueue("find:a"))
                scene.override = r => r === "cancel" ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
                scene.sent = []
                keyClick(Qt.Key_Return)
                scene.holdWhen = null; scene.flushHeld()
                tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500)
                scene.override = null
                compare(chat.stopQueued, false, "failed slow-bypass cancel must clear stopQueued")
                scene.finishDelayedCancel("ready", "[Đã dừng.]")
                chat.pollNow(); tryVerify(() => !chat.pending, 1500); wait(80)
                compare(requests("turn:").length, 0, "failed slow-bypass cancel must not stale auto-send")
                compare(c.text, "Sửa gốc"); return
            }

            scene.sent = []
            keyClick(Qt.Key_Return)
            if (d.tag === "queue-already-present") {
                wait(60)
                tryVerify(() => !chat.pending, 1000)
                compare(requests("turn:").length, 0, "must not overtake existing queued item")
                compare(requests("queue:").length, 0)
                compare(requests("queue-send").length, 0)
                scene.finishDelayedCancel("ready", "[Đã dừng.]")
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
                wait(100)
                compare(requests("turn:").length, 0, "must not auto-send edited turn ahead of held queue")
                compare(requests("queue-send").length, 0)
                compare(c.text, "Sửa gốc", "edited draft must be preserved")
                compare(chat.editSynced, true)
                compare(findAll(chat, "queuedMessage", true).length, 1)
                return
            }

            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500)
            compare(chat.phase, "streaming")
            compare(requests("turn:").length, 0)

            if (d.tag === "draft-changed") {
                c.forceActiveFocus()
                c.insert(c.text.length, " thêm")
                compare(c.text, "Sửa gốc thêm")
            } else if (d.tag === "target-changed") {
                // Switch edit target to the second user message ("Câu A") while cancel is pending.
                clickPencil(chat, 1)
                tryVerify(() => !chat.pending && chat.editingMessage !== 2 && chat.editSynced, 1500)
                compare(c.text, "Câu A")
            } else if (d.tag === "edit-canceled-button") {
                const cancelEditBtn = findEditAction(chat, "Hủy sửa")
                verify(cancelEditBtn !== null && cancelEditBtn.enabled, "Hủy sửa must stay usable while cancel is pending")
                mouseClick(cancelEditBtn)
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 1500)
                compare(c.text, "Nháp ban đầu")
            } else if (d.tag === "edit-canceled-escape") {
                c.forceActiveFocus()
                keyClick(Qt.Key_Escape)
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 1500)
                compare(c.text, "Nháp ban đầu")
            } else if (d.tag === "chat-changed") {
                verify(chat.openChat(scene.otherChatId))
                tryVerify(() => !chat.pending && chat.viewedChat === scene.otherChatId, 1500)
            } else if (d.tag === "queue-arrived") {
                scene.queueMsgs = [{ token: "otherQ", text: "Tin chờ đến sau", items: [] }]
                scene.queueChat = scene.chatId
                scene.queueView = scene.viewNo
                scene.queueDirty = true
            } else if (d.tag === "ended-interrupted") {
                scene.finishDelayedCancel("interrupted", "Lượt bị ngắt.")
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.phase === "interrupted", 1500)
                wait(80)
                compare(requests("turn:").length, 0, "must not auto-send on interrupted state")
                compare(c.text, "Sửa gốc")
                // Later recovery to ready must NOT revive the stale pending auto-resend.
                scene.brokerState = "ready"
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
                wait(100)
                compare(requests("turn:").length, 0, "stale pending resend must stay disarmed after non-ready state")
                compare(c.text, "Sửa gốc")
                return
            } else if (d.tag === "stop-failed-desktop-idle") {
                // Desktop supervisor failWrite/worker loss ends live turn in State:"idle" + error notice.
                scene.streamText = ""; scene.brokerState = "idle"; scene.liveChatId = ""
                scene.blocks = scene.blocks.concat([
                    { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần ngắt", Message: scene.nextMsgId++, Status: "interrupted" },
                    { ID: scene.nextBlockId++, Conversation: 1, Role: "notice", Kind: "error", Text: "Câu trả lời bị ngắt. Tin nhắn không tự gửi lại." }
                ])
                const pollsBefore = requests("poll:").length
                chat.pollNow(); tryVerify(() => !chat.pending && requests("poll:").length > pollsBefore, 1500); wait(80)
                compare(requests("turn:").length, 0, "desktop worker-loss idle/error-notice must not auto-send")
                compare(c.text, "Sửa gốc"); return
            }

            scene.finishDelayedCancel("ready", "[Đã dừng.]")
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
            wait(100)
            chat.pollNow()
            tryVerify(() => !chat.pending, 1000)

            compare(requests("turn:").length, 0, d.tag + ": must not auto-send after race")
            compare(requests("queue:").length, 0)
            compare(requests("queue-send").length, 0)

            if (d.tag === "draft-changed") {
                compare(c.text, "Sửa gốc thêm", "modified draft must be preserved")
                compare(chat.editSynced, true)
                compare(chat.editingMessage, 2)
            } else if (d.tag === "target-changed") {
                compare(c.text, "Câu A", "new target text must be preserved")
                compare(chat.editSynced, true)
                verify(chat.editingMessage !== 2)
            } else if (d.tag === "edit-canceled-button" || d.tag === "edit-canceled-escape") {
                compare(c.text, "Nháp ban đầu", "restored draft must stay untouched")
                compare(find(chat, "aiEditStrip", true), null)
            } else if (d.tag === "chat-changed") {
                compare(c.text, "", "other chat must not receive edited text")
                compare(AiDraft.get("a".repeat(32)).text, "Nháp ban đầu")
                verify(chat.openChat("a".repeat(32)))
                tryVerify(() => !chat.pending && chat.viewedChat === "a".repeat(32), 1500)
                wait(80)
                compare(requests("turn:").length, 0, "returning to original chat must not revive stale resend")
            } else if (d.tag === "queue-arrived") {
                compare(c.text, "Sửa gốc", "edited draft must be preserved when queue would be overtaken")
                compare(chat.editSynced, true)
                compare(chat.queueHeld, true)
                compare(findAll(chat, "queuedMessage", true).length, 1)
            }
        }

        // 19. Honor existing guards during streaming edit resend: IME composition,
        //     no auto-sharing (consent & secret), and waitingElsewhere.
        function test_streaming_edit_guards_ime_and_no_auto_share() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // (a) IME: changing underlined word before commit cancels neither stream nor sends;
            //     clean IME commit sends ONE cancel then ONE edited turn;
            //     starting IME composition while waiting for delayed cancel suppresses auto-send.
            scene.desktopMode = true
            scene.delayedCancel = true
            scene.startAnswering("turnA", "Câu A")
            let chat = loadTab(366, 350, false)
            let c = composerOf(chat)

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            let ime = installInput(chat, c, true, false)
            scene.sent = []
            keyClick(Qt.Key_Return)
            compare(ime.commits, 1)
            compare(requests("cancel").length, 0, "must wait for IME commit before cancelling stream")
            compare(requests("turn:").length, 0)
            ime.preeditText = "chào bạn"
            c.insert(4, ime.preeditText)
            ime.preeditText = ""
            wait(180)
            compare(requests("cancel").length, 0, "changed IME word must not trigger cancel")
            compare(requests("turn:").length, 0)
            compare(c.text, "xin chào bạn nhé")

            // Clean synchronous IME commit triggers cancel, then sends once ready.
            ime = installInput(chat, c, true, true)
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500)
            compare(c.text, "xin chào nhé")
            compare(requests("turn:").length, 0)
            scene.finishDelayedCancel("ready", "[Đã dừng.]")
            tryVerify(() => !chat.pending && requests("turn:").length === 1, 2000)
            const imePayload = JSON.parse(requests("turn:")[0].slice(5))
            compare(imePayload.Text, "xin chào nhé")
            compare(imePayload.Edits, 2)

            // Composing started while waiting for delayed cancel blocks auto-send.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.desktopMode = true
            scene.delayedCancel = true
            scene.startAnswering("turnA", "Câu A")
            chat = loadTab(366, 350, false)
            c = composerOf(chat)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Sửa chờ IME"
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500)
            ime = inputEvents.createObject(chat, { editor: c })
            chat.composerInput = ime
            ime.preeditText = "gõ"
            compare(chat.composing, true)
            scene.finishDelayedCancel("ready", "[Đã dừng.]")
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
            wait(80)
            compare(requests("turn:").length, 0, "must not auto-send while IME is composing")
            c.insert(c.text.length, " gõ")
            ime.preeditText = ""
            wait(80)
            compare(requests("turn:").length, 0, "committing new IME word must not trigger stale auto-send")
            compare(c.text, "Sửa chờ IME gõ")

            // (b) No auto-sharing: ConsentRequired and SecretWarning are never bypassed or auto-accepted.
            for (const mode of ["consent", "secret"]) {
                tab.source = ""
                wait(0)
                AiDraft.clear()
                scene.resetBroker()
                scene.desktopMode = true
                scene.delayedCancel = true
                scene.shareAccepted = mode !== "consent"
                scene.startAnswering("turnA", "Câu A")
                chat = loadTab(366, 350, false)
                c = composerOf(chat)

                clickPencil(chat, 0)
                tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
                scene.staged = [scene.makeItem("f-" + mode, mode === "secret" ? "secret.env" : "doc.txt", mode === "secret" ? "secret" : "")]
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.stagedCount === 1, 1500)

                c.forceActiveFocus()
                c.text = "Sửa kèm tệp " + mode
                const blocksBefore = scene.blocks.length
                scene.sent = []
                const resendBtn = findEditAction(chat, "Gửi lại")
                verify(resendBtn !== null && resendBtn.enabled)
                mouseClick(resendBtn)
                tryVerify(() => !chat.pending, 1500)
                if (requests("cancel").length > 0) {
                    scene.finishDelayedCancel("ready", "[Đã dừng.]")
                    chat.pollNow()
                    tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
                }
                wait(120)
                tryVerify(() => !chat.pending, 1000)

                compare(requests("share-accept").length, 0, mode + ": must never auto-accept file sharing")
                for (const r of requests("turn:"))
                    compare(JSON.parse(r.slice(5)).Confirm, false, mode + ": must never auto-confirm secret")
                compare(scene.blocks.filter(b => b.Text === "Sửa kèm tệp " + mode).length, 0,
                    mode + ": must not commit turn without explicit user confirmation")
                verify(chat.shareNoticeMode === mode || requests("turn:").length === 0,
                    mode + ": must ask user or refuse auto-send without sharing")
                if (chat.shareNoticeOpen) {
                    chat.closeShareNotice(true, false)
                    compare(chat.shareNoticeOpen, false)
                }
                compare(c.text, "Sửa kèm tệp " + mode, mode + ": draft preserved")
                compare(chat.editSynced, true)
                compare(requests("share-accept").length, 0)
                verify(scene.blocks.length <= blocksBefore + 1)
            }

            // (c) waitingElsewhere guard: streaming in another chat must not be cancelled by edit here.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.desktopMode = true
            scene.brokerState = "streaming"
            scene.liveChatId = scene.otherChatId
            scene.turnStatus = { Token: "otherTurn", State: "sent" }
            chat = loadTab(366, 350, false)
            c = composerOf(chat)
            compare(chat.waitingElsewhere, true)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Sửa khi cuộc khác chạy"
            scene.sent = []
            keyClick(Qt.Key_Return)
            wait(60)
            compare(requests("cancel").length, 0, "must not silently cancel another conversation's stream")
            compare(requests("turn:").length, 0)
            compare(c.text, "Sửa khi cuộc khác chạy")
        }

        // 20. Clear distinction between "Hủy sửa" (cancel editing) and "Dừng" (stop stream):
        //     desktop shows visible text action "Dừng" in addition to round Stop while thinking or
        //     streaming (idle, editing, and typing next queued message), clicks prove cancel with
        //     no turn and queue held, and layout has no overlap at 366x350 and 600x472.
        function test_desktop_stop_text_action_and_edit_label_distinction_data() {
            return [
                { tag: "366-light-thinking-nomic", w: 366, h: 350, dark: false, mode: "thinking", mic: false },
                { tag: "366-dark-streaming-mic", w: 366, h: 350, dark: true, mode: "streaming", mic: true },
                { tag: "600-light-streaming-mic", w: 600, h: 472, dark: false, mode: "streaming", mic: true },
                { tag: "600-dark-thinking-nomic", w: 600, h: 472, dark: true, mode: "thinking", mic: false }
            ]
        }
        function test_desktop_stop_text_action_and_edit_label_distinction(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            scene.canRecordServer = d.mic
            scene.startAnswering("turnA", "Câu A")
            if (d.mode === "streaming")
                scene.streamText = "Đang viết câu trả lời..."
            const chat = loadTab(d.w, d.h, d.dark)
            const c = composerOf(chat)
            const panel = panelOf(chat)
            compare(chat.desktop, true)
            if (d.mode === "thinking")
                compare(panel.thinking, true)
            else
                verify(!panel.thinking && panel.tailCount > 0)

            // Queue one message so every stop check also proves the queue stays held.
            c.forceActiveFocus()
            c.text = "Tin chờ 1"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && findAll(chat, "queuedMessage", true).length === 1, 1500)
            compare(c.text, "")
            waitForLayout(chat)

            // (1) Idle composer while thinking/streaming: round Stop AND visible text action "Dừng", no scope/review UI.
            let sendBtn = find(chat, "aiSend", true)
            compare(sendBtn.showStopButton, true, d.tag + ": round Stop must stay available")
            compare(sendBtn.Accessible.name, "Dừng trả lời")
            verify(find(sendBtn, "aiStopGlyph", true) !== null, d.tag + ": stop icon must stay visible on aiSend")
            let stopText = findStopTextAction(chat)
            verify(stopText !== null && stopText.enabled, d.tag + ": visible text action Dừng required on desktop")
            verify(stopText !== sendBtn, d.tag + ": text action Dừng must be distinct from round Stop")
            compare(stopText.activeFocusOnTab, true, d.tag + ": Dừng text action must be Tab-focusable")
            compare(stopText.Accessible.name, "Dừng trả lời")
            const statusStrip1 = find(chat, "aiStatusStrip", true)
            verifyDesktopPureChat(chat, d.tag + "-idle", true)
            compare(panel.notice, "Chạy trong môi trường cách ly, không dùng công cụ.")
            verify(find(chat, "aiModelName", true).width >= 40, d.tag + "-idle: aiModelName keeps usable width")
            verifyNoOverlap(chat, [
                find(chat, "aiComposer", true),
                find(chat, "aiAttach", true),
                find(chat, "aiModelChip", true),
                find(chat, "aiMic", true),
                sendBtn,
                stopText,
                statusStrip1 ? find(statusStrip1, "aiStripText", true) : null
            ], d.tag + "-idle")
            verify(find(chat, "aiComposer", true).height >= (d.w === 366 ? 76 : 80), d.tag + ": composer must stay whole")
            verify(panel.height > 0, d.tag + ": transcript panel must keep height")

            // Click "Dừng" -> proves cancel, no turn, queue remains held, and "Dừng" disappears on ready with no blank row.
            waitSwapGuard(chat)
            scene.sent = []
            mouseClick(stopText)
            tryVerify(() => !chat.pending && chat.phase === "ready" && requests("cancel").length === 1, 1500)
            compare(requests("turn:").length, 0)
            compare(requests("queue:").length, 0)
            compare(requests("queue-send").length, 0)
            compare(chat.queueHeld, true, d.tag + ": clicking Dừng must leave queue held")
            compare(findAll(chat, "queuedMessage", true).length, 1)
            verify(textsIn(findAll(chat, "queuedMessage", true)[0]).indexOf("Chưa gửi") !== -1)
            waitForLayout(chat)
            compare(findStopTextAction(chat), null, d.tag + ": Dừng text action must hide when ready")
            verifyDesktopPureChat(chat, d.tag + "-after-stop-1", false)

            // (2) While editing during thinking/streaming: "Hủy sửa" vs "Gửi lại" vs "Dừng" + round Stop.
            scene.queueHeld = false
            scene.queueDirty = true
            scene.startAnswering("turnB", "Câu B")
            if (d.mode === "streaming")
                scene.streamText = "Đang viết tiếp..."
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 1500)
            c.text = "Nháp riêng"
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Đang sửa tin"
            waitForLayout(chat)

            const editStrip = find(chat, "aiEditStrip", true)
            const cancelEditBtn = findEditAction(chat, "Hủy sửa")
            const resendBtn = findEditAction(chat, "Gửi lại")
            sendBtn = find(chat, "aiSend", true)
            stopText = findStopTextAction(chat)
            verify(cancelEditBtn !== null && cancelEditBtn.enabled, d.tag + ": edit strip must show Hủy sửa")
            compare(findEditAction(chat, "Hủy"), null, d.tag + ": edit strip must not show ambiguous Hủy")
            verify(resendBtn !== null && resendBtn.enabled, d.tag + ": edit strip must show Gửi lại")
            compare(sendBtn.showStopButton, true, d.tag + ": round Stop stays available while editing")
            verify(stopText !== null && stopText.enabled, d.tag + ": visible text action Dừng required while editing")
            verify(stopText !== cancelEditBtn && stopText !== resendBtn && stopText !== sendBtn)

            const statusStrip2 = find(chat, "aiStatusStrip", true)
            verifyDesktopPureChat(chat, d.tag + "-editing", true)
            verify(find(chat, "aiModelName", true).width >= 40, d.tag + "-editing: aiModelName keeps usable width")
            verifyNoOverlap(chat, [
                find(chat, "aiComposer", true),
                find(editStrip, "aiStripText", true),
                cancelEditBtn,
                resendBtn,
                stopText,
                statusStrip2 ? find(statusStrip2, "aiStripText", true) : null,
                find(chat, "aiAttach", true),
                find(chat, "aiModelChip", true),
                find(chat, "aiMic", true),
                sendBtn
            ], d.tag + "-editing")
            verify(find(chat, "aiComposer", true).height >= (d.w === 366 ? 76 : 80), d.tag + ": composer stays whole while editing")
            verify(panel.height > 0, d.tag + ": panel keeps height while editing")

            // Clicking "Hủy sửa" cancels editing ONLY — never cancels the stream.
            scene.sent = []
            mouseClick(cancelEditBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 1500)
            compare(requests("edit-end").length, 1)
            compare(requests("cancel").length, 0, d.tag + ": Hủy sửa must never stop the stream")
            compare(requests("turn:").length, 0)
            compare(chat.phase, "streaming")
            compare(c.text, "Nháp riêng")

            // Reopen edit and click "Dừng" -> stops stream, keeps edit open & draft intact, holds queue, collapses stop row.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            c.forceActiveFocus()
            c.text = "Giữ bản sửa khi dừng"
            waitForLayout(chat)
            waitSwapGuard(chat)
            scene.sent = []
            stopText = findStopTextAction(chat)
            verify(stopText !== null && stopText.enabled)
            mouseClick(stopText)
            tryVerify(() => !chat.pending && chat.phase === "ready" && requests("cancel").length === 1, 1500)
            compare(requests("turn:").length, 0)
            compare(requests("edit-end").length, 0, d.tag + ": Dừng must not cancel editing")
            compare(requests("queue-send").length, 0)
            compare(chat.editSynced, true)
            compare(c.text, "Giữ bản sửa khi dừng")
            compare(chat.queueHeld, true)
            compare(findAll(chat, "queuedMessage", true).length, 1)
            waitForLayout(chat)
            verifyDesktopPureChat(chat, d.tag + "-editing-ready", false)

            // Leave edit for state (3).
            mouseClick(findEditAction(chat, "Hủy sửa"))
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 1500)

            // (3) Typing next queued message during thinking/streaming: aiSend (Gửi) + aiStopBeside + visible "Dừng".
            scene.queueHeld = false
            scene.queueDirty = true
            scene.startAnswering("turnC", "Câu C")
            if (d.mode === "streaming")
                scene.streamText = "Đang viết phần ba..."
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 1500)
            c.forceActiveFocus()
            c.text = "Tin sắp xếp hàng"
            waitForLayout(chat)

            sendBtn = find(chat, "aiSend", true)
            const stopBeside = find(chat, "aiStopBeside", true)
            stopText = findStopTextAction(chat)
            compare(sendBtn.showStopButton, false, d.tag + ": aiSend switches to Send when typing queued message")
            compare(sendBtn.Accessible.name, "Gửi")
            compare(sendBtn.enabled, true)
            verify(stopBeside !== null && stopBeside.enabled, d.tag + ": aiStopBeside stays available")
            compare(stopBeside.Accessible.name, "Dừng trả lời")
            verify(stopText !== null && stopText.enabled, d.tag + ": visible text action Dừng required while typing queued message")
            verify(stopText !== sendBtn && stopText !== stopBeside)

            const statusStrip3 = find(chat, "aiStatusStrip", true)
            verifyDesktopPureChat(chat, d.tag + "-typing-queue", true)
            verify(find(chat, "aiModelName", true).width >= 40, d.tag + "-typing-queue: aiModelName keeps usable width")
            verifyNoOverlap(chat, [
                find(chat, "aiComposer", true),
                find(chat, "aiAttach", true),
                find(chat, "aiModelChip", true),
                stopBeside,
                sendBtn,
                stopText,
                statusStrip3 ? find(statusStrip3, "aiStripText", true) : null
            ], d.tag + "-typing-queue")

            waitSwapGuard(chat)
            scene.sent = []
            if (d.mode === "thinking") {
                stopText.forceActiveFocus(Qt.TabFocusReason)
                compare(stopText.activeFocus, true)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(stopText)
            }
            tryVerify(() => !chat.pending && chat.phase === "ready" && requests("cancel").length === 1, 1500)
            compare(requests("turn:").length, 0)
            compare(requests("queue:").length, 0)
            compare(requests("queue-send").length, 0)
            compare(c.text, "Tin sắp xếp hàng", d.tag + ": stopping via Dừng must preserve typed queued draft")
            compare(chat.queueHeld, true)
            compare(findAll(chat, "queuedMessage", true).length, 1)
            if (d.mode === "thinking")
                tryCompare(c, "activeFocus", true, 500)
            waitForLayout(chat)
            verifyDesktopPureChat(chat, d.tag + "-after-stop-3", false)
        }

        // 21. Desktop 366px: old-file warning stays unclipped and keyboard Gửi lại keeps focus valid.
        function test_desktop_366_old_file_warning_and_resend_focus_data() {
            return [{ tag: "old-file-warning" }, { tag: "keyboard-resend-focus" }]
        }
        function test_desktop_366_old_file_warning_and_resend_focus(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true; scene.delayedCancel = true
            scene.startAnswering("turnA", "Câu A"); scene.messageFiles = { 10: true }
            const chat = loadTab(366, 350, false), c = composerOf(chat)
            clickPencil(chat, 1)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 1500)
            waitForLayout(chat)
            if (d.tag === "old-file-warning") {
                const strip = find(chat, "aiEditStrip", true), stripText = find(strip, "aiStripText", true)
                compare(strip.text, "Đang sửa tin đã gửi · tệp cũ không gửi kèm")
                verify(!stripText.truncated && stripText.paintedWidth <= stripText.width + 1,
                    "366px edit strip clips old-file warning: width=" + stripText.width + " painted=" + stripText.paintedWidth)
                return
            }
            c.text = "Sửa kèm cảnh báo tệp"
            const resendBtn = findEditAction(chat, "Gửi lại")
            verify(resendBtn !== null && resendBtn.enabled)
            resendBtn.forceActiveFocus(Qt.TabFocusReason); compare(resendBtn.activeFocus, true)
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && requests("cancel").length === 1, 1500); wait(20)
            const cur = Window.window ? Window.window.activeFocusItem : null
            verify(cur !== null && cur.enabled && !chat.isAncestorOrSelf(cur),
                "disabling focused Gửi lại during delayed cancel must restore focus inside chat, got=" + cur)
        }
    }
}
