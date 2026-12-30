import QtQuick
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// End-to-end tab tests for editing a sent message, older-helper fallback,
// reload recovery, keyboard/IME behaviour, held-turn bubbles, and drawing.
Item {
    id: scene
    width: 660
    height: 540

    property var sent: []
    property var held: []
    property bool hold: false
    property var holdWhen: null
    property var override: null
    property int hostEscapes: 0

    // Stateful fake broker matching interface.md and the four rules.
    property bool legacyBroker: false
    property bool desktopMode: true
    property string brokerState: "ready"
    property int viewNo: 1
    property string chatId: "a".repeat(32)
    property string otherChatId: "b".repeat(32)
    property string chatAccess: "open"
    property bool archived: false
    property bool canEditServer: true
    property string runId: "1".repeat(32)
    property bool shareAccepted: true
    property var blocks: []
    property var messageTexts: ({})
    property var messageFiles: ({})
    property var staged: []
    property var aside: []
    property var draftsByChat: ({})
    property var editing: null
    property var turnStatus: null
    property bool canRecordServer: false
    property var recordingState: null
    property int nextMsgId: 10
    property int nextBlockId: 10

    Loader {
        id: tab
        width: 366
        height: 350
        Keys.onEscapePressed: scene.hostEscapes += 1
    }

    Loader {
        id: tabB
        x: 0
        y: 0
        z: -1
        width: 366
        height: 350
        visible: false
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
        hostEscapes = 0
        legacyBroker = false
        desktopMode = true
        brokerState = "ready"
        viewNo = 1
        chatId = "a".repeat(32)
        chatAccess = "open"
        archived = false
        canEditServer = true
        runId = "1".repeat(32)
        shareAccepted = true
        staged = []
        aside = []
        draftsByChat = ({})
        editing = null
        turnStatus = null
        canRecordServer = false
        recordingState = null
        nextMsgId = 10
        nextBlockId = 10
        blocks = [
            { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ đầu", Message: 2, Editable: true },
            { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời đầu", Message: 3, Status: "done" },
            { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ hai", Message: 4, Editable: true },
            { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời hai", Message: 5, Status: "done" }
        ]
        messageTexts = { 2: "Câu cũ đầu", 4: "Câu cũ hai" }
        messageFiles = ({})
    }

    function makeItem(id, name, warn) {
        return { ID: id, Kind: "text", Name: name, Bytes: 12, Warn: warn || "" }
    }

    function cloneItems(list) {
        return (list || []).map(it => Object.assign({}, it))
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
                extra.CanEdit = canEditServer && !archived && chatAccess === "open" && chatId.length > 0
            return { value: JSON.stringify(viewPayload(extra)) }
        }
        if (req.indexOf("edit:") === 0) {
            if (legacyBroker)
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            const body = JSON.parse(req.slice(5))
            const text = messageTexts[body.Message]
            if (!canEditServer || archived || chatAccess !== "open" || body.Chat !== chatId || !text)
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
            }
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "chat-new" || req === "chat-carry") {
            const carried = req === "chat-carry" && !editing && chatId.length > 0 && staged.length > 0
            endBrokerEdit()
            draftsByChat[chatId] = carried ? [] : staged
            chatId = ""
            staged = carried ? staged : []
            viewNo += 1
            return { value: JSON.stringify(viewPayload({ Carried: carried })) }
        }
        if (req.indexOf("chat-delete:") === 0) {
            endBrokerEdit()
            staged = []
            chatId = ""
            viewNo += 1
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "logout") {
            endBrokerEdit()
            staged = []
            draftsByChat = ({})
            chatId = ""
            viewNo += 1
            brokerState = desktopMode ? "disconnected" : "closed"
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "connect") {
            brokerState = "ready"
            viewNo += 1
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "share-accept") {
            shareAccepted = true
            return { value: JSON.stringify(viewPayload()) }
        }
        if (req === "folders" || req.indexOf("find:") === 0) {
            return { value: JSON.stringify(viewPayload({ Folders: [], Matches: [], Partial: false })) }
        }
        if (req.indexOf("history:") === 0) {
            return { value: JSON.stringify({
                Run: runId,
                Rev: 1,
                Archived: 0,
                Total: 1,
                Next: "",
                Rows: [{ ID: chatId, Title: "Cuộc đầu", Model: "Hydrogen", Time: "10:00", Group: "today", Pinned: false, State: "current" }]
            }) }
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
            if ((body.Edits || 0) !== target || (body.Chat && body.Chat !== chatId))
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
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
        name: "EditMessage"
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
            tabB.source = ""
            tabB.visible = false
            wait(0)
            AiDraft.clear()
        }

        function loadTab(width, height, dark) {
            tab.width = width || 366
            tab.height = height || 350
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

        function findAll(node, name, visibleOnly, out, seen) {
            out = out || []
            seen = seen || new Set()
            if (!node || seen.has(node))
                return out
            seen.add(node)
            if (node.objectName === name && (!visibleOnly || node.visible !== false))
                out.push(node)
            const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
            for (const list of lists) {
                if (!list)
                    continue
                for (let i = 0; i < list.length; ++i) {
                    const child = list[i]
                    if (child)
                        findAll(child, name, visibleOnly, out, seen)
                }
            }
            return out
        }

        function find(node, name, visibleOnly) {
            const list = findAll(node, name, visibleOnly !== false)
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
                const kids = cur.children || []
                for (let i = 0; i < kids.length; ++i)
                    stack.push(kids[i])
                if (cur.contentItem)
                    stack.push(cur.contentItem)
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

        function requests(prefix) {
            return scene.sent.filter(r => r.indexOf(prefix) === 0)
        }

        function findCancelEditAction(chat) {
            const strip = find(chat, "aiEditStrip", true)
            if (!strip)
                return null
            const actions = findAll(strip, "aiStripAction", true)
            for (let i = 0; i < actions.length; ++i) {
                if (actions[i].text === "Hủy sửa")
                    return actions[i]
            }
            return null
        }

        function test_poll_edit_and_older_helper() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // 1. Current helper: uses poll:edit:, CanEdit stays true across non-poll replies (Rule 1).
            let chat = loadTab(366, 350, false)
            verify(requests("poll:edit:").length >= 1)
            const panel = panelOf(chat)
            compare(panel.canEdit, true)
            // Non-poll reply without CanEdit must not change CanEdit.
            chat.enqueue("folders")
            tryVerify(() => !chat.pending && requests("folders").length === 1, 2000)
            compare(panel.canEdit, true)

            // 2. Older helper: refuses poll:edit: with InvalidAction -> silent fallback to poll:, no pencil, no error.
            tab.source = ""
            tab.visible = true
            tabB.source = ""
            tabB.visible = false
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.legacyBroker = true
            chat = loadTab(366, 350, false)
            compare(requests("poll:edit:").length, 1)
            verify(requests("poll:").some(r => r === "poll:0:0"))
            compare(chat.phase, "ready")
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)
            compare(panelOf(chat).canEdit, false)
            const bubble = findAll(chat, "userBubble", true)[0]
            mouseMove(bubble, 8, 8)
            wait(50)
            compare(findAll(chat, "editMessage", false).length, 0)
            // Subsequent polls stay on legacy poll: without retrying poll:edit:.
            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("poll:").length === 1, 2000)
            compare(requests("poll:edit:").length, 0)
            // Sending works normally on older helper.
            const c = composerOf(chat)
            c.text = "Hỏi cũ"
            chat.submit()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            compare(requests("turn:").length, 1)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, undefined)
        }

        function test_pencil_disabled_while_opening_and_invalid_edit_refusal() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const panel = panelOf(chat)
            const c = composerOf(chat)

            // Disable pencil while a turn is opening (Rule 3).
            c.text = "Tin đang mở"
            scene.hold = true
            chat.submit()
            compare(panel.canEdit, false, "pencil must be disabled while turn is opening")
            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    const tok = JSON.parse(req.slice(5)).Token
                    scene.brokerState = "connecting"
                    scene.turnStatus = { Token: tok, State: "opening" }
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            scene.flushHeld()
            compare(panel.canEdit, false, "pencil stays disabled while turn state is opening")

            // Streaming answer (turn taken): pencil works again while answer streams.
            scene.override = null
            scene.brokerState = "streaming"
            scene.turnStatus = { Token: JSON.parse(requests("turn:")[0].slice(5)).Token, State: "sent" }
            scene.hold = false
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming" && !chat.turnUnsettled, 2000)
            compare(panel.canEdit, true, "pencil works while an answer streams")

            // Back to ready; InvalidEdit refusal is harmless (composer, draft and aside unchanged, one quiet notice).
            scene.brokerState = "ready"
            scene.turnStatus = null
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            c.text = "Bản nháp giữ nguyên"
            c.cursorPosition = 5
            scene.override = req => req.indexOf("edit:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            scene.sent = []
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && requests("edit:").length === 1, 2000)
            compare(c.text, "Bản nháp giữ nguyên")
            compare(AiDraft.get(scene.chatId).text, "Bản nháp giữ nguyên")
            compare(Object.keys(AiDraft.aside), [])
            compare(find(chat, "aiEditStrip", true), null)
            compare(chat.dockNoticeLines.length, 1)
            compare(chat.dockNoticeLines[0], chat.actionRefusedText)
        }

        function test_refused_edit_keeps_text_edit_and_aside_data() {
            return [{ tag: "full", reason: "full" }, { tag: "start", reason: "start" }, { tag: "secret", reason: "secret" }]
        }

        function test_refused_edit_keeps_text_edit_and_aside(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.staged = [scene.makeItem("f1", "nhap.txt")]
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Bản nháp ban đầu"
            c.cursorPosition = 4

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Câu cũ đầu")
            compare(chat.stagedCount, 0)

            c.text = "Câu đã sửa"
            c.cursorPosition = c.text.length
            scene.sent = []

            if (d.tag === "secret") {
                // Attach a secret file while editing, hit SecretWarning, confirm -> keeps Edits: 2.
                scene.staged = [scene.makeItem("sec1", "key.txt", "secret")]
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)
                let asked = 0
                scene.override = req => {
                    if (req.indexOf("turn:") === 0 && asked++ === 0)
                        return { error: "com.macosglass.IslandAI1.Error.SecretWarning" }
                    return undefined
                }
                chat.submit()
                tryVerify(() => !chat.pending && chat.shareNoticeMode === "secret", 2000)
                compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
                chat.acceptShareNotice(false)
                tryVerify(() => !chat.pending && !chat.turnUnsettled && requests("turn:").length === 2, 2000)
                compare(JSON.parse(requests("turn:")[1].slice(5)).Edits, 2)
                compare(c.text, "Bản nháp ban đầu")
                compare(find(chat, "aiEditStrip", true), null)
                return
            }

            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    const tok = JSON.parse(req.slice(5)).Token
                    scene.turnStatus = { Token: tok, State: "refused", Reason: d.reason }
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            chat.submit()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
            compare(c.text, "Câu đã sửa", "refused edit must keep text in composer")
            verify(find(chat, "aiEditStrip", true) !== null, "edit must stay on after refusal")
            compare(findAll(chat, "editedMark", true).length, 0, "no mark after refusal")
            compare(AiDraft.aside[scene.chatId].text, "Bản nháp ban đầu")

            // Cancelling afterwards restores both the draft text and the aside file.
            scene.override = null
            scene.turnStatus = null
            const cancelBtn = findCancelEditAction(chat)
            verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
            mouseClick(cancelBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Bản nháp ban đầu")
            compare(c.cursorPosition, 4)
            compare(chat.stagedCount, 1)
        }

        function test_second_pencil_keeps_first_aside() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.staged = [scene.makeItem("f1", "truoc.txt")]
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp ban đầu"
            c.cursorPosition = 4

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Câu cũ đầu")
            c.text = "Đang sửa dở"
            chat.attachUrls(["file:///tmp/them.txt"])
            tryVerify(() => !chat.pending && chat.stagedCount === 1, 2000)

            // Press pencil on the second message: first aside draft and file are kept.
            clickPencil(chat, 1)
            tryVerify(() => !chat.pending && c.text === "Câu cũ hai", 2000)
            compare(c.cursorPosition, "Câu cũ hai".length)
            compare(AiDraft.aside[scene.chatId].text, "Nháp ban đầu")
            compare(AiDraft.aside[scene.chatId].cursor, 4)
            compare(chat.stagedCount, 1)

            // Cancel restores first draft and puts aside file before the newly attached file.
            const cancelBtn = findCancelEditAction(chat)
            verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
            mouseClick(cancelBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Nháp ban đầu")
            compare(c.cursorPosition, 4)
            compare(chat.stagedNames(), ["truoc.txt", "them.txt"])
        }

        function test_leaving_conversation_ends_edit_without_leak_data() {
            return ["open-other", "new", "carry", "delete", "sign-out", "disconnect"].map(tag => ({ tag: tag }))
        }

        function test_leaving_conversation_ends_edit_without_leak(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = d.tag !== "sign-out"
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp cuộc A"
            c.cursorPosition = 5

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Sửa dở cuộc A"

            if (d.tag === "open-other")
                verify(chat.openChat(scene.otherChatId))
            else if (d.tag === "new")
                verify(chat.newChat(false))
            else if (d.tag === "carry")
                verify(chat.newChat(true))
            else if (d.tag === "delete")
                verify(chat.enqueue("chat-delete:" + JSON.stringify({ IDs: [scene.chatId] })))
            else
                verify(chat.enqueue("logout"))

            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "", d.tag + ": no text of edited conversation may land in another")
            compare(Object.keys(AiDraft.aside), [])
            if (d.tag === "delete" || d.tag === "sign-out")
                compare(AiDraft.get("a".repeat(32)).text, "")
            else
                compare(AiDraft.get("a".repeat(32)).text, "Nháp cuộc A")
        }

        function test_helper_ends_while_editing_data() {
            return [{ tag: "plain", ime: false }, { tag: "composing", ime: true }]
        }

        function test_helper_ends_while_editing(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp để riêng"
            c.cursorPosition = 4

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Đang sửa"
            c.cursorPosition = c.text.length
            if (d.ime)
                chat.preedit = " thêm"

            chat.serviceOwned = false
            chat.serviceChanged(false)
            compare(find(chat, "aiEditStrip", true), null)

            if (d.ime) {
                compare(c.text, "Đang sửa", "must not overwrite composing text")
                c.text = "Đang sửa thêm"
                chat.preedit = ""
                wait(0)
                compare(c.text, "Đang sửa thêm\n\nNháp để riêng")
            } else {
                compare(c.text, "Đang sửa\n\nNháp để riêng")
            }
            compare(Object.keys(AiDraft.aside), [])
        }

        function test_multiline_attachments_and_multiblock_message() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.blocks = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Đoạn một", Message: 2, Editable: false },
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Đoạn hai\n📎 anh.png", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đã xem", Message: 3, Status: "done" }
            ]
            scene.messageTexts = { 2: "Đoạn một\nĐoạn hai" }
            scene.messageFiles = { 2: true }

            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const bubbles = findAll(chat, "userBubble", true)
            compare(bubbles.length, 2)
            // First block of multi-block message has no pencil.
            mouseMove(bubbles[0], 8, 8)
            wait(30)
            compare(findAll(chat, "editMessage", true).length, 0)

            // Last block has the pencil and opens the exact typed text once without attachment lines.
            clickPencil(chat, 1)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Đoạn một\nĐoạn hai")
            compare(c.cursorPosition, c.text.length)
            const strip = find(chat, "aiEditStrip", true)
            compare(strip.text, "Đang sửa tin đã gửi · tệp cũ không gửi kèm")

            // Sending marks only the last block of message 2.
            c.text = "Đoạn đã sửa"
            chat.submit()
            tryVerify(() => !chat.pending && !chat.turnUnsettled && findAll(chat, "editedMark", true).length === 1, 2000)
            const list = find(chat, "transcript", false)
            compare(findAll(list.itemAtIndex(0), "editedMark", true).length, 0)
            compare(findAll(list.itemAtIndex(1), "editedMark", true).length, 1)
        }

        function test_escape_and_cancel_give_draft_back_and_ime_escape() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // Long transcript so we can scroll up and verify pressing pencil scrolls nowhere.
            const many = []
            for (let i = 1; i <= 12; ++i) {
                many.push({ ID: i * 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu " + i, Message: i * 2, Editable: true })
                many.push({ ID: i * 2 + 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp " + i + "\nDòng thêm", Message: i * 2 + 1, Status: "done" })
                scene.messageTexts[i * 2] = "Câu " + i
            }
            scene.blocks = many
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            const list = find(chat, "transcript", false)
            // Scroll to the top of the conversation.
            list.contentY = list.originY
            waitForPolish(chat)
            const yBefore = list.contentY

            c.text = "Nháp đang gõ"
            c.cursorPosition = 4

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(list.contentY, yBefore, "pressing pencil must scroll nowhere")
            compare(c.activeFocus, true, "composer must have focus after pressing pencil")
            compare(c.text, "Câu 1")
            compare(c.cursorPosition, c.text.length)

            // Clicking Hủy sửa gives the draft back and keeps focus in the composer.
            const cancelBtn = findCancelEditAction(chat)
            verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
            mouseClick(cancelBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Nháp đang gõ")
            compare(c.cursorPosition, 4)
            compare(c.activeFocus, true, "composer must keep focus after Hủy")

            // Edit again: Escape order (1. open menu / @ list, 2. IME composing, 3. edit).
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.activeFocus, true)

            // Open @ mention popup -> Escape closes @ list first, edit stays on.
            c.insert(c.text.length, " @")
            tryVerify(() => chat.mentionOpen, 1000)
            scene.sent = []
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "mentionOpen", false, 1000)
            verify(find(chat, "aiEditStrip", true) !== null, "first Escape must close @ list, not edit")
            compare(requests("edit-end").length, 0)

            // Escape while IME is composing belongs to the IME, not the edit.
            chat.preedit = "gõ"
            keyClick(Qt.Key_Escape)
            wait(30)
            verify(find(chat, "aiEditStrip", true) !== null, "Escape while composing must not cancel edit")
            compare(requests("edit-end").length, 0)
            chat.preedit = ""

            // Plain Escape cancels the edit, gives draft back, keeps composer focused, and does not leak to host.
            scene.hostEscapes = 0
            keyClick(Qt.Key_Escape)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Nháp đang gõ")
            compare(c.cursorPosition, 4)
            compare(c.activeFocus, true, "composer must keep focus after Escape")
            compare(scene.hostEscapes, 0)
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

        function test_input_method_order_data() {
            return ["preedit-text-flag", "flag-text-preedit", "text-preedit-sticky"].map(tag => ({ tag }))
        }

        function test_input_method_order(d) {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, true, false)
            scene.editing = { Message: 2 }
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.editingMessage === 2)
            compare(requests("edit:"), [])
            for (const signal of d.tag.split("-")) {
                if (signal === "preedit")
                    ime.preeditText = ""
                else if (signal === "flag")
                    ime.inputMethodComposing = false
                else if (signal === "text")
                    c.insert(4, "chào")
                if (ime.preeditText || c.text === "xin  nhé")
                    compare(requests("edit:"), [], "no reload before both preedit and text settle")
            }
            tryCompare(c, "text", "Câu cũ đầu", 500)
            compare(AiDraft.aside[scene.chatId].text, "xin chào nhé")
            compare(requests("edit:").length, 1)
        }

        function test_input_method_mention() {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, false, false)
            c.text = "@ba"
            c.cursorPosition = 3
            compare(chat.mentionOpen, true)
            const popup = find(chat, "aiMention", false)
            ime.preeditText = "o"
            compare(popup.composing, true)
            ime.preeditText = ""
            compare(popup.composing, false)
            keyClick(Qt.Key_Escape)
            compare(chat.mentionOpen, false)
        }

        function test_word_started_while_pencil_pending() {
            const chat = loadTab()
            const c = composerOf(chat)
            scene.hold = true
            clickPencil(chat, 0)
            compare(requests("edit:").length, 1)
            const ime = installInput(chat, c, true, false)
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending)
            compare(c.text, "xin  nhé", "the reply must not replace a word in progress")
            compare(c.cursorPosition, 4)
            compare(chat.editSynced, false)
            ime.preeditText = ""
            c.insert(4, "chào")
            tryCompare(c, "text", "Câu cũ đầu")
            compare(requests("edit:").length, 1)
            compare(AiDraft.aside[scene.chatId].text, "xin chào nhé")
            chat.cancelEdit()
            tryCompare(c, "text", "xin chào nhé")
        }

        function test_text_arrives_before_cursor_reset() {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, true, false)
            chat.commitInput = () => c.insert(c.cursorPosition, ime.preeditText)
            keyClick(Qt.Key_Return)
            tryVerify(() => requests("turn:").length === 1, 500)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Text, "xin chào nhé")
            compare(ime.preeditText, "")
            compare(c.text, "")
        }

        function test_input_method_send_data() {
            const rows = []
            for (const kind of ["new", "follow-up", "correction"])
                for (const action of ["Return", "Enter", "Send"])
                    for (const word of ["committed", "underlined"])
                        for (const method of ["silent", "sync"])
                            rows.push({ tag: [kind, action, word, method].join("-"), kind, action,
                                        underlined: word === "underlined", sync: method === "sync" })
            return rows
        }

        function test_input_method_send(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            if (d.kind === "new") {
                scene.chatId = ""
                scene.blocks = []
            }
            if (d.kind === "correction")
                scene.brokerState = "streaming"
            const chat = loadTab()
            const c = composerOf(chat)
            const send = find(chat, "aiSend")
            if (d.kind === "correction") {
                clickPencil(chat, 0)
                tryVerify(() => !chat.pending && chat.editSynced)
                compare(send.showStopButton, true)
                scene.brokerState = "ready"
                chat.pollNow()
                tryVerify(() => !chat.pending && !send.showStopButton)
            }
            const ime = installInput(chat, c, d.underlined, d.sync)
            verify(send.enabled)
            compare(c.activeFocus, true)
            scene.sent = []
            if (d.action === "Send")
                mouseClick(send)
            else
                keyClick(d.action === "Return" ? Qt.Key_Return : Qt.Key_Enter)
            if (d.underlined && !d.sync) {
                compare(requests("turn:"), [])
                compare(ime.preeditText, "chào")
            } else {
                compare(requests("turn:").length, 1)
            }
            tryVerify(() => !chat.pending && !chat.turnUnsettled && !chat.composing, 500)
            wait(10)
            compare(requests("turn:").length, 1, "lit Send must dispatch once without a focus change")
            const payload = JSON.parse(requests("turn:")[0].slice(5))
            compare(payload.Text, "xin chào nhé")
            compare(payload.Chat, scene.chatId)
            compare(payload.Edits || 0, d.kind === "correction" ? 2 : 0)
            compare(ime.commits, d.underlined ? 1 : 0)
            compare(ime.preeditText, "")
            compare(chat.composing, false)
            compare(c.text, "")
            compare(AiDraft.get(chat.currentDraftKey()).text, "")
        }

        function test_edit_input_method_newline_data() {
            return [true, false].map(underlined => ({ tag: underlined ? "underlined" : "committed", underlined }))
        }

        function test_edit_input_method_newline(d) {
            const chat = loadTab()
            clickPencil(chat, 0)
            tryVerify(() => chat.editSynced && !chat.pending)
            const c = composerOf(chat)
            const ime = installInput(chat, c, d.underlined, false)
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            tryCompare(c, "text", "xin chào\n nhé", 500)
            compare(c.cursorPosition, 9)
            compare(ime.preeditText, "")
            compare(requests("turn:"), [])
            verify(chat.editSynced)
        }

        function test_input_method_leave_data() {
            return ["pencil", "cancel", "escape", "hide"].map(tag => ({ tag }))
        }

        function test_input_method_leave(d) {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, d.tag === "pencil" || d.tag === "hide", false)
            if (d.tag === "hide") {
                chat.visible = false
                compare(ime.preeditText, "")
                compare(AiDraft.get(scene.chatId).text, "xin chào nhé")
                compare(AiDraft.get(scene.chatId).cursor, 8)
                return
            }
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && !chat.composing, 500)
            compare(c.text, "Câu cũ đầu")
            compare(AiDraft.aside[scene.chatId].text, "xin chào nhé")
            if (d.tag === "cancel") {
                ime.preeditText = " thêm"
                const cancelBtn = findCancelEditAction(chat)
                verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
                mouseClick(cancelBtn)
            } else {
                keyClick(Qt.Key_Escape)
            }
            tryVerify(() => !chat.pending && !chat.composing, 500)
            compare(requests("edit-end").length, 1)
            compare(ime.preeditText, "")
            compare(c.text, "xin chào nhé")
            compare(c.cursorPosition, 8)
            compare(requests("turn:"), [])
        }

        function test_second_enter_reuses_the_commit_request() {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, true, false)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)
            compare(ime.commits, 1)
            tryVerify(() => requests("turn:").length === 1, 500)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Text, "xin chào nhé")
            compare(c.text, "")
        }

        function test_timeout_leaves_a_changed_document_alone() {
            const chat = loadTab()
            const c = composerOf(chat)
            const ime = installInput(chat, c, true, false)
            keyClick(Qt.Key_Return)
            compare(ime.commits, 1)
            c.insert(c.length, "!")
            verify(chat.sendWanted.length > 0)
            tryCompare(chat, "sendWanted", "", 500)
            compare(ime.preeditText, "chào")
            compare(c.text, "xin  nhé!")
            compare(c.cursorPosition, 4)
            compare(requests("turn:"), [])
        }

        function test_changed_while_waiting_data() {
            return ["send", "shift", "pencil", "cancel", "retyped"].map(tag => ({ tag }))
        }

        function test_changed_while_waiting(d) {
            const chat = loadTab()
            const c = composerOf(chat)
            if (d.tag === "cancel") {
                clickPencil(chat, 0)
                tryVerify(() => chat.editSynced)
            }
            const ime = installInput(chat, c, true, false)
            scene.sent = []
            if (d.tag === "pencil")
                clickPencil(chat, 0)
            else if (d.tag === "cancel")
                chat.cancelEdit()
            else
                keyClick(Qt.Key_Return, d.tag === "shift" ? Qt.ShiftModifier : Qt.NoModifier)
            compare(ime.commits, 1)
            verify(chat.sendWanted.length > 0)
            ime.preeditText = "chào bạn"
            if (d.tag === "retyped")
                ime.preeditText = "chào"
            wait(200)
            if (d.tag === "retyped") {
                compare(requests("turn:"), [])
                compare(ime.preeditText, "chào")
                compare(c.text, "xin  nhé")
                compare(chat.sendWanted, "")
                return
            }
            compare(chat.sendWanted, "")
            compare(c.text, "xin  nhé")
            compare(ime.preeditText, "chào bạn")
            c.insert(4, ime.preeditText)
            ime.preeditText = ""
            wait(0)
            compare(c.text, "xin chào bạn nhé")
            compare(requests("turn:"), [])
            compare(requests("edit:"), [])
            compare(requests("edit-end"), [])
        }

        function test_enter_sends_edit_once_and_shift_enter_breaks_line() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp giữ lại"
            c.cursorPosition = 4

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.activeFocus, true)

            // Shift+Enter inserts a line break without sending.
            scene.sent = []
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            compare(c.text, "Câu cũ đầu\n")
            compare(requests("turn:").length, 0)
            c.insert(c.text.length, "Dòng hai")

            // Double Enter while turn reply is held sends exactly one turn with Edits: 2.
            scene.hold = true
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)
            compare(requests("turn:").length, 1)
            const payload = JSON.parse(requests("turn:")[0].slice(5))
            compare(payload.Text, "Câu cũ đầu\nDòng hai")
            compare(payload.Edits, 2)
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && !chat.turnUnsettled && findAll(chat, "editedMark", true).length === 1, 2000)
            compare(c.text, "Nháp giữ lại", "aside draft returns once after sent")
            compare(Object.keys(AiDraft.aside), [])
        }

        function test_crossing_edit_poll_and_lost_reply() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp chờ"
            c.cursorPosition = 4

            // 1. An edit: queued behind a poll must lock Send so Enter cannot cross with Edits: 0.
            scene.hold = true
            chat.pollNow()
            clickPencil(chat, 0)
            compare(chat.sendLocked, true, "queued edit: must lock Send")
            c.forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(requests("turn:").length, 0, "Enter must not send while edit: is queued")
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Câu cũ đầu")

            // 2. Two polls (More: true then More: false) crossing an edit Send keep Edits: 2 and return draft once.
            c.text = "Câu sửa hai poll"
            const baseLen = scene.blocks.length
            const extraB1 = { ID: 8, Conversation: 1, Role: "notice", Kind: "info", Text: "Trang 1" }
            const extraB2 = { ID: 9, Conversation: 1, Role: "notice", Kind: "info", Text: "Trang 2" }
            scene.blocks = scene.blocks.concat([extraB1, extraB2])
            let pollCount = 0
            scene.override = req => {
                if (req.indexOf("poll:") === 0 && pollCount < 2) {
                    pollCount += 1
                    const b = pollCount === 1 ? [extraB1] : [extraB2]
                    const extra = { Next: (baseLen + pollCount) + ":0", More: pollCount === 1, Blocks: b, CanEdit: true }
                    return { value: JSON.stringify(scene.viewPayload(extra)) }
                }
                return undefined
            }
            scene.hold = true
            scene.sent = []
            chat.pollNow()
            chat.submit()
            compare(requests("turn:").length, 0, "turn waits behind in-flight poll")
            scene.flushOne() // poll 1 with More: true -> dispatches poll 2
            compare(requests("poll:").length, 2)
            compare(requests("turn:").length, 0, "turn waits for second poll too")
            scene.flushOne() // poll 2 with More: false -> dispatches turn: with Edits: 2
            compare(requests("turn:").length, 1)
            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
            scene.override = null
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            compare(c.text, "Nháp chờ")
            compare(Object.keys(AiDraft.aside), [])

            // 3. edit-end queued behind a poll also locks Send.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            scene.hold = true
            scene.sent = []
            chat.pollNow()
            chat.cancelEdit(true)
            compare(chat.sendLocked, true, "queued edit-end must lock Send")
            c.forceActiveFocus()
            keyClick(Qt.Key_Return)
            compare(requests("turn:").length, 0)
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Nháp chờ")

            // 4. Edit sent, then reply is lost while helper actually stored it -> draft returns ONCE.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Câu sửa lưu được"
            scene.hold = true
            scene.sent = []
            chat.submit()
            compare(requests("turn:").length, 1)
            // Helper stores it on disk before dying, so the reply never comes back.
            scene.blocks = scene.blocks.concat([
                { ID: 20, Conversation: 1, Role: "user", Kind: "text", Text: "Câu sửa lưu được", Message: 20, Editable: true, Edits: 2 }
            ])
            scene.blocks[0] = Object.assign({}, scene.blocks[0], { Edited: true })
            scene.editing = null
            scene.held = []
            scene.hold = false
            chat.serviceOwned = false
            chat.serviceChanged(false)
            compare(chat.turnLost, true)
            // Helper comes back with a new run; page settles the lost edit turn -> draft returns ONCE.
            scene.runId = "2".repeat(32)
            scene.viewNo = 5
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.turnUnsettled && !chat.pending, 2000)
            compare(c.text, "Nháp chờ", "draft must return exactly once after lost sent reply")
            compare(Object.keys(AiDraft.aside), [])

            // 5. Edit sent, then reply is lost and helper did NOT store it -> correction + aside both kept.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Câu sửa chưa kịp lưu"
            scene.hold = true
            scene.sent = []
            chat.submit()
            compare(requests("turn:").length, 1)
            scene.editing = null
            scene.held = []
            scene.hold = false
            chat.serviceOwned = false
            chat.serviceChanged(false)
            scene.runId = "3".repeat(32)
            scene.viewNo = 6
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.turnUnsettled && !chat.pending, 2000)
            compare(c.text, "Câu sửa chưa kịp lưu\n\nNháp chờ")
            compare(Object.keys(AiDraft.aside), [])
        }

        function test_no_pencil_for_voice_archived_readonly_data() {
            return [
                { tag: "voice-clip", blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "📎 Ghi âm.wav", Message: 2, Editable: false }], access: "open", archived: false },
                { tag: "archived", blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Tin lưu trữ", Message: 2, Editable: true }], access: "open", archived: true },
                { tag: "ended", blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Tin cũ", Message: 2, Editable: true }], access: "ended", archived: false },
                { tag: "damaged", blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Tin hỏng", Message: 2, Editable: true }], access: "damaged", archived: false },
                { tag: "failed", blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Tin lỗi", Message: 2, Editable: true }], access: "failed", archived: false }
            ]
        }

        function test_no_pencil_for_voice_archived_readonly(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.blocks = d.blocks
            scene.chatAccess = d.access
            scene.archived = d.archived
            const chat = loadTab(366, 350, false)
            const bubble = find(chat, "userBubble", true)
            verify(bubble !== null)
            mouseMove(bubble, 8, 8)
            wait(30)
            compare(findAll(chat, "editMessage", false).length, 0)
        }

        function test_reload_editing_without_text() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // Case A: AiDraft still has the edit -> goes on with it, does not send edit: again.
            scene.messageFiles = { 2: true }
            let chat = loadTab(366, 350, false)
            let c = composerOf(chat)
            c.text = "Nháp giữ"
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Đã sửa nửa chừng"

            tab.source = ""
            wait(0)
            scene.sent = []
            chat = loadTab(366, 350, false)
            c = composerOf(chat)
            compare(requests("edit:").length, 0, "reloaded tab with AiDraft.aside must not re-ask edit:")
            compare(c.text, "Đã sửa nửa chừng")
            const strip = find(chat, "aiEditStrip", true)
            verify(strip !== null)
            compare(strip.text, "Đang sửa tin đã gửi · tệp cũ không gửi kèm")
            compare(AiDraft.aside[scene.chatId].text, "Nháp giữ")

            // Case B: AiDraft lost the edit (e.g. fresh process) while composer has unsent text -> re-asks edit: and keeps composer text aside.
            tab.source = ""
            tab.visible = true
            tabB.source = ""
            tabB.visible = false
            wait(0)
            AiDraft.clear()
            AiDraft.set(scene.chatId, "Chữ vừa gõ", 10)
            scene.sent = []
            chat = loadTab(366, 350, false)
            c = composerOf(chat)
            tryVerify(() => !chat.pending && requests("edit:").length === 1 && c.text === "Câu cũ đầu", 2000)
            compare(AiDraft.aside[scene.chatId].text, "Chữ vừa gõ", "composer text must never be lost on reload edit sync")
            verify(find(chat, "aiEditStrip", true) !== null)
            // Cancelling returns the preserved composer text.
            const cancelBtn = findCancelEditAction(chat)
            verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
            mouseClick(cancelBtn)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "Chữ vừa gõ")
        }

        function test_held_turn_bubble_when_lost_or_question_data() {
            return [{ tag: "lost" }, { tag: "question" }]
        }

        function test_held_turn_bubble_when_lost_or_question(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            if (d.tag === "question")
                scene.staged = [scene.makeItem("f1", "ghi.txt")]
            let chat = loadTab(366, 350, false)
            let c = composerOf(chat)
            c.text = "Tin bị giữ"
            scene.hold = true
            chat.submit()
            // Type a new draft so giveBack does not return "Tin bị giữ" to the composer.
            c.text = "Tin kế tiếp"

            if (d.tag === "question") {
                scene.override = req => req.indexOf("turn:") === 0
                    ? { error: "com.macosglass.IslandAI1.Error.ConsentRequired" } : undefined
                scene.hold = false
                scene.flushHeld()
                tryVerify(() => !chat.pending && chat.shareNoticeMode === "consent", 2000)
                const bubble = find(chat, "pendingUserBubble", true)
                verify(bubble !== null, "held question turn must keep its bubble")
                compare(find(bubble, "pendingUserText", true).text, "Tin bị giữ")
                compare(find(chat, "sendingStatus", true).text, "Chưa xác nhận")
                // Cancelling returns both texts to composer and drops the bubble.
                chat.closeShareNotice(true, false)
                compare(find(chat, "pendingUserBubble", true), null)
                compare(c.text, "Tin bị giữ\n\nTin kế tiếp")
                return
            }

            // Lost turn: helper dies while "Tin kế tiếp" is in composer -> bubble stays marked unconfirmed.
            scene.held = []
            scene.hold = false
            chat.serviceOwned = false
            chat.serviceChanged(false)
            compare(chat.turnLost, true)
            let bubble = find(chat, "pendingUserBubble", true)
            verify(bubble !== null, "held lost turn must keep its bubble")
            compare(find(bubble, "pendingUserText", true).text, "Tin bị giữ")
            compare(find(chat, "sendingStatus", true).text, "Chưa xác nhận")
            compare(c.text, "Tin kế tiếp")

            // Survives a tab reload until the helper comes back.
            tab.source = ""
            wait(0)
            scene.hold = true
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            chat = tab.item
            chat.availableHeight = 350
            chat.phase = "ready"
            waitForPolish(chat)
            bubble = find(chat, "pendingUserBubble", true)
            verify(bubble !== null, "held lost turn bubble must survive reload")
            compare(find(chat, "sendingStatus", true).text, "Chưa xác nhận")

            // Once helper answers without storing it, text returns to composer and bubble disappears.
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => chat.hasHydrated && !chat.turnUnsettled && !chat.pending, 2000)
            compare(find(chat, "pendingUserBubble", true), null)
            compare(composerOf(chat).text, "Tin bị giữ\n\nTin kế tiếp")
        }

        function test_drawing_and_keyboard_sizes_and_themes_data() {
            const rows = []
            for (const w of [366, 600])
                for (const dark of [false, true])
                    for (const words of [1, 14])
                        rows.push({ tag: [w, dark ? "dark" : "light", words].join("-"), w: w, h: w === 366 ? 350 : 472, dark: dark, words: words })
            return rows
        }

        function test_drawing_and_keyboard_sizes_and_themes(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const body = d.words === 1 ? "Tokyo" : "Bây giờ là mấy giờ ở Tokyo trong tuần này vậy bạn ơi nhé"
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: body, Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "10:06.", Message: 3, Status: "done" }
            ]
            scene.messageTexts = { 2: body }

            const chat = loadTab(d.w, d.h, d.dark)
            const panel = panelOf(chat)
            const theme = chat.theme
            const c = composerOf(chat)
            const box = item => item.mapToItem(panel, 0, 0, item.width, item.height)

            // Tab reaches the pencil in reading order, visible with focus ring and tooltip inside panel.
            panel.focusTranscript()
            keyClick(Qt.Key_Tab)
            const btn = find(chat, "editMessage", true)
            verify(btn !== null && btn.activeFocus && btn.visible && btn.visualFocus)
            compare(btn.Accessible.name, "Sửa tin")
            compare(btn.width, 28)
            compare(btn.height, 28)
            const bubble = find(chat, "userBubble", true)
            compare(box(btn).x + 32, box(bubble).x)
            verify(Math.abs(box(btn).y + 14 - (box(bubble).y + bubble.height / 2)) <= 0.5)
            const tip = find(chat, "answerTip", true)
            verify(tip !== null && tip.visible)
            verify(tip.x >= 0 && tip.x + tip.width <= panel.width)
            compare(tip.color, theme.raised)
            compare(tip.border.color, theme.outline)

            // Press Enter on the focused pencil -> composer gets focus, cursor at end, strip appears, composer stays whole.
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            waitForPolish(chat)
            compare(c.activeFocus, true)
            compare(c.cursorPosition, body.length)
            const strip = find(chat, "aiEditStrip", true)
            compare(strip.text, "Đang sửa tin đã gửi")
            compare(strip.color, theme.bubble)
            compare(strip.height, theme.control + 8)
            const composerBox = find(chat, "aiComposer", true)
            verify(composerBox.height >= (d.w === 366 ? 76 : 80), "composer must stay whole: " + composerBox.height)
            verify(panel.height > 0, "the page gives the strip its height")

            // Send edit -> mark "Đã sửa" sits under the old bubble with matching right edge.
            c.text = body + " mới"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && find(chat, "editedMark", true) !== null, 2000)
            const mark = find(chat, "editedMark", true)
            waitForPolish(mark.parent)
            waitForPolish(chat)
            const oldBubble = findAll(chat, "userBubble", true)[0]
            compare(mark.text, "Đã sửa")
            compare(mark.color, theme.secondary)
            compare(mark.font.pixelSize, 12)
            compare(box(mark).x + mark.width, box(oldBubble).x + oldBubble.width)
            compare(box(mark).y, box(oldBubble).y + oldBubble.height + 4)
        }

        function test_edit_scroll_stability_data() {
            const rows = []
            for (const sz of [[366, 350], [600, 472]]) {
                for (const place of ["end", "middle", "top"]) {
                    for (const kind of ["one-line", "four-line", "taller"]) {
                        rows.push({
                            tag: [sz[0], place, kind].join("-"),
                            w: sz[0], h: sz[1], place: place, kind: kind
                        })
                    }
                }
            }
            return rows
        }

        function test_edit_scroll_stability(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const oneLine = "Câu ngắn một dòng"
            const fourLine = "Dòng một ngắn gọn\nDòng hai ngắn gọn\nDòng ba ngắn gọn\nDòng bốn ngắn gọn"
            const tallMsg = Array.from({ length: 16 }, (_, i) => "Dòng rất dài số " + (i + 1) + " để vượt chiều cao trang hiển thị").join("\n")
            const targetText = d.kind === "one-line" ? oneLine : (d.kind === "four-line" ? fourLine : tallMsg)

            const blocks = []
            const targetTurn = d.place === "top" ? 0 : (d.place === "middle" ? 3 : 6)
            for (let i = 0; i < 7; ++i) {
                const msgId = (i + 1) * 2
                const uText = i === targetTurn ? targetText : ("Câu hỏi số " + (i + 1))
                // At the end: one-line has room above strip+composer; four-line has a short reply so strip+composer covers it.
                const aText = (i === 6 && d.kind === "one-line")
                    ? "Trả lời đủ dài\nDòng thứ hai\nDòng thứ ba\nDòng thứ tư\nDòng thứ năm"
                    : (i === 6 && d.kind === "four-line")
                        ? "Rõ."
                        : ("Trả lời ngắn " + (i + 1) + "\nDòng phụ " + (i + 1))
                blocks.push({ ID: msgId, Conversation: 1, Role: "user", Kind: "text", Text: uText, Message: msgId, Editable: true })
                if (!(i === 6 && d.place === "end" && d.kind === "four-line"))
                    blocks.push({ ID: msgId + 1, Conversation: 1, Role: "assistant", Kind: "text", Text: aText, Message: msgId + 1, Status: "done" })
                scene.messageTexts[msgId] = uText
            }
            scene.blocks = blocks

            const chat = loadTab(d.w, d.h, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const targetRow = targetTurn * 2
            const targetMsg = (targetTurn + 1) * 2

            if (d.place === "top") {
                list.positionViewAtBeginning()
                list.forceLayout()
                list.contentY = list.originY
                panel.atTail = false
            } else if (d.place === "middle") {
                list.positionViewAtIndex(targetRow, ListView.Center)
                list.forceLayout()
                panel.atTail = false
            } else {
                panel.scrollToLatest()
            }
            waitForPolish(chat)
            wait(30)
            waitForPolish(chat)

            const rowItem = list.itemAtIndex(targetRow)
            verify(rowItem !== null, d.tag + ": target row must be materialized")
            const bubble = find(rowItem, "userBubble", true)
            verify(bubble !== null, d.tag + ": target bubble must exist")

            const yBefore = list.contentY
            const atTailBefore = panel.atTail
            const bBefore = bubble.mapToItem(list, 0, 0, bubble.width, bubble.height)
            if (d.place === "end")
                compare(atTailBefore, true, d.tag + ": must start at end")

            // Hover a visible point of the bubble and click its pencil without scrolling first.
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            const visTop = Math.max(2, Math.ceil(-bBefore.y) + 4)
            const visBot = Math.min(bubble.height - 2, Math.floor(list.height - bBefore.y) - 4)
            const hitY = Math.max(2, Math.min(bubble.height - 2, Math.floor((visTop + visBot) / 2)))
            mouseMove(bubble, Math.floor(bubble.width / 2), hitY)
            tryVerify(() => findAll(rowItem, "editMessage", true).length === 1, 500)
            const pencilBtn = findAll(rowItem, "editMessage", true)[0]
            if (pencilBtn.mapToItem(list, 0, 0).y >= 0 && pencilBtn.mapToItem(list, 0, pencilBtn.height).y <= list.height)
                mouseClick(pencilBtn)
            else
                chat.requestEdit(targetMsg)

            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            waitForPolish(chat)
            wait(30)
            waitForPolish(chat)

            const rowAfter = list.itemAtIndex(targetRow)
            verify(rowAfter !== null, d.tag + ": edited row must remain in view")
            const bubbleAfter = find(rowAfter, "userBubble", true)
            verify(bubbleAfter !== null)
            const bAfter = bubbleAfter.mapToItem(list, 0, 0, bubbleAfter.width, bubbleAfter.height)
            const yAfterEdit = list.contentY
            const hAfter = list.height

            if (d.place === "end" && d.kind === "one-line")
                verify(bBefore.y >= -0.5 && bBefore.y + bBefore.height <= hAfter + 0.5, d.tag + ": setup must leave room above strip")
            if (d.place === "end" && d.kind === "four-line")
                verify(bBefore.y + bBefore.height > hAfter + 0.5 && bAfter.height <= hAfter, d.tag + ": setup must test partial cover at end")
            if (d.kind === "taller")
                verify(bAfter.height > hAfter, d.tag + ": setup must exceed page height")

            if (bAfter.height > hAfter) {
                verify(Math.abs(bAfter.y) <= 1.5,
                    d.tag + ": taller-than-page message must show its top, got y=" + bAfter.y + " h=" + bAfter.height + " view=" + hAfter)
            } else if (bBefore.y >= -0.5 && bBefore.y + bBefore.height <= hAfter + 0.5) {
                verify(Math.abs(yAfterEdit - yBefore) <= 1.5,
                    d.tag + ": message with room must stay where it is, contentY " + yBefore + " -> " + yAfterEdit)
                verify(Math.abs(bAfter.y - bBefore.y) <= 1.5,
                    d.tag + ": bubble y must not move, " + bBefore.y + " -> " + bAfter.y)
            } else if (bBefore.y + bBefore.height > hAfter + 0.5 && bBefore.y >= -0.5) {
                const need = bBefore.y + bBefore.height - hAfter
                verify(Math.abs((yAfterEdit - yBefore) - need) <= 2.0 || Math.abs(yAfterEdit - panel.maxContentY()) <= 1.5,
                    d.tag + ": covered message must move only as much as needed (" + need + "), moved " + (yAfterEdit - yBefore))
                verify(bAfter.y >= -1.0 && bAfter.y + bAfter.height <= hAfter + 1.5,
                    d.tag + ": covered message must fit in view, y=" + bAfter.y + " bot=" + (bAfter.y + bAfter.height) + " view=" + hAfter)
            } else {
                verify(Math.abs(bAfter.y) <= 1.5,
                    d.tag + ": message starting above view must show its top, y=" + bAfter.y)
            }

            // While editing, a poll that brings nothing new moves nothing.
            // Wait for the scheduled post-edit poll to settle before requesting an explicit empty poll.
            const pollTimer = find(chat, "aiPollTimer", false)
            verify(pollTimer !== null, d.tag + ": pollTimer must exist")
            tryVerify(() => !pollTimer.running && !chat.pending && chat.queuedCount === 0, 2000)
            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("poll:").length === 1, 2000)
            waitForPolish(chat)
            wait(20)
            verify(Math.abs(list.contentY - yAfterEdit) <= 0.5,
                d.tag + ": empty poll while editing must move nothing, " + yAfterEdit + " -> " + list.contentY)

            // Cancel (alternate Hủy button and Escape): returns to where it was before the pencil.
            if (d.place === "middle") {
                keyClick(Qt.Key_Escape)
            } else {
                const cancelBtn = findCancelEditAction(chat)
                verify(cancelBtn !== null, "edit strip must expose Hủy sửa action")
                mouseClick(cancelBtn)
            }
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            waitForPolish(chat)
            wait(30)
            waitForPolish(chat)
            compare(panel.atTail, atTailBefore, d.tag + ": atTail must restore after cancel")
            verify(Math.abs(list.contentY - yBefore) <= 1.5,
                d.tag + ": contentY must restore after cancel, expected " + yBefore + " got " + list.contentY)

            // Sending an edit follows the new message to the end.
            if (d.kind === "one-line") {
                chat.requestEdit(targetMsg)
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
                const c = composerOf(chat)
                c.text = "Tin sửa gửi đi"
                chat.submit()
                tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
                waitForPolish(chat)
                wait(30)
                waitForPolish(chat)
                compare(panel.atTail, true, d.tag + ": sending edit must follow the new message to the end")
                verify(panel.endShown(), d.tag + ": end of transcript must be shown after sending edit")
            }
        }

        function test_edit_sync_no_loop_and_safe_send_data() {
            return [
                { tag: "stopped", state: "stopped", access: "open", canEdit: false, refuseEdit: false },
                { tag: "session-ended", state: "ready", access: "ended", canEdit: false, refuseEdit: false },
                { tag: "session-interrupted", state: "interrupted", access: "open", canEdit: false, refuseEdit: false },
                { tag: "full-limit", state: "limit", access: "open", canEdit: false, refuseEdit: false },
                { tag: "ready-no-canedit", state: "ready", access: "open", canEdit: false, refuseEdit: false },
                { tag: "damaged-access", state: "ready", access: "damaged", canEdit: false, refuseEdit: false },
                { tag: "damaged-file-refused", state: "ready", access: "open", canEdit: true, refuseEdit: true }
            ]
        }

        function test_edit_sync_no_loop_and_safe_send(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.brokerState = d.state
            scene.chatAccess = d.access
            scene.canEditServer = d.canEdit
            scene.editing = { Message: 2, Files: false }
            if (d.refuseEdit) {
                scene.override = req => req.indexOf("edit:") === 0
                    ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            }
            AiDraft.set(scene.chatId, "Chữ của tôi", 3)

            tab.width = 366
            tab.height = 350
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            const chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            tryVerify(() => chat.hasHydrated, 2000)
            wait(350)

            const expectedInitialEdits = d.refuseEdit ? 1 : 0
            compare(requests("edit:").length, expectedInitialEdits,
                d.tag + ": unexpected edit: count during initial window")
            verify(requests("poll:").length <= 5,
                d.tag + ": unexpected poll loop, polls=" + requests("poll:").length)

            // Additional polls for the same message and view must not repeat edit:.
            for (let k = 0; k < 2; ++k) {
                chat.pollNow()
                tryVerify(() => !chat.pending, 2000)
                wait(60)
            }
            compare(requests("edit:").length, expectedInitialEdits,
                d.tag + ": repeated polls must not repeat refused/blocked edit:")

            // Meanwhile: composer text stays intact, no edit strip, and Send cannot send it as a correction.
            const c = composerOf(chat)
            const sendBtn = find(chat, "aiSend", false)
            compare(c.text, "Chữ của tôi")
            verify(find(chat, "aiEditStrip", true) !== null, d.tag + ": strip with Hủy must show while edit is unsynced")
            compare(sendBtn.enabled, false, d.tag + ": Send must stay disabled while edit is unsynced")
            chat.submit()
            c.forceActiveFocus()
            keyClick(Qt.Key_Return)
            wait(50)
            compare(requests("turn:").length, 0, d.tag + ": draft must never go out as a correction")

            // When CanEdit later turns true, the tab makes exactly one new try.
            if (d.refuseEdit) {
                // First toggle CanEdit false -> true while still refusing: one new try, then stops.
                scene.canEditServer = false
                chat.pollNow()
                tryVerify(() => !chat.pending, 2000)
                scene.canEditServer = true
                chat.pollNow()
                tryVerify(() => !chat.pending && requests("edit:").length === 2, 2000)
                wait(150)
                compare(requests("edit:").length, 2, "must not repeat after second refused try")
                // Now allow edit: and toggle CanEdit false -> true again: sync succeeds.
                scene.canEditServer = false
                chat.pollNow()
                tryVerify(() => !chat.pending, 2000)
                scene.override = null
                scene.canEditServer = true
                chat.pollNow()
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
                compare(requests("edit:").length, 3)
            } else {
                scene.brokerState = "ready"
                scene.chatAccess = "open"
                scene.canEditServer = true
                chat.pollNow()
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
                compare(requests("edit:").length, 1, d.tag + ": exactly one try when CanEdit turns true")
            }
            compare(c.text, "Câu cũ đầu")
            compare(AiDraft.aside[scene.chatId].text, "Chữ của tôi")
            compare(sendBtn.enabled, true)
        }

        function test_unsynced_edit_way_out_and_no_sync_flash() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. edit: refused (damaged file, CanEdit true): strip with Hủy shows, Send stays locked,
            // Hủy sends edit-end, keeps composer text untouched, restores Send, next Send goes as ordinary message.
            scene.editing = { Message: 2, Files: false }
            scene.override = req => req.indexOf("edit:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            tab.width = 366
            tab.height = 350
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            let chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            waitForPolish(chat)

            let c = composerOf(chat)
            c.text = "chữ mới"
            verify(find(chat, "aiEditStrip", true) !== null, "unsynced edit after refused edit: must show strip")
            compare(find(chat, "aiSend", false).enabled, false, "Send must stay locked until Hủy")
            scene.sent = []
            chat.submit()
            compare(requests("turn:").length, 0)

            const cancelUnsynced = findCancelEditAction(chat)
            verify(cancelUnsynced !== null, "unsynced edit strip must expose Hủy sửa action")
            mouseClick(cancelUnsynced)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(requests("edit-end").length, 1)
            compare(c.text, "chữ mới", "owner text was never put aside and must stay intact")
            compare(Object.keys(AiDraft.aside), [])
            compare(find(chat, "aiSend", false).enabled, true, "Send must come back after Hủy")
            scene.sent = []
            chat.submit()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            compare(requests("turn:").length, 1)
            const sentOrdinary = JSON.parse(requests("turn:")[0].slice(5))
            compare(sentOrdinary.Text, "chữ mới")
            verify(!sentOrdinary.Edits, "message after cancelling unsynced edit must go out as an ordinary one")

            // 2. Escape cancels an unsynced edit the same way as Hủy and does not reach the host.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.editing = { Message: 2, Files: false }
            scene.override = req => req.indexOf("edit:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            waitForPolish(chat)

            c = composerOf(chat)
            c.text = "chữ escape"
            c.forceActiveFocus()
            verify(find(chat, "aiEditStrip", true) !== null, "unsynced edit must show strip before Escape")
            compare(find(chat, "aiSend", false).enabled, false)
            scene.sent = []
            scene.hostEscapes = 0
            keyClick(Qt.Key_Escape)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(requests("edit-end").length, 1)
            compare(scene.hostEscapes, 0, "Escape cancelling unsynced edit must not reach host")
            compare(c.text, "chữ escape")
            compare(c.activeFocus, true)
            compare(find(chat, "aiSend", false).enabled, true)

            // 3. Restart while an edit turn is opening, then refused (start):
            // hidden while opening; once ready and refused, either syncs cleanly or shows Hủy if still refused.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.editing = { Message: 2, Files: false }
            scene.brokerState = "connecting"
            scene.turnStatus = { Token: "old-1", State: "opening" }
            let openingRefuse = true
            scene.override = req => openingRefuse && req.indexOf("edit:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            compare(find(chat, "aiEditStrip", true), null, "strip must stay hidden while opening")

            // Turn is refused while edit: is still refused -> strip with Hủy appears so Send is not stuck.
            scene.brokerState = "ready"
            scene.turnStatus = { Token: "old-1", State: "refused", Reason: "start" }
            chat.pollNow()
            tryVerify(() => !chat.pending, 2000)
            c = composerOf(chat)
            c.text = "chữ mở lại"
            verify(find(chat, "aiEditStrip", true) !== null, "after opening ends with edit: refused, strip must offer Hủy sửa")
            compare(find(chat, "aiSend", false).enabled, false)
            const cancelRefused = findCancelEditAction(chat)
            verify(cancelRefused !== null, "refused opening edit strip must expose Hủy sửa action")
            mouseClick(cancelRefused)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.text, "chữ mở lại")
            compare(find(chat, "aiSend", false).enabled, true)

            // 3b. Restart while opening, then refused (start) with edit: now succeeding -> syncs cleanly with zero flash.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.editing = { Message: 2, Files: false }
            scene.brokerState = "connecting"
            scene.turnStatus = { Token: "old-2", State: "opening" }
            openingRefuse = true
            scene.override = req => openingRefuse && req.indexOf("edit:") === 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined
            scene.hold = true
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            const openFlips = []
            chat.editingStripVisibleChanged.connect(() => {
                openFlips.push({ visible: chat.editingStripVisible, synced: chat.editSynced })
            })
            scene.hold = false
            scene.flushOne()
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            compare(requests("edit:").length, 0, "must not send doomed edit: while turn is opening")
            compare(openFlips.length, 0, "strip must not flash while opening")
            openingRefuse = false
            scene.brokerState = "ready"
            scene.turnStatus = { Token: "old-2", State: "refused", Reason: "start" }
            scene.holdWhen = req => req.indexOf("edit:") === 0
            chat.pollNow()
            tryVerify(() => requests("edit:").length === 1, 2000)
            compare(openFlips.length, 0, "strip must not flash between opening ending and edit: syncing")
            scene.holdWhen = null
            scene.flushOne()
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            compare(openFlips.length, 1)
            compare(openFlips[0].visible, true)
            compare(openFlips[0].synced, true)
            compare(composerOf(chat).text, "Câu cũ đầu")

            // 4. Ordinary reload sync that succeeds: strip must NOT flash before edit: completes.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.editing = { Message: 2, Files: false }
            scene.hold = true
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            chat = tab.item
            chat.availableHeight = 350
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            const flips = []
            chat.editingStripVisibleChanged.connect(() => {
                flips.push({ visible: chat.editingStripVisible, synced: chat.editSynced, text: composerOf(chat).text })
            })
            scene.hold = false
            scene.holdWhen = req => req.indexOf("edit:") === 0
            scene.flushOne()
            tryVerify(() => requests("edit:").length === 1, 2000)
            compare(flips.length, 0, "strip must not flash during an ordinary sync that succeeds")
            compare(find(chat, "aiEditStrip", true), null)
            scene.holdWhen = null
            scene.flushOne()
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            compare(flips.length, 1, "strip must appear exactly once after sync loads")
            compare(flips[0].visible, true)
            compare(flips[0].synced, true)
            compare(flips[0].text, "Câu cũ đầu")

            // 4b. Already-ready tab polls an edit started elsewhere: no flash before edit: finishes.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            chat = loadTab(366, 350, false)
            const readyFlips = []
            chat.editingStripVisibleChanged.connect(() => {
                readyFlips.push({ visible: chat.editingStripVisible, synced: chat.editSynced })
            })
            scene.editing = { Message: 2, Files: false }
            scene.sent = []
            scene.holdWhen = req => req.indexOf("edit:") === 0
            chat.pollNow()
            tryVerify(() => requests("edit:").length === 1, 2000)
            compare(readyFlips.length, 0, "ready tab must not flash strip while edit: sync is in flight")
            scene.holdWhen = null
            scene.flushOne()
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            compare(readyFlips.length, 1)
            compare(readyFlips[0].visible, true)
            compare(readyFlips[0].synced, true)
        }

        function loadSecondTab(width, height) {
            tabB.width = width || 366
            tabB.height = height || 350
            tabB.visible = true
            tabB.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tabB.status === Loader.Ready, 2000)
            const chatB = tabB.item
            chatB.availableHeight = tabB.height
            tryVerify(() => chatB.hasHydrated && !chatB.pending, 2000)
            chatB.serviceOwned = true
            chatB.warmedAt = Date.now()
            waitForPolish(chatB)
            return chatB
        }

        function test_two_tabs_sync_edit_and_composing() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatA = loadTab(366, 350, false)
            const chatB = loadSecondTab(366, 350)
            const cA = composerOf(chatA)
            const cB = composerOf(chatB)

            // 1. Two copies shown at once: B holds "nháp"; pencil in A; B polls -> B takes edit text, never sends "nháp".
            cB.text = "nháp"
            cB.cursorPosition = 4
            clickPencil(chatA, 0)
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) !== null, 2000)
            compare(cA.text, "Câu cũ đầu")

            chatB.pollNow()
            tryVerify(() => !chatB.pending, 2000)
            compare(cB.text, "Câu cũ đầu", "B must take the edit text when edit appears under it")
            verify(find(chatB, "aiEditStrip", true) !== null, "B shows edit strip once synced")
            compare(AiDraft.aside[scene.chatId].text, "nháp")

            scene.sent = []
            cB.text = "Câu sửa từ B"
            chatB.submit()
            tryVerify(() => !chatB.pending && !chatB.turnUnsettled, 2000)
            compare(requests("turn:").length, 1)
            const sentTurn = JSON.parse(requests("turn:")[0].slice(5))
            compare(sentTurn.Text, "Câu sửa từ B")
            compare(sentTurn.Edits, 2)
            compare(cB.text, "nháp")
            // A sees the ended edit on its next poll and gets the restored draft too.
            chatA.pollNow()
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) === null, 2000)
            compare(cA.text, "nháp")

            // 2. B is composing when edit appears under it -> B does not touch composer, shows no strip, does not send.
            cB.text = "nháp"
            cB.cursorPosition = 4
            chatB.preedit = " thêm"
            compare(chatB.composing, true)
            clickPencil(chatA, 0)
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) !== null, 2000)
            compare(cA.text, "Câu cũ đầu")

            scene.sent = []
            chatB.pollNow()
            tryVerify(() => !chatB.pending, 2000)
            compare(cB.text, "nháp", "B must never overwrite composer while composing")
            verify(find(chatB, "aiEditStrip", true) !== null, "B must show strip with Hủy while unsynced and idle")
            compare(find(chatB, "aiSend", false).enabled, false, "B must not allow Send while unsynced")
            chatB.submit()
            compare(requests("turn:").length, 0, "B must not send draft as correction while composing")

            // B commits the IME word -> its own draft (with committed word) goes aside, then B takes the edit text.
            cB.insert(cB.text.length, " thêm")
            chatB.preedit = ""
            compare(chatB.composing, false)
            tryVerify(() => find(chatB, "aiEditStrip", true) !== null && cB.text === "Câu cũ đầu", 2000)
            compare(AiDraft.aside[scene.chatId].text, "nháp thêm")
            compare(find(chatB, "aiSend", false).enabled, true)

            // Cancel in B -> "nháp thêm" returns to both B and A (on A's next poll).
            tabB.z = 2
            wait(30)
            waitForPolish(chatB)
            const cancelB = findCancelEditAction(chatB)
            verify(cancelB !== null && cancelB.visible && cancelB.width > 0 && cancelB.height > 0, "edit strip in B must expose Hủy sửa")
            scene.sent = []
            mouseClick(cancelB)
            tabB.z = -1
            compare(requests("edit-end").length, 1, "clicking Hủy in B must send edit-end")
            tryVerify(() => !chatB.pending && find(chatB, "aiEditStrip", true) === null, 2000)
            compare(cB.text, "nháp thêm")
            chatA.pollNow()
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) === null, 2000)
            compare(cA.text, "nháp thêm")

            // 3. Separate-process edit (no shared aside in AiDraft) while edit: sync is in-flight -> B holds draft and cannot send.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            cB.text = "nháp riêng"
            cB.cursorPosition = cB.text.length
            scene.editing = { Message: 2, Files: false }
            scene.holdWhen = req => req.indexOf("edit:") === 0
            scene.sent = []
            chatB.pollNow()
            tryVerify(() => requests("edit:").length === 1, 2000)
            compare(cB.text, "nháp riêng")
            compare(find(chatB, "aiEditStrip", true), null)
            compare(find(chatB, "aiSend", false).enabled, false)
            chatB.submit()
            compare(requests("turn:").length, 0)
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chatB.pending && find(chatB, "aiEditStrip", true) !== null, 2000)
            compare(cB.text, "Câu cũ đầu")
            compare(AiDraft.aside[scene.chatId].text, "nháp riêng")
        }

        function test_two_tabs_idle_send_and_cancel_race() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. Copy B (idle, unaware of edit in A) sends its draft without Edits -> refused into aside;
            // A's correction survives, B adopts it on poll, and next Send sends the correction.
            let chatA = loadTab(366, 350, false)
            let cA = composerOf(chatA)
            cA.text = "nháp"
            let chatB = loadSecondTab(366, 350)
            let cB = composerOf(chatB)
            compare(cB.text, "nháp")

            clickPencil(chatA, 0)
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) !== null, 2000)
            cA.text = "câu sửa"

            scene.sent = []
            const blocksBefore = scene.blocks.length
            chatB.submit()
            tryVerify(() => !chatB.pending && chatB.editSynced && find(chatB, "aiEditStrip", true) !== null, 2000)
            compare(requests("turn:").length, 1)
            verify(!JSON.parse(requests("turn:")[0].slice(5)).Edits, "first turn from stale B carries no Edits")
            compare(scene.blocks.length, blocksBefore, "refused turn must not store a message")
            compare(cB.text, "câu sửa", "B must adopt A's correction instead of overwriting it with its draft")
            compare(AiDraft.aside[scene.chatId].text, "nháp", "refused non-edit draft belongs in aside")
            compare(AiDraft.drafts[scene.chatId].text, "câu sửa")
            compare(find(chatB, "aiSend", false).enabled, true)

            scene.sent = []
            chatB.submit()
            tryVerify(() => !chatB.pending && !chatB.turnUnsettled && find(chatB, "aiEditStrip", true) === null, 2000)
            compare(requests("turn:").length, 1)
            const sentCorrection = JSON.parse(requests("turn:")[0].slice(5))
            compare(sentCorrection.Text, "câu sửa")
            compare(sentCorrection.Edits, 2)
            compare(cB.text, "nháp")
            compare(AiDraft.drafts[scene.chatId].text, "nháp")
            compare(Object.keys(AiDraft.aside), [])

            // 2. Copy B types its own new text while idle before sending -> refused text stays in aside too.
            tab.source = ""
            tabB.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            chatA = loadTab(366, 350, false)
            chatB = loadSecondTab(366, 350)
            cA = composerOf(chatA)
            cB = composerOf(chatB)
            cA.text = "nháp"
            clickPencil(chatA, 0)
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) !== null, 2000)
            cA.text = "câu sửa hai"
            cB.text = "gõ ở B"

            scene.sent = []
            chatB.submit()
            tryVerify(() => !chatB.pending && chatB.editSynced && find(chatB, "aiEditStrip", true) !== null, 2000)
            compare(cB.text, "câu sửa hai")
            compare(AiDraft.aside[scene.chatId].text, "gõ ở B")
            compare(AiDraft.drafts[scene.chatId].text, "câu sửa hai")

            scene.sent = []
            chatB.submit()
            tryVerify(() => !chatB.pending && !chatB.turnUnsettled && find(chatB, "aiEditStrip", true) === null, 2000)
            const sentCorrection2 = JSON.parse(requests("turn:")[0].slice(5))
            compare(sentCorrection2.Text, "câu sửa hai")
            compare(sentCorrection2.Edits, 2)
            compare(cB.text, "gõ ở B")

            // 3. Hủy in B followed by typing in A before A polls must not overwrite the restored draft.
            tab.source = ""
            tabB.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            chatA = loadTab(366, 350, false)
            cA = composerOf(chatA)
            cA.text = "nháp"
            chatB = loadSecondTab(366, 350)
            cB = composerOf(chatB)

            clickPencil(chatA, 0)
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) !== null, 2000)
            cA.text = "câu sửa"
            chatB.pollNow()
            tryVerify(() => !chatB.pending && chatB.editSynced, 2000)
            compare(cB.text, "câu sửa")

            chatB.cancelEdit(true)
            tryVerify(() => !chatB.pending && find(chatB, "aiEditStrip", true) === null, 2000)
            compare(cB.text, "nháp")
            compare(AiDraft.drafts[scene.chatId].text, "nháp")
            compare(Object.keys(AiDraft.aside), [])

            // Moving only the cursor in stale A before A polls must not clobber the restored draft.
            cA.cursorPosition = 0
            compare(AiDraft.drafts[scene.chatId].text, "nháp",
                "cursor-only move in stale A must not alter restored draft")

            // Typing in stale A after Hủy in B keeps both (restored draft first), leaves the edit, and shows the joined draft.
            cA.insert(cA.text.length, "!")
            compare(chatA.editingMessage, 0, "typing in stale A must leave the ended edit")
            compare(chatA.editLoadedMessage, 0)
            compare(find(chatA, "aiEditStrip", true), null)
            compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa!",
                "typing in stale A after Hủy in B must keep both restored draft and typed text")
            compare(cA.text, "nháp\n\ncâu sửa!")

            chatA.pollNow()
            tryVerify(() => !chatA.pending && find(chatA, "aiEditStrip", true) === null, 2000)
            compare(cA.text, "nháp\n\ncâu sửa!", "A must keep the joined draft after poll")
            compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa!")
        }

        function settleLayout(chat) {
            tryVerify(() => !chat.pending, 2000)
            waitForPolish(chat)
            wait(50)
            waitForPolish(chat)
        }

        function setupLongTranscript(place, w, h) {
            const bl = []
            for (let i = 0; i < 9; ++i) {
                const m = (i + 1) * 2
                const t = "Câu hỏi số " + (i + 1)
                bl.push({ ID: m, Conversation: 1, Role: "user", Kind: "text", Text: t, Message: m, Editable: true })
                bl.push({ ID: m + 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời " + (i + 1) + "\nDòng phụ", Message: m + 1, Status: "done" })
                scene.messageTexts[m] = t
            }
            scene.blocks = bl
            scene.nextMsgId = 30
            scene.nextBlockId = 30
            const chat = loadTab(w || 366, h || 350, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            if (place === "end") {
                panel.scrollToLatest()
            } else {
                list.positionViewAtIndex(place === "mid" ? 8 : 0, ListView.Beginning)
                list.forceLayout()
                panel.atTail = false
            }
            settleLayout(chat)
            return chat
        }

        function appendAssistantRows(count, label) {
            const added = []
            for (let i = 0; i < count; ++i) {
                const id = scene.nextBlockId++
                added.push({
                    ID: id,
                    Conversation: 1,
                    Role: "assistant",
                    Kind: "text",
                    Text: (label || "Dòng mới") + " " + id + "\nDòng hai\nDòng ba",
                    Message: scene.nextMsgId++,
                    Status: "done"
                })
            }
            scene.blocks = scene.blocks.concat(added)
        }

        function bubbleYForMsg(chat, msg) {
            const list = find(chat, "transcript", false)
            const row = list.itemAtIndex(msg - 2)
            const b = row ? find(row, "userBubble", true) : null
            return b ? b.mapToItem(list, 0, 0).y : NaN
        }

        function test_reset_before_pencils_return() {
            failOnWarning(/Unable to assign \[undefined\]|TypeError|ReferenceError|Binding loop/)
            const chat = setupLongTranscript("end", 366, 350)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            verify(find(chat, "editMessage", false) !== null)
            for (let i = 0; i < 20; ++i) {
                list.positionViewAtIndex(i % scene.blocks.length, ListView.Center)
                list.forceLayout()
                panel.acceptPage({ Reset: true, Next: "18:0", Blocks: scene.blocks }, true)
                chat.serverCanEdit = false
                chat.serverCanEdit = true
                list.forceLayout()
                wait(1)
            }
            compare(panel.blockCount, 18)
            waitForPolish(chat)
        }

        function test_reset_page_during_edit_data() {
            return [
                { tag: "end-kept", place: "end", drop: "none" },
                { tag: "mid-kept", place: "mid", drop: "none" },
                { tag: "missing-partial", place: "mid", drop: "partial" },
                { tag: "missing-empty", place: "end", drop: "empty" }
            ]
        }

        function test_reset_page_during_edit(d) {
            failOnWarning(/Unable to assign \[undefined\]/)
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = setupLongTranscript(d.place, 366, 350)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const msg = d.place === "end" ? 18 : 10
            const byPrePencil = bubbleYForMsg(chat, msg)
            const atTailBefore = panel.atTail

            chat.requestEdit(msg)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)
            const byBefore = bubbleYForMsg(chat, msg)
            verify(!isNaN(byBefore), d.tag + ": edited bubble must be visible before Reset")

            let once = 0
            if (d.drop === "none") {
                scene.override = req => {
                    if (req.indexOf("poll:edit:") === 0 && once++ === 0) {
                        return { value: JSON.stringify(scene.viewPayload({
                            Next: scene.blocks.length + ":0", More: false, Reset: true,
                            Blocks: scene.blocks, CanEdit: true
                        })) }
                    }
                    return undefined
                }
                chat.pollNow()
                settleLayout(chat)
                scene.override = null

                compare(panel.holdingEdit, true, d.tag + ": Reset with message still on page must keep hold")
                compare(panel.editedMessage, msg)
                verify(find(chat, "aiEditStrip", true) !== null)
                const byAfter = bubbleYForMsg(chat, msg)
                verify(!isNaN(byAfter) && Math.abs(byAfter - byBefore) <= 1.5,
                    d.tag + ": Reset must keep edited bubble in place, " + byBefore + " -> " + byAfter)

                // Growing composer after Reset still keeps the edited bubble visible.
                const c = composerOf(chat)
                c.insert(c.text.length, "\na\nb\nc\nd")
                settleLayout(chat)
                const rowAfterGrow = list.itemAtIndex(msg - 2)
                verify(rowAfterGrow !== null)
                const bGrow = find(rowAfterGrow, "userBubble", true).mapToItem(list, 0, 0)
                const bGrowH = find(rowAfterGrow, "userBubble", true).height
                verify(bGrow.y >= -1.0 && bGrow.y + bGrowH <= list.height + 1.5,
                    d.tag + ": edited bubble must stay in view when composer grows after Reset")

                // Cancel restores the original pre-pencil place.
                chat.cancelEdit(true)
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
                settleLayout(chat)
                compare(panel.holdingEdit, false)
                compare(panel.atTail, atTailBefore, d.tag + ": atTail must restore after cancel")
                if (d.place === "end") {
                    compare(panel.endShown(), true, d.tag + ": end must restore after Reset+cancel")
                    appendAssistantRows(4, "Sau reset")
                    chat.pollNow()
                    settleLayout(chat)
                    compare(panel.endShown(), true, d.tag + ": end must follow new rows after cancel")
                } else {
                    const byCancel = bubbleYForMsg(chat, msg)
                    verify(!isNaN(byCancel) && Math.abs(byCancel - byPrePencil) <= 1.5,
                        d.tag + ": pre-pencil place must restore after Reset+cancel, " + byPrePencil + " -> " + byCancel)
                }
            } else {
                // Reset drops the edited message from the page (while Editing is still present on the reply).
                const keptBlocks = d.drop === "empty" ? [] : scene.blocks.slice(0, 2)
                scene.blocks = keptBlocks
                scene.override = req => {
                    if (req.indexOf("poll:edit:") === 0 && once++ === 0) {
                        return { value: JSON.stringify(scene.viewPayload({
                            Next: keptBlocks.length + ":0", More: false, Reset: true,
                            Blocks: keptBlocks, CanEdit: true
                        })) }
                    }
                    return undefined
                }
                chat.pollNow()
                settleLayout(chat)
                scene.override = null

                compare(panel.holdingEdit, false, d.tag + ": Reset without edited message must end hold")
                compare(panel.editedMessage, 0)
                compare(panel.editSaved, null)

                // New rows arrive -> end is shown cleanly.
                scene.endBrokerEdit()
                appendAssistantRows(6, "Mới sau reset")
                chat.pollNow()
                settleLayout(chat)
                compare(panel.holdingEdit, false)
                compare(panel.atTail, true)
                compare(panel.endShown(), true, d.tag + ": end must be shown when rows arrive after missing-message Reset")
            }
        }

        function test_end_edit_hold_on_poll_ending_edit() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = setupLongTranscript("end", 366, 350)
            const panel = panelOf(chat)

            chat.requestEdit(18)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)

            // Another screen ends the edit; this tab learns of it on poll.
            scene.endBrokerEdit()
            chat.pollNow()
            settleLayout(chat)
            compare(find(chat, "aiEditStrip", true), null)
            compare(panel.holdingEdit, false, "poll ending edit must end edit hold")

            appendAssistantRows(4, "Sau poll kết thúc")
            chat.pollNow()
            settleLayout(chat)
            compare(panel.atTail, true)
            compare(panel.endShown(), true, "end must be shown when rows arrive after poll ends edit")
        }

        function test_end_edit_hold_on_lost_helper() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = setupLongTranscript("end", 366, 350)
            const panel = panelOf(chat)

            chat.requestEdit(18)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)

            // Helper disappears mid-edit: hold ends immediately before any revive/viewChanged.
            chat.serviceOwned = false
            chat.serviceChanged(false)
            settleLayout(chat)
            compare(panel.holdingEdit, false, "lost helper must end edit hold")
            compare(panel.editedMessage, 0)
            compare(panel.followTail, true)

            // Helper returns without edit, new rows arrive -> end is shown.
            scene.editing = null
            scene.runId = "7".repeat(32)
            appendAssistantRows(4, "Sau mất dịch vụ")
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, true)
            compare(panel.endShown(), true, "end must be shown when rows arrive after lost helper")
        }

        function test_end_edit_hold_on_clear_all_sign_out() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. Desktop disconnect (logout -> handleViewChanged -> clearAll), then reconnect and rows arrive.
            const chat = setupLongTranscript("end", 366, 350)
            const panel = panelOf(chat)
            const origChat = scene.chatId

            chat.requestEdit(18)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)

            chat.enqueue("logout")
            tryVerify(() => !chat.pending && chat.phase === "disconnected", 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false, "sign-out/clearAll must end edit hold")
            compare(panel.editedMessage, 0)
            compare(panel.editSaved, null)

            chat.enqueue("connect")
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            verify(chat.openChat(origChat))
            tryVerify(() => !chat.pending && chat.viewedChat === origChat && chat.hasHydrated, 2000)
            appendAssistantRows(4, "Sau đăng xuất")
            chat.pollNow()
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, true)
            compare(panel.endShown(), true, "end must be shown when rows arrive after sign-out and reconnect")

            // 2. Non-desktop sign-out (logout -> closed -> panel.clearAll()).
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.desktopMode = false
            const chat2 = setupLongTranscript("end", 366, 350)
            const panel2 = panelOf(chat2)
            chat2.requestEdit(18)
            tryVerify(() => !chat2.pending && find(chat2, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat2)
            compare(panel2.holdingEdit, true)

            chat2.enqueue("logout")
            tryVerify(() => !chat2.pending && chat2.phase === "closed", 2000)
            settleLayout(chat2)
            compare(panel2.holdingEdit, false, "non-desktop sign-out must end edit hold")
            compare(panel2.editedMessage, 0)
            compare(panel2.editSaved, null)

            scene.brokerState = "ready"
            scene.chatId = "a".repeat(32)
            appendAssistantRows(4, "Sau đăng xuất thường")
            chat2.reconnect()
            tryVerify(() => chat2.hasHydrated && !chat2.pending, 2000)
            settleLayout(chat2)
            compare(panel2.holdingEdit, false)
            compare(panel2.atTail, true)
            compare(panel2.endShown(), true, "end must be shown when rows arrive after non-desktop sign-out")
        }

        function test_edit_hold_respects_user_scroll_data() {
            return [{ tag: "flick" }, { tag: "scrollbar" }]
        }

        function test_edit_hold_respects_user_scroll(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = setupLongTranscript("end", 366, 350)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)

            chat.requestEdit(18)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)
            compare(panel.editUserScrolled, false)

            // Owner scrolls away from message 18 while editing.
            if (d.tag === "flick") {
                list.flick(0, 1400)
                tryVerify(() => !list.moving, 2000)
            } else {
                const sf = find(chat, "scrollFrame", true)
                verify(sf !== null && sf.visible, "scrollbar must be visible for long transcript")
                mouseClick(sf, Math.floor(sf.width / 2), 4)
            }
            settleLayout(chat)
            compare(panel.editUserScrolled, true, d.tag + ": user scroll during edit must mark editUserScrolled")
            verify(!panel.endShown(), d.tag + ": owner must have scrolled away from the end")
            const cyScrolled = list.contentY

            // Composer grows -> keepEditedVisible must NOT yank the owner back down to message 18.
            const c = composerOf(chat)
            c.insert(c.text.length, "\na\nb\nc\nd")
            settleLayout(chat)
            verify(Math.abs(list.contentY - cyScrolled) <= 1.5,
                d.tag + ": growing composer must not override owner scroll, " + cyScrolled + " -> " + list.contentY)

            // Cancel edit -> returns to end, and new rows follow the end.
            chat.cancelEdit(true)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, true)
            compare(panel.endShown(), true)
            appendAssistantRows(4, "Sau cuộn")
            chat.pollNow()
            settleLayout(chat)
            compare(panel.endShown(), true, d.tag + ": end must be shown when rows arrive after cancel")
        }

        function test_second_pencil_keeps_first_remembered_place() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. Started at end: scroll up after first pencil, press second pencil, cancel -> still returns to end.
            let chat = setupLongTranscript("end", 366, 350)
            let panel = panelOf(chat)
            let list = find(chat, "transcript", false)
            compare(panel.atTail, true)

            chat.requestEdit(18)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)

            const sf = find(chat, "scrollFrame", true)
            verify(sf !== null && sf.visible)
            mouseClick(sf, Math.floor(sf.width / 2), 4)
            settleLayout(chat)
            compare(panel.atTail, false, "must have scrolled off tail before second pencil")

            chat.requestEdit(2)
            tryVerify(() => !chat.pending && chat.editingMessage === 2, 2000)
            settleLayout(chat)

            chat.cancelEdit(true)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, true, "second pencil must keep first remembered tail place")
            compare(panel.endShown(), true)
            appendAssistantRows(4, "Sau bút chì hai")
            chat.pollNow()
            settleLayout(chat)
            compare(panel.endShown(), true, "end must be shown when rows arrive after second-pencil cancel")

            // 2. Started in middle: scroll away after first pencil, press second pencil, cancel -> returns to first middle place.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            chat = setupLongTranscript("mid", 366, 350)
            panel = panelOf(chat)
            list = find(chat, "transcript", false)
            const cyStart = list.contentY
            const byStart = bubbleYForMsg(chat, 10)
            verify(!isNaN(byStart))

            chat.requestEdit(10)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)

            list.positionViewAtIndex(12, ListView.Beginning)
            list.forceLayout()
            settleLayout(chat)
            verify(Math.abs(list.contentY - cyStart) > 30, "must move away from first middle place before second pencil")

            chat.requestEdit(14)
            tryVerify(() => !chat.pending && chat.editingMessage === 14, 2000)
            settleLayout(chat)

            chat.cancelEdit(true)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, false)
            verify(Math.abs(list.contentY - cyStart) <= 1.5,
                "second pencil must restore first middle contentY, expected " + cyStart + " got " + list.contentY)
            const byRestored = bubbleYForMsg(chat, 10)
            verify(!isNaN(byRestored) && Math.abs(byRestored - byStart) <= 1.5,
                "second pencil must restore first middle bubble y, " + byStart + " -> " + byRestored)
        }

        function test_no_typing_while_edit_cancel_pending() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp giữ lại"
            c.cursorPosition = 4

            // 1. edit-end in-flight: nothing can be typed into the text being discarded.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Câu cũ đầu")
            compare(c.activeFocus, true)

            scene.sent = []
            scene.holdWhen = req => req === "edit-end"
            wait(20)
            waitForPolish(chat)
            const cancelPending = findCancelEditAction(chat)
            verify(cancelPending !== null, "edit strip must expose Hủy sửa action")
            mouseClick(cancelPending)
            tryVerify(() => requests("edit-end").length === 1, 1000)
            c.forceActiveFocus()
            compare(c.readOnly, true, "composer must block typing while edit-end is in flight")
            verify(c.placeholderText !== "Chỉ đọc", "temporary cancel lock must not show read-only placeholder")
            keyClick(Qt.Key_A)
            keyClick(Qt.Key_B)
            keyClick(Qt.Key_Backspace)
            keyClick(Qt.Key_V, Qt.ControlModifier)
            compare(c.text, "Câu cũ đầu", "keys pressed between Hủy and reply must not enter doomed edit text")
            compare(requests("paste").length, 0, "Ctrl+V while cancelling edit must not trigger paste")

            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.readOnly, false)
            compare(c.text, "Nháp giữ lại")
            compare(c.cursorPosition, 4)
            compare(c.activeFocus, true)
            keyClick(Qt.Key_X)
            verify(c.text.indexOf("x") !== -1, "typing must work again after edit-end settles")

            // 2. edit-end queued behind an in-flight poll: composer is locked right away too.
            const beforeSecond = c.text
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            scene.sent = []
            scene.hold = true
            chat.pollNow()
            keyClick(Qt.Key_Escape)
            compare(c.readOnly, true, "composer must block typing while edit-end is queued")
            keyClick(Qt.Key_Z)
            compare(c.text, "Câu cũ đầu")
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(c.readOnly, false)
            compare(c.text, beforeSecond)
        }

        function test_legacy_poll_retries_on_reshow_and_chat_open() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. One stray InvalidAction before first good poll:edit: -> tab shown again recovers pencils.
            let stray = 1
            scene.override = req => req.indexOf("poll:edit:") === 0 && stray-- > 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            let chat = loadTab(366, 350, false)
            compare(chat.legacyPoll, true)
            compare(chat.editPollOk, false)
            compare(panelOf(chat).canEdit, false)
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)

            scene.sent = []
            tab.visible = false
            wait(20)
            tab.visible = true
            tryVerify(() => chat.hasHydrated && !chat.pending && chat.editPollOk, 2000)
            compare(chat.legacyPoll, false)
            compare(panelOf(chat).canEdit, true)
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)
            verify(requests("poll:edit:").length >= 1)
            // Existing messages must also be re-hydrated with Editable: true so pencils work.
            wait(20)
            waitForPolish(chat)
            const bubble = findAll(chat, "userBubble", true)[0]
            panelOf(chat).ensureItemVisible(bubble)
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            mouseMove(bubble, Math.floor(bubble.width / 2), Math.floor(bubble.height / 2))
            tryVerify(() => findAll(chat, "editMessage", true).length === 1, 500)

            // 2. One stray InvalidAction -> opening another chat recovers pencils.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            stray = 1
            scene.override = req => req.indexOf("poll:edit:") === 0 && stray-- > 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            chat = loadTab(366, 350, false)
            compare(chat.legacyPoll, true)
            compare(panelOf(chat).canEdit, false)

            scene.sent = []
            verify(chat.openChat(scene.otherChatId))
            tryVerify(() => !chat.pending && chat.viewedChat === scene.otherChatId && chat.hasHydrated, 2000)
            compare(chat.legacyPoll, false)
            compare(chat.editPollOk, true)
            compare(panelOf(chat).canEdit, true)
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)
            wait(20)
            waitForPolish(chat)
            const bubble2 = findAll(chat, "userBubble", true)[0]
            panelOf(chat).ensureItemVisible(bubble2)
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            mouseMove(bubble2, Math.floor(bubble2.width / 2), Math.floor(bubble2.height / 2))
            tryVerify(() => findAll(chat, "editMessage", true).length === 1, 500)

            // 3. Genuine older helper: retries once on re-show and once on chat-open, no visible error and no loop.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.legacyBroker = true
            chat = loadTab(366, 350, false)
            compare(chat.legacyPoll, true)

            scene.sent = []
            tab.visible = false
            wait(20)
            tab.visible = true
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
            wait(120)
            compare(requests("poll:edit:").length, 1, "re-show on older helper tries poll:edit: once")
            compare(chat.legacyPoll, true)
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)
            chat.pollNow()
            tryVerify(() => !chat.pending, 2000)
            compare(requests("poll:edit:").length, 1, "subsequent poll must not loop poll:edit:")

            scene.sent = []
            verify(chat.openChat(scene.otherChatId))
            tryVerify(() => !chat.pending && chat.viewedChat === scene.otherChatId && chat.hasHydrated, 2000)
            wait(120)
            compare(requests("poll:edit:").length, 1, "chat-open on older helper tries poll:edit: once")
            compare(chat.legacyPoll, true)
            compare(chat.note, "")
            compare(chat.dockNoticeLines.length, 0)
            chat.pollNow()
            tryVerify(() => !chat.pending, 2000)
            compare(requests("poll:edit:").length, 1, "no loop after chat-open fallback")
        }

        function test_escape_held_repeat_after_edit_does_not_close_island() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "Nháp giữ"

            // Verify handler wiring exists on TrialChat.
            verify(typeof chat.handleEscapeKey === "function", "TrialChat must expose handleEscapeKey")
            verify(typeof chat.handleEscapeRelease === "function", "TrialChat must expose handleEscapeRelease")
            const seenPresses = []
            const seenReleases = []
            const origPress = chat.handleEscapeKey
            const origRelease = chat.handleEscapeRelease
            chat.handleEscapeKey = function(event) {
                seenPresses.push(Boolean(event.isAutoRepeat))
                origPress(event)
            }
            chat.handleEscapeRelease = function(event) {
                if (event.key === Qt.Key_Escape)
                    seenReleases.push(Boolean(event.isAutoRepeat))
                origRelease(event)
            }

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.activeFocus, true)

            // Hold Escape: initial press cancels the edit; key repeats during and after end must not reach host.
            scene.hostEscapes = 0
            scene.sent = []
            scene.holdWhen = req => req === "edit-end"
            keyPress(Qt.Key_Escape)
            tryVerify(() => requests("edit-end").length === 1, 1000)
            compare(scene.hostEscapes, 0)

            const repeatDuring = { key: Qt.Key_Escape, modifiers: 0, isAutoRepeat: true, accepted: false }
            chat.handleEscapeKey(repeatDuring)
            compare(repeatDuring.accepted, true, "repeat Escape while edit-end is in flight must be swallowed")

            // Edit ends while Escape is still held down.
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null && !chat.editingActive, 2000)
            compare(c.text, "Nháp giữ")
            compare(c.activeFocus, true)

            // X11-style auto-repeat release must not disarm repeat swallowing.
            chat.handleEscapeRelease({ key: Qt.Key_Escape, modifiers: 0, isAutoRepeat: true, accepted: false })
            const repeatAfter = { key: Qt.Key_Escape, modifiers: 0, isAutoRepeat: true, accepted: false }
            chat.handleEscapeKey(repeatAfter)
            compare(repeatAfter.accepted, true, "repeat Escape after edit has ended must not close Island")
            compare(scene.hostEscapes, 0)

            // Real key release disarms swallowing; a fresh Escape then reaches the Island host.
            keyRelease(Qt.Key_Escape)
            verify(seenReleases.indexOf(false) !== -1, "Keys.onReleased must be wired to handleEscapeRelease")
            keyClick(Qt.Key_Escape)
            verify(seenPresses.indexOf(false) !== -1, "Keys.onEscapePressed must be wired to handleEscapeKey")
            compare(scene.hostEscapes, 1, "fresh Escape after release must reach host")

            // Even if a release event were lost, a fresh non-repeat Escape press clears the guard and reaches host.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            keyPress(Qt.Key_Escape)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 2)
        }

        function test_escape_with_history_open_while_editing() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)

            chat.openHistory()
            tryVerify(() => chat.historyOpen && chat.historyPage !== null, 2000)
            wait(20)
            waitForPolish(chat)

            scene.sent = []
            scene.hostEscapes = 0
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "historyOpen", false, 1000)
            compare(requests("edit-end").length, 0, "Escape with history open must close history, not cancel edit")
            compare(chat.editingMessage, 2)
            verify(find(chat, "aiEditStrip", true) !== null)
            compare(scene.hostEscapes, 0)
        }

        function test_escape_while_recording_and_editing() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.canRecordServer = true
            const chat = loadTab(366, 350, false)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)

            chat.startRecording()
            tryVerify(() => chat.recording && !chat.pending, 2000)
            wait(20)
            waitForPolish(chat)

            scene.sent = []
            scene.hostEscapes = 0
            scene.holdWhen = req => req === "rec-stop"
            keyClick(Qt.Key_Escape)
            tryVerify(() => requests("rec-stop").length === 1, 1000)
            compare(requests("edit-end").length, 0, "Escape while recording must stop recording, not cancel edit")
            compare(scene.hostEscapes, 0)

            // A second Escape while rec-stop is still in flight must also not cancel edit or reach host.
            keyClick(Qt.Key_Escape)
            compare(requests("edit-end").length, 0, "Escape while rec-stop is pending must not cancel edit")
            compare(scene.hostEscapes, 0)

            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.recording && !chat.pending, 2000)
            compare(chat.editingMessage, 2)
            verify(find(chat, "aiEditStrip", true) !== null)
        }

        function test_legacy_poll_reset_on_new_run() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.legacyBroker = true
            const chat = loadTab(366, 350, false)
            compare(chat.legacyPoll, true)
            compare(panelOf(chat).canEdit, false)

            // Helper restarts with a new Run that supports poll:edit:.
            scene.runId = "2".repeat(32)
            scene.legacyBroker = false
            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("poll:").length === 1, 2000)
            compare(chat.legacyPoll, false, "new Run must reset legacyPoll")

            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.editPollOk, 2000)
            verify(requests("poll:edit:").length >= 1, "poll after new Run must use poll:edit:")
            compare(panelOf(chat).canEdit, true)
        }

        function test_no_legacy_fallback_after_good_poll() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            compare(chat.editPollOk, true)
            compare(chat.legacyPoll, false)

            let failOnce = 1
            scene.override = req => req.indexOf("poll:edit:") === 0 && failOnce-- > 0
                ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("poll:edit:").length === 1, 2000)
            compare(chat.legacyPoll, false, "InvalidAction after a good poll:edit: must not fall back to legacyPoll")
            compare(requests("poll:").filter(r => r.indexOf("poll:edit:") !== 0).length, 0)
            compare(chat.dockNoticeLines.length, 1)

            scene.override = null
            scene.sent = []
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("poll:edit:").length === 1, 2000)
            compare(panelOf(chat).canEdit, true)
        }

        function test_edit_strip_hidden_while_sending() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)

            c.text = "Câu sửa đang gửi"
            scene.sent = []
            scene.hold = true
            chat.submit()
            compare(requests("turn:").length, 1)
            compare(find(chat, "aiEditStrip", true), null, "edit strip must hide while turn is in flight")

            // Broker accepts turn into opening state while Editing is still active.
            const tok = JSON.parse(requests("turn:")[0].slice(5)).Token
            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    scene.brokerState = "connecting"
                    scene.turnStatus = { Token: tok, State: "opening" }
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            scene.flushHeld()
            compare(find(chat, "aiEditStrip", true), null, "edit strip must stay hidden while turn is opening")

            // If refused, edit stays on and strip comes back.
            scene.override = null
            scene.hold = false
            scene.brokerState = "ready"
            scene.turnStatus = { Token: tok, State: "refused", Reason: "start" }
            chat.pollNow()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            verify(find(chat, "aiEditStrip", true) !== null, "edit strip must return after refused turn")
        }

        function test_external_edit_end_resend_keeps_typing_data() {
            return ["inflight", "lost", "question"].map(tag => ({ tag: tag }))
        }

        function test_external_edit_end_resend_keeps_typing(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const E = "com.macosglass.IslandAI1.Error."
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "nháp"
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "sửa"
            scene.endBrokerEdit()

            if (d.tag === "question") {
                scene.override = r => r.indexOf("turn:") === 0 ? { error: E + "SecretWarning" } : undefined
                chat.submit()
                tryVerify(() => !chat.pending && chat.shareNoticeMode === "secret", 2000)
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.editingMessage === 0, 2000)
                c.insert(c.text.length, " VIET THEM")
                scene.override = null
                chat.closeShareNotice(true)
                chat.pollNow()
                tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
                verify(c.text.indexOf("sửa") !== -1, "question must keep sửa: " + c.text)
                verify(c.text.indexOf("VIET THEM") !== -1, "question must keep typed words: " + c.text)
                verify(c.text.indexOf("nháp") !== -1, "question must keep nháp: " + c.text)
                compare(Object.keys(AiDraft.aside), [])
                return
            }

            // Send with poll held -> poll answers (no Editing) -> queued turn refused -> Send again at once.
            scene.holdWhen = r => r.indexOf("poll:") === 0
            chat.pollNow()
            chat.submit()
            tryVerify(() => scene.held.length === 1, 2000)
            scene.flushOne()
            tryVerify(() => !chat.turnUnsettled && chat.editingMessage === 0 && c.text === "sửa", 2000)

            // Hold everything after the second Send so we type while the second turn is open or lost.
            scene.holdWhen = () => true
            chat.submit()
            tryVerify(() => chat.turnUnsettled, 2000)
            if (d.tag === "lost") {
                scene.held = []
                chat.serviceOwned = false
                chat.serviceChanged(false)
                compare(chat.turnLost, true)
            }

            c.insert(c.text.length, " VIET THEM")
            scene.holdWhen = null
            scene.flushHeld()
            if (d.tag === "lost") {
                scene.runId = "2".repeat(32)
                chat.serviceOwned = true
                chat.serviceChanged(true)
            }
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 3000)
            chat.pollNow()
            tryVerify(() => !chat.pending, 2000)
            compare(Object.keys(AiDraft.aside), [])
            compare(AiDraft.sent, null)
            if (d.tag === "inflight") {
                compare(scene.blocks.slice(4).map(b => b.Text), ["sửa"])
                compare(c.text, " VIET THEM\n\nnháp")
            } else {
                verify(c.text.indexOf("sửa") !== -1, "lost must keep sửa: " + c.text)
                verify(c.text.indexOf("VIET THEM") !== -1, "lost must keep typed words: " + c.text)
                verify(c.text.indexOf("nháp") !== -1, "lost must keep nháp: " + c.text)
            }
        }

        function test_stale_tab_typing_after_cancel_in_other_copy_data() {
            return ["send", "hideshow", "poll", "pencil", "lost", "openother", "reload", "attach"].map(tag => ({ tag: tag }))
        }

        function test_stale_tab_typing_after_cancel_in_other_copy(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            let a = loadTab(366, 350, false)
            let ca = composerOf(a)
            ca.text = "nháp"
            const b = loadSecondTab(366, 350)

            clickPencil(a, 0)
            tryVerify(() => !a.pending && find(a, "aiEditStrip", true) !== null, 2000)
            // Drain A's 40ms post-edit poll while edit 2 is active so timing cannot pre-sync A before typing.
            a.pollNow()
            tryVerify(() => !a.pending, 2000)
            compare(find(a, "aiPollTimer", false).running, false)
            ca.text = "câu sửa"
            b.pollNow()
            tryVerify(() => !b.pending && b.editSynced, 2000)

            b.cancelEdit(true)
            tryVerify(() => !b.pending && find(b, "aiEditStrip", true) === null, 2000)
            tabB.visible = false

            // Type in stale A (now the only copy shown): joins restored draft first, leaves edit, shows joined draft.
            ca.insert(ca.text.length, " VIET THEM")
            compare(a.editingMessage, 0, d.tag + ": A must leave edit on typing")
            compare(a.editLoadedMessage, 0)
            compare(find(a, "aiEditStrip", true), null)
            compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
            compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")

            if (d.tag === "send") {
                a.submit()
                tryVerify(() => !a.pending && !a.turnUnsettled, 2000)
                compare(scene.blocks.slice(4).map(bl => bl.Text), ["nháp\n\ncâu sửa VIET THEM"])
                return
            }
            if (d.tag === "hideshow") {
                tab.visible = false
                wait(30)
                tab.visible = true
                tryVerify(() => !a.pending, 2000)
            } else if (d.tag === "poll") {
                a.pollNow()
                tryVerify(() => !a.pending, 2000)
            } else if (d.tag === "pencil") {
                clickPencil(a, 0)
                tryVerify(() => !a.pending && find(a, "aiEditStrip", true) !== null, 2000)
                compare(AiDraft.aside[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")
                a.cancelEdit(true)
                tryVerify(() => !a.pending && find(a, "aiEditStrip", true) === null, 2000)
            } else if (d.tag === "lost") {
                a.serviceOwned = false
                a.serviceChanged(false)
                scene.runId = "2".repeat(32)
                a.serviceOwned = true
                a.serviceChanged(true)
                tryVerify(() => a.hasHydrated && !a.pending, 2000)
            } else if (d.tag === "openother") {
                verify(a.openChat(scene.otherChatId))
                tryVerify(() => !a.pending && a.viewedChat === scene.otherChatId, 2000)
                compare(AiDraft.drafts["a".repeat(32)].text, "nháp\n\ncâu sửa VIET THEM")
                return
            } else if (d.tag === "attach") {
                verify(a.enqueue("attach:" + JSON.stringify(["file:///x/a.txt"])))
                tryVerify(() => !a.pending && a.stagedCount === 1, 2000)
            } else if (d.tag === "reload") {
                tab.source = ""
                wait(20)
                a = loadTab(366, 350, false)
                ca = composerOf(a)
            }
            compare(ca.text, "nháp\n\ncâu sửa VIET THEM", d.tag + ": both restored draft and typed words must survive")
            compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")
        }

        function test_stale_tab_typing_after_other_copy_sends_or_switches_and_ime_data() {
            return [
                { tag: "sent-in-b", action: "send", ime: false, pollBeforeCommit: false },
                { tag: "pencil-in-b", action: "pencil", ime: false, pollBeforeCommit: false },
                { tag: "ime-after-cancel", action: "cancel", ime: true, pollBeforeCommit: false },
                { tag: "ime-after-cancel-preedit-first", action: "cancel", ime: true, clearFirst: true },
                { tag: "ime-after-cancel-with-poll", action: "cancel", ime: true, pollBeforeCommit: true },
                { tag: "ime-after-pencil", action: "pencil", ime: true, pollBeforeCommit: false },
                { tag: "ime-after-pencil-with-poll", action: "pencil", ime: true, pollBeforeCommit: true }
            ]
        }

        function test_stale_tab_typing_after_other_copy_sends_or_switches_and_ime(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const a = loadTab(366, 350, false)
            const ca = composerOf(a)
            ca.text = "nháp"
            const b = loadSecondTab(366, 350)

            clickPencil(a, 0)
            tryVerify(() => !a.pending && find(a, "aiEditStrip", true) !== null, 2000)
            // Drain A's 40ms post-edit poll while edit 2 is active so timing cannot turn no-poll cases into poll cases.
            a.pollNow()
            tryVerify(() => !a.pending, 2000)
            compare(find(a, "aiPollTimer", false).running, false)
            ca.text = "câu sửa"
            b.pollNow()
            tryVerify(() => !b.pending && b.editSynced, 2000)

            if (d.action === "send") {
                b.submit()
                tryVerify(() => !b.pending && !b.turnUnsettled && find(b, "aiEditStrip", true) === null, 2000)
            } else if (d.action === "cancel") {
                b.cancelEdit(true)
                tryVerify(() => !b.pending && find(b, "aiEditStrip", true) === null, 2000)
            } else {
                b.requestEdit(4)
                tryVerify(() => !b.pending && b.editingMessage === 4 && composerOf(b).text === "Câu cũ hai", 2000)
            }
            tabB.visible = false

            if (d.ime) {
                a.preedit = " VIET THEM"
                if (d.pollBeforeCommit) {
                    a.pollNow()
                    tryVerify(() => !a.pending, 2000)
                    compare(ca.text, "câu sửa", d.tag + ": poll during IME must not reload composer")
                }
                if (d.clearFirst)
                    a.preedit = ""
                ca.insert(ca.text.length, " VIET THEM")
                // Wait for all signals of the same input event before reloading.
                compare(ca.text, "câu sửa VIET THEM", d.tag + ": must not join or reload under IME")
                if (d.action === "pencil") {
                    compare(AiDraft.aside[scene.chatId].text, "nháp", d.tag + ": aside must stay untouched while composing")
                    compare(AiDraft.drafts[scene.chatId].text, "Câu cũ hai")
                } else {
                    compare(AiDraft.drafts[scene.chatId].text, "nháp", d.tag + ": restored draft must stay untouched while composing")
                }

                // Finish composing -> same join rule applies now.
                a.preedit = ""
                wait(0)
                if (d.action === "pencil") {
                    verify(AiDraft.aside[scene.chatId] !== undefined, d.tag + ": B's edit aside must stay alive")
                    compare(AiDraft.aside[scene.chatId].message, 4)
                    compare(AiDraft.aside[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")
                    compare(AiDraft.drafts[scene.chatId].text, "Câu cũ hai")
                    if (d.pollBeforeCommit) {
                        compare(a.editingMessage, 4)
                        compare(ca.text, "Câu cũ hai")
                    } else {
                        compare(a.editingMessage, 0)
                        compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
                        a.pollNow()
                        tryVerify(() => !a.pending && a.editingMessage === 4 && a.editSynced, 2000)
                        compare(ca.text, "Câu cũ hai")
                    }
                    a.cancelEdit(true)
                    tryVerify(() => !a.pending && find(a, "aiEditStrip", true) === null, 2000)
                    compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
                } else {
                    compare(a.editingMessage, 0)
                    compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
                    compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")
                    a.pollNow()
                    tryVerify(() => !a.pending, 2000)
                    compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
                }
                return
            }

            // Non-IME sent-in-b and pencil-in-b (tst_ZSeven test_a_b_goes_on).
            ca.insert(ca.text.length, " VIET THEM")
            if (d.action === "send") {
                compare(a.editingMessage, 0)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
                tab.visible = false
                wait(30)
                tab.visible = true
                tryVerify(() => !a.pending, 2000)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
            } else {
                // Another keystroke must update aside cleanly without duplicating "nháp".
                ca.insert(ca.text.length, "!")
                compare(a.editingMessage, 0)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM!")
                compare(AiDraft.aside[scene.chatId].message, 4)
                compare(AiDraft.aside[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM!")
                compare(AiDraft.drafts[scene.chatId].text, "Câu cũ hai")
                tab.visible = false
                wait(30)
                tab.visible = true
                tryVerify(() => !a.pending && a.editingMessage === 4 && a.editSynced, 2000)
                compare(ca.text, "Câu cũ hai")
                compare(AiDraft.aside[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM!")
                a.cancelEdit(true)
                tryVerify(() => !a.pending && find(a, "aiEditStrip", true) === null, 2000)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM!")
            }
        }

        function test_stale_tab_ime_poll_before_finish_composition_data() {
            return [
                { tag: "pencil-held-poll", action: "pencil", delivery: "held", clearFirst: false },
                { tag: "pencil-async-poll", action: "pencil", delivery: "async", clearFirst: false },
                { tag: "pencil-clear-first-held-poll", action: "pencil", delivery: "held", clearFirst: true },
                { tag: "cancel-held-poll", action: "cancel", delivery: "held", clearFirst: false },
                { tag: "cancel-async-poll", action: "cancel", delivery: "async", clearFirst: false },
                { tag: "cancel-clear-first-held-poll", action: "cancel", delivery: "held", clearFirst: true },
                { tag: "send-held-poll", action: "send", delivery: "held", clearFirst: false }
            ]
        }

        function test_stale_tab_ime_poll_before_finish_composition(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const a = loadTab(366, 350, false)
            const ca = composerOf(a)
            ca.text = "nháp"
            const b = loadSecondTab(366, 350)

            clickPencil(a, 0)
            tryVerify(() => !a.pending && find(a, "aiEditStrip", true) !== null, 2000)
            // Drain A's 40ms post-edit poll while edit 2 is still active so only the targeted poll races IME finish.
            a.pollNow()
            tryVerify(() => !a.pending, 2000)
            compare(find(a, "aiPollTimer", false).running, false)

            ca.text = "câu sửa"
            b.pollNow()
            tryVerify(() => !b.pending && b.editSynced, 2000)

            if (d.action === "send") {
                b.submit()
                tryVerify(() => !b.pending && !b.turnUnsettled && find(b, "aiEditStrip", true) === null, 2000)
            } else if (d.action === "cancel") {
                b.cancelEdit(true)
                tryVerify(() => !b.pending && find(b, "aiEditStrip", true) === null, 2000)
            } else {
                b.requestEdit(4)
                tryVerify(() => !b.pending && b.editingMessage === 4 && composerOf(b).text === "Câu cũ hai", 2000)
            }
            tabB.visible = false

            a.preedit = " VIET THEM"
            if (d.delivery === "held") {
                scene.holdWhen = r => r.indexOf("poll:") === 0
                a.pollNow()
                tryVerify(() => scene.held.length === 1, 2000)
            }
            if (d.clearFirst)
                a.preedit = ""
            ca.insert(ca.text.length, " VIET THEM")
            compare(ca.text, "câu sửa VIET THEM", d.tag + ": must not join or reload before finishComposition")
            compare(a.staleEditPending, true, d.tag + ": stale typing under IME must stay queued")
            if (d.action === "pencil") {
                compare(AiDraft.aside[scene.chatId].text, "nháp", d.tag + ": aside must stay untouched before finishComposition")
                compare(AiDraft.drafts[scene.chatId].text, "Câu cũ hai")
            } else {
                compare(AiDraft.drafts[scene.chatId].text, "nháp", d.tag + ": restored draft must stay untouched before finishComposition")
            }

            // Deliver A's poll after preedit clears (composing=false) but before deferred finishComposition runs.
            if (d.delivery === "async") {
                a.pollNow()
                a.preedit = ""
            } else {
                if (!d.clearFirst)
                    a.preedit = ""
                scene.holdWhen = null
                scene.flushOne()
            }
            wait(0)
            tryVerify(() => !a.pending, 2000)

            compare(a.staleEditPending, false, d.tag + ": finishComposition must settle staleEditPending")
            if (d.action === "pencil") {
                verify(AiDraft.aside[scene.chatId] !== undefined, d.tag + ": B's edit aside must stay alive")
                compare(AiDraft.aside[scene.chatId].message, 4)
                compare(AiDraft.aside[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM",
                    d.tag + ": poll before finishComposition must not drop typed edit text")
                compare(AiDraft.drafts[scene.chatId].text, "Câu cũ hai")
                compare(a.editingMessage, 4)
                compare(a.editSynced, true)
                compare(ca.text, "Câu cũ hai")
                a.cancelEdit(true)
                tryVerify(() => !a.pending && find(a, "aiEditStrip", true) === null, 2000)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
            } else {
                compare(a.editingMessage, 0)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM",
                    d.tag + ": poll before finishComposition must not drop typed text or duplicate draft")
                compare(AiDraft.drafts[scene.chatId].text, "nháp\n\ncâu sửa VIET THEM")
                a.pollNow()
                tryVerify(() => !a.pending, 2000)
                compare(ca.text, "nháp\n\ncâu sửa VIET THEM")
            }
        }

        function test_unaware_copy_sends_and_types_while_inflight_or_lost_data() {
            return ["inflight-refused", "lost-type-after", "lost-type-before-and-after"].map(tag => ({ tag: tag }))
        }

        function test_unaware_copy_sends_and_types_while_inflight_or_lost(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const a = loadTab(366, 350, false)
            const ca = composerOf(a)
            ca.text = "nháp"
            const b = loadSecondTab(366, 350)
            const cb = composerOf(b)

            clickPencil(a, 0)
            tryVerify(() => !a.pending && find(a, "aiEditStrip", true) !== null, 2000)
            ca.text = "câu sửa"

            // B does not know of the edit yet and sends "nháp".
            scene.holdWhen = r => r.indexOf("turn:") === 0
            b.submit()
            tryVerify(() => scene.held.length === 1, 2000)
            tab.visible = false

            if (d.tag === "inflight-refused") {
                cb.insert(cb.text.length, " VIET TIEP")
                scene.holdWhen = null
                scene.flushHeld()
                tryVerify(() => !b.pending && b.editSynced, 2000)
                compare(cb.text, "câu sửa")
                verify(AiDraft.aside[scene.chatId].text.indexOf("nháp") !== -1)
                verify(AiDraft.aside[scene.chatId].text.indexOf("VIET TIEP") !== -1,
                    "typing during refused non-edit turn must be kept in aside: " + AiDraft.aside[scene.chatId].text)
                b.cancelEdit(true)
                tryVerify(() => !b.pending && find(b, "aiEditStrip", true) === null, 2000)
                verify(cb.text.indexOf("VIET TIEP") !== -1)
                return
            }

            if (d.tag === "lost-type-before-and-after")
                cb.insert(cb.text.length, " VIET TIEP")

            // Helper dies while B's turn is in flight.
            scene.held = []
            a.serviceOwned = false
            b.serviceOwned = false
            b.serviceChanged(false)
            a.serviceChanged(false)
            compare(b.turnLost, true)

            if (d.tag === "lost-type-after")
                cb.insert(cb.text.length, " VIET TIEP")
            else
                cb.insert(cb.text.length, " NUA")

            // Helper comes back on a new run without the edit.
            scene.holdWhen = null
            scene.editing = null
            scene.runId = "2".repeat(32)
            b.serviceOwned = true
            b.serviceChanged(true)
            tryVerify(() => b.hasHydrated && !b.pending && !b.turnUnsettled, 3000)
            b.pollNow()
            tryVerify(() => !b.pending, 2000)

            verify(cb.text.indexOf("câu sửa") !== -1, d.tag + ": correction must be kept: " + cb.text)
            verify(cb.text.indexOf("nháp") !== -1, d.tag + ": original draft must be kept: " + cb.text)
            verify(cb.text.indexOf("VIET TIEP") !== -1, d.tag + ": typed words must be kept: " + cb.text)
            if (d.tag === "lost-type-before-and-after")
                verify(cb.text.indexOf("NUA") !== -1, d.tag + ": words typed after helper died must be kept: " + cb.text)
            compare(Object.keys(AiDraft.aside), [])
        }

        function test_edit_sync_ignored_older_view_and_failed_queue() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // 1. Minor 1 (tst_ZSeven test_d_older_once): older-View reply to edit: clears editSyncPending.
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)
            c.text = "của tôi"
            scene.editing = { Message: 2, Files: false }
            let n = 0
            scene.override = r => r.indexOf("edit:") === 0 && n++ === 0
                ? { value: JSON.stringify(Object.assign(scene.viewPayload(), { View: 0 })) } : undefined
            chat.pollNow()
            tryVerify(() => !chat.pending && requests("edit:").length === 1, 2000)
            compare(chat.editSyncPending, false, "ignored older-view edit: reply must clear editSyncPending")
            verify(find(chat, "aiEditStrip", true) !== null, "strip with Hủy must show instead of sticking hidden")
            compare(find(chat, "aiSend", false).enabled, false)

            // Re-showing retries edit: once and syncs cleanly.
            scene.override = null
            tab.visible = false
            wait(20)
            tab.visible = true
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            compare(c.text, "Câu cũ đầu")
            compare(AiDraft.aside[scene.chatId].text, "của tôi")

            // 2. Queued edit: dropped by keepWithoutWorker() also clears editSyncPending.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            const chat2 = loadTab(366, 350, false)
            scene.editing = { Message: 2, Files: false }
            chat2.editingMessage = 2
            scene.holdWhen = r => r === "folders"
            verify(chat2.enqueue("folders"))
            chat2.syncEditAfterReload(2)
            compare(chat2.editSyncPending, true)
            compare(chat2.editQueued, true)
            chat2.keepWithoutWorker()
            compare(chat2.editQueued, false)
            compare(chat2.editSyncPending, false, "dropping queued edit: in keepWithoutWorker must clear editSyncPending")
            verify(find(chat2, "aiEditStrip", true) !== null)

            // 3. In-flight edit: skipped when logout is queued, and logout fails -> editSyncPending must clear.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            const chat3 = loadTab(366, 350, false)
            scene.editing = { Message: 2, Files: false }
            scene.holdWhen = r => r.indexOf("edit:") === 0
            chat3.pollNow()
            tryVerify(() => requests("edit:").length === 1 && chat3.editSyncPending, 2000)
            scene.override = r => r === "logout"
                ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
                : (r.indexOf("edit:") === 0 ? { error: "com.macosglass.IslandAI1.Error.InvalidEdit" } : undefined)
            verify(chat3.enqueue("logout"))
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat3.pending && requests("logout").length === 1, 2000)
            compare(chat3.editSyncPending, false, "skipped edit: behind failed logout must clear editSyncPending")
            verify(find(chat3, "aiEditStrip", true) !== null)
        }

        function test_reset_page_multipage_during_edit_data() {
            return [
                { tag: "on-page1", cut: 32, gone: false },
                { tag: "on-page2", cut: 16, gone: false },
                { tag: "on-page2-shifted", cut: 16, gone: false, shift: true },
                { tag: "gone", cut: 16, gone: true }
            ]
        }

        function test_reset_page_multipage_during_edit(d) {
            failOnWarning(/Unable to assign \[undefined\]/)
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const mk = (from, n) => {
                const o = []
                for (let i = from; i < from + n; ++i) {
                    o.push({ ID: i * 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu " + i, Message: i * 2, Editable: true })
                    o.push({ ID: i * 2 + 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời\n\ndài " + i, Message: i * 2 + 1, Status: "done" })
                    scene.messageTexts[i * 2] = "Câu " + i
                }
                return o
            }
            scene.blocks = mk(1, 16)
            const chat = loadTab(366, 350, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const msg = 32
            settleLayout(chat)

            chat.requestEdit(msg)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) !== null, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, true)

            let all = d.gone ? mk(1, 14) : mk(1, 16)
            if (d.shift) {
                // Prepend extra earlier turns so msg 32 moves far below its previous row index.
                const extra = []
                for (let i = 1; i <= 10; ++i)
                    extra.push({ ID: 100 + i, Conversation: 1, Role: "notice", Kind: "info", Text: "Ghi chú thêm\n\ndòng " + i })
                all = extra.concat(all)
            }
            if (d.gone)
                scene.editing = { Message: msg, Files: false }
            scene.blocks = all
            let didReset = false
            scene.override = r => {
                if (r.indexOf("poll:") !== 0)
                    return undefined
                const q = r.replace(/^poll:(edit:)?/, "").split(":")
                const from = Number(q[q.length - 2])
                const first = !didReset
                didReset = true
                const f = first ? 0 : from
                const to = f < d.cut ? Math.min(d.cut, all.length) : all.length
                return { value: JSON.stringify(scene.viewPayload({
                    Next: to + ":0", More: to < all.length, Blocks: all.slice(f, to), CanEdit: true, Reset: first
                })) }
            }
            chat.pollNow()
            tryVerify(() => !chat.pending && !chat.morePending && panel.blockCount === all.length, 3000)
            settleLayout(chat)
            scene.override = null

            if (d.gone) {
                compare(panel.holdingEdit, false, "multi-page Reset without edited message must end hold")
                compare(panel.editedMessage, 0)
            } else {
                compare(panel.holdingEdit, true, d.tag + ": multi-page Reset with message must keep hold")
                compare(panel.editedMessage, msg)
                const range = panel.editedRange()
                verify(range !== null, d.tag + ": edited message must be in model")
                const row = list.itemAtIndex(range.first)
                verify(row !== null, d.tag + ": edited bubble row must be materialized on screen")
                const b = find(row, "userBubble", true)
                verify(b !== null)
                const rect = b.mapToItem(list, 0, 0, b.width, b.height)
                verify(rect.y >= -1.5 && rect.y + rect.height <= list.height + 1.5,
                    d.tag + ": edited bubble must be visible on screen, y=" + rect.y + " bot=" + (rect.y + rect.height) + " h=" + list.height)
            }

            if (find(chat, "aiEditStrip", true)) {
                chat.cancelEdit(true)
                tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
                settleLayout(chat)
            }
            scene.blocks = all.concat(mk(40, 3))
            chat.pollNow()
            tryVerify(() => !chat.pending && panel.blockCount === scene.blocks.length, 2000)
            settleLayout(chat)
            compare(panel.holdingEdit, false)
            compare(panel.atTail, true)
            compare(panel.endShown(), true, d.tag + ": end must be shown after new rows arrive")
        }

        function test_guard_edit_sync_finally_and_opening_check() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)

            // 1. Guards finally (~3570) clearing editSyncPending when a reply sets needEditSync
            // and returns early at chat.phase === "failed" before syncEditAfterReload.
            const chat = loadTab(366, 350, false)
            compare(chat.serverCanEdit, true)
            scene.sent = []
            scene.override = r => r === "folders" ? {
                value: JSON.stringify(scene.viewPayload({
                    State: "failed",
                    Editing: { Message: 2, Files: false },
                    Folders: []
                }))
            } : undefined
            verify(chat.enqueue("folders"))
            tryVerify(() => !chat.pending && requests("folders").length === 1, 2000)
            scene.override = null
            compare(chat.phase, "failed")
            compare(chat.editingMessage, 2)
            compare(chat.editSyncPending, false, "finally must clear editSyncPending on early failed return")
            verify(find(chat, "aiEditStrip", true) !== null, "strip with Hủy must not stay stuck hidden")
            compare(requests("edit:").length, 0)

            // 2. Guards !opening in canTryEditSync (~1987) both on composing end and on poll reply.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.editing = { Message: 2, Files: false }
            scene.brokerState = "connecting"
            scene.turnStatus = { Token: "open-1", State: "opening" }
            const chat2 = loadTab(366, 350, false)
            compare(chat2.serverCanEdit, true)
            compare(chat2.openingTurn, true)
            compare(chat2.editingMessage, 2)
            compare(requests("edit:").length, 0, "poll while opening must not send doomed edit:")

            // Finish composing while the turn is still opening -> onComposingChanged calls canTryEditSync(2).
            chat2.preedit = "gõ"
            chat2.preedit = ""
            wait(50)
            compare(requests("edit:").length, 0, "canTryEditSync(!opening) must block sync on composing end while opening")
            compare(chat2.canTryEditSync(2), false)

            // Once opening ends, poll syncs edit: cleanly without having tripped editSyncFailed.
            scene.brokerState = "ready"
            scene.turnStatus = { Token: "open-1", State: "refused", Reason: "start" }
            chat2.pollNow()
            tryVerify(() => !chat2.pending && chat2.editSynced, 2000)
            compare(requests("edit:").length, 1)
            compare(composerOf(chat2).text, "Câu cũ đầu")
        }

        function test_random_edit_conservation() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            let h = null
            const build = req => {
                const m = h
                const refuse = name => replyObj.createObject(scene, {
                    isError: true, error: { name: "com.macosglass.IslandAI1.Error." + name }
                })
                const endEdit = () => {
                    if (m.edit) {
                        m.items = m.aside.concat(m.items)
                        m.aside = []
                        m.edit = null
                    }
                }
                const opening = () => m.turn && m.turn.s === "opening"
                let text = null
                if (req.indexOf("chat-open:") === 0) {
                    const to = req.slice(10)
                    if (to !== m.chat) { endEdit(); m.items = []; m.chat = to; m.view++ }
                } else if (req === "chat-new" || req === "chat-carry") {
                    endEdit(); m.items = []; m.chat = ""; m.view++
                } else if (req === "logout") {
                    if (opening()) m.turn.s = "refused"
                    endEdit(); m.items = []; m.off = true; m.chat = ""; m.view++
                } else if (req === "connect") {
                    m.off = false
                } else if (req === "share-accept") {
                    m.share = true
                } else if (req === "edit-end") {
                    endEdit()
                } else if (req.indexOf("edit:") === 0) {
                    const e = JSON.parse(req.slice(5))
                    const row = (m.store[m.chat] || [])[e.Message - 1]
                    if (m.off || e.Chat !== m.chat || !row || opening())
                        return refuse("InvalidEdit")
                    if (!m.edit) { m.aside = m.items; m.items = [] }
                    m.edit = { msg: e.Message }
                    text = row.t
                } else if (req.indexOf("turn:") === 0) {
                    const t = JSON.parse(req.slice(5))
                    if ((t.Edits || 0) !== (m.edit ? m.edit.msg : 0)) { m.badEdits++; return refuse("InvalidTurn") }
                    if (t.Chat !== m.chat || m.off || opening()) return refuse("InvalidTurn")
                    if (t.Items.length !== m.items.length) return refuse("ItemsChanged")
                    if (m.ask && !t.Confirm && !(m.ask === "ConsentRequired" && m.share)) return refuse(m.ask)
                    if (m.took[t.Token]) m.doubled = true
                    m.took[t.Token] = true
                    m.turn = { t: t.Token, chat: t.Chat, view: m.view, text: t.Text, s: "opening", edits: t.Edits || 0, edit: m.edit, items: m.items }
                    m.items = []
                }
                const st = {
                    State: m.off ? "disconnected" : (opening() ? "connecting" : "idle"),
                    Used: 0, Model: "", View: m.view, Rev: 0, Run: m.run, Lazy: true,
                    Unlimited: true, Desktop: true, Items: m.items, ShareAccepted: m.share, Chat: m.chat
                }
                if (m.edit) {
                    st.Editing = { Message: m.edit.msg, Files: false }
                    if (text !== null) st.Editing.Text = text
                }
                if (m.turn) {
                    st.Turn = { Token: m.turn.t, State: m.turn.s }
                    if (m.turn.s === "refused") st.Turn.Reason = "start"
                    if (m.turn.s === "sent") st.Live = m.turn.chat
                }
                if (req.indexOf("poll:") === 0) {
                    const p = req.replace(/^poll:(edit:)?/, "").split(":")
                    const blks = (m.store[m.chat] || []).map((x, i) => {
                        const b = { ID: i + 1, Conversation: 1, Role: "user", Kind: "text", Text: x.t, Message: i + 1, Editable: true }
                        if (x.edits) b.Edits = x.edits
                        if (x.edited) b.Edited = true
                        return b
                    })
                    const from = p.length === 3 && Number(p[0]) !== m.view ? 0 : Number(p[p.length - 2])
                    const upto = Math.min(blks.length, from + (m.pages || 99))
                    st.Next = upto + ":0"
                    st.More = upto < blks.length
                    st.Blocks = blks.slice(Math.min(from, blks.length), upto)
                    st.CanEdit = !m.off && m.chat !== ""
                }
                return replyObj.createObject(scene, { value: JSON.stringify(st) })
            }
            const outcome = stored => {
                const m = h
                if (!m.turn || m.turn.s !== "opening") return
                const q = m.turn
                if (stored) {
                    const here = q.chat === "" && m.chat === "" && m.view === q.view
                    if (q.chat === "") q.chat = "chat-n" + (++m.made)
                    const list = m.store[q.chat] || []
                    if (q.edits) list[q.edits - 1].edited = true
                    m.store[q.chat] = list.concat([{ t: q.text, edits: q.edits }])
                    if (here) m.chat = q.chat
                    if (q.edit && m.edit === q.edit) { m.items = m.aside.concat(m.items); m.aside = []; m.edit = null }
                    q.s = "sent"
                } else {
                    if (m.chat === q.chat && m.view === q.view) m.items = q.items.concat(m.items)
                    q.s = "refused"
                }
            }
            const bus = {
                asyncCall: function(msg, ok, no) {
                    const req = String(msg.arguments[0]), run = h
                    const go = () => {
                        if (run !== h || run.dead) {
                            no(replyObj.createObject(scene, { isError: true, error: { name: "org.freedesktop.DBus.Error.NoReply" } }))
                            return
                        }
                        const c = build(req)
                        if (c.isError) no(c); else ok(c)
                    }
                    if (h.slow) h.held.push(go); else Qt.callLater(go)
                }
            }

            const stat = { lost: 0, twice: 0, stuck: 0, doubled: 0, differs: 0, helperOnly: 0, tabOnly: 0 }
            let detail = ""
            const fail = (kind, run, msg) => { stat[kind]++; if (!detail) detail = kind + " run=" + run + " " + msg }

            // Fixed seeds that lost words before (seed0=93001836 runs 19 & 59) + randomized runs with C-1a event.
            const runs = [
                { seed: 7919 * 20 + 93001836, steps: 28, legacyOps: true },
                { seed: 7919 * 60 + 93001836, steps: 28, legacyOps: true }
            ]
            for (let r = 0; r < 14; ++r)
                runs.push({ seed: 7919 * (r + 1) + 1557, steps: 24, legacyOps: false })

            for (let run = 0; run < runs.length; ++run) {
                AiDraft.clear()
                let seed = runs[run].seed
                const random = n => (seed = seed * 48271 % 2147483647) % n
                const row = t => ({ t: t, edits: 0 })
                h = {
                    chat: "chat-a", view: 1, run: "a".repeat(32),
                    store: { "chat-a": [row("o1;"), row("o2;"), row("o3;")], "chat-b": [row("o4;"), row("o5;")] },
                    turn: null, made: 0, took: {}, doubled: false, items: [], aside: [], edit: null,
                    share: true, ask: "", pages: random(3) === 0 ? 1 : 0, held: [], slow: false, dead: false, off: false, badEdits: 0
                }
                tab.width = 366; tab.height = 350
                tab.setSource("TrialChat.qml", { sessionBus: bus })
                let chat = tab.item
                chat.availableHeight = 350
                chat.serviceOwned = true
                chat.warmedAt = Date.now() + 1e9
                const words = [], many = {}, gone = {}
                let serial = 0, word = ""
                const flush = () => { h.slow = false; while (h.held.length) h.held.shift()() }
                const settleTime = () => { for (let k = 0; k < 10; ++k) wait(1) }
                const wordsOf = t => (t || "").split(/\s*;\s*/).filter(x => x).map(x => x + ";")
                const giveUp = key => {
                    if (!AiDraft.aside[key]) return
                    if (word) gone[word] = true
                    const q = AiDraft.sent && AiDraft.sent.chat === key && AiDraft.sent.state === "question" ? AiDraft.sent.text : ""
                    for (const x of wordsOf((AiDraft.drafts[key] || {}).text + ";" + q))
                        if (AiDraft.aside[key].text.indexOf(x) < 0) gone[x] = true
                }
                const giveUpAll = () => { for (const k in AiDraft.aside) giveUp(k) }
                const ending = () => /^(edit:|chat-|logout)/.test(chat.inFlightRequest)
                    || chat.requestQueue.some(r => /^(edit:|chat-|logout)/.test(r))
                settleTime()

                const type = kind => {
                    const c = composerOf(chat)
                    if (c.readOnly) return ""
                    if (chat.phase !== "ready" && chat.phase !== "connecting" && chat.phase !== "streaming") return ""
                    const w = "w" + (++serial) + ";"
                    if (c.text.length && AiDraft.sent && AiDraft.sent.given)
                        for (const x of wordsOf(c.text)) many[x] = true
                    words.push(w)
                    if (ending()) gone[w] = true
                    c.cursorPosition = c.text.length
                    if (kind === "ime ") { chat.preedit = w; return w }
                    c.insert(c.text.length, w)
                    return w
                }
                const commit = () => {
                    if (!word) return
                    if (ending()) gone[word] = true
                    const c = composerOf(chat)
                    if (!c.readOnly) c.insert(c.text.length, word)
                    else gone[word] = true
                    chat.preedit = ""; word = ""
                    wait(0)
                }
                const quiet = () => {
                    if (h.slow || word || chat.composing || h.off) return
                    for (let k = 0; k < 40 && (chat.pending || !chat.hasHydrated || chat.morePending); ++k) wait(5)
                    if (chat.pending || chat.requestQueue.length || AiDraft.sent || chat.shareNoticeMode || chat.helperGone) return
                    chat.pollNow(); settleTime()
                    for (let k = 0; k < 20 && chat.pending; ++k) wait(5)
                    if (chat.pending || AiDraft.sent || Object.keys(AiDraft.waiting).length || chat.viewedChat !== h.chat
                            || (h.turn && h.turn.s === "opening")) return
                    const e = h.edit ? h.edit.msg : 0, a = AiDraft.aside[h.chat]
                    if (e && (chat.editingMessage !== e || !a || a.message !== e))
                        fail("helperOnly", run, "helper=" + e + " tab=" + chat.editingMessage)
                    if (!e && (chat.editingMessage || Object.keys(AiDraft.aside).length))
                        fail("tabOnly", run, "tab=" + chat.editingMessage + " aside=" + JSON.stringify(AiDraft.aside))
                    if (composerOf(chat).text !== AiDraft.get(chat.currentDraftKey()).text)
                        fail("differs", run, composerOf(chat).text + " vs " + AiDraft.get(chat.currentDraftKey()).text)
                }

                const ops = runs[run].legacyOps
                    ? [0,1,3,4,4,5,6,7,8,8,10,10,11,12,13,11,12,14,16,17,18,18,19,20,20,21,22,22,23,25,24]
                    : [0,1,3,4,4,5,6,7,8,8,10,10,11,12,13,11,12,14,16,17,18,18,19,20,20,21,22,22,23,25,26,24]
                for (let step = 0; step < runs[run].steps; ++step) {
                    const op = ops[random(ops.length)]
                    if (op < 3 && !word) type("type ")
                    else if (op === 3 && !word) word = type("ime ")
                    else if (op === 4) commit()
                    else if (op < 8 && !word) { if (composerOf(chat).text) chat.submit() }
                    else if (op === 8 || op === 9) { outcome(true); chat.pollNow() }
                    else if (op === 10) { outcome(false); chat.pollNow() }
                    else if (op < 14) {
                        const rows = h.store[chat.viewedChat] || []
                        if (rows.length && panelOf(chat).canEdit) {
                            commit()
                            const n = 1 + random(rows.length)
                            if (AiDraft.aside[chat.viewedChat]) giveUp(chat.viewedChat)
                            for (const x of wordsOf(rows[n - 1].t)) many[x] = true
                            chat.requestEdit(n)
                        }
                    } else if (op === 14 || op === 15) {
                        if (chat.editingMessage && !word) {
                            if (!chat.turnHolds && !chat.turnInFlight && !chat.openingTurn) giveUp(chat.viewedChat)
                            chat.cancelEdit(true)
                        }
                    } else if (op === 16) {
                        const to = random(2) ? "chat-a" : "chat-b"
                        if (chat.viewedChat !== to) { giveUpAll(); chat.openChat(to) }
                    } else if (op === 17 && !word) { giveUpAll(); chat.newChat(false) }
                    else if (op === 18) {
                        const stored = random(2) === 1 && !(h.turn && h.turn.chat === "")
                        outcome(stored); h.dead = true; flush()
                        chat.serviceOwned = false; chat.serviceChanged(false)
                        const old = h
                        h = {
                            chat: "", view: 100 + step * 10, run: String(step % 10).repeat(32),
                            store: old.store, turn: null, made: old.made, took: old.took, doubled: old.doubled,
                            items: [], aside: [], edit: null, share: old.share, ask: old.ask, pages: old.pages,
                            held: [], slow: false, dead: false, off: false, badEdits: old.badEdits
                        }
                        if (random(2)) settleTime()
                        chat.serviceOwned = true; chat.serviceChanged(true)
                    } else if (op === 19) {
                        if (word) { words.splice(words.indexOf(word), 1); word = "" }
                        tab.source = ""; tab.setSource("TrialChat.qml", { sessionBus: bus })
                        chat = tab.item; chat.availableHeight = 350; chat.serviceOwned = true; chat.warmedAt = Date.now() + 1e9
                    } else if (op === 20) { if (h.slow) flush(); else h.slow = true }
                    else if (op === 21) { h.ask = ["SecretWarning", "", "ConsentRequired"][random(3)]; if (h.ask === "ConsentRequired") h.share = false }
                    else if (op === 22) {
                        if (chat.shareNoticeMode && chat.shareNoticeMode !== "signout") {
                            if (random(3)) chat.acceptShareNotice(false); else chat.closeShareNotice(true)
                        }
                    } else if (op === 23) { if (random(3) === 0 && chat.desktop && !word) { giveUpAll(); chat.enqueue("logout") } }
                    else if (op === 24) {
                        if (h.off) chat.enqueue("connect")
                        else { h.items = h.items.concat([{ ID: "f" + (++serial), Kind: "text", Name: "a.txt", Bytes: 10, Warn: random(2) ? "secret" : "" }]); chat.pollNow() }
                    } else if (op === 25) {
                        if (h.edit && !h.slow && !(h.turn && h.turn.s === "opening")) {
                            h.items = h.aside.concat(h.items); h.aside = []; h.edit = null; chat.pollNow()
                        }
                    } else if (op === 26) {
                        if (h.edit && !h.slow && !word && !(h.turn && h.turn.s === "opening") && composerOf(chat).text) {
                            h.items = h.aside.concat(h.items); h.aside = []; h.edit = null
                            h.slow = true
                            chat.pollNow()
                            chat.submit()
                            for (let k = 0; k < 2 && h.held.length; ++k) h.held.shift()()
                            settleTime()
                            if (composerOf(chat).text) {
                                chat.submit()
                                type("type ")
                            }
                            flush()
                        }
                    }
                    if (random(3)) settleTime()
                    if (random(3) === 0) quiet()
                }
                commit(); h.ask = ""; flush(); settleTime()
                if (chat.shareNoticeMode) chat.closeShareNotice(false)
                if (h.off) chat.enqueue("connect")
                settleTime(); outcome(false); chat.pollNow(); settleTime(); quiet()
                for (const id of ["chat-a", "chat-b"].concat(Object.keys(h.store).filter(x => x.indexOf("chat-n") === 0))) {
                    giveUpAll(); chat.openChat(id); settleTime()
                    for (let k = 0; k < 40 && (chat.pending || !chat.hasHydrated || chat.morePending || chat.viewedChat !== id); ++k) wait(15)
                    settleTime()
                }
                giveUpAll(); chat.newChat(false); settleTime(); wait(30)
                let all = ""
                for (const k in h.store) all += h.store[k].map(x => x.t).join(" ") + " "
                for (const k in AiDraft.drafts) all += AiDraft.drafts[k].text + " "
                if (AiDraft.sent || Object.keys(AiDraft.waiting).length || Object.keys(AiDraft.aside).length || AiDraft.endAside)
                    fail("stuck", run, JSON.stringify(AiDraft.aside))
                if (h.doubled) fail("doubled", run, "")
                for (const w of words) {
                    const n = all.split(" ").join("").split(w).length - 1
                    if (n === 0 && !gone[w]) fail("lost", run, w)
                    if (n > 1 && !many[w]) fail("twice", run, w + " x" + n)
                }
                tab.source = ""
            }
            compare(stat, { lost: 0, twice: 0, stuck: 0, doubled: 0, differs: 0, helperOnly: 0, tabOnly: 0 }, detail)
        }

        function isDescendant(item, ancestor) {
            for (let p = item; p; p = p.parent) {
                if (p === ancestor)
                    return true
            }
            return false
        }

        function isShownIn(item, root) {
            if (!item || item.width <= 0 || item.height <= 0 || (root && !isDescendant(item, root)))
                return false
            for (let p = item; p && p !== root; p = p.parent) {
                if (p.visible === false || p.opacity === 0)
                    return false
            }
            return !root || root.visible !== false
        }

        function visibleTextsIn(node, root, out, seen) {
            out = out || []
            seen = seen || new Set()
            if (!node || seen.has(node) || node.visible === false || node.opacity === 0)
                return out
            seen.add(node)
            const r = root || node
            if (node.text !== undefined && typeof node.text === "string" && node.text.length > 0
                    && (node.textFormat !== undefined || node.cursorPosition !== undefined)
                    && isShownIn(node, r)) {
                out.push(node.text)
            }
            const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
            for (const list of lists) {
                if (!list)
                    continue
                for (let i = 0; i < list.length; ++i)
                    visibleTextsIn(list[i], r, out, seen)
            }
            return out
        }

        function findToggle(root, label) {
            const seen = new Set()
            const stack = [root]
            while (stack.length > 0) {
                const cur = stack.pop()
                if (!cur || seen.has(cur) || cur.visible === false || cur.opacity === 0)
                    continue
                seen.add(cur)
                if (typeof cur.clicked === "function" && cur.enabled !== false && isShownIn(cur, root)) {
                    if (cur.text === label || visibleTextsIn(cur, cur).indexOf(label) !== -1)
                        return cur
                }
                const lists = [cur.children, cur.data, cur.contentItem ? [cur.contentItem] : null]
                for (const list of lists) {
                    if (!list)
                        continue
                    for (let i = 0; i < list.length; ++i)
                        stack.push(list[i])
                }
            }
            return null
        }

        function clickPencilAtRow(chat, rowIdx) {
            const list = find(chat, "transcript", false)
            list.positionViewAtIndex(rowIdx, ListView.Center)
            list.forceLayout()
            waitForPolish(chat)
            const row = list.itemAtIndex(rowIdx)
            verify(row !== null, "row " + rowIdx + " must exist")
            const bubble = find(row, "userBubble", true)
            verify(bubble !== null, "row " + rowIdx + " must have visible userBubble")
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            mouseMove(bubble, Math.floor(bubble.width / 2), Math.floor(bubble.height / 2))
            tryVerify(() => findAll(row, "editMessage", true).length === 1, 500)
            mouseClick(findAll(row, "editMessage", true)[0])
        }

        function verifyRowsFolded(list, hiddenIndices, prevVisIdx, nextVisIdx, tag) {
            list.forceLayout()
            waitForPolish(list)
            for (let i = 0; i < hiddenIndices.length; ++i) {
                const idx = hiddenIndices[i]
                const del = list.itemAtIndex(idx)
                if (del) {
                    verify(!del.visible && del.height <= 0.5,
                        tag + ": hidden row " + idx + " must have !visible and height 0 (visible=" + del.visible + " h=" + del.height + ")")
                    compare(visibleTextsIn(del, del).length, 0, tag + ": hidden row " + idx + " must render no text")
                }
            }
            if (prevVisIdx >= 0 && nextVisIdx >= 0) {
                const prevDel = list.itemAtIndex(prevVisIdx)
                const nextDel = list.itemAtIndex(nextVisIdx)
                verify(prevDel !== null && prevDel.visible && prevDel.height > 0, tag + ": prev visible row " + prevVisIdx + " missing")
                verify(nextDel !== null && nextDel.visible && nextDel.height > 0, tag + ": next visible row " + nextVisIdx + " missing")
                verify(Math.abs(nextDel.y - (prevDel.y + prevDel.height)) <= 0.5,
                    tag + ": blank row gap between " + prevVisIdx + " and " + nextVisIdx
                    + " (prevEnd=" + (prevDel.y + prevDel.height) + " nextY=" + nextDel.y + ")")
            }
        }

        // Desktop auto-fold on incremental Edits (all assistant display formats + adjacent pair),
        // pointer expand/collapse, old-pencil access, and non-desktop preservation.
        function test_desktop_edit_fold_incremental_and_non_desktop_preserve_data() {
            return [
                { tag: "desktop-366", desktop: true, w: 366, h: 350 },
                { tag: "non-desktop", desktop: false, w: 366, h: 350 }
            ]
        }

        function test_desktop_edit_fold_incremental_and_non_desktop_preserve(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = d.desktop
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ đầu", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Tiêu đề cũ", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đoạn trả lời cũ", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "list", Text: "Mục danh sách cũ", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "code", Language: "js", Text: "const oldCode = 1", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "diff", Text: "-oldLine\n+newLine", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "table", Text: "| Cột | Giá trị |\n| --- | --- |\n| cũ | 42 |", Message: 3, Status: "done" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Câu kế bên", Message: 4, Editable: true },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời kế bên", Message: 5, Status: "done" }
            ]
            scene.messageTexts = { 2: "Câu cũ đầu", 4: "Câu kế bên" }
            const origSnapshot = scene.blocks.slice(0, 7).map(b => b.Text)

            const chat = loadTab(d.w, d.h, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const c = composerOf(chat)

            // Real user edit on message 2 via hover-pencil + Return; broker accepts with Edits: 2 and answers.
            clickPencilAtRow(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.forceActiveFocus()
            c.text = "Câu đầu bản sửa"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 10, 2000)
            scene.blocks = scene.blocks.concat([
                { ID: scene.nextBlockId++, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời mới sau sửa", Message: scene.nextMsgId++, Status: "done" }
            ])
            chat.pollNow()
            tryVerify(() => !chat.pending && panel.blockCount === 11, 2000)
            settleLayout(chat)

            // Stored data and model text remain intact (no deletion or rewrite).
            for (let i = 0; i < origSnapshot.length; ++i) {
                compare(scene.blocks[i].Text, origSnapshot[i], d.tag + ": stored block " + i + " must stay unchanged")
                compare(list.model.get(i).body, origSnapshot[i], d.tag + ": model block " + i + " must stay unchanged")
            }

            // Inspect original pair at top of transcript.
            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const row0 = list.itemAtIndex(0)
            verify(row0 !== null && row0.visible, d.tag + ": original user row must remain materialized")
            const bubble0 = find(row0, "userBubble", true)
            const mark0 = find(row0, "editedMark", true)
            verify(bubble0 !== null && bubble0.height > 0, d.tag + ": userBubble must remain visible")
            verify(mark0 !== null && mark0.text === "Đã sửa", d.tag + ": editedMark must remain visible")
            verify(mark0.mapToItem(bubble0, 0, 0).y >= bubble0.height, d.tag + ": editedMark must sit below userBubble")

            if (!d.desktop) {
                // Non-desktop preserves full unfolded original question and answer, with no fold toggle.
                compare(findToggle(panel, "Xem bản cũ"), null, "non-desktop must not fold edited messages")
                compare(findToggle(panel, "Thu gọn"), null)
                verify(visibleTextsIn(bubble0, bubble0).indexOf("Câu cũ đầu") !== -1, "non-desktop keeps old prompt text visible")
                const ans0 = list.itemAtIndex(1)
                verify(ans0 !== null && ans0.visible && ans0.height > 0, "non-desktop keeps old answer visible")
                return
            }

            // Desktop: folded userBubble shows clickable "Xem bản cũ" in place of body; old answer hidden across all formats.
            const expandBtn = findToggle(bubble0, "Xem bản cũ")
            verify(expandBtn !== null, "desktop folded userBubble must show clickable Xem bản cũ toggle")
            compare(visibleTextsIn(bubble0, bubble0).indexOf("Câu cũ đầu"), -1, "folded userBubble must hide original prompt body")
            verifyRowsFolded(list, [1, 2, 3, 4, 5, 6], 0, 7, "desktop-folded")

            // Adjacent unrelated pair (rows 7-8) and latest revised pair (rows 9-10) remain normally visible.
            const row7 = list.itemAtIndex(7)
            verify(row7 !== null && visibleTextsIn(row7, row7).indexOf("Câu kế bên") !== -1, "unrelated prompt stays visible")
            compare(findAll(row7, "editedMark", true).length, 0)
            list.positionViewAtIndex(10, ListView.End)
            list.forceLayout()
            waitForPolish(chat)
            verify(visibleTextsIn(list.itemAtIndex(9), list.itemAtIndex(9)).indexOf("Câu đầu bản sửa") !== -1, "revised prompt stays visible")
            verify(visibleTextsIn(list.itemAtIndex(10), list.itemAtIndex(10)).indexOf("Trả lời mới sau sửa") !== -1, "new answer stays visible")

            // Old pencil stays operable on folded userBubble (VM edit_pencil & re-edit compatibility).
            clickPencilAtRow(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "Câu cũ đầu")
            mouseClick(findCancelEditAction(chat))
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)

            // Pointer expand restores original question body and all old assistant display formats.
            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const expandAgain = findToggle(find(list.itemAtIndex(0), "userBubble", true), "Xem bản cũ")
            verify(expandAgain !== null, "folded pair must stay folded after cancelling re-edit")
            mouseClick(expandAgain)
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)

            const row0Exp = list.itemAtIndex(0)
            verify(visibleTextsIn(row0Exp, row0Exp).indexOf("Câu cũ đầu") !== -1, "expanding must restore original prompt text")
            const collapseBtn = findToggle(row0Exp, "Thu gọn")
            verify(collapseBtn !== null, "expanded pair must show clickable Thu gọn toggle")
            const expectedOld = [
                [1, "Tiêu đề cũ"], [2, "Đoạn trả lời cũ"], [3, "Mục danh sách cũ"],
                [4, "const oldCode = 1"], [5, "-oldLine\n+newLine"], [6, "42"]
            ]
            for (const pair of expectedOld) {
                list.positionViewAtIndex(pair[0], ListView.Center)
                list.forceLayout()
                waitForPolish(chat)
                const del = list.itemAtIndex(pair[0])
                verify(del !== null && del.visible && del.height > 0, "expanded old row " + pair[0] + " must be visible")
                verify(visibleTextsIn(del, del).join("\n").indexOf(pair[1]) !== -1,
                    "expanded old row " + pair[0] + " must render " + pair[1])
            }
            verify(find(list.itemAtIndex(6), "answerActionsLoader", true) !== null, "expanded final old answer restores actions")

            // Pointer collapse hides old question body and all old answer formats again with zero blank rows.
            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const collapseNow = findToggle(list.itemAtIndex(0), "Thu gọn")
            verify(collapseNow !== null)
            mouseClick(collapseNow)
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)
            const collapsedBubble = find(list.itemAtIndex(0), "userBubble", true)
            verify(findToggle(collapsedBubble, "Xem bản cũ") !== null, "collapsing must restore Xem bản cũ")
            compare(visibleTextsIn(collapsedBubble, collapsedBubble).indexOf("Câu cũ đầu"), -1)
            verifyRowsFolded(list, [1, 2, 3, 4, 5, 6], 0, 7, "desktop-recollapsed")
        }

        // Cold restore with Edited: true (no Edits on revised block), multi-block user prompt,
        // notice/error answer blocks, and multi-page hydration split across the folded pair.
        function test_desktop_edit_fold_cold_restore_split_page_and_multiblock_user_data() {
            return [{ tag: "single-page", split: false }, { tag: "split-page", split: true }]
        }

        function test_desktop_edit_fold_cold_restore_split_page_and_multiblock_user(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            const all = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Đoạn hỏi một", Message: 2, Editable: false },
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Đoạn hỏi hai\n📎 tep.txt", Message: 2, Editable: true, Edited: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần đáp cũ", Message: 3 },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "code", Language: "sh", Text: "echo old", Message: 3, Status: "stopped" },
                { ID: 4, Conversation: 1, Role: "notice", Kind: "text", Text: "[Đã dừng.]" },
                { ID: 5, Conversation: 1, Role: "notice", Kind: "error", Text: "Câu trả lời này chưa được lưu vào lịch sử." },
                { ID: 6, Conversation: 1, Role: "user", Kind: "text", Text: "Câu kế bên", Message: 4, Editable: true },
                { ID: 7, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp kế bên", Message: 5, Status: "done" },
                { ID: 8, Conversation: 1, Role: "user", Kind: "text", Text: "Bản sửa sau tải lại", Message: 6, Editable: true },
                { ID: 9, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp mới sau tải lại", Message: 7, Status: "done" }
            ]
            scene.blocks = all
            if (d.split) {
                const cuts = [1, 3, all.length]
                let page = 0
                scene.override = req => {
                    if (req.indexOf("poll:edit:") === 0 && page < cuts.length) {
                        const from = page === 0 ? 0 : cuts[page - 1]
                        const to = cuts[page++]
                        return { value: JSON.stringify(scene.viewPayload({
                            Next: to + ":0", More: to < all.length, Blocks: all.slice(from, to), CanEdit: true
                        })) }
                    }
                    return undefined
                }
            }

            const chat = loadTab(600, 472, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            tryVerify(() => !chat.pending && !chat.morePending && panel.blockCount === all.length, 2500)
            scene.override = null
            settleLayout(chat)

            list.positionViewAtIndex(1, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const row1 = list.itemAtIndex(1)
            verify(row1 !== null && row1.visible, d.tag + ": final block of folded multiblock user must stay visible")
            const bubble1 = find(row1, "userBubble", true)
            verify(bubble1 !== null && findToggle(bubble1, "Xem bản cũ") !== null, d.tag + ": cold restore must fold on Edited:true without Edits")
            compare(visibleTextsIn(bubble1, bubble1).indexOf("Đoạn hỏi hai"), -1)
            verify(find(row1, "editedMark", true) !== null, d.tag + ": editedMark preserved on cold restore")
            verifyRowsFolded(list, [0, 2, 3, 4, 5], 1, 6, d.tag + "-cold-folded")
            const topOrigin = list.originY + (list.headerItem ? list.headerItem.height : 0)
            verify(Math.abs(row1.y - topOrigin) <= 0.5, d.tag + ": hidden earlier user block 0 must leave no top gap, y=" + row1.y + " top=" + topOrigin)
            list.positionViewAtIndex(9, ListView.End)
            list.forceLayout()
            waitForPolish(chat)
            verify(visibleTextsIn(list.itemAtIndex(8), list.itemAtIndex(8)).indexOf("Bản sửa sau tải lại") !== -1)
            verify(visibleTextsIn(list.itemAtIndex(9), list.itemAtIndex(9)).indexOf("Đáp mới sau tải lại") !== -1)

            // Expand restores earlier user chunk + final user chunk + prose/code/notice/error answer rows.
            list.positionViewAtIndex(1, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            mouseClick(findToggle(find(list.itemAtIndex(1), "userBubble", true), "Xem bản cũ"))
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)
            for (const pair of [[0, "Đoạn hỏi một"], [1, "Đoạn hỏi hai"], [2, "Phần đáp cũ"], [3, "echo old"], [4, "[Đã dừng.]"], [5, "chưa được lưu"]]) {
                list.positionViewAtIndex(pair[0], ListView.Center)
                list.forceLayout()
                waitForPolish(chat)
                const del = list.itemAtIndex(pair[0])
                verify(del !== null && del.visible && del.height > 0, d.tag + ": expanded row " + pair[0] + " visible")
                verify(visibleTextsIn(del, del).join("\n").indexOf(pair[1]) !== -1, d.tag + ": expanded row " + pair[0] + " text")
            }

            // Collapse hides row 0 and rows 2..5 again with original data intact.
            list.positionViewAtIndex(1, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const colBtn = findToggle(list.itemAtIndex(1), "Thu gọn")
            verify(colBtn !== null)
            mouseClick(colBtn)
            waitForPolish(chat)
            verifyRowsFolded(list, [0, 2, 3, 4, 5], 1, 6, d.tag + "-cold-recollapsed")
            compare(panel.blockCount, all.length)
            compare(list.model.get(0).body, "Đoạn hỏi một")
            compare(list.model.get(1).body, "Đoạn hỏi hai\n📎 tep.txt")
        }

        // Conversation ID boundary (cold restore + incremental Edits) and independent repeated revisions.
        function test_desktop_edit_fold_repeated_revision_and_conversation_boundary() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            scene.blocks = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Phiên 1 câu 2", Message: 2, Editable: false },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phiên 1 đáp 2", Message: 3, Status: "done" },
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Phiên 1 cuối đã sửa", Message: 4, Editable: false, Edited: true },
                { ID: 4, Conversation: 2, Role: "notice", Kind: "text", Text: "— Phiên mới · chưa gửi lại nội dung cũ —" },
                { ID: 5, Conversation: 2, Role: "user", Kind: "text", Text: "Phiên 2 câu 2", Message: 2, Editable: true },
                { ID: 6, Conversation: 2, Role: "assistant", Kind: "text", Text: "Phiên 2 đáp 2", Message: 3, Status: "done" }
            ]
            scene.messageTexts = { 2: "Phiên 2 câu 2" }
            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    const body = JSON.parse(req.slice(5))
                    const target = scene.editing ? scene.editing.Message : 0
                    const msgNo = scene.nextMsgId++
                    const nb = { ID: scene.nextBlockId++, Conversation: 2, Role: "user", Kind: "text", Text: body.Text, Message: msgNo, Editable: true }
                    if (target > 0) {
                        nb.Edits = target
                        for (let i = scene.blocks.length - 1; i >= 0; --i) {
                            if (scene.blocks[i].Conversation === 2 && scene.blocks[i].Role === "user" && scene.blocks[i].Message === target) {
                                scene.blocks[i] = Object.assign({}, scene.blocks[i], { Edited: true })
                                break
                            }
                        }
                    }
                    scene.blocks = scene.blocks.concat([nb])
                    scene.messageTexts[msgNo] = body.Text
                    scene.staged = []
                    scene.endBrokerEdit()
                    scene.turnStatus = { Token: body.Token, State: "sent" }
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }

            const chat = loadTab(600, 472, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const c = composerOf(chat)

            // Conv 1 row 2 (Edited: true) folds without crossing into Conv 2's separator/rows.
            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            verify(findToggle(find(list.itemAtIndex(2), "userBubble", true), "Xem bản cũ") !== null, "Conv 1 edited row folds")
            verify(visibleTextsIn(list.itemAtIndex(3), list.itemAtIndex(3)).join("").indexOf("Phiên mới") !== -1, "Conv 2 separator stays visible")
            verify(visibleTextsIn(list.itemAtIndex(4), list.itemAtIndex(4)).indexOf("Phiên 2 câu 2") !== -1, "Conv 2 prompt stays visible")

            // Edit Conv 2 Message 2 (row 4) -> folds ONLY Conv 2 (rows 4-5), never Conv 1 Message 2 (rows 0-1).
            clickPencilAtRow(chat, 4)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.forceActiveFocus()
            c.text = "Phiên 2 sửa lần 1"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 7, 2000)
            scene.blocks = scene.blocks.concat([
                { ID: scene.nextBlockId++, Conversation: 2, Role: "assistant", Kind: "text", Text: "Đáp sửa lần 1", Message: scene.nextMsgId++, Status: "done" }
            ])
            chat.pollNow()
            tryVerify(() => !chat.pending && panel.blockCount === 8, 2000)
            settleLayout(chat)

            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            verify(visibleTextsIn(list.itemAtIndex(0), list.itemAtIndex(0)).indexOf("Phiên 1 câu 2") !== -1, "Conv 1 Message 2 must not fold")
            verify(visibleTextsIn(list.itemAtIndex(1), list.itemAtIndex(1)).indexOf("Phiên 1 đáp 2") !== -1, "Conv 1 Message 3 must not fold")
            compare(findAll(list.itemAtIndex(0), "editedMark", true).length, 0)
            list.positionViewAtIndex(4, ListView.Center)
            list.forceLayout()
            waitForPolish(chat)
            verify(findToggle(find(list.itemAtIndex(4), "userBubble", true), "Xem bản cũ") !== null, "Conv 2 Message 2 must fold")
            verifyRowsFolded(list, [5], 4, 6, "conv2-first-revision")

            // Repeated revision: edit revised row 6 -> folds rows 6-7 independently while rows 8-9 stay visible.
            clickPencilAtRow(chat, 6)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.forceActiveFocus()
            c.text = "Phiên 2 sửa lần 2"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 9, 2000)
            scene.blocks = scene.blocks.concat([
                { ID: scene.nextBlockId++, Conversation: 2, Role: "assistant", Kind: "text", Text: "Đáp sửa lần 2", Message: scene.nextMsgId++, Status: "done" }
            ])
            chat.pollNow()
            tryVerify(() => !chat.pending && panel.blockCount === 10, 2000)
            settleLayout(chat)

            list.positionViewAtIndex(4, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            verify(findToggle(find(list.itemAtIndex(4), "userBubble", true), "Xem bản cũ") !== null)
            verify(findToggle(find(list.itemAtIndex(6), "userBubble", true), "Xem bản cũ") !== null, "second revision must also fold first revised pair")
            verifyRowsFolded(list, [5], 4, 6, "repeated-pair-1")
            verifyRowsFolded(list, [7], 6, 8, "repeated-pair-2")
            verify(visibleTextsIn(list.itemAtIndex(8), list.itemAtIndex(8)).indexOf("Phiên 2 sửa lần 2") !== -1)
            verify(visibleTextsIn(list.itemAtIndex(9), list.itemAtIndex(9)).indexOf("Đáp sửa lần 2") !== -1)

            // Expanding first pair does not expand second folded pair.
            mouseClick(findToggle(find(list.itemAtIndex(4), "userBubble", true), "Xem bản cũ"))
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)
            verify(visibleTextsIn(list.itemAtIndex(4), list.itemAtIndex(4)).indexOf("Phiên 2 câu 2") !== -1)
            verify(visibleTextsIn(list.itemAtIndex(5), list.itemAtIndex(5)).indexOf("Phiên 2 đáp 2") !== -1)
            verify(findToggle(find(list.itemAtIndex(6), "userBubble", true), "Xem bản cũ") !== null, "second folded pair stays folded")
            verifyRowsFolded(list, [7], 6, 8, "repeated-pair-2-still-folded")
        }

        // Failure/cancel/ordinary send must never fold; keyboard Tab + Return/Space operates Xem bản cũ / Thu gọn.
        function test_desktop_edit_fold_keyboard_and_no_fold_on_cancel_or_refusal() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.desktopMode = true
            const chat = loadTab(600, 472, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            const c = composerOf(chat)

            // 1. Cancel edit -> no fold, no mark.
            clickPencilAtRow(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Sửa rồi hủy"
            mouseClick(findCancelEditAction(chat))
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            compare(findToggle(panel, "Xem bản cũ"), null)
            compare(findAll(panel, "editedMark", true).length, 0)
            verify(visibleTextsIn(list.itemAtIndex(0), list.itemAtIndex(0)).indexOf("Câu cũ đầu") !== -1)
            verify(visibleTextsIn(list.itemAtIndex(1), list.itemAtIndex(1)).indexOf("Trả lời đầu") !== -1)

            // 2. Refused edit -> no fold, no mark.
            clickPencilAtRow(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.text = "Sửa bị từ chối"
            scene.override = req => {
                if (req.indexOf("turn:") === 0) {
                    const tok = JSON.parse(req.slice(5)).Token
                    scene.turnStatus = { Token: tok, State: "refused", Reason: "start" }
                    return { value: JSON.stringify(scene.viewPayload()) }
                }
                return undefined
            }
            chat.submit()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 2000)
            scene.override = null
            scene.turnStatus = null
            compare(findToggle(panel, "Xem bản cũ"), null, "refused edit must not fold")
            compare(findAll(panel, "editedMark", true).length, 0)
            verify(visibleTextsIn(list.itemAtIndex(1), list.itemAtIndex(1)).indexOf("Trả lời đầu") !== -1)

            // Exit edit via Escape, send an ordinary non-edit turn -> still no fold.
            c.forceActiveFocus()
            keyClick(Qt.Key_Escape)
            tryVerify(() => !chat.pending && find(chat, "aiEditStrip", true) === null, 2000)
            c.text = "Tin mới bình thường"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 5, 2000)
            compare(findToggle(panel, "Xem bản cũ"), null, "ordinary turn must not fold")

            // 3. Accepted edit -> folds, then Tab reaches Xem bản cũ without visiting hidden M3 actions,
            //    Return expands to Thu gọn, Space collapses back to Xem bản cũ.
            clickPencilAtRow(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            c.forceActiveFocus()
            c.text = "Sửa để mở bằng phím"
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 6, 2000)
            settleLayout(chat)

            list.positionViewAtIndex(0, ListView.Beginning)
            list.forceLayout()
            waitForPolish(chat)
            const row0 = list.itemAtIndex(0)
            const row1 = list.itemAtIndex(1)
            const expandToggle = findToggle(find(row0, "userBubble", true), "Xem bản cũ")
            verify(expandToggle !== null, "accepted edit must show Xem bản cũ")
            verifyRowsFolded(list, [1], 0, 2, "keyboard-initial-folded")

            panel.focusTranscript()
            let reached = false
            for (let step = 0; step < 8; ++step) {
                keyClick(Qt.Key_Tab)
                const cur = Window.window ? Window.window.activeFocusItem : null
                verify(!row1 || !isDescendant(cur, row1), "Tab must skip hidden folded answer controls")
                if (cur === expandToggle) {
                    reached = true
                    break
                }
            }
            verify(reached && expandToggle.activeFocus && expandToggle.visualFocus,
                "Tab in transcript must reach Xem bản cũ with visual focus")

            // Return expands and keeps keyboard focus on Thu gọn.
            keyClick(Qt.Key_Return)
            wait(0)
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)
            verify(visibleTextsIn(list.itemAtIndex(0), list.itemAtIndex(0)).indexOf("Câu cũ đầu") !== -1, "Return expands old prompt")
            verify(list.itemAtIndex(1).visible && list.itemAtIndex(1).height > 0, "Return expands old answer")
            const collapseToggle = findToggle(list.itemAtIndex(0), "Thu gọn")
            verify(collapseToggle !== null && collapseToggle.activeFocus, "Thu gọn must be visible and keep focus after Return")

            // Space collapses back to Xem bản cũ and keeps focus valid.
            keyClick(Qt.Key_Space)
            wait(0)
            waitForPolish(chat)
            list.forceLayout()
            waitForPolish(chat)
            verifyRowsFolded(list, [1], 0, 2, "keyboard-space-recollapsed")
            const reExpand = findToggle(find(list.itemAtIndex(0), "userBubble", true), "Xem bản cũ")
            verify(reExpand !== null && reExpand.activeFocus, "Xem bản cũ must return and keep focus after Space")
        }

        function typeKeys(text) {
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
        }

        function findStripAction(chat, label) {
            const strip = find(chat, "aiEditStrip", true)
            if (!strip)
                return null
            const actions = findAll(strip, "aiStripAction", true)
            for (let i = 0; i < actions.length; ++i) {
                if (actions[i].text === label)
                    return actions[i]
            }
            return null
        }

        function test_edit_resubmit_delayed_ack_undo_redo_data() {
            return [
                { tag: "turn-held-nonempty", mode: "turn-held", undoBeforeAck: false },
                { tag: "opening-then-poll-nonempty", mode: "opening-poll", undoBeforeAck: false },
                { tag: "turn-held-undone-before-ack", mode: "turn-held", undoBeforeAck: true },
                { tag: "streaming-resend-held", mode: "streaming-resend", undoBeforeAck: false }
            ]
        }

        function test_edit_resubmit_delayed_ack_undo_redo(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "old one", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "reply one", Message: 3, Status: "done" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "old two", Message: 4, Editable: true },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "reply two", Message: 5, Status: "done" }
            ]
            scene.messageTexts = { 2: "old one", 4: "old two" }
            if (d.mode === "streaming-resend") {
                scene.brokerState = "streaming"
                scene.turnStatus = { Token: "stream-tok", State: "sent" }
            }

            const chat = loadTab(366, 350, false)
            const panel = panelOf(chat)
            const c = composerOf(chat)
            compare(c.text, "", d.tag + ": must start with no saved aside")

            // Open edit on message 2 and revise it with real keystrokes.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true) !== null, 2000)
            compare(c.text, "old one")
            compare(c.activeFocus, true)
            typeKeys(" fix")
            compare(c.text, "old one fix")
            verify(c.canUndo)

            let openingTok = ""
            scene.sent = []
            if (d.mode === "turn-held") {
                scene.holdWhen = req => req.indexOf("turn:") === 0
                keyClick(Qt.Key_Return)
                tryVerify(() => requests("turn:").length === 1 && scene.held.length === 1, 2000)
            } else if (d.mode === "opening-poll") {
                scene.override = req => {
                    if (req.indexOf("turn:") === 0) {
                        const body = JSON.parse(req.slice(5))
                        openingTok = body.Token
                        scene.brokerState = "connecting"
                        scene.turnStatus = { Token: openingTok, State: "opening" }
                        return { value: JSON.stringify(scene.viewPayload()) }
                    }
                    return undefined
                }
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending && chat.openingTurn && requests("turn:").length === 1, 2000)
                scene.override = null
            } else {
                scene.override = req => {
                    if (req === "cancel") {
                        scene.brokerState = "ready"
                        scene.turnStatus = null
                        return { value: JSON.stringify(scene.viewPayload()) }
                    }
                    return undefined
                }
                scene.holdWhen = req => req.indexOf("turn:") === 0
                const resendBtn = findStripAction(chat, "Gửi lại")
                verify(resendBtn !== null && resendBtn.enabled, "Gửi lại must be enabled while streaming")
                mouseClick(resendBtn)
                tryVerify(() => requests("turn:").length === 1 && scene.held.length === 1, 2000)
                scene.override = null
                c.forceActiveFocus()
            }

            compare(JSON.parse(requests("turn:")[0].slice(5)).Edits, 2)
            compare(c.text, "", d.tag + ": composer must clear on resubmit")
            compare(c.canUndo, false)
            compare(c.canRedo, false)
            keyClick(Qt.Key_Up)
            compare(c.text, "", d.tag + ": Up before ack must not disclose old sent text")

            // Type B before the delayed edited-turn acknowledgement arrives.
            typeKeys("draft B")
            compare(c.text, "draft B")
            verify(c.canUndo)
            if (d.undoBeforeAck) {
                keyClick(Qt.Key_Up)
                compare(c.text, "", d.tag + ": Up before ack must undo B to empty")
                compare(c.canRedo, true)
            } else {
                c.select(0, 5)
                compare(c.selectedText, "draft")
            }

            // Deliver delayed edited-turn acknowledgement on the same conversation.
            if (d.mode === "opening-poll") {
                const msgNo = scene.nextMsgId++
                scene.blocks[0] = Object.assign({}, scene.blocks[0], { Edited: true })
                scene.blocks = scene.blocks.concat([
                    { ID: scene.nextBlockId++, Conversation: 1, Role: "user", Kind: "text", Text: "old one fix", Message: msgNo, Editable: true, Edits: 2 }
                ])
                scene.messageTexts[msgNo] = "old one fix"
                scene.endBrokerEdit()
                scene.brokerState = "streaming"
                scene.turnStatus = { Token: openingTok, State: "sent" }
                chat.pollNow()
                tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 5, 2000)
                scene.brokerState = "ready"
                scene.turnStatus = null
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            } else {
                scene.holdWhen = null
                scene.flushHeld()
                tryVerify(() => !chat.pending && !chat.turnUnsettled && panel.blockCount === 5, 2000)
            }

            compare(chat.viewedChat, scene.chatId)
            compare(chat.editingActive, false)
            compare(Object.keys(AiDraft.aside), [])

            if (d.undoBeforeAck) {
                compare(c.text, "", d.tag + ": undone B stays empty after delayed ack")
                compare(c.canRedo, true, d.tag + ": redo stack for B must survive delayed ack")
                keyClick(Qt.Key_Down)
                compare(c.text, "draft B", d.tag + ": Down after delayed ack must redo B")
                compare(AiDraft.get(scene.chatId).text, "draft B")
            } else {
                compare(c.text, "draft B", d.tag + ": B must survive delayed ack")
                compare(AiDraft.get(scene.chatId).text, "draft B")
                compare(c.canUndo, true, d.tag + ": native undo stack for B must survive delayed ack")
                compare(c.selectedText, "draft", d.tag + ": selection inside B must survive delayed ack")
                c.deselect()
                c.cursorPosition = c.length
            }

            // Native undo of B via Up and Ctrl+Z, transient recall of latest confirmed text on empty,
            // Down unwinds recall and still redoes B, with zero undo disclosure of prior edit or auto-send.
            keyClick(Qt.Key_Up)
            compare(c.text, "", d.tag + ": Up after delayed ack must undo B")
            compare(AiDraft.get(scene.chatId).text, "")
            compare(c.canUndo, false, d.tag + ": native undo must stay empty after undoing B")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(c.text, "", d.tag + ": extra Ctrl+Z must never disclose old sent text")

            keyClick(Qt.Key_Up)
            compare(c.text, "old one fix", d.tag + ": extra Up on empty must recall latest confirmed user text")
            compare(AiDraft.get(scene.chatId).text, "", d.tag + ": transient recall must not overwrite empty draft")
            compare(chat.editingActive, false, d.tag + ": recall must not re-enter edit mode")
            compare(requests("turn:").length, 1, d.tag + ": recall must not auto-send")
            keyClick(Qt.Key_Up)
            compare(c.text, "old two", d.tag + ": older Up must step to previous eligible message")
            keyClick(Qt.Key_Up)
            compare(c.text, "old two", d.tag + ": recall must skip edited-away original old one")
            keyClick(Qt.Key_Down)
            compare(c.text, "old one fix")
            keyClick(Qt.Key_Down)
            compare(c.text, "", d.tag + ": Down must unwind transient recall back to empty")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(c.text, "", d.tag + ": Ctrl+Z after unwinding recall must never disclose old sent text")

            keyClick(Qt.Key_Down)
            compare(c.text, "draft B", d.tag + ": Down after delayed ack must redo B")
            compare(AiDraft.get(scene.chatId).text, "draft B")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(c.text, "", d.tag + ": Ctrl+Z after delayed ack must undo B")
            verify(c.canRedo || chat.canRestoredRedo(), d.tag + ": redo for B must stay available after Ctrl+Z")
            keyClick(Qt.Key_Down)
            compare(c.text, "draft B", d.tag + ": Down must still redo B after Ctrl+Z")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(c.text, "", d.tag + ": second Ctrl+Z must undo B again")
            compare(requests("turn:").length, 1, d.tag + ": recall and undo/redo must never auto-send")

            if (d.undoBeforeAck) {
                // Direct re-edit of message 2 with matching draft text catches stale loadedEditMessage === 2.
                typeKeys("old one")
                compare(c.text, "old one")
                verify(c.canUndo)
                clickPencil(chat, 0)
                tryVerify(() => !chat.pending && chat.editSynced && chat.editingMessage === 2, 2000)
                compare(c.text, "old one")
                compare(c.canUndo, false, d.tag + ": re-entering edit of message 2 must clear prior draft undo")
                keyClick(Qt.Key_Up)
                compare(c.text, "old one", d.tag + ": Up inside fresh edit must not undo pre-edit draft")
                mouseClick(findCancelEditAction(chat))
                tryVerify(() => !chat.pending && !chat.editingActive, 2000)
                compare(c.text, "old one")
                c.text = ""
                typeKeys("draft B")
                keyClick(Qt.Key_Up)
                compare(c.text, "")
                compare(c.canRedo, true)
            }

            // Unrelated edit on message 4 must not inherit B's redo history.
            clickPencil(chat, 1)
            tryVerify(() => !chat.pending && chat.editSynced && chat.editingMessage === 4, 2000)
            compare(c.text, "old two")
            compare(c.canUndo, false, d.tag + ": entering unrelated edit must clear undo")
            compare(c.canRedo, false, d.tag + ": entering unrelated edit must clear redo")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            compare(c.text, "old two", d.tag + ": B must not carry into unrelated edit")
            mouseClick(findCancelEditAction(chat))
            tryVerify(() => !chat.pending && !chat.editingActive, 2000)
            compare(c.text, "")
        }

        function test_edit_undo_redo_boundaries_stay_isolated() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "old one", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "reply one", Message: 3, Status: "done" }
            ]
            scene.messageTexts = { 2: "old one" }
            const chat = loadTab(366, 350, false)
            const c = composerOf(chat)

            // 1. Cancelling an edit with no saved aside clears redo so cancelled edit text cannot leak.
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            c.selectAll()
            keyClick(Qt.Key_Backspace)
            compare(c.text, "")
            verify(c.canUndo)
            mouseClick(findCancelEditAction(chat))
            tryVerify(() => !chat.pending && !chat.editingActive, 2000)
            compare(c.text, "")
            compare(c.canUndo, false, "cancelling edit must clear edit undo stack")
            compare(c.canRedo, false, "cancelling edit must clear edit redo stack")
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            compare(c.text, "")

            // 2. Non-empty saved aside merges cleanly on delayed ack without disclosing old sent edit text.
            typeKeys("aside draft")
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            typeKeys(" fix")
            scene.holdWhen = req => req.indexOf("turn:") === 0
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.held.length === 1, 2000)
            typeKeys("draft B")
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && !chat.turnUnsettled && !chat.editingActive, 2000)
            compare(c.text, "aside draft\n\ndraft B")
            compare(c.canUndo, false)
            keyClick(Qt.Key_Up)
            compare(c.text, "aside draft\n\ndraft B")

            // 3. Leaving the conversation while an empty-aside edited turn is in flight isolates B's redo.
            c.text = ""
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            typeKeys(" fix2")
            scene.holdWhen = req => req.indexOf("turn:") === 0
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.held.length === 1, 2000)
            typeKeys("secret B")
            keyClick(Qt.Key_Up)
            compare(c.text, "")
            compare(c.canRedo, true)
            verify(chat.openChat(scene.otherChatId))
            scene.holdWhen = null
            scene.flushHeld()
            tryVerify(() => !chat.pending && chat.viewedChat === scene.otherChatId && chat.hasHydrated, 2000)
            compare(c.text, "")
            compare(c.canRedo, false, "switching chats must clear redo from previous conversation")
            c.forceActiveFocus()
            keyClick(Qt.Key_Down)
            compare(c.text, "")

            // 4. Another copy submitting the edit must not let this copy's stale edit undo leak old text.
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.resetBroker()
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "old one", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "reply one", Message: 3, Status: "done" }
            ]
            scene.messageTexts = { 2: "old one" }
            const a = loadTab(366, 350, false)
            const ca = composerOf(a)
            const b = loadSecondTab(366, 350)
            clickPencil(a, 0)
            tryVerify(() => !a.pending && a.editSynced, 2000)
            b.pollNow()
            tryVerify(() => !b.pending && b.editSynced, 2000)
            ca.forceActiveFocus()
            ca.selectAll()
            keyClick(Qt.Key_Backspace)
            compare(ca.text, "")
            verify(ca.canUndo)
            // B submits the edit and holds its reply; A polls the settled reply first.
            scene.holdWhen = req => req.indexOf("turn:") === 0
            b.submit()
            tryVerify(() => scene.held.length === 1, 2000)
            const bTok = JSON.parse(requests("turn:")[0].slice(5)).Token
            scene.endBrokerEdit()
            scene.turnStatus = { Token: bTok, State: "sent" }
            scene.holdWhen = null
            a.pollNow()
            tryVerify(() => !a.pending && !a.turnUnsettled && !a.editingActive, 2000)
            compare(ca.text, "")
            compare(ca.canUndo, false, "other copy settling edit must clear this copy's stale edit undo")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(ca.text, "", "Ctrl+Z must never expose cleared stale edit undo")
            const turnCount = requests("turn:").length
            keyClick(Qt.Key_Up)
            compare(ca.text, "old one", "plain Up on empty must recall latest confirmed user text")
            compare(a.editingActive, false, "recall must not re-enter edit mode")
            compare(AiDraft.get(scene.chatId).text, "", "transient recall must not pollute empty draft")
            compare(requests("turn:").length, turnCount, "recall must not auto-send")
            keyClick(Qt.Key_Down)
            compare(ca.text, "", "Down must unwind transient recall back to empty")
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(ca.text, "", "Ctrl+Z after unwinding recall must never expose cleared stale edit undo")
            scene.flushHeld()
        }

        function test_unload_before_deferred_kept_place_restore() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadTab(366, 350, false)
            const panel = panelOf(chat)
            const list = find(chat, "transcript", false)
            list.positionViewAtBeginning()
            list.forceLayout()
            const firstRow = list.itemAtIndex(0)
            verify(firstRow !== null, "first transcript row must exist")
            list.contentY = firstRow.y
            panel.atTail = false
            verify(panel.readingAt() !== null, "must capture a reading place before revive")

            chat.serviceOwned = false
            chat.serviceChanged(false)
            scene.runId = "2".repeat(32)
            scene.holdWhen = req => req.indexOf("poll:") === 0
            chat.serviceOwned = true
            chat.serviceChanged(true)
            verify(chat.keptPlace !== null, "revive must store keptPlace")
            tryVerify(() => scene.held.length === 1, 2000)

            // Flush the final poll synchronously, then unload before Qt.callLater restores keptPlace.
            scene.holdWhen = null
            scene.flushHeld()
            compare(chat.hasHydrated, true)
            compare(chat.keptPlace, null)
            tab.source = ""
            wait(0)
        }
    }
}
