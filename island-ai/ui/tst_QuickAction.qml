import QtQuick
import QtQuick.Templates as T
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// Desktop quick actions (slice 6b): footer "Tác vụ" bolt menu, exclusive popup & compact layout,
// 6 presets, custom templates CRUD via quick-list/quick-save, removable/pinnable chip above input,
// turn:/queue: QuickAction payload & confirm/ack/refusal/stale-ack lifecycle, per-chat RAM pin
// persistence across reload/switch/new->saved promotion/deletion/session, and combined UTF-8 budget.
Item {
    id: scene
    width: 660
    height: 540

    property var sent: []
    property var held: []
    property bool hold: false
    property var holdWhen: null
    property var delayWhen: null
    property var activeTimers: []
    property var override: null

    // Stateful desktop fake broker matching broker/quick_action.go, reply_style.go, compose.go, queue.go, and pref/.
    property bool desktopMode: true
    property bool canQueueServer: true
    property bool canEditServer: true
    property bool canRecordServer: false
    property bool shareAccepted: true
    property string cliInstalled: ""
    property string cliLatest: ""
    property string brokerState: "ready"
    property int viewNo: 1
    property string chatId: "a".repeat(32)
    property string otherChatId: "b".repeat(32)
    property string nextNewChatId: "c".repeat(32)
    property string liveChatId: ""
    property string chatAccess: "open"
    property string runId: "1".repeat(32)
    property var models: ([
        { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
        { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }
    ])
    property var efforts: ([
        { Value: "low", Name: "Low", Current: false },
        { Value: "medium", Name: "Medium", Current: true },
        { Value: "high", Name: "High", Current: false }
    ])
    property var blocks: []
    property var staged: []
    property var editing: null
    property var turnStatus: null
    property var queueMsgs: []
    property string queueChat: ""
    property int queueView: 0
    property bool queueHeld: false
    property bool queueDirty: false
    property var quickTemplates: []
    property bool quickSaveFail: false
    property var replyStyles: ({})
    property bool styleGetFail: false
    property bool styleSetFail: false
    property var acceptedTurns: []
    property var acceptedQueues: []
    property int nextMsgId: 10
    property int nextBlockId: 10

    Loader {
        id: tab
        width: 560
        height: 472
    }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    Component {
        id: delayTimerObj
        Timer {
            property var callback: null
            repeat: false
            onTriggered: {
                const idx = scene.activeTimers.indexOf(this)
                if (idx >= 0)
                    scene.activeTimers.splice(idx, 1)
                const fn = callback
                callback = null
                destroy()
                if (fn)
                    fn()
            }
        }
    }

    function cancelTimers() {
        const list = activeTimers.slice()
        activeTimers = []
        for (const t of list) {
            if (t) {
                t.stop()
                t.callback = null
                t.destroy()
            }
        }
    }

    function utf8Bytes(s) {
        const str = String(s || "")
        let bytes = 0
        for (const ch of str) {
            const cp = ch.codePointAt(0)
            bytes += cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4
        }
        return bytes
    }

    function runeCount(s) {
        let n = 0
        for (const _ of String(s || ""))
            ++n
        return n
    }

    function isControlCp(cp) {
        return cp <= 0x1F || (cp >= 0x7F && cp <= 0x9F)
    }

    function validQuickActionPrompt(s) {
        if (typeof s !== "string" || s.length === 0 || utf8Bytes(s) > 1024 || s.trim().length === 0)
            return false
        for (const ch of s) {
            const cp = ch.codePointAt(0)
            if (isControlCp(cp) && cp !== 0x09 && cp !== 0x0A)
                return false
        }
        return true
    }

    function combinedPromptBytes(qa, text) {
        const q = String(qa || "")
        const t = String(text || "")
        if (!q)
            return utf8Bytes(t)
        if (!t)
            return utf8Bytes(q)
        return utf8Bytes(q) + 2 + utf8Bytes(t)
    }

    function validChatId(id) {
        return typeof id === "string" && /^[0-9a-f]{32}$/.test(id)
    }

    function resolveReplyStyle(style) {
        if (!style || typeof style !== "object")
            return ""
        switch (style.Kind) {
        case "concise":
            return "Trả lời ngắn gọn, đúng trọng tâm."
        case "detailed":
            return "Trả lời chi tiết, rõ ràng, có cấu trúc."
        case "professional":
            return "Trả lời chuyên nghiệp, lịch sự, mạch lạc."
        case "developer":
            return "Trả lời kỹ thuật, chính xác, ưu tiên code."
        case "custom":
            return String(style.Prompt || "")
        default:
            return ""
        }
    }

    function normalizeReplyStyle(obj) {
        if (!obj || typeof obj !== "object" || Array.isArray(obj))
            return null
        for (const k of Object.keys(obj)) {
            if (k !== "Kind" && k !== "Prompt")
                return null
        }
        if (typeof obj.Kind !== "string")
            return null
        const kinds = ["default", "concise", "detailed", "professional", "developer", "custom"]
        if (kinds.indexOf(obj.Kind) === -1)
            return null
        if (obj.Kind !== "custom") {
            if (Object.prototype.hasOwnProperty.call(obj, "Prompt"))
                return null
            return { Kind: obj.Kind }
        }
        if (!Object.prototype.hasOwnProperty.call(obj, "Prompt") || !validQuickActionPrompt(obj.Prompt))
            return null
        return { Kind: "custom", Prompt: obj.Prompt }
    }

    function composedPromptBytes(stylePrompt, qa, text) {
        const s = String(stylePrompt || "")
        let q = String(qa || "")
        const t = String(text || "")
        if (q === s)
            q = ""
        let total = 0
        for (const part of [s, q, t]) {
            if (!part)
                continue
            if (total > 0)
                total += 2
            total += utf8Bytes(part)
        }
        return total
    }

    function normalizeTemplates(list) {
        if (!Array.isArray(list) || list.length > 12)
            return null
        const out = []
        const seen = Object.create(null)
        for (let i = 0; i < list.length; ++i) {
            const it = list[i]
            if (!it || typeof it !== "object" || Array.isArray(it))
                return null
            for (const k of Object.keys(it)) {
                if (k !== "Name" && k !== "Prompt")
                    return null
            }
            if (typeof it.Name !== "string" || typeof it.Prompt !== "string")
                return null
            for (const ch of it.Name) {
                const cp = ch.codePointAt(0)
                if (isControlCp(cp) || cp === 0x2028 || cp === 0x2029)
                    return null
            }
            const name = it.Name.trim()
            if (name.length === 0 || runeCount(name) > 48 || seen[name])
                return null
            if (!validQuickActionPrompt(it.Prompt))
                return null
            seen[name] = true
            out.push({ Name: name, Prompt: it.Prompt })
        }
        return out
    }

    function cloneList(list) {
        return (list || []).map(x => Object.assign({}, x))
    }

    function makeItem(id, kind, name, warn) {
        return { ID: id, Kind: kind || "text", Name: name || "file.txt", Bytes: 128, Warn: warn || "", Thumb: "" }
    }

    function resetBroker() {
        cancelTimers()
        sent = []
        held = []
        hold = false
        holdWhen = null
        delayWhen = null
        override = null
        desktopMode = true
        canQueueServer = true
        canEditServer = true
        canRecordServer = false
        shareAccepted = true
        cliInstalled = ""
        cliLatest = ""
        brokerState = "ready"
        viewNo = 1
        chatId = "a".repeat(32)
        otherChatId = "b".repeat(32)
        nextNewChatId = "c".repeat(32)
        liveChatId = ""
        chatAccess = "open"
        runId = "1".repeat(32)
        models = [
            { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
            { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }
        ]
        efforts = [
            { Value: "low", Name: "Low", Current: false },
            { Value: "medium", Name: "Medium", Current: true },
            { Value: "high", Name: "High", Current: false }
        ]
        blocks = [
            { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu đầu", Message: 2, Editable: true },
            { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời đầu", Message: 3, Status: "done" }
        ]
        staged = []
        editing = null
        turnStatus = null
        queueMsgs = []
        queueChat = ""
        queueView = 0
        queueHeld = false
        queueDirty = false
        quickTemplates = []
        quickSaveFail = false
        replyStyles = ({})
        styleGetFail = false
        styleSetFail = false
        acceptedTurns = []
        acceptedQueues = []
        nextMsgId = 10
        nextBlockId = 10
    }

    function queueHere() {
        return queueChat === chatId && (queueChat !== "" || queueView === viewNo)
    }

    function queueRows() {
        return queueMsgs.map(m => {
            const r = { Token: m.token }
            if (m.items.length > 0) {
                r.Files = m.items.length
                r.Names = m.items.map(it => it.Name)
            }
            if (m.text)
                r.Text = m.text
            return r
        })
    }

    function viewPayload(extra) {
        const v = {
            State: brokerState,
            Used: 0,
            Model: models.length > 0 ? models[0].Value : "",
            Models: cloneList(models),
            Efforts: cloneList(efforts),
            View: viewNo,
            Chat: chatId,
            Access: chatAccess,
            Rev: 1,
            Run: runId,
            Lazy: desktopMode,
            Unlimited: desktopMode,
            Desktop: desktopMode,
            ShareAccepted: shareAccepted,
            CanRecord: canRecordServer,
            Items: cloneList(staged)
        }
        if (canQueueServer)
            v.CanQueue = true
        if (cliInstalled)
            v.CLIInstalled = cliInstalled
        if (cliLatest)
            v.CLILatest = cliLatest
        if (liveChatId)
            v.Live = liveChatId
        if (queueHeld && queueMsgs.length > 0 && queueHere())
            v.QueueHeld = true
        if (editing)
            v.Editing = { Message: editing.Message, Files: Boolean(editing.Files) }
        if (turnStatus)
            v.Turn = Object.assign({}, turnStatus)
        return Object.assign(v, extra || {})
    }

    function handleRequest(req) {
        if (override) {
            const custom = override(req)
            if (custom !== undefined)
                return custom
        }
        if (req === "quick-list") {
            if (!desktopMode)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            return { value: JSON.stringify({ Templates: cloneList(quickTemplates) }) }
        }
        if (req.indexOf("quick-save:") === 0) {
            if (!desktopMode || quickSaveFail)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            let body = null
            try {
                body = JSON.parse(req.slice("quick-save:".length))
            } catch (e) {
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            }
            if (!body || typeof body !== "object" || Array.isArray(body)
                    || Object.keys(body).length !== 1 || !Array.isArray(body.Templates))
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const norm = normalizeTemplates(body.Templates)
            if (!norm)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            quickTemplates = norm
            return { value: JSON.stringify({ Templates: cloneList(quickTemplates) }) }
        }
        if (req.indexOf("style-get:") === 0) {
            if (!desktopMode || styleGetFail || brokerState === "disconnected" || brokerState === "closed")
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            let body = null
            try {
                body = JSON.parse(req.slice("style-get:".length))
            } catch (e) {
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            }
            if (!body || typeof body !== "object" || Array.isArray(body)
                    || Object.keys(body).length !== 1 || typeof body.Chat !== "string"
                    || !validChatId(body.Chat) || body.Chat !== chatId)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const stored = replyStyles[body.Chat]
            const styleObj = stored ? Object.assign({}, stored) : { Kind: "default" }
            return { value: JSON.stringify({ Chat: body.Chat, Style: styleObj }) }
        }
        if (req.indexOf("style-set:") === 0) {
            if (!desktopMode || styleSetFail || brokerState === "disconnected" || brokerState === "closed")
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            let body = null
            try {
                body = JSON.parse(req.slice("style-set:".length))
            } catch (e) {
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            }
            if (!body || typeof body !== "object" || Array.isArray(body)
                    || Object.keys(body).length !== 2 || typeof body.Chat !== "string"
                    || !validChatId(body.Chat) || body.Chat !== chatId
                    || !Object.prototype.hasOwnProperty.call(body, "Style"))
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const norm = normalizeReplyStyle(body.Style)
            if (!norm)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            if (norm.Kind === "default")
                delete replyStyles[body.Chat]
            else
                replyStyles[body.Chat] = Object.assign({}, norm)
            return { value: JSON.stringify({ Chat: body.Chat, Style: norm }) }
        }
        if (req === "cancel") {
            brokerState = "ready"
            liveChatId = ""
            turnStatus = null
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("poll:") === 0) {
            const asksEdit = req.indexOf("poll:edit:") === 0
            const raw = asksEdit ? req.slice(10) : req.slice(5)
            const parts = raw.split(":")
            const reqView = parts.length === 3 ? Number(parts[0]) : -1
            const from = reqView >= 0 && reqView !== viewNo ? 0 : Number(parts[parts.length - 2])
            const outBlocks = blocks.slice(from).map(b => Object.assign({}, b))
            const extra = { Next: blocks.length + ":0", More: false, Blocks: outBlocks }
            if (asksEdit)
                extra.CanEdit = canEditServer && chatAccess === "open" && chatId.length > 0
            if (queueHere() && (queueDirty || (queueMsgs.length > 0 && from === 0))) {
                extra.Queue = queueRows()
                queueDirty = false
            }
            return { value: JSON.stringify(viewPayload(extra)) }
        }
        if (req === "share-accept") {
            shareAccepted = true
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("edit:") === 0) {
            const body = JSON.parse(req.slice(5))
            const blk = blocks.find(b => b.Role === "user" && b.Message === body.Message)
            if (!canEditServer || body.Chat !== chatId || !blk)
                return { error: "com.macosglass.IslandAI1.Error.InvalidEdit" }
            editing = { Message: body.Message, Files: false }
            const v = viewPayload()
            v.Editing = { Message: editing.Message, Text: blk.Text, Files: false }
            return { value: JSON.stringify(v) }
        }
        if (req === "edit-end") {
            editing = null
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("turn:") === 0) {
            const body = JSON.parse(req.slice(5))
            const qa = body.QuickAction !== undefined ? String(body.QuickAction) : ""
            const text = body.Text !== undefined ? String(body.Text) : ""
            const reqItems = Array.isArray(body.Items) ? body.Items : []
            const hasStyle = Object.prototype.hasOwnProperty.call(body, "ReplyStyle")
            let normStyle = null
            if (brokerState !== "ready" && brokerState !== "idle")
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (hasStyle) {
                if (!desktopMode)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
                normStyle = normalizeReplyStyle(body.ReplyStyle)
                if (!normStyle)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            }
            const stylePrompt = normStyle ? resolveReplyStyle(normStyle) : ""
            if (qa.length > 0 && (!desktopMode || !validQuickActionPrompt(qa)))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (composedPromptBytes(stylePrompt, qa, text) > 4096)
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (reqItems.length === 0 && (text.trim().length === 0 || utf8Bytes(text) > 4096))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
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
            const wasNew = chatId === ""
            if (wasNew && nextNewChatId)
                chatId = nextNewChatId
            if (wasNew && chatId !== "" && !(body.Edits > 0) && normStyle && normStyle.Kind !== "default")
                replyStyles[chatId] = Object.assign({}, normStyle)
            editing = null
            const msgNo = nextMsgId++
            let shownText = text
            for (const it of staged)
                shownText += (shownText ? "\n" : "") + "📎 " + it.Name
            blocks = blocks.concat([{
                ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text",
                Text: shownText, Message: msgNo, Editable: text.length > 0
            }])
            acceptedTurns = acceptedTurns.concat([Object.assign({}, body, { Chat: chatId })])
            staged = []
            brokerState = "streaming"
            liveChatId = chatId
            turnStatus = { Token: body.Token, State: "sent" }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("queue:") === 0) {
            const body = JSON.parse(req.slice(6))
            const qa = body.QuickAction !== undefined ? String(body.QuickAction) : ""
            const text = body.Text !== undefined ? String(body.Text) : ""
            const reqItems = Array.isArray(body.Items) ? body.Items : []
            const hasStyle = Object.prototype.hasOwnProperty.call(body, "ReplyStyle")
            let normStyle = null
            if (!canQueueServer)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            if (hasStyle) {
                if (!desktopMode)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
                normStyle = normalizeReplyStyle(body.ReplyStyle)
                if (!normStyle)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            }
            const stylePrompt = normStyle ? resolveReplyStyle(normStyle) : ""
            if (qa.length > 0 && (!desktopMode || !validQuickActionPrompt(qa)))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (composedPromptBytes(stylePrompt, qa, text) > 4096)
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (reqItems.length === 0 && (text.trim().length === 0 || utf8Bytes(text) > 4096))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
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
            if (queueMsgs.length >= 5)
                return { error: "com.macosglass.IslandAI1.Error.QueueFull" }
            if (!body.After || (turnStatus && body.After !== turnStatus.Token))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            if (queueMsgs.length === 0) {
                queueChat = chatId
                queueView = viewNo
            }
            const takenItems = cloneList(staged)
            staged = []
            queueMsgs = queueMsgs.concat([{ token: body.Token, text: text, qa: qa, items: takenItems }])
            acceptedQueues = acceptedQueues.concat([Object.assign({}, body)])
            queueDirty = false
            return { value: JSON.stringify(viewPayload({ Queue: queueRows() })) }
        }
        if (req.indexOf("chat-open:") === 0) {
            const target = req.slice("chat-open:".length)
            if (target !== chatId) {
                chatId = target
                staged = []
                viewNo += 1
                brokerState = "ready"
                liveChatId = ""
                turnStatus = null
                blocks = [
                    { ID: nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: "Tin " + target.slice(0, 4), Message: nextMsgId++, Editable: true }
                ]
            }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "chat-new") {
            chatId = ""
            staged = []
            viewNo += 1
            brokerState = "ready"
            liveChatId = ""
            turnStatus = null
            blocks = []
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("chat-delete:") === 0) {
            const body = JSON.parse(req.slice("chat-delete:".length))
            const ids = body.IDs || []
            for (const id of ids)
                delete replyStyles[id]
            if (ids.indexOf(chatId) !== -1) {
                chatId = ""
                staged = []
                blocks = []
                viewNo += 1
            }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req.indexOf("chat-delete-all") === 0) {
            replyStyles = ({})
            chatId = ""
            staged = []
            blocks = []
            viewNo += 1
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "logout") {
            staged = []
            queueMsgs = []
            queueHeld = false
            chatId = ""
            blocks = []
            viewNo += 1
            brokerState = desktopMode ? "disconnected" : "closed"
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "connect") {
            brokerState = "ready"
            viewNo += 1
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
            // Snapshot style-get at arrival so lagging replies deliver what was read before later switches/saves.
            const snapGet = (!scene.override && req.indexOf("style-get:") === 0)
                ? scene.handleRequest(req) : undefined
            const deliver = () => {
                const res = (snapGet !== undefined && !scene.override)
                    ? snapGet : scene.handleRequest(req)
                if (res && res.error) {
                    const call = replyObj.createObject(scene, { isError: true, error: { name: res.error } })
                    reject(call)
                    return
                }
                const call = replyObj.createObject(scene, { value: res.value })
                resolve(call)
            }
            if (scene.hold || (scene.holdWhen && scene.holdWhen(req))) {
                scene.held.push(deliver)
            } else {
                const ms = scene.delayWhen ? Number(scene.delayWhen(req) || 0) : 0
                if (ms > 0) {
                    const t = delayTimerObj.createObject(scene, { interval: ms, callback: deliver })
                    scene.activeTimers.push(t)
                    t.start()
                } else {
                    Qt.callLater(deliver)
                }
            }
        }
    })

    TestCase {
        id: tc
        name: "QuickAction"
        when: windowShown

        readonly property var expectedPresets: [
            "Dịch", "Tóm tắt", "Viết lại", "Sửa chính tả", "Giải thích mã", "Phân tích ảnh"
        ]
        readonly property var expectedReplyStyleLabels: [
            "Mặc định", "Ngắn gọn", "Chi tiết", "Chuyên nghiệp", "Lập trình viên", "Tùy chỉnh"
        ]

        function init() {
            AiDraft.clear()
            scene.resetBroker()
            tab.width = 560
            tab.height = 472
            tab.visible = true
            mouseMove(scene, scene.width - 2, scene.height - 2)
        }

        function cleanup() {
            scene.hold = false
            scene.holdWhen = null
            scene.delayWhen = null
            scene.override = null
            scene.held = []
            scene.cancelTimers()
            tab.source = ""
            tab.visible = true
            wait(0)
            AiDraft.clear()
        }

        function waitLayout(chat) {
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
            wait(20)
        }

        function loadTab(width = 560, height = 472, dark = false) {
            tab.width = width
            tab.height = height
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus, availableHeight: height })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            const chat = tab.item
            chat.availableHeight = height
            chat.palette.window = dark ? "#161a22" : "#f5f7fa"
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
            waitLayout(chat)
            return chat
        }

        function childLists(node) {
            if (!node || typeof node !== "object")
                return []
            return [
                ("contentItem" in node && node.contentItem) ? [node.contentItem] : null,
                ("contentData" in node) ? node.contentData : null,
                ("data" in node) ? node.data : null,
                ("children" in node) ? node.children : null
            ]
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
            for (const list of childLists(node)) {
                for (let i = 0; list && i < list.length; ++i)
                    findAll(list[i], name, visibleOnly, out, seen)
            }
            return out
        }

        function find(node, name, visibleOnly = true) {
            const hits = findAll(node, name, visibleOnly)
            if (hits.length > 0)
                return hits[0]
            if (T.Overlay.overlay && node !== T.Overlay.overlay) {
                const over = findAll(T.Overlay.overlay, name, visibleOnly)
                if (over.length > 0)
                    return over[0]
            }
            return null
        }

        function composerOf(chat) {
            const box = find(chat, "aiComposer", false)
            const stack = [box]
            const seen = new Set()
            while (stack.length > 0) {
                const cur = stack.pop()
                if (!cur || seen.has(cur))
                    continue
                seen.add(cur)
                if (cur instanceof TextEdit && !cur.readOnly)
                    return cur
                for (const list of childLists(cur)) {
                    for (let i = 0; list && i < list.length; ++i)
                        stack.push(list[i])
                }
            }
            return null
        }

        function textItemsIn(node, out = null, seen = null) {
            out = out || []
            seen = seen || new Set()
            if (!node || seen.has(node) || node.visible === false)
                return out
            seen.add(node)
            if (node instanceof Text && String(node.text).length > 0)
                out.push(node)
            for (const list of childLists(node)) {
                for (let i = 0; list && i < list.length; ++i)
                    textItemsIn(list[i], out, seen)
            }
            return out
        }

        function textsIn(node) {
            return textItemsIn(node).map(t => String(t.text))
        }

        function rectIn(item, ref) {
            const p = item.mapToItem(ref, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height, r: p.x + item.width, b: p.y + item.height }
        }

        function rectsOverlap(a, b) {
            return a.x < b.r - 0.5 && b.x < a.r - 0.5 && a.y < b.b - 0.5 && b.y < a.b - 0.5
        }

        function verifyNoOverlap(chat, items, tag) {
            const live = items.filter(it => it && it.visible !== false && it.width > 0 && it.height > 0)
            for (let i = 0; i < live.length; ++i) {
                const bi = rectIn(live[i], chat)
                verify(bi.x >= -0.5 && bi.y >= -0.5 && bi.r <= chat.width + 0.5 && bi.b <= chat.height + 0.5,
                    tag + ": out of bounds " + live[i].objectName + " " + JSON.stringify(bi) + " in " + chat.width + "x" + chat.height)
                for (let j = i + 1; j < live.length; ++j) {
                    const bj = rectIn(live[j], chat)
                    verify(!rectsOverlap(bi, bj),
                        tag + ": overlap between " + live[i].objectName + " " + JSON.stringify(bi)
                        + " and " + live[j].objectName + " " + JSON.stringify(bj))
                }
            }
        }

        function verifyPopupInside(chat, popup, tag) {
            const face = popup.background || popup.contentItem || popup
            waitForRendering(face)
            const r = rectIn(face, chat)
            verify(r.x >= -0.5 && r.y >= -0.5 && r.r <= chat.width + 0.5 && r.b <= chat.height + 0.5,
                tag + ": popup outside panel " + JSON.stringify(r) + " in " + chat.width + "x" + chat.height)
        }

        function requests(prefix) {
            return scene.sent.filter(r => r === prefix || r.indexOf(prefix) === 0)
        }

        function parsedTurns() {
            return requests("turn:").map(r => JSON.parse(r.slice(5)))
        }

        function parsedQueues() {
            return requests("queue:").map(r => JSON.parse(r.slice(6)))
        }

        function isPinChecked(pinBtn) {
            if (!pinBtn)
                return false
            return pinBtn.checked === true || (pinBtn.Accessible && pinBtn.Accessible.checked === true)
        }

        function pressBtn(chat, item, popups) {
            const p = item.mapToItem(chat, item.width / 2, item.height / 2)
            const covered = (popups || []).some(pop => {
                if (!pop || !pop.visible)
                    return false
                const face = pop.background || pop.contentItem || pop
                const at = face.mapToItem(chat, 0, 0)
                return p.x >= at.x && p.x <= at.x + face.width
                    && p.y >= at.y && p.y <= at.y + face.height
            })
            if (!covered) {
                mouseClick(item)
            } else {
                item.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Space)
            }
        }

        function clickOutsidePopup(chat, popup) {
            const face = popup.background || popup.contentItem || popup
            const at = face.mapToItem(chat, 0, 0)
            const hit = (x, y) => x >= at.x - 1 && x <= at.x + face.width + 1
                && y >= at.y - 1 && y <= at.y + face.height + 1
            const transcript = find(chat, "transcript", true)
            if (transcript) {
                for (const pt of [[8, 8], [transcript.width - 8, 8], [8, transcript.height / 2], [transcript.width - 8, transcript.height / 2]]) {
                    const p = transcript.mapToItem(chat, pt[0], pt[1])
                    if (!hit(p.x, p.y)) {
                        mouseClick(transcript, pt[0], pt[1])
                        return
                    }
                }
            }
            const header = find(chat, "aiHeader", true)
            verify(header !== null, "fallback outside target aiHeader must exist")
            mouseClick(header, 4, 4)
        }

        function clickShareConfirm(chat) {
            tryVerify(() => find(chat, "aiShareConfirm", true) !== null, 2000, "aiShareConfirm must be visible")
            const btn = find(chat, "aiShareConfirm", true)
            if (btn.guarded !== undefined)
                tryCompare(btn, "guarded", false, 1500)
            mouseClick(btn)
        }

        function openQuickMenu(chat, byKey = false) {
            const btn = find(chat, "aiQuickActionBtn", true)
            verify(btn !== null && btn.visible, "desktop chat must show aiQuickActionBtn")
            const menu = find(chat, "aiQuickActionMenu", false)
            verify(menu !== null, "desktop chat must provide aiQuickActionMenu")
            if (byKey) {
                btn.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Space)
            } else {
                mouseClick(btn)
            }
            tryCompare(menu, "opened", true, 1000, "aiQuickActionMenu must open")
            waitLayout(chat)
            return menu
        }

        function findMenuRow(menu, rowObjectName, label) {
            const rows = findAll(menu.contentItem || menu, rowObjectName, true)
            for (const row of rows) {
                const labels = textItemsIn(row).filter(t => String(t.text).trim() === label)
                if (labels.length > 0)
                    return { row: row, labelItem: labels[0] }
            }
            return null
        }

        function pickQuickRow(chat, rowObjectName, label) {
            const menu = openQuickMenu(chat, false)
            tryVerify(() => findMenuRow(menu, rowObjectName, label) !== null, 1500,
                rowObjectName + " '" + label + "' must appear in aiQuickActionMenu")
            const hit = findMenuRow(menu, rowObjectName, label)
            if (typeof menu.reveal === "function")
                menu.reveal(hit.row)
            waitLayout(chat)
            mouseClick(hit.labelItem)
            tryCompare(menu, "opened", false, 1000, "selecting '" + label + "' must close aiQuickActionMenu")
            waitLayout(chat)
        }

        function pickPreset(chat, label) {
            pickQuickRow(chat, "aiQuickActionPresetRow", label)
        }

        function pickCustom(chat, label) {
            pickQuickRow(chat, "aiQuickActionCustomRow", label)
        }

        function returnToReady(chat) {
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            waitLayout(chat)
            waitSwapGuard(chat)
        }

        function clearQueueAndReady(chat) {
            scene.queueMsgs = []
            scene.queueDirty = true
            returnToReady(chat)
        }

        function waitSwapGuard(chat) {
            const g = find(chat, "aiSwapGuard", false)
            if (g && g.enabled)
                tryCompare(g, "enabled", false, 1500)
        }

        function typeAscii(item, str) {
            item.forceActiveFocus()
            for (let i = 0; i < str.length; ++i)
                keyClick(str.charAt(i))
        }

        function setInputValue(input, text, menu = null) {
            verify(input !== null && input.visible, "input must be visible")
            if (menu && typeof menu.reveal === "function")
                menu.reveal(input)
            mouseClick(input)
            input.forceActiveFocus()
            input.text = text
            if (input.cursorPosition !== undefined)
                input.cursorPosition = text.length
        }

        function visibleErrorText(chat) {
            const parts = []
            if (chat.note)
                parts.push(String(chat.note))
            if (Array.isArray(chat.dockNoticeLines) && chat.dockNoticeLines.length > 0)
                parts.push(chat.dockNoticeLines.join(" "))
            const notice = find(chat, "aiDockNotice", true)
            if (notice)
                parts.push(textsIn(notice).join(" "))
            return parts.join(" ")
        }

        function parsedStyleGets() {
            return requests("style-get:").map(r => JSON.parse(r.slice("style-get:".length)))
        }

        function parsedStyleSets() {
            return requests("style-set:").map(r => JSON.parse(r.slice("style-set:".length)))
        }

        function isChoiceChecked(row) {
            if (!row)
                return false
            return row.checked === true || (row.Accessible && row.Accessible.checked === true)
        }

        function isRowMarked(row) {
            return Boolean(row && (row.highlighted === true || row.activeFocus === true))
        }

        function openSettingsMenu(chat, byKey = false) {
            const gear = find(chat, "aiHeaderSettings", true)
            const menu = find(chat, "aiSettingsMenu", false)
            verify(gear !== null && gear.visible, "aiHeaderSettings must be visible")
            verify(menu !== null, "aiSettingsMenu must exist")
            if (byKey) {
                gear.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Down)
            } else {
                mouseClick(gear)
            }
            tryCompare(menu, "opened", true, 1000, "aiSettingsMenu must open")
            waitLayout(chat)
            return { gear: gear, menu: menu }
        }

        function openReplyStylePopup(chat, byKey = false) {
            const s = openSettingsMenu(chat, byKey)
            const item = find(s.menu.contentItem, "aiReplyStyleMenuItem", true)
            verify(item !== null && item.visible && item.enabled,
                "desktop aiSettingsMenu must show enabled aiReplyStyleMenuItem")
            verify(String(item.text || "").indexOf("Phong cách trả lời") !== -1,
                "aiReplyStyleMenuItem must label 'Phong cách trả lời', got: " + item.text)
            if (byKey) {
                for (let i = 0; i < (s.menu.entries ? s.menu.entries.length : 10) + 2 && !item.highlighted; ++i)
                    keyClick(Qt.Key_Down)
                compare(item.highlighted, true, "Down must reach aiReplyStyleMenuItem")
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(item)
            }
            tryCompare(s.menu, "visible", false, 1000, "activating aiReplyStyleMenuItem must close aiSettingsMenu")
            const popup = find(chat, "aiReplyStylePopup", false)
            verify(popup !== null, "desktop chat must provide aiReplyStylePopup")
            tryCompare(popup, "opened", true, 1000, "aiReplyStylePopup must open")
            waitLayout(chat)
            return { gear: s.gear, settingsMenu: s.menu, popup: popup }
        }

        function visibleStyleErrorText(chat, popup) {
            const parts = []
            const base = visibleErrorText(chat)
            if (base)
                parts.push(base)
            if (popup && popup.visible) {
                const ignore = new Set(expectedReplyStyleLabels.concat(["Phong cách trả lời", "Lưu", "Hủy", "Đóng"]))
                for (const t of textsIn(popup.contentItem || popup)) {
                    const s = t.trim()
                    if (s.length > 0 && !ignore.has(s))
                        parts.push(s)
                }
            }
            return parts.join(" ")
        }

        function pickReplyStylePreset(chat, label, expectSave = true, byKey = false) {
            const beforeSets = requests("style-set:").length
            const r = openReplyStylePopup(chat, byKey)
            tryVerify(() => findMenuRow(r.popup, "aiReplyStyleRow", label) !== null, 1500,
                "aiReplyStyleRow '" + label + "' must appear in aiReplyStylePopup")
            const hit = findMenuRow(r.popup, "aiReplyStyleRow", label)
            if (typeof r.popup.reveal === "function")
                r.popup.reveal(hit.row)
            waitLayout(chat)
            if (byKey) {
                for (let i = 0; i < 10 && !isRowMarked(hit.row); ++i)
                    keyClick(Qt.Key_Down)
                verify(isRowMarked(hit.row), "keyboard navigation must reach aiReplyStyleRow '" + label + "'")
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(hit.labelItem)
            }
            if (expectSave) {
                tryVerify(() => requests("style-set:").length === beforeSets + 1
                    && scene.activeTimers.length === 0 && !chat.pending, 2500,
                    "selecting '" + label + "' on existing chat must finish style-set:")
            } else {
                waitLayout(chat)
            }
            waitLayout(chat)
            if (r.popup.opened) {
                r.popup.close()
                tryCompare(r.popup, "visible", false, 500)
            }
            return r.popup
        }

        function saveCustomReplyStyle(chat, prompt, expectSave = true) {
            const beforeSets = requests("style-set:").length
            const r = openReplyStylePopup(chat, false)
            if (find(r.popup, "aiReplyStylePromptInput", true) === null) {
                const hit = findMenuRow(r.popup, "aiReplyStyleRow", "Tùy chỉnh")
                verify(hit !== null, "aiReplyStyleRow 'Tùy chỉnh' must appear in aiReplyStylePopup")
                if (typeof r.popup.reveal === "function")
                    r.popup.reveal(hit.row)
                mouseClick(hit.labelItem)
                tryVerify(() => find(r.popup, "aiReplyStylePromptInput", true) !== null, 1000,
                    "selecting 'Tùy chỉnh' must show aiReplyStylePromptInput")
            }
            const input = find(r.popup, "aiReplyStylePromptInput", true)
            compare(input.textFormat, TextEdit.PlainText, "aiReplyStylePromptInput must use PlainText")
            setInputValue(input, prompt, r.popup)
            const saveBtn = find(r.popup, "aiReplyStyleSave", true)
            verify(saveBtn !== null && saveBtn.visible && saveBtn.enabled, "aiReplyStyleSave must be enabled")
            mouseClick(saveBtn)
            if (expectSave) {
                tryVerify(() => requests("style-set:").length === beforeSets + 1
                    && scene.activeTimers.length === 0 && !chat.pending, 2500,
                    "saving custom reply style on existing chat must finish style-set:")
            } else {
                waitLayout(chat)
            }
            waitLayout(chat)
            if (r.popup.opened) {
                r.popup.close()
                tryCompare(r.popup, "visible", false, 500)
            }
            return r.popup
        }

        function findStripAction(chat, label) {
            const strip = find(chat, "aiEditStrip", true)
            if (!strip)
                return null
            const actions = findAll(strip, "aiStripAction", true)
            for (const a of actions) {
                if (String(a.text) === label)
                    return a
            }
            return null
        }

        // 1. Desktop-only scope, accessible "Tác vụ" bolt button adjacent to effort,
        // compact icon-only mode at 360px, full mode at 560px, and zero footer overlap.
        function test_desktop_only_footer_compact_and_layout() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // Non-desktop (trial): quick actions stay hidden and never call quick-list.
            scene.desktopMode = false
            let chat = loadTab(560, 472, false)
            compare(chat.desktop, false)
            compare(find(chat, "aiQuickActionBtn", true), null, "non-desktop must hide aiQuickActionBtn")
            compare(find(chat, "aiQuickActionChip", true), null, "non-desktop must hide aiQuickActionChip")
            compare(requests("quick-list").length, 0, "non-desktop must never call quick-list")
            compare(requests("quick-save:").length, 0, "non-desktop must never call quick-save:")
            tab.source = ""
            wait(0)
            AiDraft.clear()

            // Desktop wide (560x472) with effort + mic: full "Tác vụ" label + bolt AiGlyph, adjacent to effort.
            scene.resetBroker()
            scene.desktopMode = true
            scene.canRecordServer = true
            chat = loadTab(560, 472, false)
            const attachBtn = find(chat, "aiAttach", true)
            const modelChip = find(chat, "aiModelChip", true)
            const effortChip = find(chat, "aiEffortChip", true)
            const quickBtn = find(chat, "aiQuickActionBtn", true)
            const micBtn = find(chat, "aiMic", true)
            const sendBtn = find(chat, "aiSend", true)
            verify(attachBtn && modelChip && effortChip && quickBtn && micBtn && sendBtn,
                "560px desktop footer must show attach, model, effort, aiQuickActionBtn, mic, send")
            verify(quickBtn.enabled && quickBtn.activeFocusOnTab, "aiQuickActionBtn must be focusable via Tab")
            verify(String(quickBtn.Accessible.name || "").indexOf("Tác vụ") !== -1,
                "aiQuickActionBtn must have accessible name containing 'Tác vụ', got: " + quickBtn.Accessible.name)
            const bolt = find(quickBtn, "aiQuickActionIcon", true)
            verify(bolt !== null && bolt.width > 0 && bolt.height > 0, "aiQuickActionBtn must show bolt aiQuickActionIcon")
            const boltPath = bolt.paths && bolt.paths[bolt.name]
            verify(typeof boltPath === "string" && boltPath.length > 0 && !/[mlhvcsqtaz]/.test(boltPath),
                "aiQuickActionIcon must use an absolute AiGlyph SVG path")
            const wideTexts = textItemsIn(quickBtn)
            verify(wideTexts.some(t => String(t.text).trim() === "Tác vụ" && !t.truncated),
                "560px wide mode must render untruncated 'Tác vụ' label")

            const rEff = rectIn(effortChip, chat)
            const rQuick = rectIn(quickBtn, chat)
            const rMic = rectIn(micBtn, chat)
            verify(rEff.r <= rQuick.x + 0.5 && rQuick.r <= rMic.x + 0.5,
                "aiQuickActionBtn must sit adjacent to aiEffortChip and left of aiMic/aiSend")
            verifyNoOverlap(chat, [attachBtn, modelChip, effortChip, quickBtn, micBtn, sendBtn], "desktop-560-idle")

            // Narrow desktop (360x350, dark, mic visible): icon-only compact mode, zero overlap.
            tab.source = ""
            wait(0)
            chat = loadTab(360, 350, true)
            const nAttach = find(chat, "aiAttach", true)
            const nModel = find(chat, "aiModelChip", true)
            const nEffort = find(chat, "aiEffortChip", true)
            const nQuick = find(chat, "aiQuickActionBtn", true)
            const nMic = find(chat, "aiMic", true)
            const nSend = find(chat, "aiSend", true)
            verify(nAttach && nModel && nEffort && nQuick && nMic && nSend,
                "360px narrow desktop footer must keep all controls visible")
            compare(textItemsIn(nQuick).length, 0, "360px narrow aiQuickActionBtn must collapse to icon-only compact mode")
            verify(find(nQuick, "aiQuickActionIcon", true) !== null, "compact aiQuickActionBtn must keep bolt icon")
            verify(String(nQuick.Accessible.name || "").indexOf("Tác vụ") !== -1,
                "compact aiQuickActionBtn must retain accessible 'Tác vụ' name")
            verifyNoOverlap(chat, [nAttach, nModel, nEffort, nQuick, nMic, nSend], "desktop-360-mic")

            // Narrow 360px while streaming with composer text (aiStopBeside + aiSend visible) + selected chip.
            pickPreset(chat, "Dịch")
            scene.brokerState = "streaming"
            scene.liveChatId = scene.chatId
            scene.turnStatus = { Token: "stream1", State: "sent" }
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 2000)
            const composer = composerOf(chat)
            composer.text = "Tin đang gõ"
            waitLayout(chat)
            const stopBeside = find(chat, "aiStopBeside", true)
            const chip = find(chat, "aiQuickActionChip", true)
            verify(stopBeside !== null && chip !== null, "360px streaming must keep aiStopBeside and aiQuickActionChip visible")
            verifyNoOverlap(chat, [nAttach, nModel, nEffort, nQuick, stopBeside, nSend], "desktop-360-streaming-stopBeside")
            verify(!rectsOverlap(rectIn(chip, chat), rectIn(composer, chat)),
                "aiQuickActionChip must not overlap composer text input")

            // Desktop with <2 efforts (aiEffortChip hidden): aiQuickActionBtn stays visible next to model chip.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.efforts = [{ Value: "medium", Name: "Medium", Current: true }]
            chat.pollNow()
            tryVerify(() => !chat.pending && find(chat, "aiEffortChip", true) === null, 2000)
            waitLayout(chat)
            const qNoEff = find(chat, "aiQuickActionBtn", true)
            verify(qNoEff !== null && qNoEff.visible, "aiQuickActionBtn must stay visible when aiEffortChip is hidden")
            verifyNoOverlap(chat, [find(chat, "aiAttach", true), find(chat, "aiModelChip", true), qNoEff, find(chat, "aiMic", true), find(chat, "aiSend", true)],
                "desktop-360-no-effort")
        }

        // 2. Exclusive popup vs model/effort/attach menus, Escape focus return, bounds at 360px & 560px,
        // and clean close on share notice / destroy.
        function test_exclusive_menu_keyboard_and_bounds() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            for (const size of [{ w: 560, h: 472 }, { w: 360, h: 350 }]) {
                tab.source = ""
                wait(0)
                const chat = loadTab(size.w, size.h, false)
                const quickBtn = find(chat, "aiQuickActionBtn", true)
                const quickMenu = openQuickMenu(chat, false)
                compare(chat.anyPopupOpen, true, "chat.anyPopupOpen must be true while aiQuickActionMenu is open")
                verifyPopupInside(chat, quickMenu, "quickMenu-" + size.w)

                // Second click on button closes menu cleanly.
                mouseClick(quickBtn)
                tryCompare(quickMenu, "opened", false, 500)
                compare(chat.anyPopupOpen, false)

                // Exclusive vs modelMenu and effortMenu (both directions).
                const modelChip = find(chat, "aiModelChip", true)
                const modelMenu = find(chat, "aiModelMenu", false)
                const effortChip = find(chat, "aiEffortChip", true)
                const effortMenu = find(chat, "aiEffortMenu", false)
                const attachBtn = find(chat, "aiAttach", true)
                const attachMenu = find(chat, "aiAttachMenu", false)
                verify(modelChip && modelMenu && effortChip && effortMenu && attachBtn && attachMenu)

                const allPopups = [quickMenu, modelMenu, effortMenu, attachMenu]
                for (const other of [
                    { name: "model", btn: modelChip, menu: modelMenu },
                    { name: "effort", btn: effortChip, menu: effortMenu },
                    { name: "attach", btn: attachBtn, menu: attachMenu }
                ]) {
                    pressBtn(chat, other.btn, allPopups)
                    tryCompare(other.menu, "opened", true, 1000, other.name + " opens")
                    pressBtn(chat, quickBtn, allPopups)
                    tryCompare(quickMenu, "opened", true, 1000, "quick opens over " + other.name)
                    tryCompare(other.menu, "visible", false, 500, "opening quick must close " + other.name)

                    pressBtn(chat, other.btn, allPopups)
                    tryCompare(other.menu, "opened", true, 1000, other.name + " reopens")
                    tryCompare(quickMenu, "visible", false, 500, "opening " + other.name + " must close quick")
                    other.menu.close()
                    tryCompare(other.menu, "visible", false, 500)
                }

                // Outside click closes menu cleanly.
                openQuickMenu(chat, false)
                clickOutsidePopup(chat, quickMenu)
                tryCompare(quickMenu, "visible", false, 500, "outside click must close aiQuickActionMenu")

                // Keyboard open + Escape restores focus & visualFocus to aiQuickActionBtn.
                composerOf(chat).forceActiveFocus()
                openQuickMenu(chat, true)
                keyClick(Qt.Key_Escape)
                tryCompare(quickMenu, "visible", false, 500, "Escape must close aiQuickActionMenu")
                tryCompare(quickBtn, "activeFocus", true, 500, "Escape must restore focus to aiQuickActionBtn")
                tryCompare(quickBtn, "visualFocus", true, 500, "keyboard Escape must restore visualFocus ring")
            }

            // Share notice closes open quick menu, and destroy leaves no leaked overlay child.
            const chat = loadTab(560, 472, false)
            const quickMenu = openQuickMenu(chat, false)
            chat.openShareNotice("signout", null)
            tryCompare(quickMenu, "visible", false, 500, "AiShareNotice must close aiQuickActionMenu")
            chat.closeShareNotice(false)
            openQuickMenu(chat, false)
            tab.source = ""
            wait(40)
            if (T.Overlay.overlay)
                compare(T.Overlay.overlay.children.filter(c => c.visible).length, 0, "destroy must not leak open overlay")
        }

        // 3. All 6 presets present, chip above input, never auto-send/auto-attach or mutate
        // composer text/cursor/undo/attachments, sends resolved instruction (not label), file-only allowed, empty blocked.
        function test_six_presets_non_mutating_selection_and_resolved_send() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.staged = [scene.makeItem("img1", "image", "screen.png")]
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)
            verify(composer !== null)
            compare(chat.stagedCount, 1)

            // Verify all 6 presets exist with exact Vietnamese labels.
            const menu = openQuickMenu(chat, false)
            const presetRows = findAll(menu.contentItem || menu, "aiQuickActionPresetRow", true)
            compare(presetRows.length, 6, "aiQuickActionMenu must show exactly 6 preset rows")
            for (const want of expectedPresets) {
                verify(presetRows.some(r => textsIn(r).some(s => s.trim() === want)),
                    "missing preset '" + want + "' in aiQuickActionMenu")
            }
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false, 500)

            // Type real text so native Qt undo stack has an entry, place cursor in the middle.
            typeAscii(composer, "hello world")
            composer.cursorPosition = 5
            compare(composer.text, "hello world")
            compare(composer.canUndo, true, "real typing must populate native undo stack")
            scene.sent = []

            // Pick "Phân tích ảnh": must NOT auto-attach, open file dialog, auto-send, or mutate composer/undo/attachments.
            pickPreset(chat, "Phân tích ảnh")
            compare(requests("turn:").length, 0, "selecting preset must never auto-send")
            compare(requests("queue:").length, 0, "selecting preset must never auto-queue")
            compare(requests("attach:").length, 0, "'Phân tích ảnh' must never auto-attach")
            compare(chat.fileDialogOpen, false, "'Phân tích ảnh' must never auto-open file dialog")
            compare(chat.stagedCount, 1, "staged attachments must stay untouched")
            compare(composer.text, "hello world", "composer text must not mutate on quick-action select")
            compare(composer.cursorPosition, 5, "cursorPosition must not mutate on quick-action select")
            compare(composer.canUndo, true, "native undo stack must not be wiped on quick-action select")

            const chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && chip.visible, "selecting preset must show aiQuickActionChip")
            verify(textsIn(chip).some(t => t.trim() === "Phân tích ảnh"), "chip must show selected preset label")
            const chipBox = rectIn(chip, chat)
            const inputBox = rectIn(composer, chat)
            verify(chipBox.b <= inputBox.y + 1,
                "aiQuickActionChip must appear above composer input: chip=" + JSON.stringify(chipBox) + " input=" + JSON.stringify(inputBox))

            // Switch to "Dịch", then verify Ctrl+Z still undoes our earlier typing cleanly.
            pickPreset(chat, "Dịch")
            compare(composer.text, "hello world")
            compare(composer.cursorPosition, 5)
            compare(composer.canUndo, true)
            composer.forceActiveFocus()
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            verify(composer.text !== "hello world", "Ctrl+Z must still undo typed text after selecting quick actions")

            // Retype and send with Enter -> turn: carries resolved QuickAction (not bare "Dịch") separate from Text.
            composer.text = ""
            typeAscii(composer, "Translate this")
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            const t1 = parsedTurns()[0]
            compare(t1.Text, "Translate this", "turn Text must remain original user text")
            verify(typeof t1.QuickAction === "string" && t1.QuickAction.trim().length > 0,
                "turn must include non-empty resolved QuickAction")
            verify(t1.QuickAction !== "Dịch",
                "QuickAction must be a resolved instruction, not the bare label 'Dịch'")
            verify(scene.utf8Bytes(t1.QuickAction) <= 1024, "preset QuickAction must fit <= 1024 UTF-8 bytes")

            // File-only send with "Phân tích ảnh" (empty composer + staged image) is allowed.
            returnToReady(chat)
            scene.staged = [scene.makeItem("img2", "image", "diagram.png")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)
            pickPreset(chat, "Phân tích ảnh")
            compare(composer.text, "")
            scene.sent = []
            const sendBtn = find(chat, "aiSend", true)
            verify(sendBtn.enabled, "file-only send with quick action must be enabled")
            mouseClick(sendBtn)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            const t2 = parsedTurns()[0]
            compare(t2.Text, "", "file-only turn Text must remain empty")
            compare(t2.Items, ["img2"])
            verify(typeof t2.QuickAction === "string" && t2.QuickAction.trim().length > 0 && t2.QuickAction !== "Phân tích ảnh",
                "file-only turn must send resolved QuickAction instruction")

            // Empty composer + no files + preset selected must NOT send an empty turn.
            returnToReady(chat)
            compare(chat.stagedCount, 0)
            pickPreset(chat, "Tóm tắt")
            scene.sent = []
            compare(find(chat, "aiSend", true).enabled, false, "selected quick action without text/files must not enable Send")
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            wait(40)
            compare(requests("turn:").length, 0, "empty composer + quick action must not dispatch turn:")

            // Clicking aiQuickActionRemove removes chip without touching text/cursor/undo, and next send is plain.
            typeAscii(composer, "Plain next")
            composer.cursorPosition = 5
            const removeBtn = find(find(chat, "aiQuickActionChip", true), "aiQuickActionRemove", true)
            verify(removeBtn !== null, "aiQuickActionChip must have aiQuickActionRemove")
            mouseClick(removeBtn)
            tryVerify(() => find(chat, "aiQuickActionChip", true) === null, 500, "removing chip must hide aiQuickActionChip")
            compare(composer.text, "Plain next")
            compare(composer.cursorPosition, 5)
            compare(composer.canUndo, true)
            scene.sent = []
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].QuickAction || "", "", "removed quick action must not be sent")
        }

        // 4. Lifecycle: clear only on ack unless pinned, preserve on refusal/failure,
        // stale ack must not clear a newer selection or a newly pinned action.
        function test_pin_ack_refusal_failure_and_stale_ack_lifecycle() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            // A. Unpinned: stays while in-flight, preserved on refusal and transport failure, clears on ack.
            pickPreset(chat, "Tóm tắt")
            let chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null)
            compare(isPinChecked(find(chip, "aiQuickActionPin", true)), false, "new selection starts unpinned")

            scene.holdWhen = req => req.indexOf("turn:") === 0
            composer.text = "Bản nháp 1"
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.held.length === 1, 1000)
            verify(find(chat, "aiQuickActionChip", true) !== null,
                "unpinned chip must not clear before turn ack")

            // Refusal (InvalidTurn) preserves chip and composer text.
            scene.override = req => req.indexOf("turn:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidTurn" } : undefined
            scene.flushHeld()
            tryVerify(() => !chat.pending && chat.note.length > 0, 1500)
            scene.override = null
            tryVerify(() => !chat.pending, 1000)
            verify(find(chat, "aiQuickActionChip", true) !== null, "refused turn must preserve quick action")
            compare(composer.text, "Bản nháp 1")

            // Transport failure (ServiceUnknown) preserves chip and composer text.
            scene.override = req => req.indexOf("turn:") === 0
                ? { error: "org.freedesktop.DBus.Error.ServiceUnknown" } : undefined
            scene.holdWhen = null
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => !chat.pending && chat.phase === "offline", 1500)
            scene.override = null
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            verify(find(chat, "aiQuickActionChip", true) !== null, "failed turn must preserve quick action")
            compare(composer.text, "Bản nháp 1")

            // Acknowledged success clears unpinned chip.
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && chat.phase === "streaming", 2000)
            verify(find(chat, "aiQuickActionChip", true) === null, "acknowledged turn must clear unpinned chip")
            compare(composer.text, "")

            // Next turn without selection sends no QuickAction.
            returnToReady(chat)
            scene.sent = []
            composer.text = "Không có tác vụ"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].QuickAction || "", "")

            // B. Pinned survives acknowledged sends until unpinned.
            returnToReady(chat)
            pickPreset(chat, "Viết lại")
            chip = find(chat, "aiQuickActionChip", true)
            let pinBtn = find(chip, "aiQuickActionPin", true)
            verify(pinBtn !== null)
            mouseClick(pinBtn)
            tryVerify(() => isPinChecked(pinBtn), 500, "clicking aiQuickActionPin must pin action")

            scene.sent = []
            composer.text = "Đoạn A"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            const pinnedQA = parsedTurns()[0].QuickAction
            verify(pinnedQA && pinnedQA !== "Viết lại")
            chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && isPinChecked(find(chip, "aiQuickActionPin", true)),
                "pinned action must survive acknowledged send")

            returnToReady(chat)
            scene.sent = []
            composer.text = "Đoạn B"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].QuickAction, pinnedQA, "subsequent turn must reuse pinned QuickAction")
            verify(find(chat, "aiQuickActionChip", true) !== null)

            // Unpin then send -> now ack clears chip.
            returnToReady(chat)
            pinBtn = find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true)
            mouseClick(pinBtn)
            tryVerify(() => !isPinChecked(pinBtn), 500)
            composer.text = "Đoạn C"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => !chat.pending && chat.phase === "streaming", 2000)
            verify(find(chat, "aiQuickActionChip", true) === null, "unpinned action must clear on next ack")

            // C. Stale ack does NOT clear a newer selection changed while turn was in flight.
            returnToReady(chat)
            pickPreset(chat, "Dịch")
            scene.holdWhen = req => req.indexOf("turn:") === 0
            composer.text = "Đang gửi 1"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.held.length === 1, 1000)
            // User changes choice while first turn is still in flight.
            pickPreset(chat, "Giải thích mã")
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 2000)
            chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && textsIn(chip).some(t => t.trim() === "Giải thích mã"),
                "stale turn ack must not clear newer action selection")

            // Stale ack also does NOT clear an action that the user pinned while turn was in flight.
            returnToReady(chat)
            pickPreset(chat, "Sửa chính tả")
            scene.holdWhen = req => req.indexOf("turn:") === 0
            composer.text = "Đang gửi 2"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.held.length === 1, 1000)
            pinBtn = find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true)
            mouseClick(pinBtn)
            tryVerify(() => isPinChecked(pinBtn), 500)
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 2000)
            chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && isPinChecked(find(chip, "aiQuickActionPin", true)),
                "stale turn ack must not clear action pinned while in flight")
        }

        // 5. Share consent + secret warning confirmation keeps QuickAction; synthetic Continue never includes it.
        function test_share_secret_confirmation_and_synthetic_continue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.shareAccepted = false
            scene.staged = [scene.makeItem("sec1", "text", "keys.env", "secret")]
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            pickPreset(chat, "Giải thích mã")
            composer.text = "Kiểm tra tệp"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => find(chat, "aiShareConfirm", true) !== null, 2000, "consent notice must open")
            const firstQA = parsedTurns()[0].QuickAction
            verify(firstQA && firstQA !== "Giải thích mã")

            // Cancel share notice via keyboard -> preserves chip & composer text.
            const cancelBtn = find(chat, "aiShareCancel", true)
            verify(cancelBtn !== null)
            cancelBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false, 1000)
            verify(find(chat, "aiQuickActionChip", true) !== null, "cancelling consent must keep quick action")
            compare(composer.text, "Kiểm tra tệp")

            // Send again -> confirm consent -> secret warning opens -> confirm secret -> retried turn keeps QuickAction.
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            clickShareConfirm(chat)
            tryVerify(() => chat.shareNoticeMode === "secret" && find(chat, "aiShareConfirm", true) !== null, 2000,
                "secret warning must follow consent")
            clickShareConfirm(chat)
            tryVerify(() => !chat.pending && chat.phase === "streaming" && !chat.shareNoticeOpen, 2000)
            const confirmedTurns = parsedTurns().filter(t => t.Confirm === true)
            compare(confirmedTurns.length, 1, "secret confirmation must retry turn:")
            compare(confirmedTurns[0].Text, "Kiểm tra tệp", "confirmed turn must keep original Text")
            compare(confirmedTurns[0].QuickAction, firstQA, "confirmed turn must preserve QuickAction across consent+secret")
            verify(find(chat, "aiQuickActionChip", true) === null, "ack after confirm must clear unpinned chip")

            // Synthetic "Tiếp tục" (Continue) must NEVER send QuickAction or consume selected/pinned action.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.staged = []
            scene.blocks = [
                { ID: 20, Conversation: 1, Role: "user", Kind: "text", Text: "Viết dài", Message: 20, Editable: true },
                { ID: 21, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một phần câu trả lời",
                  Message: 21, Ended: Date.now(), Millis: 2000, Status: "limit", Rating: "" }
            ]
            scene.viewNo += 1
            chat.pollNow()
            tryVerify(() => !chat.pending && find(chat, "answerContinue", true) !== null, 2000,
                "cut assistant answer must show answerContinue")

            pickPreset(chat, "Dịch")
            scene.sent = []
            mouseClick(find(chat, "answerContinue", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].Text, "Tiếp tục")
            compare(parsedTurns()[0].QuickAction || "", "", "synthetic Continue must never include QuickAction")
            verify(find(chat, "aiQuickActionChip", true) !== null,
                "synthetic Continue must not consume or clear selected quick action")
        }

        // 6. Queue integration: snapshot at enqueue, pin/unpin ack, stale ack, refusal preservation,
        // and secret confirmation through queue:.
        function test_queue_snapshot_confirm_refusal_and_stale_ack() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.brokerState = "streaming"
            scene.liveChatId = scene.chatId
            scene.turnStatus = { Token: "live0", State: "sent" }
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            // 1) Unpinned enqueue -> queue: carries QuickAction separate from Text; ack clears chip; bubble hides instruction.
            pickPreset(chat, "Dịch")
            composer.text = "Tin chờ 1"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            const q1 = parsedQueues()[0]
            compare(q1.Text, "Tin chờ 1")
            verify(typeof q1.QuickAction === "string" && q1.QuickAction.trim().length > 0 && q1.QuickAction !== "Dịch",
                "queue: must snapshot resolved QuickAction instruction")
            verify(find(chat, "aiQuickActionChip", true) === null, "acknowledged queue: must clear unpinned chip")
            const queuedRow = find(chat, "queuedMessage", true)
            verify(queuedRow !== null)
            const qTexts = textsIn(queuedRow).join("\n")
            verify(qTexts.indexOf("Tin chờ 1") !== -1, "queued bubble must show original text")
            verify(qTexts.indexOf(q1.QuickAction) === -1, "queued bubble must never expose hidden QuickAction")

            // 2) Pinned enqueue keeps chip, removing chip sends next queued item without QuickAction.
            pickPreset(chat, "Tóm tắt")
            mouseClick(find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true))
            composer.text = "Tin chờ 2"
            scene.sent = []
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            const q2 = parsedQueues()[0]
            verify(q2.QuickAction && q2.QuickAction !== "Tóm tắt" && q2.QuickAction !== q1.QuickAction)
            verify(find(chat, "aiQuickActionChip", true) !== null, "pinned chip must stay after queue ack")

            mouseClick(find(find(chat, "aiQuickActionChip", true), "aiQuickActionRemove", true))
            composer.text = "Tin chờ 3"
            scene.sent = []
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            compare(parsedQueues()[0].QuickAction || "", "", "plain queued item must have no QuickAction")

            // 3) Stale queue ack does not clear newer selection changed while queue: is in flight.
            pickPreset(chat, "Viết lại")
            scene.holdWhen = req => req.indexOf("queue:") === 0
            composer.text = "Tin chờ 4"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.held.length === 1, 1000)
            pickPreset(chat, "Sửa chính tả")
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending, 2000)
            const chipAfter = find(chat, "aiQuickActionChip", true)
            verify(chipAfter !== null && textsIn(chipAfter).some(t => t.trim() === "Sửa chính tả"),
                "stale queue ack must not clear newer action selection")

            // 4) Queue refusal preserves selected action and composer text.
            scene.override = req => req.indexOf("queue:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidTurn" } : undefined
            composer.text = "Tin chờ lỗi"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => !chat.pending, 2000)
            scene.override = null
            verify(find(chat, "aiQuickActionChip", true) !== null, "refused queue: must preserve quick action")
            compare(composer.text, "Tin chờ lỗi")

            // 5) Secret attachment confirmation on queue: preserves QuickAction.
            scene.staged = [scene.makeItem("qsec", "text", "token.env", "secret")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)
            pickPreset(chat, "Phân tích ảnh")
            composer.text = "Chờ mật khẩu"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => chat.shareNoticeMode === "secret" && find(chat, "aiShareConfirm", true) !== null, 2000)
            const preQA = parsedQueues()[0].QuickAction
            verify(preQA && preQA !== "Phân tích ảnh")
            clickShareConfirm(chat)
            tryVerify(() => !chat.pending && !chat.shareNoticeOpen, 2000)
            const confirmedQ = parsedQueues().filter(q => q.Confirm === true)
            compare(confirmedQ.length, 1)
            compare(confirmedQ[0].Text, "Chờ mật khẩu")
            compare(confirmedQ[0].QuickAction, preQA, "confirmed queue: must preserve QuickAction")
        }

        // 7. Custom templates CRUD via quick-list/quick-save, PlainText rendering (no rich HTML),
        // validation limits (unique trimmed 1-48 runes, U+2028, 1-1024B prompt, max 12), and failure preservation.
        function test_custom_templates_crud_validation_and_plain_text() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const htmlName = "Mẫu <b>HTML</b> & \"1\""
            const htmlPrompt = "Dịch <img src=x onerror=1>\n\t<i>giữ nguyên</i>"
            scene.quickTemplates = [{ Name: htmlName, Prompt: htmlPrompt }]

            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            // List via quick-list & verify PlainText rendering in menu + chip + plain user bubble.
            let menu = openQuickMenu(chat, false)
            tryVerify(() => requests("quick-list").length >= 1 && findMenuRow(menu, "aiQuickActionCustomRow", htmlName) !== null, 2000,
                "quick-list template must appear as aiQuickActionCustomRow")
            const htmlRow = findMenuRow(menu, "aiQuickActionCustomRow", htmlName)
            compare(htmlRow.labelItem.textFormat, Text.PlainText, "custom template row must render PlainText")
            compare(htmlRow.labelItem.text, htmlName, "HTML-like template name must stay literal")

            mouseClick(htmlRow.labelItem)
            tryCompare(menu, "opened", false, 1000)
            const chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null)
            const chipLbl = textItemsIn(chip).find(t => String(t.text).trim() === htmlName)
            verify(chipLbl !== undefined, "chip must show literal HTML-like template name")
            compare(chipLbl.textFormat, Text.PlainText, "chip label must render PlainText")

            composer.text = "Kiểm tra HTML"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].Text, "Kiểm tra HTML")
            compare(parsedTurns()[0].QuickAction, htmlPrompt, "custom template must send exact custom Prompt")
            const allVisible = textsIn(find(chat, "transcript", true)).join("\n")
            verify(allVisible.indexOf("<img") === -1 && allVisible.indexOf("giữ nguyên") === -1,
                "hidden custom instruction must never render in transcript")

            // Create new template via real UI form -> quick-save:.
            returnToReady(chat)
            menu = openQuickMenu(chat, false)
            const addBtn = find(menu, "aiQuickActionAdd", true)
            verify(addBtn !== null && addBtn.enabled, "aiQuickActionMenu must provide aiQuickActionAdd")
            mouseClick(addBtn)
            tryVerify(() => find(chat, "aiQuickActionNameInput", true) !== null, 1000)
            setInputValue(find(chat, "aiQuickActionNameInput", true), "  Review mã  ", menu)
            setInputValue(find(chat, "aiQuickActionPromptInput", true), "Kiểm tra lỗi logic\n\tngắn gọn", menu)
            scene.sent = []
            mouseClick(find(chat, "aiQuickActionSave", true))
            tryVerify(() => requests("quick-save:").length === 1 && !chat.pending, 2000)
            compare(scene.quickTemplates.length, 2)
            compare(scene.quickTemplates[1], { Name: "Review mã", Prompt: "Kiểm tra lỗi logic\n\tngắn gọn" })
            if (!menu.opened)
                menu = openQuickMenu(chat, false)
            tryVerify(() => findMenuRow(menu, "aiQuickActionCustomRow", "Review mã") !== null, 1000)

            // Edit existing template via aiQuickActionEdit -> quick-save:.
            const editRow = findMenuRow(menu, "aiQuickActionCustomRow", "Review mã")
            const editBtn = find(editRow.row, "aiQuickActionEdit", true)
            verify(editBtn !== null, "custom row must provide aiQuickActionEdit")
            mouseClick(editBtn)
            tryVerify(() => find(chat, "aiQuickActionNameInput", true) !== null, 1000)
            setInputValue(find(chat, "aiQuickActionNameInput", true), "Review bảo mật", menu)
            setInputValue(find(chat, "aiQuickActionPromptInput", true), "Tìm lỗ hổng bảo mật", menu)
            scene.sent = []
            mouseClick(find(chat, "aiQuickActionSave", true))
            tryVerify(() => requests("quick-save:").length === 1 && !chat.pending, 2000)
            compare(scene.quickTemplates[1], { Name: "Review bảo mật", Prompt: "Tìm lỗ hổng bảo mật" })
            if (!menu.opened)
                menu = openQuickMenu(chat, false)
            tryVerify(() => findMenuRow(menu, "aiQuickActionCustomRow", "Review bảo mật") !== null, 1000)
            compare(findMenuRow(menu, "aiQuickActionCustomRow", "Review mã"), null)

            // Delete template via aiQuickActionDelete -> quick-save:.
            const delRow = findMenuRow(menu, "aiQuickActionCustomRow", htmlName)
            const delBtn = find(delRow.row, "aiQuickActionDelete", true)
            verify(delBtn !== null, "custom row must provide aiQuickActionDelete")
            scene.sent = []
            mouseClick(delBtn)
            tryVerify(() => requests("quick-save:").length === 1 && !chat.pending, 2000)
            compare(scene.quickTemplates.length, 1)
            compare(scene.quickTemplates[0].Name, "Review bảo mật")
            if (!menu.opened)
                menu = openQuickMenu(chat, false)
            tryVerify(() => findMenuRow(menu, "aiQuickActionCustomRow", htmlName) === null, 1000)

            // Validation: invalid name/prompt cases must never corrupt saved list.
            const badCases = [
                { name: "   ", prompt: "Hợp lệ" },
                { name: "Review bảo mật", prompt: "Trùng tên" },
                { name: "a".repeat(49), prompt: "Tên quá 48 ký tự" },
                { name: "Dòng\u2028mới", prompt: "Cấm U+2028" },
                { name: "Trống prompt", prompt: "  \n\t " },
                { name: "Quá 1024B", prompt: "á".repeat(513) }
            ]
            for (const bc of badCases) {
                if (!menu.opened)
                    menu = openQuickMenu(chat, false)
                const add = find(menu, "aiQuickActionAdd", true)
                if (add && find(chat, "aiQuickActionNameInput", true) === null)
                    mouseClick(add)
                tryVerify(() => find(chat, "aiQuickActionNameInput", true) !== null, 1000)
                setInputValue(find(chat, "aiQuickActionNameInput", true), bc.name, menu)
                setInputValue(find(chat, "aiQuickActionPromptInput", true), bc.prompt, menu)
                const saveBtn = find(chat, "aiQuickActionSave", true)
                if (saveBtn && saveBtn.enabled) {
                    mouseClick(saveBtn)
                    tryVerify(() => !chat.pending, 1000)
                }
                compare(scene.quickTemplates.length, 1, "invalid template must not persist: " + JSON.stringify(bc.name))
                const cancelBtn = find(chat, "aiQuickActionCancel", true)
                if (cancelBtn && cancelBtn.visible)
                    mouseClick(cancelBtn)
            }

            // Broker InvalidAction on valid save preserves existing list without data loss.
            if (!menu.opened)
                menu = openQuickMenu(chat, false)
            if (find(chat, "aiQuickActionNameInput", true) === null)
                mouseClick(find(menu, "aiQuickActionAdd", true))
            tryVerify(() => find(chat, "aiQuickActionNameInput", true) !== null, 1000)
            setInputValue(find(chat, "aiQuickActionNameInput", true), "Mẫu lỗi lưu", menu)
            setInputValue(find(chat, "aiQuickActionPromptInput", true), "Hướng dẫn hợp lệ", menu)
            scene.quickSaveFail = true
            scene.sent = []
            mouseClick(find(chat, "aiQuickActionSave", true))
            tryVerify(() => requests("quick-save:").length === 1 && !chat.pending, 2000)
            scene.quickSaveFail = false
            compare(scene.quickTemplates.length, 1, "failed quick-save: must keep existing templates")
            const cancelAfterFail = find(chat, "aiQuickActionCancel", true)
            if (cancelAfterFail && cancelAfterFail.visible)
                mouseClick(cancelAfterFail)
            if (!menu.opened)
                menu = openQuickMenu(chat, false)
            tryVerify(() => findMenuRow(menu, "aiQuickActionCustomRow", "Review bảo mật") !== null, 1000,
                "existing template must stay visible after failed save")

            // Max 12 templates cap: 13th entry cannot be added or corrupt the 12 templates.
            tab.source = ""
            wait(0)
            scene.quickTemplates = []
            for (let i = 1; i <= 12; ++i)
                scene.quickTemplates.push({ Name: "Mẫu " + i, Prompt: "Chỉ dẫn " + i })
            const chat12 = loadTab(560, 472, false)
            const menu12 = openQuickMenu(chat12, false)
            tryVerify(() => findAll(menu12.contentItem || menu12, "aiQuickActionCustomRow", true).length >= 1, 2000)
            const add12 = find(menu12, "aiQuickActionAdd", true)
            if (add12 && add12.visible && add12.enabled) {
                mouseClick(add12)
                if (find(chat12, "aiQuickActionNameInput", true) !== null) {
                    setInputValue(find(chat12, "aiQuickActionNameInput", true), "Mẫu 13", menu12)
                    setInputValue(find(chat12, "aiQuickActionPromptInput", true), "Vượt 12", menu12)
                    const save12 = find(chat12, "aiQuickActionSave", true)
                    if (save12 && save12.enabled) {
                        mouseClick(save12)
                        tryVerify(() => !chat12.pending, 1000)
                    }
                }
            }
            compare(scene.quickTemplates.length, 12, "custom template list must never exceed 12 entries")
        }

        // 8. Per-chat isolation, RAM pin survival across popup reload & chat switching,
        // first new -> saved chat promotion, and clearing on deletion / session end.
        function test_per_chat_isolation_pin_reload_promotion_deletion_and_session() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = "a".repeat(32)
            const chatB = "b".repeat(32)
            const chatPromoted = "c".repeat(32)
            scene.chatId = chatA
            scene.nextNewChatId = chatPromoted
            let chat = loadTab(560, 472, false)

            // Pin "Dịch" on chatA.
            pickPreset(chat, "Dịch")
            let pinA = find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true)
            mouseClick(pinA)
            tryVerify(() => isPinChecked(pinA), 500)

            // Switch to chatB -> no leak from chatA; plain send in chatB has no QuickAction.
            chat.openChat(chatB)
            tryVerify(() => !chat.pending && chat.viewedChat === chatB, 2000)
            waitLayout(chat)
            compare(find(chat, "aiQuickActionChip", true), null, "chatA quick action must not leak into chatB")

            // Select unpinned "Tóm tắt" in chatB, switch back to chatA -> chatA restores pinned "Dịch".
            pickPreset(chat, "Tóm tắt")
            chat.openChat(chatA)
            tryVerify(() => !chat.pending && chat.viewedChat === chatA, 2000)
            waitLayout(chat)
            let chipA = find(chat, "aiQuickActionChip", true)
            verify(chipA !== null && textsIn(chipA).some(t => t.trim() === "Dịch")
                && isPinChecked(find(chipA, "aiQuickActionPin", true)),
                "switching back to chatA must restore pinned 'Dịch'")

            // Switch back to chatB -> chatB keeps its own unpinned "Tóm tắt".
            chat.openChat(chatB)
            tryVerify(() => !chat.pending && chat.viewedChat === chatB, 2000)
            waitLayout(chat)
            let chipB = find(chat, "aiQuickActionChip", true)
            verify(chipB !== null && textsIn(chipB).some(t => t.trim() === "Tóm tắt")
                && !isPinChecked(find(chipB, "aiQuickActionPin", true)),
                "chatB must keep its own isolated selection")

            // Popup reload on chatA -> RAM pin survives destroy + recreate!
            chat.openChat(chatA)
            tryVerify(() => !chat.pending && chat.viewedChat === chatA, 2000)
            tab.source = ""
            wait(20)
            chat = loadTab(560, 472, false)
            compare(chat.viewedChat, chatA)
            chipA = find(chat, "aiQuickActionChip", true)
            verify(chipA !== null && textsIn(chipA).some(t => t.trim() === "Dịch")
                && isPinChecked(find(chipA, "aiQuickActionPin", true)),
                "per-chat pin in RAM must survive popup reload")

            // First new chat ("") -> pin "Giải thích mã" -> send first turn -> promotes to chatPromoted!
            const newBtn = find(chat, "aiHeaderNew", true)
            verify(newBtn !== null)
            mouseClick(newBtn)
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            waitLayout(chat)
            compare(find(chat, "aiQuickActionChip", true), null, "new chat must start with no leaked action")

            pickPreset(chat, "Giải thích mã")
            const pinNew = find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true)
            mouseClick(pinNew)
            tryVerify(() => isPinChecked(pinNew), 500)

            composerOf(chat).text = "Hỏi đầu tiên"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && chat.viewedChat === chatPromoted, 2000)
            let chipProm = find(chat, "aiQuickActionChip", true)
            verify(chipProm !== null && textsIn(chipProm).some(t => t.trim() === "Giải thích mã")
                && isPinChecked(find(chipProm, "aiQuickActionPin", true)),
                "pin on new chat must promote to newly saved chat ID")

            // Opening another brand-new chat must NOT still carry the promoted pin.
            returnToReady(chat)
            mouseClick(find(chat, "aiHeaderNew", true))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(find(chat, "aiQuickActionChip", true), null, "promoted pin must not remain leaked on 'new'")

            // Switching back to chatPromoted + popup reload keeps its promoted pin!
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            tab.source = ""
            wait(20)
            chat = loadTab(560, 472, false)
            chipProm = find(chat, "aiQuickActionChip", true)
            verify(chipProm !== null && textsIn(chipProm).some(t => t.trim() === "Giải thích mã")
                && isPinChecked(find(chipProm, "aiQuickActionPin", true)),
                "promoted chat pin must survive switch and popup reload")

            // Deleting chatA clears chatA's pin while preserving chatPromoted's pin.
            chat.enqueue("chat-delete:" + JSON.stringify({ IDs: [chatA], Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            chat.openChat(chatA)
            tryVerify(() => !chat.pending && chat.viewedChat === chatA, 2000)
            compare(find(chat, "aiQuickActionChip", true), null, "deleted chat must clear its pinned quick action")

            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            verify(find(chat, "aiQuickActionChip", true) !== null, "deleting another chat must preserve chatPromoted pin")

            // chat-delete-all clears saved chats' pins too.
            chat.enqueue("chat-delete-all:" + JSON.stringify({ Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            compare(find(chat, "aiQuickActionChip", true), null, "chat-delete-all must clear saved chat pins")

            // Session end (logout / disconnect -> reconnect) clears remaining pins/selections.
            pickPreset(chat, "Dịch")
            mouseClick(find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true))
            chat.enqueue("logout")
            tryVerify(() => !chat.pending && chat.phase === "disconnected", 2000)
            chat.enqueue("connect")
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            compare(find(chat, "aiQuickActionChip", true), null, "session disconnect/logout must clear per-chat pins")

            // Closed session poll also clears active selection/pin (verified across reload).
            pickPreset(chat, "Viết lại")
            mouseClick(find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true))
            scene.brokerState = "closed"
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)
            tab.source = ""
            wait(20)
            scene.brokerState = "ready"
            chat = loadTab(560, 472, false)
            compare(find(chat, "aiQuickActionChip", true), null, "closed session must clear quick action pins")
        }

        // 9. Combined UTF-8 byte budget (QuickAction + "\n\n" + Text <= 4096 bytes) on turn: and queue:.
        function test_combined_utf8_byte_budget_turn_and_queue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // 512 'á' chars = 1024 UTF-8 bytes (exact max QuickAction prompt).
            const qa1024 = "á".repeat(512)
            compare(scene.utf8Bytes(qa1024), 1024)
            // 1535 'é' chars = 3070 UTF-8 bytes -> 1024 + 2 ("\n\n") + 3070 = 4096 exact!
            const textExact = "é".repeat(1535)
            const textOver = textExact + "a" // 3071 bytes (< 4096 alone, but 4097 combined!)
            scene.quickTemplates = [{ Name: "Ngân sách UTF-8", Prompt: qa1024 }]

            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)
            pickCustom(chat, "Ngân sách UTF-8")

            // Over-budget on turn: (4097 combined bytes while Text alone is only 3071 < 4096).
            composer.text = textOver
            scene.sent = []
            const sendBtn = find(chat, "aiSend", true)
            if (sendBtn.enabled) {
                mouseClick(sendBtn)
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedTurns.length, 0, "4097 combined UTF-8 bytes must not be accepted")
            compare(composer.text, textOver, "over-budget turn must preserve composer text")
            verify(find(chat, "aiQuickActionChip", true) !== null, "over-budget turn must preserve quick action chip")
            const turnFeedback = visibleErrorText(chat)
            verify(turnFeedback.indexOf("quá dài") !== -1 || turnFeedback.indexOf("4096") !== -1,
                "over-budget combined turn must explain length limit (not generic refusal), got: '" + turnFeedback + "'")

            // Exact 4096 combined UTF-8 bytes succeeds on turn:.
            composer.text = textExact
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedTurns.length === 1 && !chat.pending && chat.phase === "streaming", 2000)
            compare(scene.acceptedTurns[0].QuickAction, qa1024)
            compare(scene.acceptedTurns[0].Text, textExact)

            // Now chat is streaming (queue mode): verify combined 4097 vs 4096 UTF-8 budget on queue:.
            pickCustom(chat, "Ngân sách UTF-8")
            composer.text = textOver
            scene.sent = []
            const qSendBtn = find(chat, "aiSend", true)
            if (qSendBtn.enabled) {
                mouseClick(qSendBtn)
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedQueues.length, 0, "4097 combined UTF-8 bytes must not enqueue")
            compare(composer.text, textOver, "over-budget queue must preserve composer text")
            verify(find(chat, "aiQuickActionChip", true) !== null, "over-budget queue must preserve quick action chip")
            const queueFeedback = visibleErrorText(chat)
            verify(queueFeedback.indexOf("quá dài") !== -1 || queueFeedback.indexOf("4096") !== -1,
                "over-budget combined queue must explain length limit, got: '" + queueFeedback + "'")

            // Exact 4096 combined UTF-8 bytes succeeds on queue:.
            composer.text = textExact
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedQueues.length === 1 && !chat.pending, 2000)
            compare(scene.acceptedQueues[0].QuickAction, qa1024)
            compare(scene.acceptedQueues[0].Text, textExact)
        }

        // 10. abandonCall() during in-flight quick-save: must reset quickSaving and pendingQuickSaveMeta.
        function test_abandon_call_resets_quick_save_state() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(560, 472, false)
            const menu = openQuickMenu(chat, false)
            tryVerify(() => chat.quickListLoaded, 2000)
            mouseClick(find(menu, "aiQuickActionAdd", true))
            tryVerify(() => find(chat, "aiQuickActionNameInput", true) !== null, 1000)
            setInputValue(find(chat, "aiQuickActionNameInput", true), "Mẫu treo", menu)
            setInputValue(find(chat, "aiQuickActionPromptInput", true), "Hướng dẫn kiểm tra", menu)

            scene.holdWhen = req => req.indexOf("quick-save:") === 0
            mouseClick(find(chat, "aiQuickActionSave", true))
            tryVerify(() => scene.held.length === 1 && chat.inFlightRequest.indexOf("quick-save:") === 0, 1000)
            compare(chat.quickSaving, true)
            verify(chat.pendingQuickSaveMeta !== null)

            chat.abandonCall()
            compare(chat.quickSaving, false, "abandonCall must reset quickSaving before clearing inFlightRequest")
            compare(chat.pendingQuickSaveMeta, null, "abandonCall must clear pendingQuickSaveMeta")

            // Stale held reply is ignored and a fresh save succeeds cleanly.
            scene.holdWhen = null
            scene.flushHeld()
            wait(20)
            scene.quickTemplates = []
            scene.sent = []
            const saveBtn = find(chat, "aiQuickActionSave", true)
            verify(saveBtn !== null && saveBtn.enabled, "Save button must re-enable after abandonCall")
            mouseClick(saveBtn)
            tryVerify(() => requests("quick-save:").length === 1 && !chat.pending && !chat.quickSaving, 2000)
            compare(scene.quickTemplates.length, 1)
            compare(scene.quickTemplates[0].Name, "Mẫu treo")
        }

        // 11. Editing disables aiQuickActionBtn with clear hint, hides chip, never sends QuickAction on edits,
        // and preserves the original draft's unpinned or pinned quick action across edit cancel and submit.
        function test_editing_disables_quick_action_and_preserves_original_draft_selection() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            // Unpinned action on original draft stays intact across edit submission.
            pickPreset(chat, "Tóm tắt")
            composer.text = "Nháp gốc"
            chat.enqueue('edit:{"Chat":"' + scene.chatId + '","Message":2}')
            tryVerify(() => !chat.pending && chat.editingActive && chat.editSynced, 2000)
            waitLayout(chat)

            compare(find(chat, "aiQuickActionChip", true), null, "chip must hide while editing")
            const quickBtn = find(chat, "aiQuickActionBtn", true)
            verify(quickBtn !== null && quickBtn.visible, "aiQuickActionBtn stays visible (disabled) during editing")
            compare(quickBtn.enabled, false, "aiQuickActionBtn must be disabled during editing")
            compare(quickBtn.activeFocusOnTab, false, "disabled aiQuickActionBtn must not take Tab focus while editing")
            const hint = String(quickBtn.Accessible.name || "") + " " + String(quickBtn.Accessible.description || "")
            verify(hint.indexOf("Tác vụ") !== -1 && hint.indexOf("sửa") !== -1,
                "disabled aiQuickActionBtn must keep 'Tác vụ' and explain editing restriction, got: " + hint)

            const menu = find(chat, "aiQuickActionMenu", false)
            mouseClick(quickBtn)
            wait(40)
            compare(menu.opened, false, "clicking disabled aiQuickActionBtn during edit must not open menu")

            composer.forceActiveFocus()
            composer.text = "Câu đầu đã sửa"
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && !chat.editingActive, 2000)
            compare(parsedTurns()[0].Edits, 2)
            compare(parsedTurns()[0].QuickAction || "", "", "edited turn must never include QuickAction")
            waitLayout(chat)
            compare(composer.text, "Nháp gốc", "original draft returns after edit submit")
            let chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && textsIn(chip).some(t => t.trim() === "Tóm tắt"),
                "original draft's unpinned quick action must survive edit submission")
            compare(quickBtn.enabled, true, "aiQuickActionBtn must re-enable after edit finishes")

            // Pinned action also survives entering and cancelling edit, and open menu closes on entering edit.
            returnToReady(chat)
            pickPreset(chat, "Dịch")
            mouseClick(find(find(chat, "aiQuickActionChip", true), "aiQuickActionPin", true))
            openQuickMenu(chat, false)
            chat.enqueue('edit:{"Chat":"' + scene.chatId + '","Message":2}')
            tryVerify(() => !chat.pending && chat.editingActive && chat.editSynced, 2000)
            compare(menu.opened, false, "entering edit mode must close open aiQuickActionMenu")
            compare(quickBtn.enabled, false)

            chat.enqueue("edit-end")
            tryVerify(() => !chat.pending && !chat.editingActive, 2000)
            waitLayout(chat)
            chip = find(chat, "aiQuickActionChip", true)
            verify(chip !== null && textsIn(chip).some(t => t.trim() === "Dịch")
                && isPinChecked(find(chip, "aiQuickActionPin", true)),
                "cancelling edit must restore original draft's pinned quick action")
        }

        // 12. Cancelling share consent or secret warnings on queued messages must clear pendingQueueQA bookkeeping.
        function test_cancelled_share_secret_notices_do_not_leak_pending_queue_qa() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.brokerState = "streaming"
            scene.liveChatId = scene.chatId
            scene.turnStatus = { Token: "live0", State: "sent" }
            scene.shareAccepted = false
            scene.staged = [scene.makeItem("qsec1", "text", "keys.env", "secret")]
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)

            pickPreset(chat, "Dịch")
            composer.text = "Tin chờ hủy"

            // Cancel ConsentRequired twice (mouse click & Escape) -> pendingQueueQA must stay empty.
            for (let i = 0; i < 2; ++i) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => chat.shareNoticeMode === "consent" && find(chat, "aiShareCancel", true) !== null, 2000)
                const cancelBtn = find(chat, "aiShareCancel", true)
                if (i === 0) {
                    wait(Qt.styleHints.mouseDoubleClickInterval + 40)
                    mouseClick(cancelBtn)
                } else {
                    cancelBtn.forceActiveFocus(Qt.TabFocusReason)
                    keyClick(Qt.Key_Escape)
                }
                tryCompare(chat, "shareNoticeOpen", false, 1000)
                compare(Object.keys(AiDraft.pendingQueueQA).length, 0,
                    "cancelling consent notice must clear pendingQueueQA (iter " + i + ")")
                verify(find(chat, "aiQuickActionChip", true) !== null, "cancelling consent must keep chip")
            }

            // Confirm ConsentRequired -> SecretWarning opens -> cancel SecretWarning -> pendingQueueQA empty.
            mouseClick(find(chat, "aiSend", true))
            clickShareConfirm(chat)
            tryVerify(() => chat.shareNoticeMode === "secret" && find(chat, "aiShareCancel", true) !== null, 2000)
            const cancelSec = find(chat, "aiShareCancel", true)
            cancelSec.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false, 1000)
            compare(Object.keys(AiDraft.pendingQueueQA).length, 0,
                "cancelling secret warning notice must clear pendingQueueQA")
            verify(find(chat, "aiQuickActionChip", true) !== null, "cancelling secret warning must keep chip")

            // Confirming on retry still clears unpinned chip on ack and leaves pendingQueueQA empty.
            mouseClick(find(chat, "aiSend", true))
            clickShareConfirm(chat)
            tryVerify(() => !chat.pending && !chat.shareNoticeOpen && scene.acceptedQueues.length === 1, 2000)
            compare(find(chat, "aiQuickActionChip", true), null, "confirmed queue ack must still clear unpinned chip")
            compare(Object.keys(AiDraft.pendingQueueQA).length, 0, "acknowledged queue must leave pendingQueueQA empty")
        }

        // 13. Long multiline custom prompt editor scrolls cleanly to the last line without clipping or overflow.
        function test_multiline_prompt_editor_scrolls_without_overflow() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            for (const size of [{ w: 360, h: 350 }, { w: 560, h: 472 }]) {
                tab.source = ""
                wait(0)
                scene.quickTemplates = []
                const chat = loadTab(size.w, size.h, false)
                const menu = openQuickMenu(chat, false)
                tryVerify(() => chat.quickListLoaded, 2000)
                mouseClick(find(menu, "aiQuickActionAdd", true))
                tryVerify(() => find(chat, "aiQuickActionPromptInput", true) !== null, 1000)

                const nameInput = find(chat, "aiQuickActionNameInput", true)
                const promptInput = find(chat, "aiQuickActionPromptInput", true)
                const saveBtn = find(chat, "aiQuickActionSave", true)
                verify(nameInput && promptInput && saveBtn)

                const lines = []
                for (let i = 1; i <= 16; ++i)
                    lines.push("Dòng hướng dẫn số " + i)
                const longPrompt = lines.join("\n")

                setInputValue(nameInput, "Mẫu nhiều dòng", menu)
                promptInput.forceActiveFocus()
                promptInput.text = longPrompt
                promptInput.cursorPosition = 0
                waitLayout(chat)

                // Find the prompt editor's own scrollable Flickable (distinct from the outer menu Flickable).
                let editorFlick = null
                let clippedAncestor = null
                for (let p = promptInput.parent; p && p !== menu.contentItem; p = p.parent) {
                    if (!clippedAncestor && p.clip === true)
                        clippedAncestor = p
                    if (!editorFlick && p.contentY !== undefined && p.contentHeight !== undefined && p.interactive !== undefined)
                        editorFlick = p
                }
                verify(editorFlick !== null, size.w + "px: prompt editor must live inside its own scrollable Flickable")
                verify(clippedAncestor !== null, size.w + "px: prompt editor viewport must clip overflow")
                verify(editorFlick.contentHeight > editorFlick.height + 10,
                    size.w + "px: 16-line prompt must exceed viewport height to require scrolling, got ch="
                    + editorFlick.contentHeight + " h=" + editorFlick.height)

                const boxRect = rectIn(clippedAncestor, chat)
                const saveRect = rectIn(saveBtn, chat)
                verify(boxRect.b <= saveRect.y + 0.5,
                    size.w + "px: prompt editor box must not overlap Save button: box="
                    + JSON.stringify(boxRect) + " save=" + JSON.stringify(saveRect))

                // Move cursor to last line -> editor must scroll so the last line is visible inside the viewport.
                promptInput.forceActiveFocus()
                promptInput.cursorPosition = promptInput.length
                waitLayout(chat)
                tryVerify(() => editorFlick.contentY > 0, 500,
                    size.w + "px: moving cursor to last line must scroll prompt editor down")
                const lastRect = promptInput.positionToRectangle(promptInput.length)
                const lastTop = lastRect.y + promptInput.y
                const lastBot = lastTop + lastRect.height
                verify(lastTop >= editorFlick.contentY - 2 && lastBot <= editorFlick.contentY + editorFlick.height + 2,
                    size.w + "px: last line must be visible in editor viewport (last=[" + lastTop + "," + lastBot
                    + "], view=[" + editorFlick.contentY + "," + (editorFlick.contentY + editorFlick.height) + "])")

                // Edit at the last line and save -> full multiline text persists cleanly.
                typeAscii(promptInput, " CUOI")
                scene.sent = []
                mouseClick(saveBtn)
                tryVerify(() => requests("quick-save:").length === 1 && !chat.pending, 2000)
                compare(scene.quickTemplates.length, 1)
                compare(scene.quickTemplates[0].Prompt, longPrompt + " CUOI")
            }
        }

        // 14. Narrowed aiSwapGuard must not disarm on tiny edge jitter and cause Send->Stop or Stop->Mic misfire.
        function test_narrow_swap_guard_prevents_double_click_misfire_with_jitter() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.canRecordServer = true
            scene.brokerState = "streaming"
            scene.liveChatId = scene.chatId
            scene.turnStatus = { Token: "live0", State: "sent" }
            const chat = loadTab(560, 472, false)
            const composer = composerOf(chat)
            const sendBtn = find(chat, "aiSend", true)
            const guard = find(chat, "aiSwapGuard", false)
            verify(sendBtn && guard)

            // (a) Send -> Stop swap: small 3px pointer jitter into bottom padding must NOT disarm aiSwapGuard.
            composer.text = "Tin nhanh"
            waitLayout(chat)
            tryCompare(guard, "enabled", false, 1500)
            scene.sent = []
            mouseClick(sendBtn)
            compare(guard.enabled, true, "Send->Stop swap must arm aiSwapGuard")
            mouseMove(sendBtn, sendBtn.width / 2, sendBtn.height + 3)
            mouseMove(sendBtn, sendBtn.width / 2, sendBtn.height / 2)
            compare(guard.enabled, true, "3px jitter below aiSend must not disarm aiSwapGuard")
            mouseClick(sendBtn)
            tryVerify(() => !chat.pending && requests("queue:").length === 1, 1000)
            wait(40)
            compare(requests("cancel").length, 0, "double-click with 3px jitter must not misfire Stop")

            // (b) aiStopBeside -> aiMic swap: small 3px jitter left of aiMic must NOT disarm aiSwapGuard.
            tryCompare(guard, "enabled", false, 1500)
            composer.text = "Tin chờ kế"
            waitLayout(chat)
            const stopBeside = find(chat, "aiStopBeside", true)
            verify(stopBeside !== null)
            mouseMove(stopBeside, 2, stopBeside.height / 2)
            scene.brokerState = "ready"
            scene.liveChatId = ""
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
            compare(guard.enabled, true, "Stop->Mic swap must arm aiSwapGuard")
            const micBtn = find(chat, "aiMic", true)
            verify(micBtn !== null && micBtn.enabled)
            mouseMove(micBtn, -3, micBtn.height / 2)
            mouseMove(micBtn, 2, micBtn.height / 2)
            compare(guard.enabled, true, "3px jitter left of aiMic must not disarm aiSwapGuard")
            scene.sent = []
            mouseClick(micBtn)
            wait(40)
            compare(requests("rec-start").length, 0, "click after 3px jitter must not misfire Mic")
        }

        // 15. Reply style (slice 7b): desktop-only entry inside Cài đặt AI via aiHeaderSettings,
        // update dot/actions & session entries preserved, accessible 6 keyboard/pointer choices,
        // custom plain editor validation (1024 UTF-8B), bounds/exclusivity, and zero mutation/auto-send.
        function test_reply_style_menu_desktop_only_keyboard_bounds_and_non_mutating() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // Non-desktop: hides aiReplyStyleMenuItem, keeps session items, never sends style-get/set or ReplyStyle.
            scene.desktopMode = false
            scene.cliInstalled = "1.6.4"
            scene.cliLatest = "1.10.0"
            let chat = loadTab(560, 472, false)
            const ndSettings = openSettingsMenu(chat, false)
            compare(find(ndSettings.menu.contentItem, "aiReplyStyleMenuItem", true), null,
                "non-desktop must hide aiReplyStyleMenuItem")
            verify(find(ndSettings.menu.contentItem, "aiStatusMenuItem", true) !== null,
                "non-desktop must keep aiStatusMenuItem")
            verify(find(ndSettings.menu.contentItem, "aiLogoutMenuItem", true) !== null,
                "non-desktop must keep aiLogoutMenuItem")
            ndSettings.menu.close()
            composerOf(chat).text = "Tin bản dùng thử"
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(Object.prototype.hasOwnProperty.call(parsedTurns()[0], "ReplyStyle"), false,
                "non-desktop turn must never send ReplyStyle")
            compare(requests("style-get:").length, 0, "non-desktop must never call style-get:")
            compare(requests("style-set:").length, 0, "non-desktop must never call style-set:")
            tab.source = ""
            wait(0)
            AiDraft.clear()

            // Desktop with CLI update at 360x350 dark & 560x472 light: preserves update dot/actions + session options.
            for (const cfg of [{ w: 360, h: 350, dark: true }, { w: 560, h: 472, dark: false }]) {
                tab.source = ""
                wait(0)
                scene.resetBroker()
                scene.cliInstalled = "1.6.4"
                scene.cliLatest = "1.7.2"
                chat = loadTab(cfg.w, cfg.h, cfg.dark)
                const gear = find(chat, "aiHeaderSettings", true)
                const dot = find(gear, "aiCliUpdateDot", true)
                verify(dot !== null && dot.visible, cfg.w + "px: aiCliUpdateDot must remain visible")

                const sm = openSettingsMenu(chat, false)
                verify(find(sm.menu.contentItem, "aiStatusMenuItem", true) !== null, "aiStatusMenuItem must remain")
                verify(find(sm.menu.contentItem, "aiCliUpdateInfo", true) !== null, "aiCliUpdateInfo must remain")
                verify(find(sm.menu.contentItem, "aiCliUpdateCopyMenuItem", true) !== null,
                    "aiCliUpdateCopyMenuItem must remain")
                verify(find(sm.menu.contentItem, "aiLogoutMenuItem", true) !== null, "aiLogoutMenuItem must remain")
                verify(find(sm.menu.contentItem, "aiReplyStyleMenuItem", true) !== null,
                    cfg.w + "px: desktop aiSettingsMenu must show aiReplyStyleMenuItem")
                sm.menu.close()
                tryCompare(sm.menu, "visible", false, 500)

                // Keyboard open -> aiReplyStylePopup inside panel bounds, exclusive, Escape returns focus to gear.
                const opened = openReplyStylePopup(chat, true)
                compare(chat.anyPopupOpen, true, "chat.anyPopupOpen must be true while aiReplyStylePopup is open")
                verifyPopupInside(chat, opened.popup, "replyStyle-" + cfg.w)
                const rows = findAll(opened.popup.contentItem || opened.popup, "aiReplyStyleRow", true)
                compare(rows.length, 6, "aiReplyStylePopup must show all 6 style choices")
                for (const want of expectedReplyStyleLabels) {
                    const hit = findMenuRow(opened.popup, "aiReplyStyleRow", want)
                    verify(hit !== null, "missing aiReplyStyleRow '" + want + "'")
                    verify(String(hit.row.Accessible.name || "").indexOf(want) !== -1,
                        "aiReplyStyleRow '" + want + "' must expose accessible name")
                }
                verify(isChoiceChecked(findMenuRow(opened.popup, "aiReplyStyleRow", "Mặc định").row),
                    "fresh chat must default to 'Mặc định'")

                keyClick(Qt.Key_Escape)
                tryCompare(opened.popup, "visible", false, 500, "Escape must close aiReplyStylePopup")
                tryCompare(gear, "activeFocus", true, 500, "Escape must return focus to aiHeaderSettings")
                tryCompare(gear, "visualFocus", true, 500, "keyboard Escape must restore visualFocus ring on gear")
            }

            // Exclusivity vs aiQuickActionMenu/aiModelMenu, outside click, share notice, and clean destroy.
            const popOpened = openReplyStylePopup(chat, false)
            const quickBtn = find(chat, "aiQuickActionBtn", true)
            const quickMenu = find(chat, "aiQuickActionMenu", false)
            pressBtn(chat, quickBtn, [popOpened.popup, quickMenu])
            tryCompare(quickMenu, "opened", true, 1000)
            tryCompare(popOpened.popup, "visible", false, 500, "opening quickActionMenu must close aiReplyStylePopup")
            openReplyStylePopup(chat, false)
            tryCompare(quickMenu, "visible", false, 500, "opening aiReplyStylePopup must close quickActionMenu")
            clickOutsidePopup(chat, popOpened.popup)
            tryCompare(popOpened.popup, "visible", false, 500, "outside click must close aiReplyStylePopup")
            openReplyStylePopup(chat, false)
            chat.openShareNotice("signout", null)
            tryCompare(popOpened.popup, "visible", false, 500, "AiShareNotice must close aiReplyStylePopup")
            chat.closeShareNotice(false)

            // Exact preset Kind wire payloads (no Prompt key) + keyboard selection.
            const presetPairs = [
                { label: "Ngắn gọn", kind: "concise", byKey: true },
                { label: "Chi tiết", kind: "detailed", byKey: false },
                { label: "Chuyên nghiệp", kind: "professional", byKey: false },
                { label: "Lập trình viên", kind: "developer", byKey: false },
                { label: "Mặc định", kind: "default", byKey: false }
            ]
            for (const p of presetPairs) {
                scene.sent = []
                pickReplyStylePreset(chat, p.label, true, p.byKey)
                const sets = parsedStyleSets()
                compare(sets.length, 1, "preset '" + p.label + "' must send one style-set:")
                compare(sets[0].Chat, scene.chatId)
                compare(sets[0].Style, { Kind: p.kind }, "preset '" + p.label + "' must send exact Kind without Prompt")
                compare(Object.prototype.hasOwnProperty.call(sets[0].Style, "Prompt"), false,
                    "preset '" + p.label + "' must not include Prompt key")
            }

            // Custom plain editor validation (1024 UTF-8B, blank, control chars), Cancel, PlainText, non-mutating & no auto-send.
            scene.staged = [scene.makeItem("img1", "image", "screen.png")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)
            const composer = composerOf(chat)
            typeAscii(composer, "hello world")
            composer.cursorPosition = 5
            compare(composer.canUndo, true)

            scene.sent = []
            pickReplyStylePreset(chat, "Chi tiết", true, false)
            const rCust = openReplyStylePopup(chat, false)
            mouseClick(findMenuRow(rCust.popup, "aiReplyStyleRow", "Tùy chỉnh").labelItem)
            tryVerify(() => find(rCust.popup, "aiReplyStylePromptInput", true) !== null, 1000)
            const pInput = find(rCust.popup, "aiReplyStylePromptInput", true)
            const pSave = find(rCust.popup, "aiReplyStyleSave", true)
            const pCancel = find(rCust.popup, "aiReplyStyleCancel", true)
            verify(pInput && pSave && pCancel, "custom editor must expose prompt input, save, and cancel")
            compare(pInput.textFormat, TextEdit.PlainText, "custom editor must be PlainText")

            // Invalid custom prompts must not persist or replace 'detailed'.
            for (const bad of ["  \n\t ", "a\x1bb", "á".repeat(513)]) {
                setInputValue(pInput, bad, rCust.popup)
                if (pSave.enabled) {
                    mouseClick(pSave)
                    waitLayout(chat)
                }
                compare(scene.replyStyles[scene.chatId], { Kind: "detailed" },
                    "invalid custom prompt must not persist: " + bad.length)
            }
            // Cancel leaves 'detailed' intact.
            setInputValue(pInput, "Sẽ hủy", rCust.popup)
            mouseClick(pCancel)
            waitLayout(chat)
            compare(scene.replyStyles[scene.chatId], { Kind: "detailed" }, "Cancel must not persist custom style")
            if (rCust.popup.opened) {
                rCust.popup.close()
                tryCompare(rCust.popup, "visible", false, 500)
            }

            // Exact 1024 UTF-8 bytes and HTML-like literal prompt save cleanly without mutating draft/undo/attachments.
            const exact1024 = "á".repeat(512)
            saveCustomReplyStyle(chat, exact1024, true)
            compare(scene.replyStyles[scene.chatId], { Kind: "custom", Prompt: exact1024 })
            const htmlPrompt = "Phong cách <b>riêng</b>\n\t& \"code\""
            saveCustomReplyStyle(chat, htmlPrompt, true)
            compare(scene.replyStyles[scene.chatId], { Kind: "custom", Prompt: htmlPrompt })

            compare(requests("turn:").length, 0, "reply style selection must never auto-send turn:")
            compare(requests("queue:").length, 0, "reply style selection must never auto-queue:")
            compare(chat.stagedCount, 1, "reply style selection must not mutate staged attachments")
            compare(composer.text, "hello world", "reply style selection must not mutate composer text")
            compare(composer.cursorPosition, 5, "reply style selection must not mutate cursorPosition")
            compare(composer.canUndo, true, "reply style selection must preserve native undo stack")
            composer.forceActiveFocus()
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            verify(composer.text !== "hello world", "Ctrl+Z must still undo typed text after reply style changes")

            // Destroy while open leaves no leaked overlay.
            openReplyStylePopup(chat, false)
            tab.source = ""
            wait(40)
            if (T.Overlay.overlay)
                compare(T.Overlay.overlay.children.filter(c => c.visible).length, 0, "destroy must not leak open overlay")
        }

        // 16. Existing chat async style-get/style-set with realistic delay, save failure handling,
        // per-chat isolation, and lagging style-get reads (same-chat & cross-chat) never clobbering newer selection.
        function test_reply_style_async_persistence_save_failure_and_lagging_reads() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = scene.chatId
            const chatB = scene.otherChatId
            scene.replyStyles = {}
            scene.replyStyles[chatA] = { Kind: "professional" }
            scene.replyStyles[chatB] = { Kind: "custom", Prompt: "Ưu tiên <b>ví dụ</b>" }
            scene.delayWhen = req => (req.indexOf("style-get:") === 0 || req.indexOf("style-set:") === 0) ? 70 : 0

            let chat = loadTab(560, 472, false)
            tryVerify(() => requests("style-get:").length >= 1, 2000,
                "existing desktop chat must read persisted style via async style-get:")
            const gets = parsedStyleGets()
            compare(Object.keys(gets[0]), ["Chat"], "style-get: payload must contain exact Chat key only")
            compare(gets[0].Chat, chatA)
            tryVerify(() => scene.activeTimers.length === 0, 1500, "delayed style-get: must complete")
            waitLayout(chat)

            // Verify delayed persisted style is reflected in popup and sent on turn:.
            let pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Chuyên nghiệp").row),
                "loaded chatA must mark 'Chuyên nghiệp' checked")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            composerOf(chat).text = "Kiểm tra tải chậm"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "professional" },
                "turn must send chatA's persisted professional style")
            returnToReady(chat)

            // Save failure (preset & custom) must show error and must NOT show persisted success or change active style.
            scene.styleSetFail = true
            let failPop = openReplyStylePopup(chat, false).popup
            scene.sent = []
            mouseClick(findMenuRow(failPop, "aiReplyStyleRow", "Lập trình viên").labelItem)
            tryVerify(() => requests("style-set:").length === 1 && scene.activeTimers.length === 0 && !chat.pending, 2500)
            waitLayout(chat)
            const presetErr = visibleStyleErrorText(chat, failPop).toLowerCase()
            verify(presetErr.indexOf("không") !== -1 || presetErr.indexOf("lỗi") !== -1
                || presetErr.indexOf("thất bại") !== -1 || presetErr.indexOf("chưa") !== -1,
                "failed preset style-set: must show error feedback, got: '" + presetErr + "'")
            if (!failPop.opened)
                failPop = openReplyStylePopup(chat, false).popup
            verify(!isChoiceChecked(findMenuRow(failPop, "aiReplyStyleRow", "Lập trình viên").row),
                "failed style-set: must not mark 'Lập trình viên' as persisted")
            verify(isChoiceChecked(findMenuRow(failPop, "aiReplyStyleRow", "Chuyên nghiệp").row),
                "failed style-set: must keep prior 'Chuyên nghiệp' checked")

            // Custom save failure also must not show persisted success.
            mouseClick(findMenuRow(failPop, "aiReplyStyleRow", "Tùy chỉnh").labelItem)
            tryVerify(() => find(failPop, "aiReplyStylePromptInput", true) !== null, 1000)
            setInputValue(find(failPop, "aiReplyStylePromptInput", true), "Tùy chỉnh lỗi", failPop)
            scene.sent = []
            mouseClick(find(failPop, "aiReplyStyleSave", true))
            tryVerify(() => requests("style-set:").length === 1 && scene.activeTimers.length === 0 && !chat.pending, 2500)
            waitLayout(chat)
            const customErr = visibleStyleErrorText(chat, failPop).toLowerCase()
            verify(customErr.indexOf("không") !== -1 || customErr.indexOf("lỗi") !== -1
                || customErr.indexOf("thất bại") !== -1 || customErr.indexOf("chưa") !== -1,
                "failed custom style-set: must show error feedback, got: '" + customErr + "'")
            if (failPop.opened) {
                failPop.close()
                tryCompare(failPop, "visible", false, 500)
            }
            scene.styleSetFail = false

            composerOf(chat).text = "Sau lỗi lưu"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "professional" },
                "after failed saves, next turn must still use prior persisted 'professional'")
            returnToReady(chat)

            // Same-chat lagging style-get: must NOT clobber newer style-set: selection.
            scene.delayWhen = null
            scene.replyStyles[chatA] = { Kind: "concise" }
            tab.source = ""
            wait(20)
            scene.sent = []
            scene.holdWhen = req => req.indexOf("style-get:") === 0
            chat = loadTab(560, 472, false)
            tryVerify(() => requests("style-get:").length === 1 && scene.held.length === 1, 2000,
                "reloaded chatA must issue async style-get:")
            scene.holdWhen = null
            pickReplyStylePreset(chat, "Lập trình viên", true, false)
            compare(scene.replyStyles[chatA], { Kind: "developer" })
            // Now deliver the lagging style-get: snapshot (which still carries old 'concise').
            wait(50)
            scene.flushHeld()
            waitLayout(chat)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").row),
                "lagging same-chat style-get: must not clobber newer 'Lập trình viên' selection")
            pop.close()
            composerOf(chat).text = "Không bị ghi đè cùng chat"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "developer" })
            returnToReady(chat)

            // Cross-chat lagging style-get(chatA) must NOT clobber chatB's own style.
            tab.source = ""
            wait(20)
            scene.sent = []
            scene.holdWhen = req => req.indexOf("style-get:") === 0 && req.indexOf(chatA) !== -1
            chat = loadTab(560, 472, false)
            tryVerify(() => scene.held.length === 1, 2000, "chatA style-get: must be held")
            chat.openChat(chatB)
            tryVerify(() => !chat.pending && chat.viewedChat === chatB, 2000)
            tryVerify(() => parsedStyleGets().some(g => g.Chat === chatB), 2000,
                "switching to chatB must fetch chatB's own style-get:")
            waitLayout(chat)
            // Deliver lagging chatA style-get: (developer) after chatB loaded its custom style.
            scene.holdWhen = null
            scene.flushHeld()
            waitLayout(chat)
            composerOf(chat).text = "Tin của chatB"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "custom", Prompt: "Ưu tiên <b>ví dụ</b>" },
                "lagging style-get(chatA) must not clobber chatB's own custom style")
        }

        // 17. Wire payloads on turn/queue (separate from QuickAction & Text), per-send snapshots when selection
        // changes, omit on default, edited & streaming-resubmitted turns, share/secret confirmation,
        // no hidden style leak in UI, and synthetic Continue omits ReplyStyle.
        function test_reply_style_turn_queue_edit_resubmit_share_snapshot_and_no_leak() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.replyStyles[scene.chatId] = { Kind: "concise" }
            const chat = loadTab(560, 472, false)
            wait(40)
            const composer = composerOf(chat)

            // 1) Side-by-side QuickAction + ReplyStyle on manual turn:; unpinned QuickAction clears, ReplyStyle persists.
            pickPreset(chat, "Dịch")
            composer.text = "Câu hỏi 1"
            scene.sent = []
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && chat.phase === "streaming", 2000)
            const t1 = parsedTurns()[0]
            compare(t1.Text, "Câu hỏi 1")
            verify(typeof t1.QuickAction === "string" && t1.QuickAction.length > 0 && t1.QuickAction !== "Dịch")
            compare(t1.ReplyStyle, { Kind: "concise" },
                "manual turn must send separate ReplyStyle alongside QuickAction and Text")
            compare(Object.prototype.hasOwnProperty.call(t1.ReplyStyle, "Prompt"), false)
            compare(find(chat, "aiQuickActionChip", true), null, "unpinned QuickAction must still clear on ack")
            const rendered1 = textsIn(find(chat, "transcript", true)).join("\n")
            verify(rendered1.indexOf("Trả lời ngắn gọn") === -1 && rendered1.indexOf("ReplyStyle") === -1,
                "rendered transcript must never show hidden reply style")

            // 2) Queued payloads: side-by-side QuickAction + per-send snapshot as style changes while streaming + omit on default.
            pickPreset(chat, "Tóm tắt")
            composer.text = "Chờ 1"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            const q1 = parsedQueues()[0]
            compare(q1.Text, "Chờ 1")
            verify(typeof q1.QuickAction === "string" && q1.QuickAction.length > 0)
            compare(q1.ReplyStyle, { Kind: "concise" }, "queued item Q1 must snapshot concise ReplyStyle")

            // Change style while Q1 is still queued -> Q2 snapshots custom, Q1's sent payload stayed concise.
            saveCustomReplyStyle(chat, "STYLE_Q2_SECRET", true)
            composer.text = "Chờ 2"
            scene.sent = []
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            const q2 = parsedQueues()[0]
            compare(q2.ReplyStyle, { Kind: "custom", Prompt: "STYLE_Q2_SECRET" },
                "queued item Q2 must snapshot updated custom ReplyStyle")
            compare(scene.acceptedQueues[0].ReplyStyle, { Kind: "concise" },
                "earlier queued item snapshot must remain concise after style switch")

            const queuedTexts = findAll(chat, "queuedMessage", true).map(q => textsIn(q).join("\n")).join("\n")
            verify(queuedTexts.indexOf("Trả lời ngắn gọn") === -1 && queuedTexts.indexOf("STYLE_Q2_SECRET") === -1,
                "queued bubbles must never expose hidden style wording")

            // Switch to default -> Q3 and next manual turn OMIT ReplyStyle completely.
            pickReplyStylePreset(chat, "Mặc định", true, false)
            composer.text = "Chờ 3"
            scene.sent = []
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedQueues().length === 1 && !chat.pending, 2000)
            compare(Object.prototype.hasOwnProperty.call(parsedQueues()[0], "ReplyStyle"), false,
                "default ReplyStyle must be omitted from queue: payload")

            clearQueueAndReady(chat)
            composer.text = "Thường mặc định"
            scene.sent = []
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(Object.prototype.hasOwnProperty.call(parsedTurns()[0], "ReplyStyle"), false,
                "default ReplyStyle must be omitted from turn: payload")

            // 3) Edited turn AND streaming-resubmitted edited turn include ReplyStyle (while QuickAction stays omitted).
            returnToReady(chat)
            pickReplyStylePreset(chat, "Lập trình viên", true, false)
            pickPreset(chat, "Dịch")
            composer.text = "Nháp giữ"
            chat.enqueue('edit:{"Chat":"' + scene.chatId + '","Message":2}')
            tryVerify(() => !chat.pending && chat.editingActive && chat.editSynced, 2000)
            composer.forceActiveFocus()
            composer.text = "Câu đầu đã sửa"
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && !chat.editingActive, 2000)
            compare(parsedTurns()[0].Edits, 2)
            compare(parsedTurns()[0].QuickAction || "", "", "edited turn must omit QuickAction")
            compare(parsedTurns()[0].ReplyStyle, { Kind: "developer" },
                "edited turn must include current ReplyStyle")

            // Streaming edit resubmit via 'Gửi lại' (cancel -> auto-resend).
            chat.enqueue('edit:{"Chat":"' + scene.chatId + '","Message":2}')
            tryVerify(() => !chat.pending && chat.editingActive && chat.editSynced
                && find(chat, "aiEditStrip", true) !== null, 2000)
            composer.forceActiveFocus()
            composer.text = "Câu đầu gửi lại"
            waitLayout(chat)
            const resendBtn = findStripAction(chat, "Gửi lại")
            verify(resendBtn !== null && resendBtn.enabled, "'Gửi lại' must be enabled while streaming")
            scene.sent = []
            mouseClick(resendBtn)
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && !chat.editingActive, 2500)
            compare(parsedTurns()[0].Edits, 2)
            compare(parsedTurns()[0].Text, "Câu đầu gửi lại")
            compare(parsedTurns()[0].QuickAction || "", "")
            compare(parsedTurns()[0].ReplyStyle, { Kind: "developer" },
                "streaming-resubmitted edited turn must include ReplyStyle")

            // 4) Share consent + secret confirmation preserves snapshotted ReplyStyle on both turn: and queue:.
            returnToReady(chat)
            saveCustomReplyStyle(chat, "STYLE_SHARE_SNAP", true)
            scene.shareAccepted = false
            scene.staged = [scene.makeItem("sec1", "text", "keys.env", "secret")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)

            composer.text = "Tệp bí mật"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => chat.shareNoticeMode === "consent" && find(chat, "aiShareCancel", true) !== null, 2000)
            find(chat, "aiShareCancel", true).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false, 1000)

            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            clickShareConfirm(chat)
            tryVerify(() => chat.shareNoticeMode === "secret" && find(chat, "aiShareConfirm", true) !== null, 2000)
            clickShareConfirm(chat)
            tryVerify(() => !chat.pending && chat.phase === "streaming" && !chat.shareNoticeOpen, 2000)
            const confTurn = parsedTurns().filter(t => t.Confirm === true)
            compare(confTurn.length, 1)
            compare(confTurn[0].ReplyStyle, { Kind: "custom", Prompt: "STYLE_SHARE_SNAP" },
                "confirmed turn: must preserve snapshotted ReplyStyle across consent+secret")

            scene.staged = [scene.makeItem("qsec1", "text", "token.env", "secret")]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)
            composer.text = "Chờ bí mật"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => chat.shareNoticeMode === "secret" && find(chat, "aiShareConfirm", true) !== null, 2000)
            clickShareConfirm(chat)
            tryVerify(() => !chat.pending && !chat.shareNoticeOpen, 2000)
            const confQueue = parsedQueues().filter(q => q.Confirm === true)
            compare(confQueue.length, 1)
            compare(confQueue[0].ReplyStyle, { Kind: "custom", Prompt: "STYLE_SHARE_SNAP" },
                "confirmed queue: must preserve snapshotted ReplyStyle across secret confirmation")

            // 5) Synthetic Continue ('Tiếp tục') must NEVER include or clear ReplyStyle.
            scene.brokerState = "ready"
            scene.liveChatId = ""
            scene.staged = []
            scene.queueMsgs = []
            scene.queueDirty = true
            scene.blocks = [
                { ID: 20, Conversation: 1, Role: "user", Kind: "text", Text: "Viết dài", Message: 20, Editable: true },
                { ID: 21, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một phần",
                  Message: 21, Ended: Date.now(), Millis: 2000, Status: "limit", Rating: "" }
            ]
            scene.viewNo += 1
            chat.pollNow()
            tryVerify(() => !chat.pending && find(chat, "answerContinue", true) !== null, 2000)
            scene.sent = []
            mouseClick(find(chat, "answerContinue", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].Text, "Tiếp tục")
            compare(Object.prototype.hasOwnProperty.call(parsedTurns()[0], "ReplyStyle"), false,
                "synthetic Continue must never include ReplyStyle")
            returnToReady(chat)
            composer.text = "Sau Tiếp tục"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "custom", Prompt: "STYLE_SHARE_SNAP" },
                "synthetic Continue must not clear chat's active ReplyStyle")
        }

        // 18. Unidentified (new) chat: zero style-get/set on empty ID, RAM survival across popup reload,
        // first-turn promotion persistence, and clearing on chat-new / chat-delete / delete-all / logout / closed.
        function test_reply_style_unidentified_chat_reload_promotion_and_session_isolation() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = scene.chatId
            const chatPromoted = scene.nextNewChatId
            scene.chatId = ""
            scene.blocks = []
            let chat = loadTab(560, 472, false)
            compare(requests("style-get:").length, 0, "unidentified chat must never call style-get:")
            compare(requests("style-set:").length, 0, "unidentified chat must never call style-set:")

            // Select custom style on unidentified chat -> no style-get/set, survives popup reload in session RAM.
            const newPrompt = "STYLE_NEW_CHAT_RAM"
            saveCustomReplyStyle(chat, newPrompt, false)
            compare(requests("style-get:").length, 0, "selecting style on empty chat ID must not call style-get:")
            compare(requests("style-set:").length, 0, "selecting style on empty chat ID must not call style-set:")

            tab.source = ""
            wait(20)
            chat = loadTab(560, 472, false)
            compare(requests("style-get:").length, 0, "reloaded unidentified chat must not call style-get:")
            let pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Tùy chỉnh").row),
                "unidentified chat style must survive popup reload in session RAM")
            pop.close()

            // First turn sends ReplyStyle; broker persists it at promotion to chatPromoted.
            composerOf(chat).text = "Câu đầu cuộc mới"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending && chat.viewedChat === chatPromoted, 2000)
            compare(parsedTurns()[0].Chat, "")
            compare(parsedTurns()[0].ReplyStyle, { Kind: "custom", Prompt: newPrompt },
                "first turn on unidentified chat must send RAM ReplyStyle")
            compare(scene.replyStyles[chatPromoted], { Kind: "custom", Prompt: newPrompt })

            // New chat ('Cuộc mới') starts clean (no leaked style, zero style-get/set on empty ID).
            returnToReady(chat)
            scene.sent = []
            mouseClick(find(chat, "aiHeaderNew", true))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(requests("style-get:").length, 0, "chat-new must not call style-get: on empty ID")
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "brand-new chat must start with 'Mặc định'")
            pop.close()

            // Explicit chat-new clears an unsent unidentified selection back to Mặc định.
            pickReplyStylePreset(chat, "Chuyên nghiệp", false, false)
            scene.sent = []
            mouseClick(find(chat, "aiHeaderNew", true))
            tryVerify(() => requests("chat-new").length === 1 && !chat.pending && chat.viewedChat === "", 2000)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "clicking Cuộc mới must clear unsent unidentified style")
            pop.close()

            // Reopening promoted chat fetches its persisted style via style-get:.
            scene.sent = []
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            tryVerify(() => parsedStyleGets().some(g => g.Chat === chatPromoted), 2000)
            waitLayout(chat)
            composerOf(chat).text = "Tiếp tục cuộc đã lưu"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => parsedTurns().length === 1 && !chat.pending, 2000)
            compare(parsedTurns()[0].ReplyStyle, { Kind: "custom", Prompt: newPrompt })
            returnToReady(chat)

            // Deletion clears deleted chat's cached/stored style while leaving other chats intact; delete-all clears saved chats.
            scene.replyStyles[chatA] = { Kind: "detailed" }
            chat.openChat(chatA)
            tryVerify(() => !chat.pending && chat.viewedChat === chatA, 2000)
            wait(40)
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            wait(40)
            chat.enqueue("chat-delete:" + JSON.stringify({ IDs: [chatA], Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            chat.openChat(chatA)
            tryVerify(() => !chat.pending && chat.viewedChat === chatA, 2000)
            wait(40)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "deleted chat must clear its style back to 'Mặc định'")
            pop.close()

            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            wait(40)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Tùy chỉnh").row),
                "deleting chatA must keep chatPromoted style intact")
            pop.close()

            chat.enqueue("chat-delete-all:" + JSON.stringify({ Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            chat.openChat(chatPromoted)
            tryVerify(() => !chat.pending && chat.viewedChat === chatPromoted, 2000)
            wait(40)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "chat-delete-all must clear saved chat styles")
            pop.close()

            // Session isolation: logout (disconnected -> aiConnectMenuItem preserved -> connect) & closed clear RAM styles.
            mouseClick(find(chat, "aiHeaderNew", true))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            pickReplyStylePreset(chat, "Ngắn gọn", false, false)
            chat.enqueue("logout")
            tryVerify(() => !chat.pending && chat.phase === "disconnected", 2000)
            const discMenu = openSettingsMenu(chat, false).menu
            verify(find(discMenu.contentItem, "aiConnectMenuItem", true) !== null,
                "disconnected settings menu must preserve aiConnectMenuItem")
            discMenu.close()
            chat.enqueue("connect")
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "logout/disconnect must clear unidentified session RAM style")
            pop.close()

            pickReplyStylePreset(chat, "Chi tiết", false, false)
            scene.brokerState = "closed"
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)
            tab.source = ""
            wait(20)
            scene.brokerState = "ready"
            chat = loadTab(560, 472, false)
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Mặc định").row),
                "closed session must clear unidentified session RAM style")
            pop.close()
        }

        // 19. Combined 4096 UTF-8 byte budget joining [resolved style, QuickAction unless identical, text]
        // by "\n\n": custom + distinct QuickAction, identical dedup, and exact preset wording on turn: & queue:.
        function test_reply_style_combined_utf8_budget_turn_and_queue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const style512 = "á".repeat(256)    // 512 UTF-8 bytes
            const qa512 = "é".repeat(256)       // 512 UTF-8 bytes (distinct)
            const same1024 = "á".repeat(512)    // 1024 UTF-8 bytes (exact custom/QA max)
            compare(scene.utf8Bytes(style512), 512)
            compare(scene.utf8Bytes(qa512), 512)
            compare(scene.utf8Bytes(same1024), 1024)

            // 512 + 2 + 512 + 2 + 3068 = 4096 exact; +1 = 4097 (while QA+text alone is only 3583 <= 4096).
            const textExact3 = "ó".repeat(1534)
            const textOver3 = textExact3 + "a"
            scene.replyStyles[scene.chatId] = { Kind: "custom", Prompt: style512 }
            scene.quickTemplates = [
                { Name: "QA 512", Prompt: qa512 },
                { Name: "QA 1024 Same", Prompt: same1024 }
            ]

            const chat = loadTab(560, 472, false)
            wait(40)
            const composer = composerOf(chat)

            // (a) 3-part custom style + distinct QuickAction + text on turn: and queue:.
            pickCustom(chat, "QA 512")
            composer.text = textOver3
            scene.sent = []
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedTurns.length, 0,
                "4097 combined UTF-8 bytes ([style, QuickAction, text]) must not be accepted on turn:")
            compare(composer.text, textOver3, "over-budget turn must preserve composer text")
            verify(find(chat, "aiQuickActionChip", true) !== null, "over-budget turn must preserve quick action chip")
            const fbTurn = visibleErrorText(chat)
            verify(fbTurn.indexOf("quá dài") !== -1 || fbTurn.indexOf("4096") !== -1,
                "over-budget combined turn must explain 4096-byte limit, got: '" + fbTurn + "'")

            composer.text = textExact3
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedTurns.length === 1 && !chat.pending && chat.phase === "streaming", 2000)
            compare(scene.acceptedTurns[0].ReplyStyle, { Kind: "custom", Prompt: style512 })
            compare(scene.acceptedTurns[0].QuickAction, qa512)

            // Queue mode with 3-part combined budget.
            pickCustom(chat, "QA 512")
            composer.text = textOver3
            scene.sent = []
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedQueues.length, 0,
                "4097 combined UTF-8 bytes ([style, QuickAction, text]) must not enqueue")
            const fbQueue = visibleErrorText(chat)
            verify(fbQueue.indexOf("quá dài") !== -1 || fbQueue.indexOf("4096") !== -1,
                "over-budget combined queue must explain 4096-byte limit, got: '" + fbQueue + "'")

            composer.text = textExact3
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedQueues.length === 1 && !chat.pending, 2000)
            compare(scene.acceptedQueues[0].ReplyStyle, { Kind: "custom", Prompt: style512 })
            compare(scene.acceptedQueues[0].QuickAction, qa512)

            // (b) Identical custom style == QuickAction deduplicates QA: 1024 + 2 + 3070 = 4096 exact succeeds.
            clearQueueAndReady(chat)
            saveCustomReplyStyle(chat, same1024, true)
            pickCustom(chat, "QA 1024 Same")
            const textDedupExact = "é".repeat(1535) // 3070 bytes
            const textDedupOver = textDedupExact + "a"
            composer.text = textDedupOver
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedTurns.length, 1, "4097 dedup combined bytes must not send turn:")
            composer.text = textDedupExact
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedTurns.length === 2 && !chat.pending && chat.phase === "streaming", 2000)

            pickCustom(chat, "QA 1024 Same")
            composer.text = textDedupOver
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedQueues.length, 1, "4097 dedup combined bytes must not enqueue")
            composer.text = textDedupExact
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedQueues.length === 2 && !chat.pending, 2000)

            // (c) Exact preset wording ('concise' -> 'Trả lời ngắn gọn, đúng trọng tâm.') boundary on turn: & queue:.
            clearQueueAndReady(chat)
            compare(find(chat, "aiQuickActionChip", true), null)
            pickReplyStylePreset(chat, "Ngắn gọn", true, false)
            const conciseBytes = scene.utf8Bytes("Trả lời ngắn gọn, đúng trọng tâm.")
            const textPresetExact = "a".repeat(4096 - conciseBytes - 2)
            const textPresetOver = textPresetExact + "a"
            composer.text = textPresetOver
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedTurns.length, 2, "4097 preset combined bytes must not send turn:")
            composer.text = textPresetExact
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedTurns.length === 3 && !chat.pending && chat.phase === "streaming", 2000)

            composer.text = textPresetOver
            if (find(chat, "aiSend", true).enabled) {
                mouseClick(find(chat, "aiSend", true))
                tryVerify(() => !chat.pending, 2000)
            }
            compare(scene.acceptedQueues.length, 2, "4097 preset combined bytes must not enqueue")
            composer.text = textPresetExact
            waitSwapGuard(chat)
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.acceptedQueues.length === 3 && !chat.pending, 2000)
        }

        // 20. Deleting another chat must not hang active read/save; failed save during held read
        // must not discard the pending read.
        function test_reply_style_delete_other_chat_and_failed_save_while_held_read() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = scene.chatId
            const chatB = scene.otherChatId

            // (a) Deleting another chat while style-get: is held on chatB must NOT hang replyStyleLoading.
            scene.chatId = chatB
            scene.replyStyles = {}
            scene.replyStyles[chatA] = { Kind: "concise" }
            scene.replyStyles[chatB] = { Kind: "detailed" }
            scene.holdWhen = req => req.indexOf("style-get:") === 0 && req.indexOf(chatB) !== -1
            let chat = loadTab(560, 472, false)
            tryVerify(() => scene.held.length === 1 && chat.replyStyleLoading, 2000,
                "chatB style-get: must be held")
            scene.holdWhen = null
            chat.enqueue("chat-delete:" + JSON.stringify({ IDs: [chatA], Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            scene.flushHeld()
            tryVerify(() => !chat.replyStyleLoading, 1000,
                "deleting another chat must not leave chatB style-get: stuck loading")
            let pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Chi tiết").row),
                "chatB must finish loading its 'Chi tiết' style after deleting unrelated chatA")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            // (b) Deleting another chat while style-set: is held on chatB must NOT hang replyStyleSaving.
            scene.holdWhen = req => req.indexOf("style-set:") === 0
            pop = openReplyStylePopup(chat, false).popup
            mouseClick(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").labelItem)
            tryVerify(() => scene.held.length === 1 && chat.replyStyleSaving, 2000,
                "chatB style-set: must be held")
            scene.holdWhen = null
            chat.enqueue("chat-delete:" + JSON.stringify({ IDs: [chatA], Run: scene.runId }))
            tryVerify(() => !chat.pending, 2000)
            scene.flushHeld()
            tryVerify(() => !chat.replyStyleSaving, 1000,
                "deleting another chat must not leave chatB style-set: stuck saving")
            tryCompare(pop, "visible", false, 1000,
                "chatB style-set: must still complete and close popup after unrelated delete")
            compare(scene.replyStyles[chatB], { Kind: "developer" })
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").row),
                "chatB must show saved 'Lập trình viên' after unrelated delete")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            // (c) Failed style-set: during a held style-get: must NOT discard the pending read.
            tab.source = ""
            wait(20)
            AiDraft.clear()
            scene.chatId = chatA
            scene.replyStyles = {}
            scene.replyStyles[chatA] = { Kind: "concise" }
            scene.sent = []
            scene.holdWhen = req => req.indexOf("style-get:") === 0
            chat = loadTab(560, 472, false)
            tryVerify(() => scene.held.length === 1 && chat.replyStyleLoading, 2000,
                "chatA style-get: must be held")
            scene.holdWhen = null
            scene.styleSetFail = true
            pop = openReplyStylePopup(chat, false).popup
            mouseClick(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").labelItem)
            tryVerify(() => requests("style-set:").length === 1 && !chat.replyStyleSaving, 2000)
            scene.styleSetFail = false
            scene.flushHeld()
            tryVerify(() => !chat.replyStyleLoading, 1000)
            waitLayout(chat)
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Ngắn gọn").row),
                "failed save while read is held must still let held style-get: load persisted 'Ngắn gọn'")
            verify(visibleStyleErrorText(chat, pop).length > 0, "save error must stay visible after held read arrives")
            pop.close()
            tryCompare(pop, "visible", false, 500)
        }

        // 21. Pending first-turn promotion preserves newer unidentified selection (persisting via style-set:,
        // and never showing unpersisted success on save failure) and closes any stale custom editor across chat changes.
        function test_reply_style_pending_promotion_selection_and_no_stale_editor() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatPromoted = scene.nextNewChatId

            // (a) Newer style selected while first turn is pending persists on promotion; open custom editor closes.
            scene.chatId = ""
            scene.blocks = []
            let chat = loadTab(560, 472, false)
            pickReplyStylePreset(chat, "Ngắn gọn", false, false)

            scene.holdWhen = req => req.indexOf("turn:") === 0
            composerOf(chat).text = "Câu đầu đang gửi"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.held.length === 1 && chat.viewedChat === "", 2000,
                "first turn on unidentified chat must be held pending promotion")
            scene.holdWhen = null

            pickReplyStylePreset(chat, "Lập trình viên", false, false)
            let pop = openReplyStylePopup(chat, false).popup
            mouseClick(findMenuRow(pop, "aiReplyStyleRow", "Tùy chỉnh").labelItem)
            tryVerify(() => find(pop, "aiReplyStylePromptInput", true) !== null, 1000)
            setInputValue(find(pop, "aiReplyStylePromptInput", true), "STALE_ACROSS_PROMOTE", pop)

            scene.flushHeld()
            tryVerify(() => chat.viewedChat === chatPromoted && !chat.pending, 2000)
            tryCompare(pop, "visible", false, 1000,
                "chat promotion must close stale open custom editor popup")
            compare(find(chat, "aiReplyStylePromptInput", true), null,
                "no stale custom editor input may survive chat change")
            tryVerify(() => parsedStyleSets().some(s => s.Chat === chatPromoted && s.Style.Kind === "developer")
                && !chat.replyStyleSaving, 2000,
                "newer style selected during pending first turn must persist via style-set: on promotion")
            compare(scene.replyStyles[chatPromoted], { Kind: "developer" })
            pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").row),
                "promoted chat must keep newer 'Lập trình viên' selection")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            // (b) If promoted style-set: fails, UI must NOT show unpersisted success and must surface error.
            tab.source = ""
            wait(20)
            AiDraft.clear()
            scene.resetBroker()
            scene.chatId = ""
            scene.nextNewChatId = "d".repeat(32)
            scene.blocks = []
            chat = loadTab(560, 472, false)
            pickReplyStylePreset(chat, "Ngắn gọn", false, false)
            scene.holdWhen = req => req.indexOf("turn:") === 0
            composerOf(chat).text = "Câu đầu lỗi lưu sau"
            scene.sent = []
            mouseClick(find(chat, "aiSend", true))
            tryVerify(() => scene.held.length === 1 && chat.viewedChat === "", 2000)
            scene.holdWhen = null
            pickReplyStylePreset(chat, "Lập trình viên", false, false)
            scene.styleSetFail = true
            scene.flushHeld()
            tryVerify(() => chat.viewedChat === "d".repeat(32)
                && parsedStyleSets().some(s => s.Chat === "d".repeat(32) && s.Style.Kind === "developer")
                && !chat.replyStyleSaving, 2000)
            scene.styleSetFail = false
            verify(visibleErrorText(chat).length > 0, "failed background promotion style-set: must surface an error")
            pop = openReplyStylePopup(chat, false).popup
            verify(!isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").row),
                "failed promotion style-set: must not mark 'Lập trình viên' as persisted")
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Ngắn gọn").row),
                "failed promotion style-set: must keep broker-persisted 'Ngắn gọn'")
            pop.close()
            tryCompare(pop, "visible", false, 500)
        }

        // 22. Async state lifecycle: poll-driven disconnected -> reconnect reloads style,
        // and helperLost resets held style-set/style-get so revive recovers cleanly.
        function test_reply_style_async_lifecycle_poll_disconnect_and_helper_lost() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = scene.chatId
            scene.replyStyles = {}
            scene.replyStyles[chatA] = { Kind: "developer" }
            const chat = loadTab(560, 472, false)
            tryVerify(() => parsedStyleGets().some(g => g.Chat === chatA) && !chat.replyStyleLoading, 2000)

            // (a) Poll-driven disconnected -> reconnect on same chat must reload persisted style.
            scene.brokerState = "disconnected"
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "disconnected", 2000)
            scene.sent = []
            chat.enqueue("connect")
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            tryVerify(() => parsedStyleGets().some(g => g.Chat === chatA) && !chat.replyStyleLoading, 2000,
                "reconnecting after poll-driven disconnected must reload persisted style via style-get:")
            let pop = openReplyStylePopup(chat, false).popup
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Lập trình viên").row),
                "reloaded style after reconnect must restore 'Lập trình viên'")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            // (b) helperLost during held style-set: must reset replyStyleSaving and allow fresh save after revive.
            scene.holdWhen = req => req.indexOf("style-set:") === 0
            pop = openReplyStylePopup(chat, false).popup
            mouseClick(findMenuRow(pop, "aiReplyStyleRow", "Chuyên nghiệp").labelItem)
            tryVerify(() => scene.held.length === 1 && chat.replyStyleSaving, 2000)
            chat.serviceChanged(false)
            compare(chat.replyStyleSaving, false, "helperLost must reset replyStyleSaving")
            compare(chat.replyStyleLoading, false, "helperLost must reset replyStyleLoading")
            tryCompare(pop, "visible", false, 500, "helperLost must close replyStylePopup")
            scene.holdWhen = null
            scene.flushHeld()
            wait(20)
            compare(chat.currentReplyStyle, { Kind: "developer" },
                "abandoned helper save reply must not apply after helperLost")
            scene.replyStyles[chatA] = { Kind: "developer" }
            chat.serviceChanged(true)
            tryVerify(() => !chat.pending && !chat.helperGone && chat.hasHydrated, 2000)
            tryVerify(() => !chat.replyStyleLoading, 2000)
            pickReplyStylePreset(chat, "Chuyên nghiệp", true, false)
            compare(scene.replyStyles[chatA], { Kind: "professional" })
        }

        // 23. Custom editor typed-text focus, Tab/Backtab/Escape/Return keyboard access on custom buttons,
        // Accessible names, inline validation & compact 360x350 bounds, load-error retry, and no hidden prompt leak.
        function test_reply_style_custom_keyboard_focus_errors_and_retry() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = scene.chatId
            scene.replyStyles = {}
            scene.replyStyles[chatA] = { Kind: "concise" }
            scene.styleGetFail = true

            const chat = loadTab(360, 350, false)
            tryVerify(() => requests("style-get:").length >= 1 && !chat.replyStyleLoading, 2000)
            // Initial load failed -> open popup, see error & Retry button; clear failure and retry via keyboard.
            let opened = openReplyStylePopup(chat, true)
            let pop = opened.popup
            tryVerify(() => !chat.replyStyleLoading, 2000)
            const retryBtn = find(pop, "aiReplyStyleRetry", true)
            verify(retryBtn !== null && retryBtn.visible && retryBtn.enabled,
                "failed style-get: must show accessible retry button aiReplyStyleRetry")
            verify(String(retryBtn.Accessible.name || "").length > 0, "retry button must expose Accessible.name")
            scene.styleGetFail = false
            scene.sent = []
            retryBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("style-get:").length === 1 && !chat.replyStyleLoading, 2000)
            waitLayout(chat)
            verify(isChoiceChecked(findMenuRow(pop, "aiReplyStyleRow", "Ngắn gọn").row),
                "keyboard retry must load persisted 'Ngắn gọn'")
            pop.close()
            tryCompare(pop, "visible", false, 500)

            // Keyboard open -> navigate to 'Tùy chỉnh' -> Return -> immediate typed text focus (no extra click).
            opened = openReplyStylePopup(chat, true)
            pop = opened.popup
            const customRow = findMenuRow(pop, "aiReplyStyleRow", "Tùy chỉnh").row
            for (let i = 0; i < 10 && !isRowMarked(customRow); ++i)
                keyClick(Qt.Key_Down)
            verify(isRowMarked(customRow), "Down must reach 'Tùy chỉnh'")
            keyClick(Qt.Key_Return)
            const pInput = find(pop, "aiReplyStylePromptInput", true)
            const pCancel = find(pop, "aiReplyStyleCancel", true)
            const pSave = find(pop, "aiReplyStyleSave", true)
            verify(pInput && pCancel && pSave, "custom editor controls must exist immediately")
            compare(pInput.activeFocus, true, "opening 'Tùy chỉnh' must focus aiReplyStylePromptInput immediately")
            verify(String(pCancel.Accessible.name || "").indexOf("Hủy") !== -1,
                "aiReplyStyleCancel must expose Accessible.name 'Hủy'")
            verify(String(pSave.Accessible.name || "").indexOf("Lưu") !== -1,
                "aiReplyStyleSave must expose Accessible.name 'Lưu'")

            // Type directly without manually calling forceActiveFocus().
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_B)
            compare(pInput.text, "ab", "typed keys must go straight into aiReplyStylePromptInput")

            // Tab moves focus from promptInput to Cancel (must not insert '\t' into promptInput).
            keyClick(Qt.Key_Tab)
            compare(pCancel.activeFocus, true, "Tab from promptInput must focus aiReplyStyleCancel")
            compare(pInput.text, "ab", "Tab navigation must not insert literal tab into promptInput")

            // Backtab returns focus to promptInput cleanly.
            keyClick(Qt.Key_Backtab)
            compare(pInput.activeFocus, true, "Backtab from Cancel must return focus to promptInput")
            keyClick(Qt.Key_Tab)
            compare(pCancel.activeFocus, true)

            // Escape on Cancel closes ONLY the custom form back to choice list (popup stays open).
            keyClick(Qt.Key_Escape)
            tryVerify(() => find(pop, "aiReplyStylePromptInput", true) === null, 500)
            compare(pop.visible, true, "Escape from custom Cancel button must return to choice list, not dismiss popup")

            // Reopen custom form via Return, submit invalid empty via keyboard Return on Save -> inline error & bounds.
            keyClick(Qt.Key_Return)
            const pInput2 = find(pop, "aiReplyStylePromptInput", true)
            const pCancel2 = find(pop, "aiReplyStyleCancel", true)
            const pSave2 = find(pop, "aiReplyStyleSave", true)
            verify(pInput2 && pCancel2 && pSave2)
            compare(pInput2.activeFocus, true)
            keyClick(Qt.Key_Tab)
            compare(pCancel2.activeFocus, true)
            keyClick(Qt.Key_Tab)
            compare(pSave2.activeFocus, true, "Tab from Cancel must focus aiReplyStyleSave")
            scene.sent = []
            keyClick(Qt.Key_Return)
            waitLayout(chat)
            compare(requests("style-set:").length, 0, "blank custom prompt must not call style-set:")
            compare(pop.visible, true, "validation error must keep popup open")
            verify(visibleStyleErrorText(chat, pop).indexOf("trống") !== -1,
                "blank submit via keyboard must show inline validation error")
            verifyPopupInside(chat, pop, "custom-error-360")

            // Tab back to promptInput, type valid prompt, Tab -> Cancel -> Save, Return submits & restores gear focus.
            keyClick(Qt.Key_Tab)
            compare(pInput2.activeFocus, true, "Tab from Save must wrap focus back to promptInput")
            for (const ch of "SECRET_KB_PROMPT")
                keyClick(ch)
            compare(pInput2.text, "SECRET_KB_PROMPT")
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Tab)
            compare(pSave2.activeFocus, true)
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("style-set:").length === 1 && !chat.replyStyleSaving, 2000)
            tryCompare(pop, "visible", false, 1000, "keyboard Save must close popup on success")
            tryCompare(opened.gear, "activeFocus", true, 500, "keyboard custom Save must return focus to aiHeaderSettings")
            tryCompare(opened.gear, "visualFocus", true, 500, "keyboard custom Save must restore visualFocus on gear")
            compare(scene.replyStyles[chatA], { Kind: "custom", Prompt: "SECRET_KB_PROMPT" })

            // Verify hidden custom prompt is NOT leaked into settings menu or header.
            const sm = openSettingsMenu(chat, false).menu
            const menuJoined = textsIn(sm.contentItem).join("\n")
            compare(menuJoined.indexOf("SECRET_KB_PROMPT"), -1, "settings menu must never leak custom style prompt")
            sm.close()
            tryCompare(sm, "visible", false, 500)
            const headerJoined = textsIn(find(chat, "aiHeader", true)).join("\n")
            compare(headerJoined.indexOf("SECRET_KB_PROMPT"), -1, "header must never leak custom style prompt")
        }
    }
}
