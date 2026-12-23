import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft
import "drawing.js" as Drawing

Item {
    id: scene
    width: 620
    height: 520

    property var sentRequests: []
    property var queuedReplies: []
    property bool holdReplies: false
    property var heldCallbacks: []
    property int destroyedReplies: 0

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
            Component.onDestruction: scene.destroyedReplies += 1
        }
    }

    function flushHeldReplies() {
        const list = scene.heldCallbacks.slice()
        scene.heldCallbacks = []
        for (let i = 0; i < list.length; ++i)
            list[i]()
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sentRequests.push(req)
            const queued = scene.queuedReplies.shift()
            const next = queued && typeof queued.fn === "function" ? queued.fn(req) : queued
            const reply = replyObj.createObject(scene, {
                isError: Boolean(next && next.isError),
                value: next ? next.value : "",
                error: next && next.error !== undefined ? next.error : ({ name: "" })
            })
            const deliver = function() {
                if (reply.isError)
                    reject(reply)
                else
                    resolve(reply)
            }
            if (scene.holdReplies)
                scene.heldCallbacks.push(deliver)
            else
                Qt.callLater(deliver)
        }
    })

    T.Control {
        id: host
        width: 550
        height: popupLayout.implicitHeight
        padding: 0
        property color bgColor: "#191e27"
        background: Rectangle { color: host.bgColor }
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader { id: loader; Layout.fillWidth: true }
        }
    }

    Item { id: drawnPanel }
    DrawingCheck { id: drawing; test: historyTest; panel: drawnPanel }
    Component { id: stripComponent; AiStrip {} }

    TestCase {
        id: historyTest
        name: "History"
        when: windowShown

        function resetDrafts() {
            if (typeof AiDraft.clearAll === "function")
                AiDraft.clearAll()
            else
                AiDraft.clear()
        }

        function init() {
            resetDrafts()
            scene.holdReplies = false
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.destroyedReplies = 0
            host.visible = true
            host.width = 550
            if (Window.window)
                Window.window.requestActivate()
        }

        function cleanup() {
            scene.holdReplies = false
            scene.heldCallbacks = []
            drawnPanel.parent = scene
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            resetDrafts()
            scene.sentRequests = []
            scene.queuedReplies = []
        }

        function applyPalette(textCol, baseCol, hostBg) {
            host.bgColor = hostBg
            const groups = [host.palette, host.palette.active, host.palette.inactive]
            for (let i = 0; i < groups.length; ++i) {
                if (!groups[i]) continue
                groups[i].text = textCol
                groups[i].windowText = textCol
                groups[i].base = baseCol
                groups[i].window = baseCol
            }
        }

        function loadDrawn(d) {
            host.width = d.w
            if (d.theme === "dark")
                applyPalette("#f2f5fa", "#161a22", "#161a22")
            else
                applyPalette("#141c2b", "#f5f7fa", "#f5f7fa")
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: false,
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            const chat = loader.item
            loader.Layout.preferredHeight = d.h
            chat.availableHeight = d.h
            waitForPolish(popupLayout)
            tryCompare(chat, "height", d.h)
            tryCompare(chat, "width", d.w)
            Window.window.requestActivate()
            drawnPanel.parent = chat
            drawnPanel.x = 0
            drawnPanel.y = 0
            drawnPanel.width = d.w
            drawnPanel.height = d.h
            return chat
        }

        function drawnStates(names) {
            const rows = []
            for (const name of names)
                for (const theme of ["light", "dark"])
                    for (const size of [{ tag: "366", w: 366, h: 350 }, { tag: "600", w: 600, h: 472 }])
                        rows.push({ tag: name + "-" + theme + "-" + size.tag, of: name, theme: theme,
                                    w: size.w, h: size.h, suffix: "-" + theme + "-" + size.tag })
            return rows
        }

        function sampleCatalog() {
            return {
                Models: [
                    { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                    { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }
                ],
                Efforts: [
                    { Value: "low", Name: "Low", Current: false },
                    { Value: "medium", Name: "Medium", Current: true },
                    { Value: "high", Name: "High", Current: false }
                ]
            }
        }

        function pickerDiffers(item, state, name) {
            const drawn = Drawing.states[state][name]
            const found = []
            if (!item || !item.visible)
                return state + " " + name + ": not visible"
            const at = item.mapToItem(drawnPanel, 0, 0)
            const off = (a, b) => Math.abs(a - b) > 1.000001
            if (off(at.x, drawn.x) || off(at.y, drawn.y) || off(item.width, drawn.w) || off(item.height, drawn.h))
                found.push("box " + at.x + "," + at.y + " " + item.width + "x" + item.height)
            if (String(item.background.color) !== drawn.bg)
                found.push("background " + item.background.color)
            if (item.background.radius !== drawn.radius)
                found.push("radius " + item.background.radius)
            const words = ["aiModelName", "aiModelEffort"].map(n => findByName(item, n, [], false)).filter(t => t)
            const shown = words.map(t => t.text).join("")
            if (shown !== drawn.text)
                found.push("text " + JSON.stringify(shown) + " expected " + JSON.stringify(drawn.text))
            for (const t of words) {
                if (String(t.color) !== drawn.fg || t.font.pixelSize !== drawn.size || t.font.weight !== drawn.weight)
                    found.push("font " + t.color + " " + t.font.pixelSize + " " + t.font.weight)
                if (t.truncated)
                    found.push("cut off: " + t.text)
            }
            return found.length ? state + " " + name + ": " + found.join("; ") : ""
        }

        function loadChat(transportOn) {
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: Boolean(transportOn),
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            const chat = loader.item
            chat.availableHeight = 350
            waitForPolish(popupLayout)
            wait(20)
            return chat
        }

        function findByName(node, target, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node.objectName === target)
                return node
            if (node.contentItem) {
                const hit = findByName(node.contentItem, target, seen, includeHidden)
                if (hit) return hit
            }
            if (node.footerItem) {
                const hit = findByName(node.footerItem, target, seen, includeHidden)
                if (hit) return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findByName(node.data[i], target, seen, includeHidden)
                if (hit) return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findByName(node.children[i], target, seen, includeHidden)
                if (hit) return hit
            }
            return null
        }

        function findComposer(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node instanceof TextEdit && !node.readOnly)
                return node
            if (node.contentItem) {
                const hit = findComposer(node.contentItem, seen)
                if (hit) return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findComposer(node.data[i], seen)
                if (hit) return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findComposer(node.children[i], seen)
                if (hit) return hit
            }
            return null
        }

        function findAgentPanel(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (typeof node.acceptPage === "function" && typeof node.countText === "function")
                return node
            if (node.contentItem) {
                const hit = findAgentPanel(node.contentItem, seen)
                if (hit) return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findAgentPanel(node.data[i], seen)
                if (hit) return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findAgentPanel(node.children[i], seen)
                if (hit) return hit
            }
            return null
        }

        function viewReply(state, view, chatId, extra) {
            const obj = {
                State: state,
                Model: "fixture",
                Used: 0,
                View: view,
                Access: "open"
            }
            if (chatId)
                obj.Chat = chatId
            if (extra) {
                const keys = Object.keys(extra)
                for (let i = 0; i < keys.length; ++i)
                    obj[keys[i]] = extra[keys[i]]
            }
            return JSON.stringify(obj)
        }

        function pollViewReply(state, view, chatId, next, blocks, extra) {
            const obj = {
                State: state,
                Model: "fixture",
                Used: 0,
                View: view,
                Access: "open",
                Next: next || "0:0",
                More: false,
                Blocks: blocks || null,
                Delta: ""
            }
            if (chatId)
                obj.Chat = chatId
            if (extra) {
                const keys = Object.keys(extra)
                for (let i = 0; i < keys.length; ++i)
                    obj[keys[i]] = extra[keys[i]]
            }
            return JSON.stringify(obj)
        }

        // Builds only turn reply states that island-ai/tests/agyvm/history.go emits.
        function turnReply(kind, opts) {
            const o = opts || {}
            const view = o.view
            const chatId = o.chat || ""
            const tok = o.token || ""
            const isPoll = Boolean(o.poll)
            const extra = o.extra ? Object.assign({}, o.extra) : {}
            let state = ""
            let access = o.access !== undefined ? o.access : "open"
            let live = ""
            let turn = null
            switch (kind) {
            case "opening":
                state = "connecting"
                live = o.live !== undefined ? o.live : chatId
                turn = { Token: tok, State: "opening" }
                break
            case "streaming":
                state = "streaming"
                verify(typeof o.live === "string" && o.live.length > 0, "streaming turnReply requires non-empty live chat ID")
                live = o.live
                turn = { Token: tok, State: "sent" }
                break
            case "done":
                state = (o.used || 0) >= 5 ? "limit" : "ready"
                turn = { Token: tok, State: "sent" }
                break
            case "refused-history":
                state = "ready"
                verify(access === "open" || access === "damaged", "history refusal access must be open or damaged")
                turn = { Token: tok, State: "refused", Reason: "history" }
                break
            case "refused-full":
                state = "ready"
                access = "open"
                turn = { Token: tok, State: "refused", Reason: "full" }
                break
            case "refused-cancelled":
                state = "ready"
                access = "open"
                turn = { Token: tok, State: "refused", Reason: "cancelled" }
                break
            case "refused-open":
                state = o.state || "ready"
                verify(state === "ready" || state === "choose" || state === "interrupted",
                       "open refusal state must be ready, choose or interrupted")
                if (state === "ready")
                    verify(access === "open" || access === "failed", "ready open refusal access must be open or failed")
                else
                    access = "open"
                turn = { Token: tok, State: "refused", Reason: "open" }
                break
            case "refused-worker-failed":
                state = "failed"
                access = chatId ? "ended" : "open"
                turn = { Token: tok, State: "refused", Reason: "worker" }
                break
            case "refused-worker-interrupted":
                state = "interrupted"
                access = "open"
                turn = { Token: tok, State: "refused", Reason: "worker" }
                break
            default:
                verify(false, "unknown turnReply kind: " + kind)
            }
            verify(tok.length > 0, "turnReply requires a token")
            extra.Access = access
            if (live)
                extra.Live = live
            else
                delete extra.Live
            if (o.used !== undefined)
                extra.Used = o.used
            extra.Turn = turn
            if (isPoll)
                return pollViewReply(state, view, chatId, o.next || "0:0", o.blocks || null, extra)
            return viewReply(state, view, chatId, extra)
        }

        function lastTurnPayload() {
            for (let i = scene.sentRequests.length - 1; i >= 0; --i) {
                if (scene.sentRequests[i].indexOf("turn:") === 0)
                    return JSON.parse(scene.sentRequests[i].slice(5))
            }
            return null
        }

        function longBlocks(label, count) {
            const blocks = []
            for (let i = 0; i < count; ++i) {
                blocks.push({
                    ID: i + 1,
                    Conversation: 1,
                    Role: i % 2 === 0 ? "user" : "assistant",
                    Kind: "text",
                    Text: label + " dòng số " + (i + 1) + " với nội dung đủ dài để danh sách phải cuộn.",
                    Language: ""
                })
            }
            return blocks
        }

        function test_drafts_belong_to_their_conversation() {
            // AiDraft per-conversation API (move and restoreParkedNew removed per Ruling PP).
            compare(typeof AiDraft.get, "function", "AiDraft.get must exist")
            compare(typeof AiDraft.set, "function", "AiDraft.set must exist")
            compare(typeof AiDraft.drop, "function", "AiDraft.drop must exist")
            compare(typeof AiDraft.clearAll, "function", "AiDraft.clearAll must exist")
            compare(AiDraft.move, undefined, "AiDraft.move must be removed")
            compare(AiDraft.restoreParkedNew, undefined, "AiDraft.restoreParkedNew must be removed")

            AiDraft.set("new", "tạm", 2)
            compare(AiDraft.get("new").text, "tạm")
            compare(AiDraft.get("new").cursor, 2)
            AiDraft.set("moved-1", "", 0)
            compare(AiDraft.get("moved-1").text, "", "empty draft must be dropped")
            AiDraft.drop("new")
            compare(AiDraft.get("new").text, "")

            // Written drafts and the open draft are never silently dropped.
            AiDraft.viewedChat = "k-open"
            AiDraft.set("k-open", "đang mở", 2)
            for (let i = 0; i < 60; ++i)
                AiDraft.set("k-" + i, "d-" + i, 1)
            compare(AiDraft.get("k-0").text, "d-0", "written draft must not be silently evicted")
            compare(AiDraft.get("k-open").text, "đang mở", "open draft must not be silently evicted")
            compare(AiDraft.get("k-59").text, "d-59")
            AiDraft.clearAll()

            // Live conversation switching via openChat/newChat preserves each draft and cursor.
            const chat = loadChat(false)
            verify(typeof chat.openChat === "function", "TrialChat.openChat must exist")
            verify(typeof chat.newChat === "function", "TrialChat.newChat must exist")
            verify(chat.viewedChat !== undefined, "TrialChat.viewedChat must exist")

            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            verify(composer !== null && panel !== null)

            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "1:0", longBlocks("A", 1)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.viewedChat, "chat-a")
            compare(panel.countText("A dòng số 1"), 1)

            composer.text = "Bản nháp A"
            composer.cursorPosition = 4
            compare(AiDraft.get("chat-a").text, "Bản nháp A")
            compare(AiDraft.get("chat-a").cursor, 4)

            // Open B: view changes, rows clear, composer switches to B.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "chat-b") },
                { isError: false, value: pollViewReply("ready", 2, "chat-b", "1:0", longBlocks("B", 1)) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && scene.sentRequests.length === 2, 2000)
            compare(scene.sentRequests[0], "chat-open:chat-b")
            compare(scene.sentRequests[1], "poll:2:0:0")
            compare(chat.viewedChat, "chat-b")
            compare(panel.countText("A dòng số 1"), 0, "changing View must clear old rows")
            compare(panel.countText("B dòng số 1"), 1)
            compare(composer.text, "")

            composer.text = "Bản nháp B"
            composer.cursorPosition = 2

            // Back to A: text and cursor of A return.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "chat-a") },
                { isError: false, value: pollViewReply("ready", 3, "chat-a", "1:0", longBlocks("A", 1)) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && scene.sentRequests.length === 2, 2000)
            compare(scene.sentRequests[1], "poll:3:0:0")
            compare(composer.text, "Bản nháp A")
            compare(composer.cursorPosition, 4)
            compare(AiDraft.get("chat-b").text, "Bản nháp B")
            compare(AiDraft.get("chat-b").cursor, 2)

            // Reply from an older View changes nothing.
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("ready", 2, "chat-b", "1:0", longBlocks("OLD", 1)) }
            ]
            chat.pollNow()
            scene.flushHeldReplies()
            compare(chat.viewedChat, "chat-a", "older View reply must not change viewedChat")
            compare(composer.text, "Bản nháp A", "older View reply must not touch draft")
            compare(panel.countText("OLD dòng số 1"), 0, "older View reply must not touch rows")
            compare(panel.countText("A dòng số 1"), 1)
        }

        function test_draft_survives_tab_change_and_plasma_reload_of_the_tab() {
            let chat = loadChat(false)
            verify(chat.viewedChat !== undefined, "TrialChat.viewedChat must exist")
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            let composer = findComposer(chat, [])
            composer.text = "Giữ qua tải lại"
            composer.cursorPosition = 6

            // Tab hidden and shown again.
            host.visible = false
            wait(20)
            host.visible = true
            wait(20)
            compare(composer.text, "Giữ qua tải lại")
            compare(composer.cursorPosition, 6)

            // Plasma destroys and reloads TrialChat; draft, cursor and viewNo survive.
            scene.forceActiveFocus()
            scene.sentRequests = []
            loader.setSource("")
            wait(20)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, "chat-a", "0:0", null) }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            verify(composer !== null)
            compare(chat.viewedChat, "chat-a")
            compare(composer.text, "Giữ qua tải lại")
            compare(composer.cursorPosition, 6)
            compare(composer.activeFocus, false, "restoring draft must not steal focus")
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 1, 2000)
            compare(scene.sentRequests[0], "poll:2:0:0", "reloaded tab must poll with saved View")
            compare(composer.text, "Giữ qua tải lại")
            compare(composer.cursorPosition, 6)
        }

        function test_sent_text_clears_only_its_own_draft() {
            const chat = loadChat(false)
            verify(typeof chat.openChat === "function", "TrialChat.openChat must exist")
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            verify(composer !== null && panel !== null)

            // Hydrate chat-a with enough blocks to scroll.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "24:0", longBlocks("A", 24)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            const list = findByName(panel, "transcript", [], false)
            verify(list !== null)
            tryVerify(() => list.contentHeight > list.height, 1000)
            list.contentY = list.originY
            tryCompare(panel, "atTail", false, 1000)

            // Keep background 40ms streaming polls from consuming queued turn transitions.
            let pollFallback = () => pollViewReply("ready", 1, "chat-a", "24:0", longBlocks("A", 24))
            const origAsync = scene.fakeBus.asyncCall
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("poll:") === 0 && scene.queuedReplies.length === 0) {
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: pollFallback(),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        scene.sentRequests.push(req)
                        return
                    }
                    origAsync(msg, resolve, reject)
                }
            }

            // Send with turn:, Token and Chat. While opening, draft stays and list does not jump.
            composer.text = "Câu hỏi A"
            composer.cursorPosition = 9
            scene.sentRequests = []
            let tok = ""
            pollFallback = () => turnReply("opening", { poll: true, view: 1, chat: "chat-a", token: tok, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { fn: function(req) {
                    tok = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
                } }
            ]
            chat.submit()
            tryVerify(() => !chat.pending && tok.length > 0, 2000)
            compare(scene.sentRequests.length, 1)
            verify(scene.sentRequests[0].indexOf("turn:") === 0, "submit must send turn:, got: " + scene.sentRequests[0])
            const payload = lastTurnPayload()
            compare(payload.Chat, "chat-a")
            compare(payload.Text, "Câu hỏi A")
            compare(composer.text, "Câu hỏi A", "opening reply must keep draft")
            compare(panel.atTail, false, "opening reply must not scroll to latest")

            // Switch to chat-b before Turn.State "sent" arrives, and type a draft in B.
            pollFallback = () => turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 2, chat: "chat-b", live: "chat-a", token: tok }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b" && panel.countText("B dòng số 1 ") === 1, 2000)
            composer.text = "Nháp B"
            waitForPolish(popupLayout)
            const listB = findByName(panel, "transcript", [], false)
            tryVerify(() => listB.contentHeight > listB.height, 1000)
            listB.contentY = listB.originY
            tryCompare(panel, "atTail", false, 1000)

            // Turn.State "sent" arrives as streaming while viewing B: clears A only, keeps B, does not scroll B.
            pollFallback = () => turnReply("streaming", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("streaming", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.get("chat-a").text, "", "sent reply must clear A's draft even while B is open")
            compare(composer.text, "Nháp B", "sent reply for A must not clear B's draft")
            compare(AiDraft.get("chat-b").text, "Nháp B")
            compare(panel.atTail, false, "sent reply for A must not scroll B")

            // Repeated sent reply must not clear a newly typed draft in A.
            pollFallback = () => turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok, used: 1, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("done", { view: 3, chat: "chat-a", token: tok, used: 1 }) },
                { isError: false, value: turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok, used: 1, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a" && panel.countText("A dòng số 1 ") === 1, 2000)
            compare(composer.text, "")
            composer.text = "Nháp mới A"
            scene.queuedReplies = [
                { isError: false, value: turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok, used: 1, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Nháp mới A", "repeated sent reply must not clear edited draft")

            // Same conversation still open: scrollToLatest runs once on streaming sent, not on repeat.
            waitForPolish(popupLayout)
            const listA = findByName(panel, "transcript", [], false)
            tryVerify(() => listA.contentHeight > listA.height, 1000)
            listA.contentY = listA.originY
            tryCompare(panel, "atTail", false, 1000)
            scene.sentRequests = []
            composer.text = "Câu hỏi 2"
            let tok2 = ""
            pollFallback = () => turnReply("opening", { poll: true, view: 3, chat: "chat-a", token: tok2, used: 1, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { fn: function(req) {
                    tok2 = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: 3, chat: "chat-a", token: tok2, used: 1 }) }
                } }
            ]
            chat.submit()
            tryVerify(() => !chat.pending && tok2.length > 0, 2000)
            compare(panel.atTail, false, "opening reply must not scroll")
            pollFallback = () => turnReply("streaming", { poll: true, view: 3, chat: "chat-a", live: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("streaming", { poll: true, view: 3, chat: "chat-a", live: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "")
            tryCompare(panel, "atTail", true, 1000)
            listA.contentY = listA.originY
            tryCompare(panel, "atTail", false, 1000)
            scene.queuedReplies = [
                { isError: false, value: turnReply("streaming", { poll: true, view: 3, chat: "chat-a", live: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(panel.atTail, false, "repeated sent reply must not scroll again")

            // Turn finishes before next submit (real broker sequence: streaming -> done).
            pollFallback = () => turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)

            // Lost reply keeps draft and clears only when poll confirms sent for that token.
            composer.text = "Thử mất phản hồi"
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
            chat.submit()
            tryVerify(() => !chat.pending && chat.phase === "offline", 2000)
            const tok3 = lastTurnPayload().Token
            compare(composer.text, "Thử mất phản hồi", "lost reply must keep draft")
            compare(scene.sentRequests.length, 1, "lost reply must not resend")
            chat.transportEnabled = true
            pollFallback = () => turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok3, used: 3, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("done", { poll: true, view: 3, chat: "chat-a", token: tok3, used: 3, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.reconnect()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "", "later poll confirming sent must clear the draft")

            // New conversation gets an ID without a new View: AiDraft.move("new", id).
            pollFallback = () => pollViewReply("ready", 4, "", "0:0", null)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 4, "") },
                { isError: false, value: pollViewReply("ready", 4, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
            composer.text = "Câu đầu"
            scene.sentRequests = []
            let tokNew = ""
            pollFallback = () => turnReply("opening", { poll: true, view: 4, chat: "", token: tokNew })
            scene.queuedReplies = [
                { fn: function(req) {
                    tokNew = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: 4, chat: "", token: tokNew }) }
                } }
            ]
            chat.submit()
            tryVerify(() => !chat.pending && tokNew.length > 0, 2000)
            compare(lastTurnPayload().Chat, "")
            composer.text = "Soạn tiếp"
            pollFallback = () => turnReply("streaming", { poll: true, view: 4, chat: "chat-new-id", live: "chat-new-id", token: tokNew, used: 4, next: "1:0", blocks: longBlocks("N", 1) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("streaming", { poll: true, view: 4, chat: "chat-new-id", live: "chat-new-id", token: tokNew, used: 4, next: "1:0", blocks: longBlocks("N", 1) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.viewedChat, "chat-new-id")
            compare(AiDraft.get("new").text, "", "new key must move to assigned ID")
            compare(AiDraft.get("chat-new-id").text, "Soạn tiếp", "edited draft must follow new ID without being cleared")
            compare(composer.text, "Soạn tiếp")
            chat.sessionBus = scene.fakeBus
        }

        function test_new_chat_is_local() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            verify(newBtn !== null)

            const signedIn = ["interrupted", "connecting", "choose", "failed", "ready", "streaming", "limit"]
            chat.used = 5
            for (let i = 0; i < signedIn.length; ++i) {
                chat.phase = signedIn[i]
                compare(newBtn.enabled, true, "＋ Cuộc mới must be enabled in signed-in state " + signedIn[i])
            }
            const signedOut = ["offline", "login", "closed"]
            for (let i = 0; i < signedOut.length; ++i) {
                chat.phase = signedOut[i]
                compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled in state " + signedOut[i])
            }

            // Clicking ＋ sends "chat-new" only, also from interrupted.
            chat.phase = "interrupted"
            chat.used = 2
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "") },
                { isError: false, value: pollViewReply("ready", 2, "", "0:0", null) }
            ]
            mouseClick(newBtn)
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 1, 2000)
            const nonPolls = scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
            compare(nonPolls, ["chat-new"], "clicking ＋ must send chat-new only")
        }

        function test_mode_returns_to_ask_review() {
            const chat = loadChat(false)
            verify(typeof chat.openChat === "function", "TrialChat.openChat must exist")
            verify(typeof chat.newChat === "function", "TrialChat.newChat must exist")
            chat.transportEnabled = true
            const reviewBox = findByName(chat, "aiReviewMode", [], false)
            verify(reviewBox !== null)

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Switch to Auto in chat-a.
            reviewBox.currentIndex = 1
            reviewBox.activated(1)
            compare(chat.autoDemo, true)
            compare(reviewBox.currentIndex, 1)

            // Opening chat-b returns mode to Ask Review.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "chat-b") },
                { isError: false, value: pollViewReply("ready", 2, "chat-b", "0:0", null) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            compare(reviewBox.currentIndex, 0, "opening another chat must reset review mode")
            compare(chat.autoDemo, false)

            // New chat also returns mode to Ask Review.
            reviewBox.currentIndex = 1
            reviewBox.activated(1)
            compare(chat.autoDemo, true)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "") },
                { isError: false, value: pollViewReply("ready", 3, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(reviewBox.currentIndex, 0, "newChat must reset review mode")
            compare(chat.autoDemo, false)

            // Assigning an ID to "new" without a new View keeps the chosen mode.
            reviewBox.currentIndex = 1
            reviewBox.activated(1)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 3, "chat-n1", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.viewedChat, "chat-n1")
            compare(reviewBox.currentIndex, 1, "same View getting an ID must keep chosen mode")
            compare(chat.autoDemo, true)
        }

        function test_sign_out_clears_every_draft() {
            compare(typeof AiDraft.set, "function", "AiDraft.set must exist")
            compare(typeof AiDraft.get, "function", "AiDraft.get must exist")

            // Sign-out via logout clears every draft.
            let chat = loadChat(false)
            chat.transportEnabled = true
            chat.phase = "ready"
            AiDraft.set("new", "nháp mới", 2)
            AiDraft.set("chat-a", "nháp A", 3)
            AiDraft.set("chat-b", "nháp B", 1)
            findComposer(chat, []).text = "nháp hiện tại"

            scene.queuedReplies = [{ isError: false, value: viewReply("closed", 4, "") }]
            verify(chat.enqueue("logout"))
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.get("new").text, "")
            compare(AiDraft.get("chat-a").text, "")
            compare(AiDraft.get("chat-b").text, "")
            compare(findComposer(chat, []).text, "")

            loader.setSource("")
            chat = loadChat(false)
            compare(findComposer(chat, []).text, "")
            compare(AiDraft.get("chat-a").text, "")

            // Poll reporting closed also clears every draft.
            chat.transportEnabled = true
            chat.phase = "ready"
            AiDraft.set("new", "lại mới", 1)
            AiDraft.set("chat-x", "lại X", 1)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("closed", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.get("new").text, "")
            compare(AiDraft.get("chat-x").text, "")
            compare(findComposer(chat, []).text, "")
        }

        function test_strips_match_drawing_data() {
            return drawnStates(["opened", "ended", "resume-failed", "waiting", "elsewhere"])
        }

        function test_strips_match_drawing(d) {
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const chat = loadDrawn(d)
            const composer = findComposer(chat, [])
            const byName = name => findByName(chat, name, [], false)
            const cat = sampleCatalog()
            const blocks = [{
                ID: 1, Conversation: 1, Role: "user", Kind: "text",
                Text: d.of === "elsewhere" ? "Câu hỏi cũ" : drawn.question0.text, Language: ""
            }]
            const titleText = d.of === "elsewhere" ? "Lịch sử" : drawn.titleText.text

            chat.transportEnabled = true
            let extra = Object.assign({ Title: titleText, CanRecord: true }, cat)
            let replyState = "ready"
            if (d.of === "ended") {
                extra.Access = "ended"
            } else if (d.of === "resume-failed") {
                extra.Access = "failed"
            } else if (d.of === "waiting" || d.of === "elsewhere") {
                replyState = "streaming"
                extra.Live = "chat-live"
                extra.Access = "open"
            } else {
                extra.Access = "open"
            }

            scene.queuedReplies = [{ isError: false, value: pollViewReply(replyState, 2, "chat-view", "1:0", blocks, extra) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            if (d.of === "resume-failed" || d.of === "waiting")
                composer.text = drawn.draft.text
            if (d.of === "waiting")
                composer.forceActiveFocus()
            else
                scene.forceActiveFocus()
            waitForPolish(popupLayout)
            wait(40)

            const found = []
            const check = (item, name) => {
                const diff = drawing.differences(item, state, name)
                if (diff)
                    found.push(diff)
            }
            const inked = (item, name, overrideInk) => {
                const glyph = item ? findByName(item, "aiGlyph", [], false) : null
                const want = overrideInk !== undefined ? overrideInk : drawn[name].fg
                if (!glyph || String(glyph.color) !== want)
                    found.push(state + " " + name + " glyph: expected " + want + ", got " + (glyph ? glyph.color : "none"))
            }

            if (d.of === "elsewhere") {
                // The history page itself is Task 9; verify the same strip spec at its position.
                verify(chat.stripSpec !== undefined && chat.stripSpec !== null, "TrialChat.stripSpec must exist for waiting/elsewhere")
                const strip = createTemporaryObject(stripComponent, drawnPanel, {
                    x: drawn.strip.x,
                    y: drawn.strip.y,
                    width: drawn.strip.w,
                    theme: chat.theme,
                    kind: chat.stripSpec.kind,
                    text: chat.stripSpec.text,
                    actions: chat.stripSpec.actions
                })
                verify(strip !== null)
                waitForPolish(strip)
                wait(20)
                check(strip, "strip")
                check(findByName(strip, "aiStripText", [], false), "stripText")
                const acts = []
                for (let i = 0; i < strip.children.length; ++i) {
                    const c = strip.children[i]
                    for (let j = 0; c.children && j < c.children.length; ++j)
                        if (c.children[j].objectName === "aiStripAction")
                            acts.push(c.children[j])
                }
                compare(acts.length, 2, "elsewhere strip must have Quay lại and Dừng")
                check(acts[0], "stripAction0")
                check(acts[1], "stripAction1")
                strip.destroy()
                verify(found.length === 0, found.join("\n"))
                return
            }

            // Header shows the conversation title in all chat states.
            const bar = byName("aiHeader")
            check(bar, "head")
            check(byName("aiHeaderBrand"), "title")
            check(findByName(byName("aiHeaderBrand"), "aiGlyph", [], false), "titleIcon")
            check(byName("aiHeaderTitle"), "titleText")
            check(byName("aiHeaderHistory"), "history")
            check(byName("aiHeaderNew"), "new")
            check(byName("aiHeaderSettings"), "gear")

            const strip = byName("aiStatusStrip")
            if (d.of === "opened") {
                compare(strip, null, "opened conversation must show no strip")
            } else {
                verify(strip !== null, d.of + " must show aiStatusStrip")
                check(strip, "strip")
                check(findByName(strip, "aiStripText", [], false), "stripText")
                if (d.of === "ended" || d.of === "resume-failed")
                    check(findByName(strip, "aiStripIcon", [], false), "stripIcon")
                const acts = []
                for (let i = 0; i < strip.children.length; ++i) {
                    const c = strip.children[i]
                    for (let j = 0; c.children && j < c.children.length; ++j)
                        if (c.children[j].objectName === "aiStripAction")
                            acts.push(c.children[j])
                }
                if (d.of === "waiting") {
                    compare(acts.length, 2, "waiting strip must have Quay lại and Dừng")
                    check(acts[0], "stripAction0")
                    check(acts[1], "stripAction1")
                } else {
                    compare(acts.length, 1, d.of + " strip must have Bắt đầu cuộc mới")
                    check(acts[0], "stripAction0")
                }
            }

            check(byName("aiComposer"), "composer")
            check(composer, "draft")
            check(byName("aiAttach"), "add")
            inked(byName("aiAttach"), "add")
            // Ruling BB: broker refuses rec-start outside ready, so mic looks disabled while waiting.
            if (d.of === "waiting") {
                const disabledInk = Drawing.tokens[d.theme].disabled
                compare(byName("aiMic").enabled, false)
                inked(byName("aiMic"), "mic", disabledInk)
            } else {
                check(byName("aiMic"), "mic")
                inked(byName("aiMic"), "mic")
            }
            check(byName("aiSend"), "send")
            inked(byName("aiSend"), "send")
            const picker = pickerDiffers(byName("aiModelChip"), state, "model")
            if (picker)
                found.push(picker)
            check(byName("aiReviewMode"), "review")
            verify(found.length === 0, found.join("\n"))
        }

        function test_start_new_carries_the_draft_and_does_not_send() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(composer !== null && sendBtn !== null)

            // Resume-failed chat with kept draft.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null, { Access: "failed", Title: "Cuộc cũ" }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Bản nháp mang theo"
            composer.cursorPosition = 6
            waitForPolish(popupLayout)
            compare(composer.readOnly, true, "resume-failed composer must be read-only")
            compare(sendBtn.enabled, false, "resume-failed must lock Send")

            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "resume-failed must show aiStatusStrip")
            tryVerify(() => strip.width > 0, 1000)
            const startNew = findByName(strip, "aiStripAction", [], false)
            verify(startNew !== null, "resume-failed must show Bắt đầu cuộc mới")
            compare(startNew.text, "Bắt đầu cuộc mới")

            // Clicking Bắt đầu cuộc mới sends chat-carry only and moves the draft without sending.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "", { Access: "open", Carried: true }) },
                { isError: false, value: pollViewReply("ready", 2, "", "0:0", null, { Access: "open" }) }
            ]
            mouseClick(startNew)
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            const nonPolls = scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
            compare(nonPolls, ["chat-carry"], "Bắt đầu cuộc mới must send chat-carry only, never turn:")
            compare(chat.viewedChat, "")
            compare(composer.text, "Bản nháp mang theo", "draft must be carried into the new conversation")
            compare(composer.cursorPosition, 6, "cursor must be carried into the new conversation")
            compare(AiDraft.get("chat-a").text, "", "old draft must be moved away")
            compare(AiDraft.get("new").text, "Bản nháp mang theo")
            compare(composer.readOnly, false)
            compare(sendBtn.enabled, true)
            compare(findByName(chat, "aiStatusStrip", [], false), null)

            // Carried: false keeps both drafts untouched.
            AiDraft.set("new", "Đang có sẵn", 3)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "chat-e", { Access: "ended", Title: "Cuộc kết thúc" }) },
                { isError: false, value: pollViewReply("ready", 3, "chat-e", "0:0", null, { Access: "ended", Title: "Cuộc kết thúc" }) }
            ]
            verify(chat.openChat("chat-e"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-e", 2000)
            composer.text = "Bản nháp ở cuộc kết thúc"
            waitForPolish(popupLayout)
            const endedStrip = findByName(chat, "aiStatusStrip", [], false)
            verify(endedStrip !== null, "ended chat must show aiStatusStrip")
            tryVerify(() => endedStrip.width > 0, 1000)
            const carryEnded = findByName(endedStrip, "aiStripAction", [], false)
            verify(carryEnded !== null)
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 4, "", { Access: "open" }) },
                { isError: false, value: pollViewReply("ready", 4, "", "0:0", null, { Access: "open" }) }
            ]
            // The nested layouts place the button a frame later.
            wait(50)
            mouseClick(carryEnded)
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(composer.text, "Đang có sẵn", "Carried absent/false must not overwrite existing new draft")
            compare(AiDraft.get("chat-e").text, "Bản nháp ở cuộc kết thúc", "old draft must stay when not carried")

            // Opening a resume-failed conversation again retries it (Access returns to open, draft stays).
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 5, "chat-r", { Access: "failed", Title: "Thử lại mở" }) },
                { isError: false, value: pollViewReply("ready", 5, "chat-r", "0:0", null, { Access: "failed", Title: "Thử lại mở" }) }
            ]
            verify(chat.openChat("chat-r"))
            tryVerify(() => !chat.pending && chat.chatAccess === "failed", 2000)
            composer.text = "Giữ khi thử mở lại"
            composer.cursorPosition = 5
            waitForPolish(popupLayout)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null)
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 6, "chat-r", { Access: "open", Title: "Thử lại mở" }) },
                { isError: false, value: pollViewReply("ready", 6, "chat-r", "0:0", null, { Access: "open", Title: "Thử lại mở" }) }
            ]
            verify(chat.openChat("chat-r"), "re-opening a failed conversation must be allowed")
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            compare(scene.sentRequests[0], "chat-open:chat-r")
            compare(scene.sentRequests[1], "poll:6:0:0")
            compare(chat.chatAccess, "open")
            compare(findByName(chat, "aiStatusStrip", [], false), null, "retry open must clear resume-failed strip")
            compare(composer.text, "Giữ khi thử mở lại")
            compare(composer.cursorPosition, 5)
            compare(composer.readOnly, false)
            compare(sendBtn.enabled, true)
        }

        function test_back_and_stop_in_the_waiting_strip() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(composer !== null && sendBtn !== null)

            // Recorded live conversation answering elsewhere.
            let mode = "other"
            scene.queuedReplies = []
            const origAsync = scene.fakeBus.asyncCall
            const savedBus = scene.fakeBus
            const smartBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("poll:") === 0 && scene.queuedReplies.length === 0) {
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: mode === "other"
                                ? pollViewReply("streaming", 2, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" })
                                : mode === "live"
                                    ? pollViewReply("streaming", 3, "chat-a", "0:0", null, { Live: "chat-a", Title: "Cuộc A" })
                                    : pollViewReply("streaming", 4, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" }),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        scene.sentRequests.push(req)
                        return
                    }
                    origAsync(msg, resolve, reject)
                }
            }
            chat.sessionBus = smartBus
            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 2, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Soạn nháp trong lúc chờ"
            waitForPolish(popupLayout)
            compare(sendBtn.enabled, false, "Send must be locked while answering elsewhere")
            let strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "waiting strip must be visible")
            tryVerify(() => strip.width > 0, 1000)
            const actionsOf = function(st) {
                const out = []
                for (let i = 0; i < st.children.length; ++i) {
                    const c = st.children[i]
                    for (let j = 0; c.children && j < c.children.length; ++j)
                        if (c.children[j].objectName === "aiStripAction")
                            out.push(c.children[j])
                }
                return out
            }
            let acts = actionsOf(strip)
            compare(acts.length, 2)
            compare(acts[0].text, "Quay lại")
            compare(acts[1].text, "Dừng")

            // Quay lại opens chat-a.
            mode = "live"
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("streaming", 3, "chat-a", { Live: "chat-a", Title: "Cuộc A" }) },
                { isError: false, value: pollViewReply("streaming", 3, "chat-a", "0:0", null, { Live: "chat-a", Title: "Cuộc A" }) }
            ]
            mouseClick(acts[0])
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a", 2000)
            const nonPolls1 = scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
            compare(nonPolls1, ["chat-open:chat-a"])
            compare(findByName(chat, "aiStatusStrip", [], false), null, "returning to live chat hides waiting strip")
            compare(sendBtn.enabled, true, "stop button is enabled in the live chat itself")

            // Open chat-b again and click Dừng -> sends cancel.
            mode = "other2"
            scene.queuedReplies = [
                { isError: false, value: viewReply("streaming", 4, "chat-b", { Live: "chat-a", Title: "Cuộc B" }) },
                { isError: false, value: pollViewReply("streaming", 4, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            waitForPolish(popupLayout)
            strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null)
            tryVerify(() => strip.width > 0, 1000)
            acts = actionsOf(strip)
            chat.sessionBus = savedBus
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 4, "chat-b", { Title: "Cuộc B" }) }]
            mouseClick(acts[1])
            tryVerify(() => !chat.pending && scene.sentRequests.filter(r => r.indexOf("poll:") !== 0).length >= 1, 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("poll:") !== 0), ["cancel"])
            compare(findByName(chat, "aiStatusStrip", [], false), null)

            // Model open (connecting, Live "", no opening Turn) must NOT show the waiting strip.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("connecting", 4, "chat-b", "0:0", null, { Title: "Cuộc B" }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(findByName(chat, "aiStatusStrip", [], false), null, "model open without pending turn is not waiting elsewhere")

            // New conversation that waits (Live "", State "connecting", Turn.State "opening"):
            // known by Live and State/Turn; opening another chat shows the waiting strip with Dừng.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 5, "") },
                { isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            composer.text = "Câu mới chưa có ID"
            let tok = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 5, chat: "", token: tok }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok.length > 0, 2000)
            compare(findByName(chat, "aiStatusStrip", [], false), null, "still viewing the waiting new chat")

            // Switch to chat-b while the new chat waits (Live is still "").
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 6, chat: "chat-b", live: "", token: tok }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 6, chat: "chat-b", live: "", token: tok }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            waitForPolish(popupLayout)
            strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "new waiting conversation (empty Live) must show waiting strip on another chat")
            tryVerify(() => strip.width > 0, 1000)
            acts = actionsOf(strip)
            compare(acts.length, 1, "new waiting conversation has no ID yet, so only Dừng is shown")
            compare(acts[0].text, "Dừng")
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 6, chat: "chat-b", live: "", token: tok }) },
                { isError: false, value: turnReply("refused-cancelled", { poll: true, view: 6, chat: "chat-b", token: tok }) }
            ]
            mouseClick(acts[0])
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            compare(scene.sentRequests[0], "cancel")
            compare(findByName(chat, "aiStatusStrip", [], false), null, "cancelled turn must show no strip")

            // Also when opening a second new chat (View 8, Chat "") while View 7 (Chat "") waits.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 7, "") },
                { isError: false, value: pollViewReply("ready", 7, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 7, 2000)
            composer.text = "Chờ ở cuộc mới 7"
            let tok2 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok2 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 7, chat: "", token: tok2 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok2.length > 0, 2000)
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 8, chat: "", live: "", token: tok2 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 8, chat: "", live: "", token: tok2 }) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 8, 2000)
            waitForPolish(popupLayout)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null, "new chat 8 must show waiting strip while new chat 7 waits")
        }

        function test_refused_turn_keeps_the_draft_data() {
            return [
                { tag: "history", replyKind: "refused-history", reason: "history", state: "ready", access: "open", kind: "error", readOnly: false,
                  text: "Không lưu được lịch sử. Tin nhắn chưa được gửi.", action: "" },
                { tag: "full", replyKind: "refused-full", reason: "full", state: "ready", access: "open", kind: "error", readOnly: false,
                  text: "Lịch sử đã đầy 50 MiB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.", action: "" },
                { tag: "open", replyKind: "refused-open", reason: "open", state: "ready", access: "failed", kind: "error", readOnly: true,
                  text: "Không tiếp tục được phiên này. Tin nhắn chưa được gửi và vẫn còn ở dưới.", action: "Bắt đầu cuộc mới" },
                { tag: "worker", replyKind: "refused-worker-failed", reason: "worker", state: "failed", access: "ended", kind: "warning", readOnly: true,
                  text: "Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này.", action: "Bắt đầu cuộc mới" },
                { tag: "worker-interrupted", replyKind: "refused-worker-interrupted", reason: "worker", state: "interrupted", access: "open", kind: "warning", readOnly: false,
                  text: "Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này.", action: "Bắt đầu cuộc mới" },
                { tag: "cancelled", replyKind: "refused-cancelled", reason: "cancelled", state: "ready", access: "open", kind: "", readOnly: false,
                  text: "", action: "" }
            ]
        }

        function test_refused_turn_keeps_the_draft(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            verify(composer !== null)

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Bản nháp giữ nguyên"
            composer.cursorPosition = 4

            let tok = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok.length > 0, 2000)
            compare(composer.text, "Bản nháp giữ nguyên")

            scene.queuedReplies = [{
                isError: false,
                value: turnReply(d.replyKind, {
                    poll: true, view: 1, chat: "chat-a", token: tok, access: d.access, state: d.state
                })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)

            verify(chat.phase !== "offline", d.tag + " must never lead to offline/disconnected")
            compare(chat.phase, d.state, d.tag + " phase must match history.go")
            compare(composer.text, "Bản nháp giữ nguyên", d.tag + " must keep composer draft")
            compare(composer.cursorPosition, 4, d.tag + " must keep cursor")
            compare(AiDraft.get("chat-a").text, "Bản nháp giữ nguyên")
            compare(composer.readOnly, d.readOnly, d.tag + " readOnly")

            const strip = findByName(chat, "aiStatusStrip", [], false)
            if (d.reason === "cancelled") {
                compare(strip, null, "cancelled must show no strip")
            } else {
                verify(strip !== null, d.tag + " must show aiStatusStrip")
                compare(strip.kind, d.kind)
                compare(findByName(strip, "aiStripText", [], false).text, d.text)
                const icon = findByName(strip, "aiStripIcon", [], false)
                verify(icon !== null && icon.visible)
                compare(icon.name, d.kind === "error" ? "error" : "warning")
                const act = findByName(strip, "aiStripAction", [], false)
                if (d.action) {
                    verify(act !== null)
                    compare(act.text, d.action)
                } else {
                    compare(act, null)
                }
            }

            // Re-opening after a failed open clears the strip and allows sending again.
            if (d.reason === "open") {
                scene.queuedReplies = [
                    { isError: false, value: viewReply("ready", 2, "chat-a", { Access: "open" }) },
                    { isError: false, value: pollViewReply("ready", 2, "chat-a", "0:0", null, { Access: "open" }) }
                ]
                verify(chat.openChat("chat-a"))
                tryVerify(() => !chat.pending && chat.chatAccess === "open", 2000)
                compare(findByName(chat, "aiStatusStrip", [], false), null)
                compare(composer.text, "Bản nháp giữ nguyên")
                compare(composer.readOnly, false)
            }
        }

        function test_damaged_chat_is_read_only() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            const attachBtn = findByName(chat, "aiAttach", [], false)
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const reviewBox = findByName(chat, "aiReviewMode", [], false)
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(composer && panel && attachBtn && modelChip && reviewBox && sendBtn)

            const cat = sampleCatalog()
            const blocks = [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Tin còn đọc được", Language: "" }]
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 2, "chat-dmg", "1:0", blocks, Object.assign({
                    Access: "damaged", Title: "Cuộc hỏng", CanRecord: true
                }, cat))
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)

            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "damaged chat must show aiStatusStrip")
            compare(strip.kind, "warning")
            compare(findByName(strip, "aiStripText", [], false).text,
                "Cuộc trò chuyện này bị hỏng một phần. Bạn vẫn đọc được phần còn lại.")
            compare(findByName(strip, "aiStripAction", [], false), null)
            compare(panel.countText("Tin còn đọc được"), 1, "damaged chat remains readable")
            compare(composer.readOnly, true)
            compare(composer.placeholderText, "Chỉ đọc")
            compare(attachBtn.enabled, false)
            compare(findByName(chat, "aiMic", [], false).enabled, false)
            compare(chat.modelCanOpen, false)
            compare(reviewBox.enabled, false)
            compare(sendBtn.enabled, false)
            scene.sentRequests = []
            chat.submit()
            compare(scene.sentRequests.length, 0, "damaged chat must not send")
        }

        function test_reading_works_when_failed_or_at_the_limit() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            const historyBtn = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(composer && panel && historyBtn && newBtn && sendBtn)

            for (const caseData of [
                { state: "failed", used: 2, view: 1, nextView: 2 },
                { state: "limit", used: 5, view: 3, nextView: 4 }
            ]) {
                scene.queuedReplies = [{
                    isError: false,
                    value: pollViewReply(caseData.state, caseData.view, "chat-a", "0:0", null, { Used: caseData.used })
                }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                composer.text = "Không gửi được"
                compare(historyBtn.enabled, true, "history must work in " + caseData.state)
                compare(newBtn.enabled, true, "new chat must work in " + caseData.state)
                compare(sendBtn.enabled, false, "Send must stay locked in " + caseData.state)
                scene.sentRequests = []
                chat.submit()
                compare(scene.sentRequests.length, 0, "submit must not send in " + caseData.state)

                // Even while a poll is pending in failed/limit, chat-open drains instead of being cleared.
                scene.holdReplies = true
                scene.queuedReplies = [
                    { isError: false, value: pollViewReply(caseData.state, caseData.view, "chat-a", "0:0", null, { Used: caseData.used }) },
                    { isError: false, value: viewReply(caseData.state, caseData.nextView, "chat-b", { Used: caseData.used, Access: "ended" }) },
                    { isError: false, value: pollViewReply(caseData.state, caseData.nextView, "chat-b", "1:0", longBlocks("READ", 1), { Used: caseData.used, Access: "ended" }) }
                ]
                chat.pollNow()
                verify(chat.openChat("chat-b"), "chat-open must succeed in " + caseData.state)
                scene.flushHeldReplies()
                scene.flushHeldReplies()
                tryVerify(() => scene.heldCallbacks.length > 0, 2000)
                scene.flushHeldReplies()
                compare(chat.viewedChat, "chat-b", "chat-open must switch view in " + caseData.state)
                compare(panel.countText("READ dòng số 1 "), 1)
                scene.holdReplies = false
            }
        }

        function test_model_chip_drops_prefix_before_eliding() {
            // Drawing data: "Hydrogen · Medium" at 366 px, "Gemini 4 Hydrogen · Medium" at 600 px.
            for (const row of [
                { tag: "366-light", theme: "light", w: 366, h: 350, state: "empty-light-366" },
                { tag: "366-dark", theme: "dark", w: 366, h: 350, state: "empty-dark-366" },
                { tag: "600-light", theme: "light", w: 600, h: 472, state: "empty-light-600" },
                { tag: "600-dark", theme: "dark", w: 600, h: 472, state: "empty-dark-600" }
            ]) {
                const chat = loadDrawn(row)
                chat.transportEnabled = true
                scene.queuedReplies = [{
                    isError: false,
                    value: pollViewReply("ready", 1, "chat-a", "0:0", null, Object.assign({ CanRecord: true }, sampleCatalog()))
                }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                waitForPolish(popupLayout)
                const chip = findByName(chat, "aiModelChip", [], false)
                const nameLbl = findByName(chip, "aiModelName", [], false)
                const effLbl = findByName(chip, "aiModelEffort", [], false)
                verify(chip && nameLbl && effLbl)
                const want = Drawing.states[row.state].model.text
                compare(nameLbl.text + effLbl.text, want, row.tag + " chip text must match drawing")
                compare(chip.Accessible.name, "Gemini 4 Hydrogen · Medium", row.tag + " accessible name keeps full name")
                const tip = findByName(chip, "aiModelTip", [], true)
                verify(tip !== null, row.tag + " tooltip aiModelTip must exist")
                compare(tip.text, "Gemini 4 Hydrogen · Medium", row.tag + " tooltip keeps full name")
            }

            // Versioned shared prefix (e.g. "Gemini 3.1 Hydrogen") drops before eliding.
            const chatVer = loadDrawn({ theme: "light", w: 366, h: 350 })
            chatVer.transportEnabled = true
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 1, "chat-a", "0:0", null, {
                    CanRecord: true,
                    Models: [{ Value: "gemini-3.1-hydrogen", Name: "Gemini 3.1 Hydrogen", Current: true }],
                    Efforts: [{ Value: "medium", Name: "Medium", Current: true }]
                })
            }]
            chatVer.pollNow()
            tryCompare(chatVer, "pending", false, 2000)
            waitForPolish(popupLayout)
            const chipVer = findByName(chatVer, "aiModelChip", [], false)
            const nameVer = findByName(chipVer, "aiModelName", [], false)
            const effVer = findByName(chipVer, "aiModelEffort", [], false)
            compare(nameVer.text + effVer.text, "Hydrogen · Medium", "versioned Gemini prefix must drop at 366 px")
            compare(chipVer.Accessible.name, "Gemini 3.1 Hydrogen · Medium")
            const tipVer = findByName(chipVer, "aiModelTip", [], true)
            verify(tipVer !== null)
            compare(tipVer.text, "Gemini 3.1 Hydrogen · Medium")

            // Longest name of the catalogue at 366, 456 and 600 px: drop prefix first, then elide end.
            const longest = "Gemini 4 Nitrogen Pro Experimental 12-2026"
            for (const sz of [{ w: 366, h: 350 }, { w: 456, h: 350 }, { w: 600, h: 472 }]) {
                const chat = loadDrawn({ theme: "light", w: sz.w, h: sz.h })
                chat.transportEnabled = true
                scene.queuedReplies = [{
                    isError: false,
                    value: pollViewReply("ready", 1, "chat-a", "0:0", null, {
                        CanRecord: true,
                        Models: [{ Value: "gemini-4-m6", Name: longest, Current: true }],
                        Efforts: [{ Value: "medium", Name: "Medium", Current: true }]
                    })
                }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                waitForPolish(popupLayout)
                const chip = findByName(chat, "aiModelChip", [], false)
                const nameLbl = findByName(chip, "aiModelName", [], false)
                const effLbl = findByName(chip, "aiModelEffort", [], false)
                const caret = findByName(chip, "aiModelCaret", [], false)
                verify(chip && nameLbl && effLbl && caret)
                compare(nameLbl.text, "Nitrogen Pro Experimental 12-2026", "w=" + sz.w + " must drop Gemini prefix first")
                compare(nameLbl.elide, Text.ElideRight)
                compare(nameLbl.truncated, true, "w=" + sz.w + " longest name must still elide end after dropping prefix")
                compare(effLbl.text, " · Medium")
                compare(effLbl.truncated, false, "w=" + sz.w + " effort must not truncate")
                verify(caret.mapToItem(chip, caret.width, 0).x <= chip.width + 0.5, "w=" + sz.w + " caret stays inside chip")
                compare(chip.Accessible.name, longest + " · Medium", "w=" + sz.w + " accessible name keeps full name")
                const tip = findByName(chip, "aiModelTip", [], true)
                verify(tip !== null, "w=" + sz.w + " tooltip must exist")
                compare(tip.text, longest + " · Medium", "w=" + sz.w + " tooltip keeps full name")
            }
        }

        function test_refused_turn_from_other_chat_does_not_leak_strip() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Câu hỏi A"
            let tok = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok.length > 0, 2000)

            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 2, chat: "chat-b", live: "chat-a", token: tok, extra: { Title: "Cuộc B" } }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, extra: { Title: "Cuộc B" } }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            composer.text = "Nháp B"

            scene.queuedReplies = [{
                isError: false,
                value: turnReply("refused-open", {
                    poll: true, view: 2, chat: "chat-b", access: "open", token: tok, extra: { Title: "Cuộc B" }
                })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(findByName(chat, "aiStatusStrip", [], false), null, "refused turn for chat-a must not show strip on chat-b")
            compare(composer.readOnly, false)
            compare(composer.text, "Nháp B")
            compare(AiDraft.get("chat-a").text, "Câu hỏi A")
        }

        function test_typing_and_ime_composing_not_disturbed_by_reply() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            // Hydrate View 1 with omitted Access (chatAccess === "").
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 1, "chat-a", "0:0", null, { Access: undefined })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.chatAccess, "")

            let cursorWrites = 0
            composer.onCursorPositionChanged.connect(() => { cursorWrites += 1 })
            composer.text = "Xin chào Việt Nam"
            composer.select(4, 8)
            cursorWrites = 0
            // Same-view poll transitions chatAccess "" -> "open" while keeping readOnly false.
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 1, "chat-a", "1:0", longBlocks("A", 1), { Title: "Chào", Access: "open" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Xin chào Việt Nam")
            compare(composer.selectionStart, 4, "selection must survive poll reply")
            compare(composer.selectionEnd, 8, "selection must survive poll reply")
            compare(cursorWrites, 0, "poll reply keeping readOnly false must not rewrite cursorPosition")

            // IME composing guard prevents clearing composer mid-composition on Turn.State "sent".
            let stIme = AiDraft.emptyState()
            stIme.drafts["chat-a"] = { text: "Đang soạn", cursor: 9 }
            stIme.shownKey = "chat-a"
            stIme.composerKey = "chat-a"
            stIme.viewedChat = "chat-a"
            stIme.viewNo = 1
            stIme = AiDraft.beginTurn(stIme, "tok-ime", "Đang soạn", "chat-a").state
            const rHold = AiDraft.resolveDraftReply(stIme, { View: 1, Chat: "chat-a", Live: "chat-a", Turn: { Token: "tok-ime", State: "sent" } }, "poll:1:0:0", false, true)
            compare(rHold.loadComposer, false, "must not clear active chat while IME composing")
            compare(rHold.state.drafts["chat-a"].text, "Đang soạn")
            compare(rHold.state.sent.deferredClear, true)
            const rClear = AiDraft.finishComposing(rHold.state)
            compare(rClear.loadComposer, true)
            compare(rClear.state.drafts["chat-a"], undefined)
            const rOther = AiDraft.resolveDraftReply(Object.assign({}, stIme, { shownKey: "chat-b", composerKey: "chat-b" }),
                { View: 1, Chat: "chat-b", Live: "chat-a", Turn: { Token: "tok-ime", State: "sent" } }, "poll:1:0:0", false, true)
            compare(rOther.state.drafts["chat-a"], undefined, "other chat draft may clear while composing here")
        }

        function test_draft_with_attachments_on_view_change() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const itemsA = [{ ID: "a1", Kind: "image", Name: "anh-a.png", Bytes: 2048, Warn: "", Thumb: "" }]
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 1, "chat-a", "0:0", null, { Items: itemsA })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Nháp kèm ảnh"
            const stripList = findByName(chat, "aiStripList", [], false)
            verify(stripList !== null)
            compare(stripList.count, 1)

            // Switching to chat-b whose reply omits Items must clear chat-a's cards at once.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "chat-b") },
                { isError: false, value: viewReply("ready", 2, "chat-b") }
            ]
            scene.holdReplies = true
            verify(chat.openChat("chat-b"))
            scene.flushHeldReplies()
            compare(chat.viewedChat, "chat-b")
            compare(stripList.count, 0, "old chat attachments must clear on viewChanged even when reply omits Items")
            compare(composer.text, "")
            scene.holdReplies = false
            scene.queuedReplies = []

            // Switching back restores draft and attachments from the broker.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "chat-a", { Items: itemsA }) },
                { isError: false, value: pollViewReply("ready", 3, "chat-a", "0:0", null, { Items: itemsA }) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a", 2000)
            compare(composer.text, "Nháp kèm ảnh")
            compare(stripList.count, 1)
        }

        function test_double_send_and_queue_full_keep_strip() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Gửi một lần"

            scene.holdReplies = true
            scene.sentRequests = []
            scene.queuedReplies = [{ fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
            } }]
            mouseClick(sendBtn)
            mouseClick(sendBtn)
            chat.submit()
            compare(scene.sentRequests.length, 1, "two clicks on Send must dispatch turn: once")
            scene.flushHeldReplies()
            scene.holdReplies = false
            tryCompare(chat, "pending", false, 2000)

            // Queue full must not wipe an existing refused strip.
            chat.phase = "ready"
            chat.refusedReason = "full"
            waitForPolish(popupLayout)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null)
            scene.holdReplies = true
            chat.pollNow()
            const filler = []
            for (let i = 0; i < chat.maxQueueSize; ++i)
                filler.push("folders")
            chat.setQueue(filler)
            chat.submit()
            compare(chat.refusedReason, "full", "refused strip must stay when enqueue fails on full queue")
            scene.holdReplies = false
            chat.clearQueue()
        }

        function test_stop_while_opening_stays_queued() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: "tok-open", extra: { Title: "Cuộc B" } })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null)
            tryVerify(() => strip.width > 0, 1000)
            const stopBtn = strip.children[2].children[1]
            verify(stopBtn && stopBtn.text === "Dừng")

            // Broker still connecting while remembering cancel: must not clear stopQueued early.
            scene.sentRequests = []
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("opening", { view: 2, chat: "chat-b", live: "chat-a", token: "tok-open", extra: { Title: "Cuộc B" } })
            }]
            mouseClick(stopBtn)
            tryVerify(() => !chat.pending && scene.sentRequests.filter(r => r.indexOf("poll:") !== 0).length >= 1, 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("poll:") !== 0), ["cancel"])
            compare(chat.stopQueued, true, "stopQueued must stay true while still opening")
            mouseClick(stopBtn)
            chat.requestStop()
            compare(scene.sentRequests.filter(r => r.indexOf("poll:") !== 0), ["cancel"], "second Stop while opening must not send another cancel")

            // Once broker answers ready + refused/cancelled, stopQueued resets and strip goes.
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("refused-cancelled", { poll: true, view: 2, chat: "chat-b", token: "tok-open", extra: { Title: "Cuộc B" } })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.stopQueued, false)
            compare(findByName(chat, "aiStatusStrip", [], false), null)
        }

        function test_sign_out_while_turn_refused_and_reload() {
            let chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Bản nháp mật"

            // Queue logout while a refused poll reply for chat-a is still in flight.
            scene.holdReplies = true
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: turnReply("refused-open", {
                    poll: true, view: 1, chat: "chat-a", access: "failed", token: "tok-x",
                    next: "1:0", blocks: longBlocks("SECRET", 1), extra: { Title: "Tiêu đề mật" }
                }) },
                { isError: false, value: viewReply("closed", 2, "") }
            ]
            chat.pollNow()
            verify(chat.enqueue("logout"))
            // Deliver the stale refused poll reply first (before logout replies).
            scene.heldCallbacks.shift()()
            compare(AiDraft.viewedChat, "", "stale reply after queued logout must not restore AiDraft.viewedChat")
            compare(AiDraft.viewNo, 0, "stale reply after queued logout must not restore AiDraft.viewNo")
            compare(chat.viewedChat, "", "stale reply after queued logout must not restore viewedChat")
            compare(chat.chatAccess, "", "stale reply after queued logout must not restore chatAccess")
            compare(panel.countText("SECRET dòng số 1"), 0, "stale reply after queued logout must not show old blocks")
            // Deliver logout reply.
            scene.flushHeldReplies()
            scene.holdReplies = false
            tryCompare(chat, "phase", "closed", 2000)
            compare(AiDraft.get("chat-a").text, "")

            // Destroy and recreate tab: stays signed-out / empty.
            loader.setSource("")
            chat = loadChat(false)
            compare(chat.viewedChat, "")
            compare(chat.viewNo, 0)
            compare(findComposer(chat, []).text, "")
            compare(findByName(chat, "aiStatusStrip", [], false), null)
        }

        function test_strip_wrapping_and_focus_and_exclusivity() {
            const chat = loadDrawn({ theme: "light", w: 366, h: 350 })
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            verify(composer && panel)

            // Long texts wrap cleanly inside 342 px at 366 px panel width.
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 1, "chat-a", "0:0", null, { Access: "open" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.forceActiveFocus()
            chat.refusedReason = "full"
            waitForPolish(popupLayout)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null)
            tryVerify(() => strip.width === 342, 1000)
            const words = findByName(strip, "aiStripText", [], false)
            verify(words.x + words.width <= strip.width - 12 + 0.5, "wrapped strip text must stay inside strip")
            verify(words.lineCount >= 2, "long full-history text must wrap at 366 px")
            // Appearing strip must not steal focus from composer.
            compare(composer.activeFocus, true, "appearing strip must not steal focus from composer")

            // Long info strip elides cleanly left of both buttons at 366 px.
            const longInfo = createTemporaryObject(stripComponent, drawnPanel, {
                width: 342,
                theme: chat.theme,
                kind: "info",
                text: "Gemini đang trả lời ở cuộc trò chuyện rất dài khác trong lịch sử",
                actions: [
                    { text: "Quay lại", run: function() {} },
                    { text: "Dừng", danger: true, run: function() {} }
                ]
            })
            waitForPolish(longInfo)
            const longInfoWords = findByName(longInfo, "aiStripText", [], false)
            verify(longInfoWords.truncated === true, "long info text must elide")
            verify(longInfoWords.x + longInfoWords.width <= longInfo.children[2].x - 4 + 0.5, "elided info text stays left of buttons")
            longInfo.destroy()

            // One strip at a time (Ruling NN): dockNotice replaces aiStatusStrip while shown, then strip returns.
            chat.showDockNotice(["Thông báo phụ."], false, "warn")
            waitForPolish(popupLayout)
            verify(findByName(chat, "aiDockNotice", [], false) !== null, "dockNotice must show in place of aiStatusStrip")
            compare(findByName(chat, "aiStatusStrip", [], false), null, "aiStatusStrip must hide while dockNotice shows")
            chat.clearDockNotice()
            waitForPolish(popupLayout)
            compare(findByName(chat, "aiDockNotice", [], false), null)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null, "aiStatusStrip must return when dockNotice clears")

            // Focus on Dừng returns to composer when strip disappears.
            chat.refusedReason = ""
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("streaming", 2, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            const waitStrip = findByName(chat, "aiStatusStrip", [], false)
            verify(waitStrip !== null)
            tryVerify(() => waitStrip.width === 342, 1000)
            const waitText = findByName(waitStrip, "aiStripText", [], false)
            const stopBtn = waitStrip.children[2].children[1]
            verify(stopBtn && stopBtn.text === "Dừng")
            verify(waitText.x + waitText.width <= waitStrip.children[2].x - 4 + 0.5, "info text stays left of buttons")

            stopBtn.forceActiveFocus()
            compare(stopBtn.activeFocus, true)
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 2, "chat-b", "0:0", null, { Title: "Cuộc B" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            compare(findByName(chat, "aiStatusStrip", [], false), null)
            tryCompare(composer, "activeFocus", true, 500)

            // Moving focus away intentionally before the strip disappears must not pull focus back to composer.
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("streaming", 3, "chat-b", "0:0", null, { Live: "chat-a", Title: "Cuộc B" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            tryVerify(() => findByName(chat, "aiStatusStrip", [], false) !== null, 1000)
            const stripAgain = findByName(chat, "aiStatusStrip", [], false)
            tryVerify(() => stripAgain.width === 342, 1000)
            stripAgain.children[2].children[1].forceActiveFocus()
            newBtn.forceActiveFocus()
            compare(newBtn.activeFocus, true)
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("ready", 3, "chat-b", "0:0", null, { Title: "Cuộc B" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            compare(newBtn.activeFocus, true, "strip disappearing after focus moved must leave focus where user put it")
        }

        function test_broker_restart_resyncs_reloaded_and_loaded_tab() {
            // Reloaded tab: broker restarts while unloaded with a lower View (1 < 5).
            let chat = loadChat(false)
            chat.transportEnabled = true
            let composer = findComposer(chat, [])
            let panel = findAgentPanel(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "chat-a", "1:0", longBlocks("OLD", 1)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Nháp A"
            loader.setSource("")
            wait(20)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("login", 1, "", "0:0", null) }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 1, 2000)
            compare(scene.sentRequests[0], "poll:5:0:0")
            compare(chat.phase, "login", "reloaded tab must accept lower View from restarted broker instead of staying offline")
            compare(chat.viewNo, 1)
            compare(chat.viewedChat, "")
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "Nháp A")

            // Reloaded tab: broker restarts with equal View (5 === 5) and different Chat ("").
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "chat-a", "1:0", longBlocks("EQ", 1)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            loader.setSource("")
            wait(20)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            panel = findAgentPanel(chat, [])
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 1, 2000)
            compare(chat.viewedChat, "", "equal View with different Chat must resync view")
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "Nháp A")

            // Loaded tab: reconnect() against a restarted broker with lower, equal, or higher View.
            for (const next of [
                { tag: "lower", view: 1, chatId: "", label: "LOW" },
                { tag: "equal-same-chat", view: 1, chatId: "", label: "EQ2" },
                { tag: "higher", view: 9, chatId: "chat-b", label: "HIGH" }
            ]) {
                const reviewBox = findByName(chat, "aiReviewMode", [], false)
                reviewBox.currentIndex = 1
                reviewBox.activated(1)
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", next.view, next.chatId, "1:0", longBlocks(next.label, 1)) }]
                chat.reconnect()
                tryCompare(chat, "pending", false, 2000)
                compare(chat.viewNo, next.view, next.tag + " reconnect must adopt broker View")
                compare(chat.viewedChat, next.chatId, next.tag + " reconnect must adopt broker Chat")
                compare(panel.countText(next.label + " dòng số 1"), 1, next.tag + " reconnect must load new broker rows")
                compare(panel.countText("LOW dòng số 1"), next.label === "LOW" ? 1 : 0, next.tag + " must clear previous broker rows")
                compare(reviewBox.currentIndex, 0, next.tag + " reconnect must reset review mode")
            }
        }

        function test_failed_sign_out_shows_notice_and_allows_retry() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            verify(composer && panel)

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null, { Used: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Nháp cần xóa"

            // Broker fails LockProfile: replies State "failed" with bumped View and puts notice in panel.
            const lockNotice = "[Không khóa được lịch sử · Chưa đăng xuất xong · Bấm Đăng xuất lại.]"
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("failed", 2, "", { Used: 1 }) },
                { isError: false, value: pollViewReply("failed", 2, "", "1:0", [
                    { ID: 1, Conversation: 1, Role: "notice", Kind: "error", Text: lockNotice, Language: "" }
                ], { Used: 1 }) }
            ]
            verify(chat.enqueue("logout"))
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            compare(scene.sentRequests[0], "logout")
            compare(scene.sentRequests[1], "poll:2:0:0", "failed logout must poll the bumped View to load retry notice")
            compare(chat.phase, "failed")
            compare(chat.viewNo, 2)
            compare(AiDraft.viewNo, 2)
            compare(AiDraft.get("chat-a").text, "")
            compare(panel.countText("Không khóa được lịch sử"), 1, "failed logout notice must be visible in panel")

            // "Đăng xuất" remains enabled in settings menu and retries cleanly to closed.
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            verify(gear !== null)
            mouseClick(gear)
            const logoutItem = findByName(chat, "aiLogoutMenuItem", [], true)
            verify(logoutItem !== null)
            compare(logoutItem.enabled, true, "Đăng xuất must stay enabled after failed lock")
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: viewReply("closed", 3, "", { Used: 1 }) }]
            mouseClick(logoutItem)
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)
            compare(scene.sentRequests[0], "logout")
            compare(panel.countText("Không khóa được lịch sử"), 0)
        }

        function test_new_chat_while_opening_and_queued_carry() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            verify(composer !== null)

            // Part A1: View 8 opened while View 7 (Chat "") is opening -> View 7 gets sent.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 7, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Câu hỏi 7"
            let tok7 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok7 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 7, chat: "", token: tok7 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok7.length > 0, 2000)

            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 8, chat: "", live: "", token: tok7 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 8, chat: "", live: "", token: tok7 }) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 8, 2000)
            compare(composer.text, "", "View 8 must not load View 7's in-flight draft")
            composer.text = "Nháp 8"
            scene.queuedReplies = [{ isError: false, value: turnReply("streaming", { poll: true, view: 8, chat: "", live: "chat-7-id", token: tok7 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Nháp 8", "sent View 7 must not clear View 8's draft")
            compare(AiDraft.get("new").text, "Nháp 8")
            compare(AiDraft.get("new:7").text, "", "sent View 7 draft must be dropped")
            compare(AiDraft.get("chat-7-id").text, "", "sent View 7 draft must not move to chat-7-id")

            // Part A2: View 11 empty while View 10 opening -> View 10 refused restores unsent text.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 10, "") },
                { isError: false, value: pollViewReply("ready", 10, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 10, 2000)
            composer.text = "Câu hỏi 10"
            let tok10 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok10 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 10, chat: "", token: tok10 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok10.length > 0, 2000)
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 11, chat: "", live: "", token: tok10 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 11, chat: "", live: "", token: tok10 }) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 11, 2000)
            compare(composer.text, "")
            scene.queuedReplies = [{ isError: false, value: turnReply("refused-cancelled", { poll: true, view: 11, chat: "", token: tok10 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Câu hỏi 10", "refused View 10 must return unsent text to empty View 11")
            compare(AiDraft.get("new").text, "Câu hỏi 10")

            // Part A3: View 13 edited while View 12 opening -> View 12 refused preserves both drafts.
            composer.text = "Câu hỏi 12"
            let tok12 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok12 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 12, chat: "", token: tok12 }) }
            } }]
            chat.viewNo = 12
            AiDraft.viewNo = 12
            chat.submit()
            tryVerify(() => !chat.pending && tok12.length > 0, 2000)
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 13, chat: "", live: "", token: tok12 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 13, chat: "", live: "", token: tok12 }) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 13, 2000)
            composer.text = "Nháp 13"
            scene.queuedReplies = [{ isError: false, value: turnReply("refused-cancelled", { poll: true, view: 13, chat: "", token: tok12 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Câu hỏi 12\n\nNháp 13", "refused View 12 merges older text before View 13 draft")
            compare(AiDraft.get("new").text, "Câu hỏi 12\n\nNháp 13")
            compare(AiDraft.get("new:12").text, "", "new:<view> parking must not exist")
            // Next empty new chat shows the merged draft in "new".
            composer.text = ""
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 14, "") },
                { isError: false, value: pollViewReply("ready", 14, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 14, 2000)
            compare(composer.text, "")

            // Part B: chat-carry queued behind chat-open:chat-b carries chat-b's draft, not chat-a's.
            composer.text = ""
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 20, "chat-a", { Access: "ended" }) },
                { isError: false, value: pollViewReply("ready", 20, "chat-a", "0:0", null, { Access: "ended" }) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a", 2000)
            composer.text = "Nháp A"
            AiDraft.set("chat-b", "Nháp B", 2)
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 21, "chat-b", { Access: "ended" }) },
                { isError: false, value: viewReply("ready", 22, "", { Access: "open", Carried: true }) },
                { isError: false, value: pollViewReply("ready", 22, "", "0:0", null, { Access: "open" }) }
            ]
            verify(chat.openChat("chat-b"))
            verify(chat.newChat(true))
            scene.flushHeldReplies()
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length > 0, 2000)
            scene.flushHeldReplies()
            scene.holdReplies = false
            compare(composer.text, "Nháp B", "queued chat-carry must move prevChat (chat-b), not chat-a")
            compare(AiDraft.get("chat-a").text, "Nháp A", "chat-a draft must stay untouched")
            compare(AiDraft.get("chat-b").text, "", "chat-b draft must have moved to new")
            compare(AiDraft.get("new").text, "Nháp B")
        }

        function test_choose_recovery_and_ime_deferred_clear() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const cat = sampleCatalog()
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null, cat) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Part A: chooseModel, chooseEffort, chooseDefaultModel clear refusedReason after choose recovery.
            for (const pick of [
                { tag: "model", run: () => chat.chooseModel("gemini-4-helium", "Gemini 4 Helium", false) },
                { tag: "effort", run: () => chat.chooseEffort("high", "High", false) },
                { tag: "default", run: () => chat.chooseDefaultModel() }
            ]) {
                composer.text = "Câu " + pick.tag
                let tok = ""
                scene.queuedReplies = [{ fn: function(req) {
                    tok = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
                } }]
                chat.submit()
                tryVerify(() => !chat.pending && tok.length > 0, 2000)
                scene.queuedReplies = [{ isError: false, value: turnReply("refused-open", {
                    poll: true, view: 1, chat: "chat-a", state: "choose", token: tok,
                    extra: Object.assign({ ModelNotice: "missing" }, cat)
                }) }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                compare(chat.refusedReason, "open", pick.tag + " refusal must show open strip")
                waitForPolish(popupLayout)
                verify(findByName(chat, "aiStatusStrip", [], false) !== null)

                scene.queuedReplies = [
                    { isError: false, value: viewReply("connecting", 1, "chat-a", cat) },
                    { isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null, cat) }
                ]
                pick.run()
                tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
                waitForPolish(popupLayout)
                compare(chat.refusedReason, "", pick.tag + " recovery must clear refusedReason")
                compare(findByName(chat, "aiStatusStrip", [], false), null, pick.tag + " recovery must hide error strip")
            }

            // Part B: IME-deferred clear keeps AiDraft.sent until composition ends, and never scrolls twice.
            composer.text = "Gửi IME"
            let tokIme = ""
            scene.queuedReplies = [{ fn: function(req) {
                tokIme = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tokIme }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tokIme.length > 0, 2000)
            const rIme1 = AiDraft.applyReply({ View: 1, Chat: "chat-a", Live: "chat-a", Turn: { Token: tokIme, State: "sent" } }, "poll:1:0:0", false, true)
            chat.syncDraftState()
            compare(rIme1.shouldScroll, true)
            compare(rIme1.loadComposer, false)
            compare(composer.text, "Gửi IME", "composing draft must not be cleared mid-composition")
            verify(AiDraft.sent !== null, "AiDraft.sent must stay alive while clear is deferred for IME")
            compare(AiDraft.sent.deferredClear, true)
            const rIme1Repeat = AiDraft.applyReply({ View: 1, Chat: "chat-a", Live: "chat-a", Turn: { Token: tokIme, State: "sent" } }, "poll:1:0:0", false, true)
            compare(rIme1Repeat.shouldScroll, false, "repeated sent reply must not scroll twice")
            // Cancelled composition: text unchanged -> clears when composition ends.
            const rIme1End = AiDraft.applyFinishComposing()
            chat.syncDraftState()
            if (rIme1End.loadComposer)
                chat.loadDraft(rIme1End.composerKey, false)
            compare(composer.text, "", "cancelling composition must clear the deferred sent draft")
            compare(AiDraft.get("chat-a").text, "")
            compare(AiDraft.sent, null)

            // Committed composition: text edited -> keeps edit when composition ends.
            chat.phase = "ready"
            composer.text = "Gửi IME 2"
            let tokIme2 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tokIme2 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tokIme2 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tokIme2.length > 0, 2000)
            const rIme2 = AiDraft.applyReply({ View: 1, Chat: "chat-a", Live: "chat-a", Turn: { Token: tokIme2, State: "sent" } }, "poll:1:0:0", false, true)
            chat.syncDraftState()
            compare(rIme2.shouldScroll, true)
            composer.text = "Gửi IME 2 đã sửa"
            const rIme2End = AiDraft.applyFinishComposing()
            chat.syncDraftState()
            if (rIme2End.loadComposer)
                chat.loadDraft(rIme2End.composerKey, false)
            compare(composer.text, "Gửi IME 2 đã sửa", "committed edit must stay")
            compare(AiDraft.sent, null)
        }

        function test_view_change_and_read_only_close_transient_ui() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const cat = sampleCatalog()
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null, cat) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            const fileLoader = findByName(chat, "aiFileDialogLoader", [], true)
            const folderLoader = findByName(chat, "aiFolderDialogLoader", [], true)
            const modelMenu = findByName(chat, "aiModelMenu", [], true)
            const attachMenu = findByName(chat, "aiAttachMenu", [], true)
            const settingsMenu = findByName(chat, "aiSettingsMenu", [], true)
            verify(fileLoader && folderLoader && modelMenu && attachMenu && settingsMenu)

            // Part A1: fileDialogLoader, dragActive, dockNotice, modelMenu open while viewChanged arrives in ready.
            chat.openFileDialog()
            verify(fileLoader.active)
            chat.dragActive = true
            chat.showDockNotice(["Thông báo cũ"], false, "warn")
            modelMenu.open()
            verify(modelMenu.opened)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, "chat-b", "0:0", null, cat) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.viewedChat, "chat-b")
            compare(fileLoader.active, false, "viewChanged must close fileDialogLoader")
            compare(chat.dragActive, false, "viewChanged must clear dragActive")
            compare(chat.dockNoticeLines.length, 0, "viewChanged must clear dockNotice")
            compare(modelMenu.opened, false, "viewChanged must close modelMenu even when phase stays ready")

            // Part A2: folderDialogLoader, mentionAwaitsFolder, attachMenu open while viewChanged arrives in ready.
            chat.openFolderDialog(true)
            verify(folderLoader.active && chat.mentionAwaitsFolder)
            attachMenu.open()
            verify(attachMenu.opened)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 3, "chat-c", "0:0", null, cat) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.viewedChat, "chat-c")
            compare(folderLoader.active, false, "viewChanged must close folderDialogLoader")
            compare(chat.mentionAwaitsFolder, false, "viewChanged must clear mentionAwaitsFolder")
            compare(attachMenu.opened, false, "viewChanged must close attachMenu even when phase stays ready")

            // Part A3: settingsMenu open while viewChanged arrives in ready.
            settingsMenu.open()
            verify(settingsMenu.opened)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 4, "chat-d", "0:0", null, cat) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(settingsMenu.opened, false, "viewChanged must close settingsMenu")

            // Part B: Same-view transition to chatReadOnly closes menus, dialogs, dragActive; keeps settingsMenu.
            attachMenu.open()
            chat.dragActive = true
            chat.openFileDialog()
            verify(attachMenu.opened && chat.dragActive && fileLoader.active)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 4, "chat-d", "0:0", null, Object.assign({ Access: "failed" }, cat)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.chatReadOnly, true)
            compare(attachMenu.opened, false, "chatReadOnly must close attachMenu")
            compare(chat.dragActive, false, "chatReadOnly must clear dragActive")
            compare(fileLoader.active, false, "chatReadOnly must close fileDialogLoader")

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "chat-e", "0:0", null, Object.assign({ Access: "open" }, cat)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            settingsMenu.open()
            verify(settingsMenu.opened)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "chat-e", "0:0", null, Object.assign({ Access: "damaged" }, cat)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(settingsMenu.opened, true, "chatReadOnly must leave settingsMenu usable")
            settingsMenu.close()
        }

        function test_read_only_model_chip_is_disabled_with_model_name() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const cat = sampleCatalog()
            const modelChip = findByName(chat, "aiModelChip", [], false)
            verify(modelChip !== null)

            let view = 1
            for (const row of [
                { state: "ready", access: "ended", used: 1, name: "Gemini 4 Hydrogen · Medium" },
                { state: "ready", access: "damaged", used: 1, name: "Gemini 4 Hydrogen · Medium" },
                { state: "ready", access: "failed", used: 1, name: "Gemini 4 Hydrogen · Medium" },
                { state: "streaming", access: "ended", used: 1, name: "Gemini 4 Hydrogen · Medium", live: "chat-live" },
                { state: "choose", access: "ended", used: 1, name: "Chọn mô hình" }
            ]) {
                const extra = Object.assign({ Access: row.access, Used: row.used }, cat)
                if (row.live)
                    extra.Live = row.live
                scene.queuedReplies = [{ isError: false, value: pollViewReply(row.state, view++, "chat-ro", "0:0", null, extra) }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                waitForPolish(popupLayout)
                const tag = row.state + "/" + row.access
                compare(modelChip.enabled, false, tag + " modelChip must be disabled")
                compare(modelChip.Accessible.name, row.name, tag + " accessible name must say model only")
                compare(modelChip.Accessible.role, Accessible.Button, tag + " read-only modelChip role")
                verify(findByName(modelChip, "aiModelLock", [], false) !== null, tag + " lock icon must remain visible")
                chat.activateModelChip()
                compare(chat.dockNoticeLines.length, 0, tag + " clicking/activating must not queue empty notice")
            }

            // Open ready conversation stays interactive with ButtonMenu role.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", view, "chat-open", "0:0", null, Object.assign({ Access: "open" }, cat)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(modelChip.enabled, true)
            compare(modelChip.Accessible.role, Accessible.ButtonMenu)
        }

        function test_dock_notice_preempts_strip_and_popups_clear_strip() {
            const chat = loadDrawn({ theme: "light", w: 366, h: 350 })
            chat.transportEnabled = true
            const cat = sampleCatalog()
            scene.queuedReplies = [{
                isError: false,
                value: pollViewReply("streaming", 2, "chat-b", "0:0", null, Object.assign({
                    Live: "chat-a", Title: "Cuộc B", CanRecord: true
                }, cat))
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "waiting strip must show initially")

            // folderBottomOffset includes statusStrip so folderPopup and mentionPopup never cover Quay lại / Dừng.
            const composerRect = findByName(chat, "aiComposer", [], false)
            verify(composerRect !== null)
            verify(composerRect.folderBottomOffset >= strip.height, "folderBottomOffset must clear aiStatusStrip height")

            // Ruling NN: clicking locked model chip during waiting shows dockNotice in place of statusStrip (never both).
            chat.activateModelChip()
            waitForPolish(popupLayout)
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null, "dockNotice must preempt passive statusStrip")
            compare(findByName(chat, "aiStatusStrip", [], false), null, "statusStrip must hide while dockNotice shows")
            compare(composerRect.folderBottomOffset, notice.height + chat.theme.gap)

            // Clearing dockNotice brings statusStrip back.
            chat.clearDockNotice()
            waitForPolish(popupLayout)
            compare(findByName(chat, "aiDockNotice", [], false), null)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null, "statusStrip must return after dockNotice clears")

            // With shareNotice open, dockNotice is hidden and attachStrip must not double-count it.
            chat.showDockNotice(["Thông báo phụ."], false, "warn")
            chat.openShareNotice("consent", null)
            waitForPolish(popupLayout)
            const attachStrip = findByName(chat, "aiStrip", [], true)
            verify(attachStrip !== null)
            // Share notice hides both dockNotice and statusStrip.
            compare(findByName(chat, "aiDockNotice", [], false), null)
            compare(findByName(chat, "aiStatusStrip", [], false), null)
            compare(attachStrip.maxRows, 1)
            compare(attachStrip.roomTaken, false)
            chat.closeShareNotice(false)
            chat.clearDockNotice()
        }

        function test_draft_state_machine_data() {
            const setText = (text, cursor) => ({ op: "type", text: text, cursor: cursor })
            const send = (tok, text, chatId) => ({ op: "send", tok: tok, text: text, chat: chatId || "" })
            const abort = () => ({ op: "abort" })
            const reply = (r, req, first, composing, markSentText) => ({
                op: "reply", reply: r, req: req || "poll:1:0:0",
                first: Boolean(first), composing: Boolean(composing),
                expectSent: markSentText || ""
            })
            const finishIme = (markSentText) => ({ op: "finishIme", expectSent: markSentText || "" })
            const check = (spec) => ({ op: "check", spec: spec })

            return [
                {
                    tag: "new-send-id-same-view-unchanged",
                    steps: [
                        setText("T1", 2),
                        send("k1", "T1", ""),
                        check({ shownKey: "turn:k1", newText: "", draftAt: { "turn:k1": "T1" }, sent: true }),
                        reply({ View: 1, Chat: "", Turn: { Token: "k1", State: "opening" } }, "turn:k1", false),
                        check({ shownKey: "turn:k1", newText: "", draftAt: { "turn:k1": "T1" }, shouldScroll: false }),
                        reply({ View: 1, Chat: "c1", Live: "c1", Turn: { Token: "k1", State: "sent" } }, "poll:1:0:0", false, false, "T1"),
                        check({ shownKey: "c1", loadComposer: true, shouldScroll: true, draftAt: { c1: "", "turn:k1": "" }, sent: false }),
                        // Repeated sent reply must not scroll again or clear newly typed text.
                        setText("N2", 2),
                        reply({ View: 1, Chat: "c1", Live: "c1", Turn: { Token: "k1", State: "sent" } }, "poll:1:0:0", false),
                        check({ shownKey: "c1", loadComposer: false, shouldScroll: false, draftAt: { c1: "N2" } })
                    ]
                },
                {
                    tag: "new-send-id-same-view-edited-and-reloaded",
                    steps: [
                        reply({ View: 5, Chat: "" }, "poll:0:0", true),
                        setText("T1", 2),
                        send("k1", "T1", ""),
                        setText("E1", 2),
                        // Tab reload before ID: firstReply true, same View 5, still opening.
                        reply({ View: 5, Chat: "", Turn: { Token: "k1", State: "opening" } }, "poll:5:0:0", true),
                        check({ shownKey: "turn:k1", newText: "", draftAt: { "turn:k1": "E1" } }),
                        // Tab reload after ID assigned on same View 5 (Finding 1).
                        reply({ View: 5, Chat: "c5", Live: "c5", Turn: { Token: "k1", State: "sent" } }, "poll:5:0:0", true),
                        check({ shownKey: "c5", newText: "", draftAt: { c5: "E1", "turn:k1": "" }, shouldScroll: true, sent: false })
                    ]
                },
                {
                    tag: "new-send-abandon-refused-same-view-reloaded",
                    steps: [
                        reply({ View: 5, Chat: "" }, "poll:0:0", true),
                        setText("T1", 2),
                        send("k1", "T1", ""),
                        reply({ View: 5, Chat: "c5", Turn: { Token: "k1", State: "refused", Reason: "history" } }, "poll:5:0:0", true),
                        check({ shownKey: "c5", newText: "", draftAt: { c5: "T1", "turn:k1": "" }, refusal: "history", sent: false })
                    ]
                },
                {
                    tag: "stored-send-switch-sent-late-and-refused",
                    steps: [
                        reply({ View: 1, Chat: "cA" }, "poll:0:0", true),
                        setText("A1", 2),
                        send("kA", "A1", "cA"),
                        reply({ View: 1, Chat: "cA", Turn: { Token: "kA", State: "opening" } }, "turn:kA", false),
                        reply({ View: 2, Chat: "cB", Live: "cA", Turn: { Token: "kA", State: "opening" } }, "chat-open:cB", false),
                        setText("B1", 2),
                        reply({ View: 2, Chat: "cB", Live: "cA", Turn: { Token: "kA", State: "sent" } }, "poll:2:0:0", false, false, "A1"),
                        check({ shownKey: "cB", draftAt: { cA: "", cB: "B1" }, shouldScroll: false, sent: false }),
                        // Late opening reply for old token changes nothing.
                        reply({ View: 2, Chat: "cB", Live: "cA", Turn: { Token: "kA", State: "opening" } }, "poll:2:0:0", false),
                        check({ shownKey: "cB", draftAt: { cA: "", cB: "B1" }, loadComposer: false }),
                        // Switch back to A, send again, switch to B, refused must not leak strip.
                        reply({ View: 3, Chat: "cA" }, "chat-open:cA", false),
                        setText("A2", 2),
                        send("kA2", "A2", "cA"),
                        reply({ View: 4, Chat: "cB", Turn: { Token: "kA2", State: "opening" } }, "chat-open:cB", false),
                        reply({ View: 4, Chat: "cB", Turn: { Token: "kA2", State: "refused", Reason: "full" } }, "poll:4:0:0", false),
                        check({ shownKey: "cB", draftAt: { cA: "A2", cB: "B1" }, refusal: null, sent: false }),
                        // Late opening for kA2 does not resurrect sent.
                        reply({ View: 4, Chat: "cB", Turn: { Token: "kA2", State: "opening" } }, "poll:4:0:0", false),
                        check({ draftAt: { cA: "A2", cB: "B1" }, sent: false }),
                        // Back to A shows A2.
                        reply({ View: 5, Chat: "cA" }, "chat-open:cA", false),
                        check({ shownKey: "cA", draftAt: { cA: "A2" }, loadComposer: true })
                    ]
                },
                {
                    tag: "new-send-edited-switch-to-stored-then-sent-moves-to-live",
                    steps: [
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        setText("T1", 2),
                        send("k1", "T1", ""),
                        setText("E1", 2),
                        reply({ View: 2, Chat: "cB", Turn: { Token: "k1", State: "opening" } }, "chat-open:cB", false),
                        setText("B1", 2),
                        // Deferred 3: sent arrives while viewing cB; edited draft moves to s.Live (cLive).
                        reply({ View: 2, Chat: "cB", Live: "cLive", Turn: { Token: "k1", State: "sent" } }, "poll:2:0:0", false),
                        check({ shownKey: "cB", newText: "", draftAt: { cLive: "E1", cB: "B1", "turn:k1": "" }, shouldScroll: false, sent: false }),
                        reply({ View: 3, Chat: "cLive" }, "chat-open:cLive", false),
                        check({ shownKey: "cLive", draftAt: { cLive: "E1" }, loadComposer: true })
                    ]
                },
                {
                    tag: "new-send-open-second-new-type-then-sent-and-refused",
                    steps: [
                        reply({ View: 7, Chat: "" }, "poll:0:0", true),
                        setText("Q7", 2),
                        send("k7", "Q7", ""),
                        reply({ View: 8, Chat: "", Turn: { Token: "k7", State: "opening" } }, "chat-new", false),
                        check({ shownKey: "new", newText: "", draftAt: { "turn:k7": "Q7" }, loadComposer: true }),
                        setText("N8", 2),
                        reply({ View: 8, Chat: "", Live: "c7", Turn: { Token: "k7", State: "sent" } }, "poll:8:0:0", false, false, "Q7"),
                        check({ shownKey: "new", newText: "N8", draftAt: { c7: "", "turn:k7": "" }, loadComposer: false, sent: false }),
                        // Now Q9 from new, open new View 10, type N10, Q9 refused -> older first, blank line, newer second.
                        setText("Q9", 2),
                        send("k9", "Q9", ""),
                        reply({ View: 10, Chat: "", Turn: { Token: "k9", State: "opening" } }, "chat-new", false),
                        setText("N10", 3),
                        reply({ View: 10, Chat: "", Turn: { Token: "k9", State: "refused", Reason: "cancelled" } }, "poll:10:0:0", false),
                        check({ shownKey: "new", newText: "Q9\n\nN10", draftAt: { "turn:k9": "" }, loadComposer: true, refusal: null, sent: false })
                    ]
                },
                {
                    tag: "broker-restart-lower-equal-higher-view",
                    steps: [
                        // Lower View (5 -> 1)
                        reply({ View: 5, Chat: "" }, "poll:0:0", true),
                        setText("L5", 2),
                        send("kL", "L5", ""),
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        check({ shownKey: "new", newText: "L5", draftAt: { "turn:kL": "" }, loadComposer: true, sent: false }),
                        // Equal View (5 -> 5)
                        reply({ View: 5, Chat: "" }, "poll:5:0:0", false),
                        setText("E5", 2),
                        send("kE", "E5", ""),
                        reply({ View: 5, Chat: "" }, "poll:0:0", true),
                        check({ shownKey: "new", newText: "E5", draftAt: { "turn:kE": "" }, loadComposer: true, sent: false }),
                        // Higher View (5 -> 9) with newer text already in "new"
                        setText("O5", 2),
                        send("kO", "O5", ""),
                        reply({ View: 6, Chat: "", Turn: { Token: "kO", State: "opening" } }, "chat-new", false),
                        setText("N6", 2),
                        reply({ View: 9, Chat: "" }, "poll:0:0", true),
                        check({ shownKey: "new", newText: "O5\n\nN6", draftAt: { "turn:kO": "" }, loadComposer: true, sent: false }),
                        // Restart showing stored chat: older new draft still visible in "new".
                        setText("P9", 2),
                        send("kP", "P9", ""),
                        reply({ View: 2, Chat: "cX" }, "chat-open:cX", true),
                        check({ shownKey: "cX", newText: "P9", draftAt: { "turn:kP": "" }, sent: false }),
                        // Stored chat send + restart keeps stored chat draft.
                        setText("SX", 2),
                        send("kX", "SX", "cX"),
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        check({ shownKey: "new", newText: "P9", draftAt: { cX: "SX" }, sent: false })
                    ]
                },
                {
                    tag: "chat-carry-in-between-and-abort-and-sign-out",
                    steps: [
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        setText("Q1", 2),
                        send("k1", "Q1", ""),
                        // D-Bus refusal aborts turn back to "new".
                        abort(),
                        check({ shownKey: "new", newText: "Q1", draftAt: { "turn:k1": "" }, sent: false }),
                        // Re-send Q1, then open ended chat-a and carry its draft into "new" while k1 opens.
                        send("k1", "Q1", ""),
                        reply({ View: 2, Chat: "cA", Access: "ended", Turn: { Token: "k1", State: "opening" } }, "chat-open:cA", false),
                        setText("CA", 2),
                        reply({ View: 3, Chat: "", Carried: true, Turn: { Token: "k1", State: "opening" } }, "chat-carry", false),
                        check({ shownKey: "new", newText: "CA", draftAt: { cA: "", "turn:k1": "Q1" }, loadComposer: true }),
                        // k1 refused merges older Q1 before newer CA.
                        reply({ View: 3, Chat: "", Turn: { Token: "k1", State: "refused", Reason: "worker" } }, "poll:3:0:0", false),
                        check({ shownKey: "new", newText: "Q1\n\nCA", draftAt: { "turn:k1": "" }, loadComposer: true, sent: false }),
                        // Sign-out failed keeps bumped View and clears all drafts.
                        reply({ View: 4, Chat: "", State: "failed" }, "logout", false, false, "Q1\n\nCA"),
                        check({ shownKey: "new", newText: "", viewNo: 4, sent: false })
                    ]
                },
                {
                    tag: "chat-carry-after-stored-send-and-false-carry",
                    steps: [
                        reply({ View: 1, Chat: "cA" }, "poll:0:0", true),
                        setText("A1", 2),
                        send("kA", "A1", "cA"),
                        reply({ View: 2, Chat: "", Carried: true, Turn: { Token: "kA", State: "opening" } }, "chat-carry", false),
                        check({ shownKey: "new", newText: "A1", draftAt: { cA: "" }, sent: true }),
                        reply({ View: 2, Chat: "", Turn: { Token: "kA", State: "sent" } }, "poll:2:0:0", false, false, "A1"),
                        check({ shownKey: "new", newText: "", sent: false }),
                        // Carried: false keeps both drafts.
                        setText("NK", 2),
                        reply({ View: 3, Chat: "cE" }, "chat-open:cE", false),
                        setText("CE", 2),
                        reply({ View: 4, Chat: "", Carried: false }, "chat-carry", false),
                        check({ shownKey: "new", newText: "NK", draftAt: { cE: "CE" } })
                    ]
                },
                {
                    tag: "ime-composing-defers-clear-merge-and-switch",
                    steps: [
                        // 1. Sent unchanged while composing on new chat assigned c1.
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        setText("I1", 2),
                        send("kI1", "I1", ""),
                        reply({ View: 1, Chat: "c1", Live: "c1", Turn: { Token: "kI1", State: "sent" } }, "poll:1:0:0", false, true),
                        check({ loadComposer: false, shouldScroll: true, draftAt: { "turn:kI1": "I1" }, sent: true }),
                        // Repeated sent while composing must not scroll twice.
                        reply({ View: 1, Chat: "c1", Live: "c1", Turn: { Token: "kI1", State: "sent" } }, "poll:1:0:0", false, true),
                        check({ loadComposer: false, shouldScroll: false, sent: true }),
                        finishIme("I1"),
                        check({ shownKey: "c1", loadComposer: true, draftAt: { c1: "", "turn:kI1": "" }, sent: false }),
                        // 2. Sent edited while composing keeps edit in assigned chat.
                        reply({ View: 2, Chat: "" }, "chat-new", false),
                        setText("I2", 2),
                        send("kI2", "I2", ""),
                        reply({ View: 2, Chat: "c2", Live: "c2", Turn: { Token: "kI2", State: "sent" } }, "poll:2:0:0", false, true),
                        check({ loadComposer: false, sent: true }),
                        setText("I2x", 3),
                        finishIme(),
                        check({ shownKey: "c2", draftAt: { c2: "I2x", "turn:kI2": "" }, sent: false }),
                        // 3. Restart merge while composing on "new" does not clobber older text.
                        reply({ View: 3, Chat: "" }, "chat-new", false),
                        setText("I3", 2),
                        send("kI3", "I3", ""),
                        reply({ View: 4, Chat: "", Turn: { Token: "kI3", State: "opening" } }, "chat-new", false),
                        setText("C4", 2),
                        reply({ View: 1, Chat: "" }, "poll:0:0", true, true),
                        check({ loadComposer: false, composerKey: "new", draftAt: { "turn:kI3": "I3", "new": "C4" } }),
                        setText("C4x", 3),
                        finishIme(),
                        check({ shownKey: "new", newText: "I3\n\nC4x", draftAt: { "turn:kI3": "" }, loadComposer: true, sent: false })
                    ]
                },
                {
                    tag: "carry-leaves-a-text-on-its-way-when-new-holds-one",
                    steps: [
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        setText("N1", 2),
                        reply({ View: 2, Chat: "cA" }, "chat-open:cA", false),
                        setText("A1", 2),
                        send("kA", "A1", "cA"),
                        reply({ View: 3, Chat: "", Carried: true, Turn: { Token: "kA", State: "opening" } }, "chat-carry", false),
                        check({ shownKey: "new", newText: "N1", draftAt: { cA: "A1" }, sent: true }),
                        reply({ View: 3, Chat: "", Turn: { Token: "kA", State: "sent" } }, "poll:3:0:0", false, false, "A1"),
                        check({ shownKey: "new", newText: "N1", draftAt: { cA: "" }, sent: false })
                    ]
                },
                {
                    tag: "send-before-the-composition-ends-does-nothing",
                    steps: [
                        reply({ View: 1, Chat: "cA" }, "poll:0:0", true),
                        setText("A1", 2),
                        send("kA", "A1", "cA"),
                        reply({ View: 1, Chat: "cA", Live: "cA", Turn: { Token: "kA", State: "sent" } }, "poll:1:0:0", false, true),
                        send("kB", "A1", "cA"),
                        check({ draftAt: { cA: "A1" }, sent: true }),
                        finishIme("A1"),
                        check({ shownKey: "cA", draftAt: { cA: "" }, sent: false })
                    ]
                },
                {
                    tag: "late-token-after-new-turn-and-older-view-ignored",
                    steps: [
                        reply({ View: 5, Chat: "" }, "poll:0:0", true),
                        setText("T1", 2),
                        send("k1", "T1", ""),
                        reply({ View: 1, Chat: "" }, "poll:0:0", true),
                        check({ shownKey: "new", newText: "T1", sent: false }),
                        send("k2", "T1", ""),
                        // Older view ignored on same connected broker.
                        reply({ View: 0, Chat: "" }, "poll:1:0:0", false),
                        check({ ignored: true, sent: true }),
                        // Calls are answered in order: a reply still naming k1 proves k2 was not taken.
                        reply({ View: 1, Chat: "", Turn: { Token: "k1", State: "sent" } }, "turn:k2", false),
                        check({ shownKey: "new", newText: "T1", draftAt: { "turn:k2": "" }, sent: false }),
                        // A new send is confirmed and clears it.
                        send("k3", "T1", ""),
                        reply({ View: 1, Chat: "c2", Live: "c2", Turn: { Token: "k3", State: "sent" } }, "poll:1:0:0", false, false, "T1"),
                        check({ shownKey: "c2", draftAt: { c2: "", "turn:k3": "" }, sent: false })
                    ]
                }
            ]
        }

        function test_draft_state_machine(d) {
            verify(typeof AiDraft.emptyState === "function", "AiDraft.emptyState must exist")
            verify(typeof AiDraft.resolveDraftReply === "function", "AiDraft.resolveDraftReply must exist")
            verify(typeof AiDraft.beginTurn === "function", "AiDraft.beginTurn must exist")
            verify(typeof AiDraft.abortTurn === "function", "AiDraft.abortTurn must exist")
            verify(typeof AiDraft.finishComposing === "function", "AiDraft.finishComposing must exist")

            let st = AiDraft.emptyState()
            let lastRes = null
            // Track every non-replaced typed text atom as "draft" or "sent".
            const tracked = {}
            const countOccurrences = (drafts, atom) => {
                let count = 0
                const keys = Object.keys(drafts)
                for (let i = 0; i < keys.length; ++i) {
                    const parts = drafts[keys[i]].text.split("\n\n")
                    for (let j = 0; j < parts.length; ++j) {
                        if (parts[j] === atom)
                            count += 1
                    }
                }
                return count
            }
            let composingNow = false
            const assertInvariant = (label) => {
                const keys = Object.keys(st.drafts)
                if (!composingNow) {
                    compare(st.composerKey, st.shownKey, label + " composer and shown keys agree")
                    if (st.viewedChat)
                        compare(st.shownKey, st.viewedChat, label + " shown key is the viewed chat")
                }
                for (let i = 0; i < keys.length; ++i) {
                    verify(keys[i].indexOf("new:") !== 0, label + " forbidden key " + keys[i])
                    if (keys[i].indexOf("turn:") === 0)
                        verify(st.sent !== null && st.sent.key === keys[i], label + " orphaned " + keys[i])
                    verify(st.drafts[keys[i]].text.length > 0, label + " empty draft left at " + keys[i])
                }
                const atoms = Object.keys(tracked)
                for (let i = 0; i < atoms.length; ++i) {
                    const atom = atoms[i]
                    const want = tracked[atom] === "sent" ? 0 : 1
                    compare(countOccurrences(st.drafts, atom), want,
                            label + " invariant for " + atom + " (state=" + tracked[atom] + ")")
                }
            }

            for (let i = 0; i < d.steps.length; ++i) {
                const step = d.steps[i]
                const label = d.tag + "[" + i + ":" + step.op + "]"
                if (step.op === "type") {
                    const k = st.composerKey
                    const oldParts = st.drafts[k] ? st.drafts[k].text.split("\n\n") : []
                    for (let p = 0; p < oldParts.length; ++p)
                        delete tracked[oldParts[p]]
                    const nextDrafts = Object.assign(Object.create(null), st.drafts)
                    if (step.text.length === 0)
                        delete nextDrafts[k]
                    else
                        nextDrafts[k] = { text: step.text, cursor: step.cursor }
                    st = Object.assign({}, st, { drafts: nextDrafts })
                    if (step.text.length > 0) {
                        const newParts = step.text.split("\n\n")
                        for (let p = 0; p < newParts.length; ++p)
                            tracked[newParts[p]] = "draft"
                    }
                } else if (step.op === "send") {
                    const res = AiDraft.beginTurn(st, step.tok, step.text, step.chat)
                    st = res.state
                    lastRes = res
                } else if (step.op === "abort") {
                    const res = AiDraft.abortTurn(st)
                    st = res.state
                    lastRes = res
                } else if (step.op === "reply") {
                    const res = AiDraft.resolveDraftReply(st, step.reply, step.req, step.first, step.composing)
                    composingNow = step.composing
                    st = res.state
                    lastRes = res
                    if (step.expectSent) {
                        const parts = step.expectSent.split("\n\n")
                        for (let p = 0; p < parts.length; ++p)
                            tracked[parts[p]] = "sent"
                    }
                } else if (step.op === "finishIme") {
                    composingNow = false
                    const res = AiDraft.finishComposing(st)
                    st = res.state
                    lastRes = res
                    if (step.expectSent) {
                        const parts = step.expectSent.split("\n\n")
                        for (let p = 0; p < parts.length; ++p)
                            tracked[parts[p]] = "sent"
                    }
                } else if (step.op === "check") {
                    const sp = step.spec
                    if (sp.shownKey !== undefined)
                        compare(st.shownKey, sp.shownKey, label + " shownKey")
                    if (sp.composerKey !== undefined)
                        compare(st.composerKey, sp.composerKey, label + " composerKey")
                    if (sp.newText !== undefined)
                        compare(st.drafts["new"] ? st.drafts["new"].text : "", sp.newText, label + " drafts.new")
                    if (sp.viewNo !== undefined)
                        compare(st.viewNo, sp.viewNo, label + " viewNo")
                    if (sp.sent !== undefined)
                        compare(st.sent !== null, sp.sent, label + " sent")
                    if (sp.loadComposer !== undefined)
                        compare(lastRes.loadComposer, sp.loadComposer, label + " loadComposer")
                    if (sp.shouldScroll !== undefined)
                        compare(lastRes.shouldScroll, sp.shouldScroll, label + " shouldScroll")
                    if (sp.refusal !== undefined)
                        compare(lastRes.refusal, sp.refusal, label + " refusal")
                    if (sp.ignored !== undefined)
                        compare(lastRes.ignored, sp.ignored, label + " ignored")
                    if (sp.draftAt) {
                        const dk = Object.keys(sp.draftAt)
                        for (let j = 0; j < dk.length; ++j)
                            compare(st.drafts[dk[j]] ? st.drafts[dk[j]].text : "", sp.draftAt[dk[j]], label + " draftAt." + dk[j])
                    }
                }
                assertInvariant(label)
            }
        }

        function test_same_view_id_and_abandon_on_reload_or_reconnect() {
            // Finding 1 Part A: unloaded tab reload gets assigned ID on the same View 5.
            let chat = loadChat(false)
            chat.transportEnabled = true
            let composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Câu 5"
            let tok5 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok5 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 5, chat: "", token: tok5 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok5.length > 0, 2000)
            composer.text = "Soạn tiếp 5"
            loader.setSource("")
            wait(20)
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("streaming", { poll: true, view: 5, chat: "chat-5", live: "chat-5", token: tok5, used: 1 })
            }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-5", 2000)
            compare(composer.text, "Soạn tiếp 5", "reloaded same-View ID assignment must keep edited draft on chat-5")
            compare(AiDraft.get("chat-5").text, "Soạn tiếp 5")
            compare(AiDraft.get("new").text, "")

            // Finding 1 Part B: loaded tab reconnect() gets assigned ID on the same View 6.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 6, "") },
                { isError: false, value: pollViewReply("ready", 6, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 6, 2000)
            composer.text = "Câu 6"
            let tok6 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok6 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 6, chat: "", token: tok6 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok6.length > 0, 2000)
            composer.text = "Soạn tiếp 6"
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("streaming", { poll: true, view: 6, chat: "chat-6", live: "chat-6", token: tok6, used: 2 })
            }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-6", 2000)
            compare(composer.text, "Soạn tiếp 6", "reconnect same-View ID assignment must keep edited draft on chat-6")
            compare(AiDraft.get("chat-6").text, "Soạn tiếp 6")
            compare(AiDraft.get("new").text, "")

            // Finding 1 Part C: abandonTurn refusal assigns ID on same View 7 after reload.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 7, "") },
                { isError: false, value: pollViewReply("ready", 7, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 7, 2000)
            composer.text = "Câu bị bỏ"
            let tok7 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok7 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 7, chat: "", token: tok7 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok7.length > 0, 2000)
            loader.setSource("")
            wait(20)
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("refused-history", { poll: true, view: 7, chat: "chat-7", token: tok7 })
            }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-7", 2000)
            compare(composer.text, "Câu bị bỏ", "abandonTurn refusal on same View must keep draft visible on chat-7")
            compare(AiDraft.get("chat-7").text, "Câu bị bỏ")
            compare(AiDraft.get("new").text, "")
            compare(chat.refusedReason, "history", "abandonTurn refusal must show refusal strip")
            waitForPolish(popupLayout)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null)

            // Deferred 3: pre-switch edit of opening new turn moves to s.Live when sent arrives elsewhere.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 8, "") },
                { isError: false, value: pollViewReply("ready", 8, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 8, 2000)
            composer.text = "Câu 8"
            let tok8 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok8 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 8, chat: "", token: tok8 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok8.length > 0, 2000)
            composer.text = "Câu 8 sửa"
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 9, chat: "chat-b", live: "", token: tok8 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 9, chat: "chat-b", live: "", token: tok8 }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            composer.text = "Nháp B"
            scene.queuedReplies = [{
                isError: false,
                value: turnReply("streaming", { poll: true, view: 9, chat: "chat-b", live: "chat-8", token: tok8, used: 3 })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Nháp B")
            compare(AiDraft.get("chat-8").text, "Câu 8 sửa", "pre-switch edit must move to s.Live on sent")
            compare(AiDraft.get("new").text, "")
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 10, "chat-8") },
                { isError: false, value: pollViewReply("ready", 10, "chat-8", "0:0", null) }
            ]
            verify(chat.openChat("chat-8"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-8", 2000)
            compare(composer.text, "Câu 8 sửa")
        }

        function test_broker_restart_with_pending_new_turn_keeps_draft_visible() {
            // Finding 2 Part A: loaded tab, lost turn, restarted broker with lower/equal/higher View.
            for (const nextView of [1, 5, 9]) {
                AiDraft.clearAll()
                let chat = loadChat(false)
                chat.transportEnabled = true
                let composer = findComposer(chat, [])
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                composer.text = "Nháp mất " + nextView
                scene.sentRequests = []
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
                chat.submit()
                tryVerify(() => !chat.pending && chat.phase === "offline", 2000)
                scene.sentRequests = []
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", nextView, "", "0:0", null) }]
                chat.reconnect()
                tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
                compare(composer.text, "Nháp mất " + nextView, "restarted broker View " + nextView + " must show unconfirmed draft immediately")
                compare(AiDraft.get("new").text, "Nháp mất " + nextView)
                compare(AiDraft.get("new:5").text, "")
                compare(AiDraft.sent, null)
                compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0, "must never resend automatically")
                loader.setSource("")
                wait(10)
            }

            // Finding 2 Part B: unloaded tab reload, moved to second new chat and typed there -> both kept older first.
            AiDraft.clearAll()
            let chat = loadChat(false)
            chat.transportEnabled = true
            let composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Cũ 5"
            let tok5 = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok5 = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 5, chat: "", token: tok5 }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok5.length > 0, 2000)
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 6, chat: "", live: "", token: tok5 }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 6, chat: "", live: "", token: tok5 }) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 6, 2000)
            composer.text = "Mới 6"
            loader.setSource("")
            wait(20)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat = loadChat(true)
            composer = findComposer(chat, [])
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            compare(composer.text, "Cũ 5\n\nMới 6", "both drafts must be kept: older first, blank line, newer second")
            compare(AiDraft.get("new").text, "Cũ 5\n\nMới 6")
            compare(AiDraft.get("new:5").text, "")
            compare(AiDraft.sent, null)
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0)

            // Finding 2 Part C: lost turn then chat-open to stored chat keeps draft visible in "new" (not hidden in "new:5").
            AiDraft.clearAll()
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Nháp không tới"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
            chat.submit()
            tryVerify(() => !chat.pending && chat.phase === "offline", 2000)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-b", "0:0", null) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            compare(composer.text, "")
            compare(AiDraft.get("new").text, "Nháp không tới")
            compare(AiDraft.get("new:5").text, "")
            compare(AiDraft.sent, null)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "") },
                { isError: false, value: pollViewReply("ready", 2, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(composer.text, "Nháp không tới")
        }

        // Random orders of events against a small model of what the user typed and
        // what a reply has proven sent. The broker side follows history.go.
        function test_random_draft_events_data() {
            return [
                { tag: "send-any-time", seed: 1000, anytime: true, stale: false, ime: false, history: true },
                { tag: "queued-send", seed: 2000, anytime: false, stale: true, ime: false, history: true },
                { tag: "composing", seed: 3000, anytime: false, stale: false, ime: true, history: true },
                { tag: "everything", seed: 4000, anytime: true, stale: true, ime: true, history: true },
                { tag: "no-history", seed: 5000, anytime: true, stale: false, ime: true, history: false }
            ]
        }

        function test_random_draft_events(d) {
            for (let n = 0; n < 600; ++n) {
                const failure = playRandomSequence(d, d.seed + n)
                if (failure)
                    fail(failure)
            }
        }

        function playRandomSequence(d, seed) {
            let state = seed
            const rnd = (n) => {
                state = (state * 48271) % 2147483647
                return state % n
            }
            const pick = (list) => list[rnd(list.length)]
            const log = []
            let st = AiDraft.emptyState()
            let shown = "" // what the composer displays
            let composing = false
            let composeKey = ""
            let wish = null // what was on screen when Send was pressed while composing
            let word = "" // the word being composed
            let serial = 0
            const broker = { view: 1, chat: "", chats: { cA: true, cB: true }, turn: null, pending: null,
                             live: "", gone: false, interrupted: false, signedOut: false }
            const panel = { view: 0, chat: "", first: true }
            const atoms = {} // name -> { state: "live" | "sent" | "gone", homes: [] }
            const moved = {} // turn key -> where its text went
            let waiting = "" // a turn key whose text moves when the composition ends
            let turn = null // { token, chat, view, key, atoms, text }
            let last = null

            const textAt = (k) => st.drafts[k] ? st.drafts[k].text : ""
            const atomsIn = (text) => text.length ? text.split("\n\n") : []
            const screen = () => panel.chat
                || (turn && turn.chat === "" && turn.view === panel.view ? turn.key : "new")
            const load = (res) => {
                st = res.state
                if (res.loadComposer)
                    shown = textAt(st.composerKey)
            }
            const reply = (extra) => {
                const phase = broker.gone ? "failed" : broker.pending ? "connecting"
                    : broker.live ? "streaming" : broker.interrupted ? "interrupted" : "ready"
                // A broker without a history names no conversation and no turn.
                if (!d.history)
                    return Object.assign({ State: phase, Used: 0 }, extra || {})
                const r = { State: phase, View: broker.view, Access: broker.gone && broker.chat ? "ended" : "open" }
                if (broker.chat) r.Chat = broker.chat
                const live = broker.live || (broker.pending ? broker.pending.origin : "")
                if (live) r.Live = live
                if (broker.turn) r.Turn = Object.assign({}, broker.turn)
                return Object.assign(r, extra || {})
            }
            const nav = (r) => r.Chat ? "chat-open:" + r.Chat : "chat-new"
            const forget = () => {
                for (const name in atoms) atoms[name].state = "gone"
                turn = null
                wish = null
                composing = false
                shown = ""
            }
            // The model learns that the turn is over.
            const settle = (kind, r) => {
                if (composing)
                    waiting = turn.key
                if (turn.chat === "") {
                    const dest = (kind !== "unknown" && r.View === turn.view && r.Chat)
                        || (kind === "sent" && r.Live) || "new"
                    moved[turn.key] = dest
                    for (const name in atoms) {
                        if (atoms[name].homes.indexOf(turn.key) !== -1)
                            atoms[name].homes = [dest]
                    }
                }
                // An edited draft is a new text and stays.
                if (kind === "sent" && turn.draft === turn.text) {
                    for (let i = 0; i < turn.atoms.length; ++i) {
                        if (atoms[turn.atoms[i]].state === "live")
                            atoms[turn.atoms[i]].state = "sent"
                    }
                }
                turn = null
            }
            const deliver = (r, req) => {
                const ignored = !panel.first && r.View !== undefined && r.View < panel.view
                const before = JSON.stringify(st.drafts)
                log.push((panel.first ? "first " : "") + req + " " + JSON.stringify(r) + (composing ? " (composing)" : ""))
                const res = AiDraft.resolveDraftReply(st, r, req, panel.first, composing)
                if (ignored) {
                    if (!res.ignored || JSON.stringify(res.state.drafts) !== before)
                        return "a late reply changed something"
                    return ""
                }
                load(res)
                if (r.State === "closed") {
                    forget()
                    panel.view = 0
                    panel.chat = ""
                    panel.first = true
                    return ""
                }
                panel.first = false
                if (r.View !== undefined) {
                    panel.view = r.View
                    panel.chat = r.Chat || ""
                }
                last = { r: r, req: req }
                if (req === "logout") { // the lock failed: signed in, but everything is gone
                    forget()
                    return ""
                }
                if (turn) {
                    const mine = r.Turn && r.Turn.Token === turn.token
                    if (mine && (r.Turn.State === "sent" || r.Turn.State === "refused"))
                        settle(r.Turn.State, r)
                    else if (r.View === undefined && req.indexOf("turn:") === 0 && r.State === "streaming")
                        settle("sent", r)
                    else if (!mine)
                        settle("unknown", r)
                }
                return ""
            }
            const write = (text, key) => {
                if (turn && st.sent && key === st.sent.key)
                    turn.draft = text
                const old = atomsIn(shown)
                for (let i = 0; i < old.length; ++i)
                    atoms[old[i]].state = "gone"
                shown = text
                const parts = atomsIn(text)
                for (let i = 0; i < parts.length; ++i)
                    atoms[parts[i]] = { state: "live", homes: [moved[key] || key] }
                if (text.length)
                    st.drafts[st.composerKey] = { text: text, cursor: text.length }
                else
                    delete st.drafts[st.composerKey]
            }
            const newAtom = () => "s" + (++serial)
            const switchTo = (chat) => {
                broker.view += 1
                broker.chat = chat
                broker.interrupted = false
                return reply()
            }
            const randomChat = () => rnd(3) === 0 ? "" : pick(Object.keys(broker.chats))
            const startComposing = () => {
                log.push("composing")
                composing = true
                composeKey = st.composerKey
                word = newAtom()
            }
            const check = () => {
                const count = {}
                const where = {}
                for (const k in st.drafts) {
                    if (!st.drafts[k].text)
                        return "empty draft at " + k
                    if (k !== "new" && !broker.chats[k] && !(turn && turn.key === k)
                            && !(composing && (k === composeKey || k === waiting)))
                        return "draft under a key no conversation has: " + k
                    const parts = atomsIn(st.drafts[k].text)
                    for (let i = 0; i < parts.length; ++i) {
                        count[parts[i]] = (count[parts[i]] || 0) + 1
                        where[parts[i]] = k
                    }
                }
                for (const name in atoms) {
                    const a = atoms[name]
                    const c = count[name] || 0
                    if (a.state === "live") {
                        if (c !== 1)
                            return "unsent " + name + " is in " + c + " drafts"
                        if (!composing) {
                            if (a.homes.indexOf(where[name]) === -1)
                                return "unsent " + name + " is in " + where[name] + ", wanted " + a.homes
                            a.homes = [where[name]]
                        }
                    } else if (c !== 0 && !(composing && a.state === "sent")) {
                        return (a.state === "sent" ? "proven sent " : "removed ") + name + " is still in " + where[name]
                    }
                }
                if (shown !== textAt(st.composerKey))
                    return "composer shows " + JSON.stringify(shown) + " but " + st.composerKey + " holds " + JSON.stringify(textAt(st.composerKey))
                if (composing) {
                    // It may only follow its own text, unchanged, to where the turn's went.
                    if (st.composerKey !== composeKey && moved[composeKey] !== st.composerKey)
                        return "composer key moved while composing: " + st.composerKey
                    composeKey = st.composerKey
                    return ""
                }
                if (st.composerKey !== screen() || st.shownKey !== screen())
                    return "on screen " + screen() + ", composer key " + st.composerKey + ", shown key " + st.shownKey
                waiting = ""
                if (Boolean(st.sent) !== Boolean(turn))
                    return turn ? "the unsettled turn is forgotten" : "a settled turn still locks Send"
                return ""
            }
            // Press Send, or dispatch a turn that was queued for the conversation "chat".
            const send = (chat, text, again) => {
                const tok = again || "k" + (++serial)
                const before = JSON.stringify([st.drafts, st.sent])
                log.push("send " + tok + " chat=" + chat + " text=" + JSON.stringify(text))
                load(AiDraft.beginTurn(st, tok, text, chat))
                if (turn) {
                    if (JSON.stringify([st.drafts, st.sent]) !== before)
                        return "Send did something while a turn is unsettled"
                    return ""
                }
                if (!st.sent || st.sent.token !== tok)
                    return "the turn was not recorded"
                turn = { token: tok, chat: chat, view: panel.view, key: chat || "turn:" + tok,
                         atoms: atomsIn(text), text: text, draft: text }
                delete moved[turn.key]
                if (waiting === turn.key)
                    waiting = ""
                if (!chat) {
                    for (const name in atoms) {
                        if (atoms[name].state === "live" && atoms[name].homes.indexOf("new") !== -1)
                            atoms[name].homes = [turn.key]
                    }
                    if (composeKey === "new")
                        composeKey = turn.key
                }
                // What the user does before the call is answered.
                if (!composing && rnd(5) === 0) {
                    const typed = newAtom()
                    log.push("type " + typed)
                    write(typed, screen())
                }
                if (d.ime && !composing && rnd(4) === 0)
                    startComposing()
                const how = rnd(10)
                const accept = !broker.pending && !broker.live && !broker.gone && !broker.interrupted
                    && broker.chat === chat
                if (how === 0) {
                    log.push("  lost on the way out")
                    panel.first = true
                } else if (!accept || how === 1) {
                    log.push("  D-Bus org.example error")
                    load(AiDraft.abortTurn(st, composing))
                    settle("unknown", {})
                    // The share notice sends the same turn again after the consent.
                    if (!again && accept && rnd(2) === 0)
                        return check() || send(chat, text, tok)
                } else if (how === 2) {
                    broker.turn = { Token: tok, State: "refused", Reason: "history" }
                    return deliver(reply(), "turn:" + tok)
                } else {
                    broker.turn = { Token: tok, State: d.history ? "opening" : "sent" }
                    if (d.history)
                        broker.pending = { token: tok, origin: chat, view: broker.view }
                    else
                        broker.live = "answer"
                    if (how === 3) {
                        log.push("  reply lost or broken")
                        panel.first = true
                    } else {
                        return deliver(reply(), "turn:" + tok)
                    }
                }
                return ""
            }
            const refuse = (token, reason) => {
                broker.turn = { Token: token, State: "refused", Reason: reason }
                broker.pending = null
            }
            const endWorker = () => {
                if (broker.pending)
                    refuse(broker.pending.token, "worker")
                broker.live = ""
                broker.gone = true
                log.push("worker ended")
            }
            const progress = () => {
                const p = broker.pending
                if (!p) {
                    // The message could not be written after all.
                    if (broker.live && broker.turn && broker.turn.State === "sent" && rnd(6) === 0) {
                        refuse(broker.turn.Token, "worker")
                        endWorker()
                    }
                    broker.live = ""
                    return
                }
                broker.pending = null
                const viewing = broker.chat === p.origin && (p.origin !== "" || broker.view === p.view)
                const outcome = rnd(10)
                const sent = outcome < 6
                const recorded = sent || (outcome < 8 && !p.origin)
                let id = p.origin
                if (recorded && !id) {
                    id = "c" + (++serial)
                    broker.chats[id] = true
                    if (viewing) broker.chat = id
                }
                if (sent) {
                    broker.live = id
                    broker.turn = { Token: p.token, State: "sent" }
                } else {
                    const reason = pick(recorded ? ["history", "full", "cancelled", "worker"]
                        : ["history", "full", "cancelled", "open", "worker"])
                    refuse(p.token, reason)
                    broker.interrupted = reason === "open" && rnd(3) === 0
                }
                log.push("broker: " + JSON.stringify(broker.turn) + " chat=" + id)
            }
            const restart = () => {
                broker.view = pick([1, broker.view, broker.view + 2])
                broker.chat = d.history ? randomChat() : ""
                broker.pending = null
                broker.turn = null
                broker.live = ""
                broker.gone = false
                broker.interrupted = false
                broker.signedOut = false
                panel.first = true
                log.push("broker restart, view " + broker.view)
            }
            const endComposing = () => {
                composing = false
                load(AiDraft.finishComposing(st))
                const failure = check()
                const seen = wish
                wish = null
                if (failure || !seen)
                    return failure
                if (turn || panel.first || seen.view !== panel.view || seen.key !== st.composerKey
                        || seen.text !== shown)
                    return ""
                const refused = send(panel.chat, shown)
                // A share notice may have sent it twice by now, but never anything else.
                if (!refused && st.sent && (st.sent.text !== seen.text || (st.sent.chat || "new") !== seen.key))
                    return "sent what was not on screen at the press"
                return refused
            }

            let failure = deliver(reply(), "poll:0:0") || check()
            for (let step = 0; step < 12 && !failure; ++step) {
                const what = rnd(21)
                // Attachments can be sent with no text at all.
                const canSend = !panel.first && (shown.length > 0 || rnd(5) === 0) && (d.anytime || !turn)
                if (d.ime && composing && what < 6) {
                    const how = rnd(8)
                    if (how > 1) {
                        // The composed word, another one, or the word over a selection.
                        const added = how === 2 ? newAtom() : word
                        const text = how !== 3 && shown ? shown + "\n\n" + added : added
                        log.push("commit " + JSON.stringify(text))
                        write(text, composeKey)
                    } else {
                        log.push("composition cancelled")
                    }
                    failure = endComposing()
                } else if (d.ime && !composing && what < 3) {
                    startComposing()
                } else if (what < 6) {
                    if (composing) {
                        // Nothing else is typed while composing.
                    } else if (turn && !turn.carried && screen() === turn.key && turn.text && rnd(3) === 0) {
                        log.push("edit back " + JSON.stringify(turn.text))
                        write(turn.text, turn.key)
                    } else {
                        const text = rnd(6) === 0 ? "" : newAtom()
                        log.push("type " + JSON.stringify(text))
                        write(text, screen())
                    }
                } else if (what < 9) {
                    if (composing) {
                        // The button is off while a turn is unsettled.
                        if (!st.sent && !panel.first) {
                            log.push("Send clicked while composing")
                            wish = { view: panel.view, key: st.composerKey,
                                     text: shown ? shown + "\n\n" + word : word }
                        }
                    } else if (canSend) {
                        failure = send(panel.chat, shown)
                    }
                } else if (what === 9) {
                    if (d.stale && !turn && !composing && !panel.first && shown.length > 0 && !broker.signedOut) {
                        const chat = panel.chat
                        const text = shown
                        const r = switchTo(randomChat())
                        failure = deliver(r, nav(r)) || check() || send(chat, text)
                    }
                } else if (what < 12) {
                    if (d.history && !broker.signedOut) {
                        const r = switchTo(randomChat())
                        if (rnd(8) === 0) {
                            log.push("switch, reply broken")
                            panel.first = true
                        } else {
                            failure = deliver(r, nav(r))
                        }
                    }
                } else if (what === 12) {
                    const from = panel.chat
                    if (from && broker.chat === from && !broker.signedOut) {
                        const carried = rnd(4) !== 0
                        if (turn && turn.chat === from)
                            turn.carried = true
                        const r = switchTo("")
                        if (carried) r.Carried = true
                        failure = deliver(r, "chat-carry")
                        if (carried) {
                            for (const name in atoms) {
                                if (atoms[name].homes.indexOf(from) !== -1)
                                    atoms[name].homes = [from, "new"]
                            }
                        }
                    }
                } else if (what < 16) {
                    progress()
                    if (rnd(3) !== 0)
                        failure = deliver(reply(), "poll:" + panel.view + ":0:0")
                } else if (what === 16) {
                    // A late reply of an older View, or the last one once more.
                    if (d.history && !panel.first && panel.view > 1 && rnd(2) === 0)
                        failure = deliver({ State: "ready", View: panel.view - 1, Chat: "cA", Access: "open" }, "poll:0:0")
                    else if (last && !panel.first && last.req.indexOf("turn:") !== 0 && last.req !== "logout"
                             && (!turn || (last.r.Turn && last.r.Turn.Token === turn.token)))
                        failure = deliver(last.r, last.req)
                } else if (what === 17) {
                    log.push("tab reload")
                    wish = null
                    composing = false
                    const res = AiDraft.finishComposing(st)
                    st = res.state
                    shown = textAt(st.composerKey)
                    panel.first = true
                } else if (what === 18) {
                    restart()
                    failure = deliver(reply(), "poll:0:0")
                } else if (what === 19) {
                    endWorker()
                    if (rnd(2) === 0)
                        failure = deliver(reply(), "poll:" + panel.view + ":0:0")
                } else if (rnd(3) === 0) {
                    // Sign-out, with a lock that is written or not.
                    const locked = rnd(2) === 0
                    broker.view += 1
                    broker.chat = ""
                    if (broker.pending)
                        refuse(broker.pending.token, "cancelled")
                    broker.live = ""
                    broker.gone = true
                    broker.signedOut = true
                    if (locked) {
                        failure = deliver(reply({ State: "closed" }), "logout")
                        restart()
                    } else {
                        failure = deliver(reply({ State: "failed" }), "logout")
                    }
                } else {
                    failure = deliver(reply(), "poll:" + panel.view + ":0:0")
                }
                failure = failure || check()
            }
            return failure ? d.tag + " seed=" + seed + ": " + failure + "\n  " + log.join("\n  ") : ""
        }

        function test_a_reply_that_does_not_name_the_turn_releases_it_data() {
            return [
                { tag: "no-turn", turn: undefined },
                { tag: "another-turn", turn: { Token: "other", State: "sent" } }
            ]
        }

        function test_a_reply_that_does_not_name_the_turn_releases_it(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Chưa được nhận"
            const extra = d.turn ? { Turn: d.turn } : null
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 1, "chat-a", extra) }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Chưa được nhận")
            compare(AiDraft.sent, null)
            compare(sendBtn.enabled, true, "Send must not stay locked")
        }

        function test_broker_without_history_takes_or_refuses_a_turn_data() {
            return [
                { tag: "taken", reply: '{"State":"streaming","Model":"fixture","Used":1}', left: "" },
                { tag: "refused", reply: '{"State":"ready","Model":"fixture","Used":0}', left: "Gửi đi" }
            ]
        }

        function test_broker_without_history_takes_or_refuses_a_turn(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            chat.phase = "ready"
            composer.text = "Gửi đi"
            scene.queuedReplies = [{ isError: false, value: d.reply }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, d.left)
            compare(AiDraft.get("new").text, d.left)
            compare(AiDraft.sent, null)
        }

        function standInBroker(view, chatId, errors) {
            let turn = null
            const answer = { fn: function(req) {
                if (req.indexOf("turn:") === 0) {
                    if (errors.length)
                        return { isError: true, value: "", error: { name: errors.shift() } }
                    turn = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: view, chat: chatId, token: turn }) }
                }
                const extra = turn ? { Turn: { Token: turn, State: "opening" } } : null
                return { isError: false, value: req.indexOf("poll:") === 0
                    ? pollViewReply("ready", view, chatId, "0:0", null, extra)
                    : viewReply("ready", view, chatId, extra) }
            } }
            return Array(64).fill(answer)
        }

        function turnsSent() {
            return scene.sentRequests.filter(r => r.indexOf("turn:") === 0).map(r => JSON.parse(r.slice(5)).Text)
        }

        function composingChat(text, preedit) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = text
            composer.cursorPosition = text.length
            chat.preedit = preedit
            chat.composing = true
            waitForPolish(popupLayout)
            scene.sentRequests = []
            scene.queuedReplies = standInBroker(1, "chat-a", [])
            return chat
        }

        // What an input method does when it commits.
        function commit(chat, text) {
            findComposer(chat, []).text = text
            chat.preedit = ""
            chat.composing = false
        }

        function test_send_while_composing_goes_once_when_the_composition_ends_data() {
            return [
                { tag: "committed-text-and-word", text: "xin ", preedit: "chào", clicks: 1, want: "xin chào" },
                { tag: "only-a-composed-word", text: "", preedit: "chào", clicks: 1, want: "chào" },
                { tag: "two-clicks", text: "xin ", preedit: "chào", clicks: 2, want: "xin chào" },
                { tag: "word-in-the-middle", text: "xin  nhé", at: 4, preedit: "chào", clicks: 1, want: "xin chào nhé" }
            ]
        }

        function test_send_while_composing_goes_once_when_the_composition_ends(d) {
            const chat = composingChat(d.text, d.preedit)
            if (d.at !== undefined)
                findComposer(chat, []).cursorPosition = d.at
            const sendBtn = findByName(chat, "aiSend", [], false)
            compare(sendBtn.enabled, true, "Send must be enabled for a composed word")
            for (let i = 0; i < d.clicks; ++i)
                mouseClick(sendBtn)
            compare(turnsSent(), [], "nothing goes while composing")
            commit(chat, d.want)
            tryVerify(() => !chat.pending, 2000)
            compare(turnsSent(), [d.want])
            // The click is used up: a later composition sends nothing.
            const token = JSON.parse(scene.sentRequests.filter(r => r.indexOf("turn:") === 0)[0].slice(5)).Token
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null,
                                     { Turn: { Token: token, State: "sent" } }) }]
            chat.pollNow()
            tryVerify(() => !chat.pending && AiDraft.sent === null, 2000)
            chat.composing = true
            commit(chat, "câu sau")
            wait(50)
            compare(turnsSent(), [d.want])
        }

        function test_send_while_composing_is_forgotten_data() {
            return [
                { tag: "cancelled-with-nothing-left" },
                { tag: "types-on" },
                { tag: "stop" },
                { tag: "phase" },
                { tag: "access" },
                { tag: "view" },
                { tag: "another-chat" },
                { tag: "enter-only" }
            ]
        }

        function test_send_while_composing_is_forgotten(d) {
            const chat = composingChat("", "chào")
            const composer = findComposer(chat, [])
            if (d.tag === "enter-only") {
                composer.handleEnter({ modifiers: 0, accepted: true, isAutoRepeat: false }, true)
                commit(chat, "chào")
            } else {
                mouseClick(findByName(chat, "aiSend", [], false))
                if (d.tag === "types-on") {
                    chat.preedit = "chào b"
                } else if (d.tag === "stop") {
                    chat.requestStop()
                    tryVerify(() => !chat.pending, 2000)
                } else if (d.tag === "phase") {
                    chat.phase = "connecting"
                    chat.phase = "ready"
                } else if (d.tag === "access") {
                    chat.setChatAccess("failed")
                    chat.setChatAccess("open")
                } else if (d.tag === "view" || d.tag === "another-chat") {
                    // What the other chat holds must not go with that click.
                    AiDraft.set("chat-b", "nháp của b", 4)
                    scene.queuedReplies = [{ isError: false, value: d.tag === "view"
                        ? pollViewReply("ready", 2, "chat-a", "0:0", null)
                        : pollViewReply("ready", 1, "chat-b", "0:0", null) }]
                    chat.pollNow()
                    tryCompare(chat, "pending", false, 2000)
                }
                commit(chat, d.tag === "cancelled-with-nothing-left" ? ""
                             : d.tag === "types-on" ? "chào bạn" : "chào")
            }
            wait(50)
            compare(turnsSent(), [])
            // Nor does a later composition bring it back, even to the same screen.
            chat.composing = true
            commit(chat, d.tag === "another-chat" ? composer.text : "chào")
            wait(50)
            compare(turnsSent(), [])
            if (d.tag !== "cancelled-with-nothing-left" && d.tag !== "another-chat") {
                // Only that wish is forgotten.
                compare(composer.text.indexOf("chào"), 0)
                compare(AiDraft.sent, null)
            }
        }

        function fileItems(id) {
            return [{ ID: id, Kind: "image", Name: id + ".png", Bytes: 2048, Warn: "", Thumb: "" }]
        }

        // A reply that changes what is on screen.
        function showOnScreen(chat, view, chatId, extra, state) {
            const waiting = scene.queuedReplies
            scene.queuedReplies = [{ isError: false,
                value: pollViewReply(state || "ready", view, chatId, "0:0", null, extra) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = waiting
        }

        function test_a_composed_word_goes_only_with_the_screen_of_the_press_data() {
            return [
                { tag: "cancelled-with-text-left", text: "Đừng gửi ", preedit: "tệp này", commit: "Đừng gửi " },
                { tag: "one-letter-deleted", text: "Đừng gửi ", preedit: "t", commit: "Đừng gửi " },
                { tag: "word-dropped-with-a-file", text: "", preedit: "tệp này", commit: "", files: "a1" },
                { tag: "word-changed-on-commit", text: "xin ", preedit: "chao", commit: "xin chào" },
                { tag: "file-added", text: "xin ", preedit: "chào", commit: "xin chào", filesAfter: "a1" },
                { tag: "other-chat-with-a-draft", text: "xin ", preedit: "chào", commit: "xin chào",
                  before: true, draftB: "nháp của b" },
                { tag: "other-chat-with-files", text: "xin ", preedit: "chào", commit: "xin chào",
                  before: true, filesB: "b1" }
            ]
        }

        function test_a_composed_word_goes_only_with_the_screen_of_the_press(d) {
            const chat = composingChat(d.text, d.preedit)
            const composer = findComposer(chat, [])
            if (d.files)
                showOnScreen(chat, 1, "chat-a", { Items: fileItems(d.files) })
            // The other conversation arrives while the word is still being composed.
            if (d.before) {
                if (d.draftB)
                    AiDraft.set("chat-b", d.draftB, d.draftB.length)
                showOnScreen(chat, 1, "chat-b", d.filesB ? { Items: fileItems(d.filesB) } : null)
            }
            scene.sentRequests = []
            mouseClick(findByName(chat, "aiSend", [], false))
            if (d.filesAfter)
                showOnScreen(chat, 1, "chat-a", { Items: fileItems(d.filesAfter) })
            commit(chat, d.commit)
            wait(50)
            compare(turnsSent(), [])
            // And nothing typed is lost.
            compare(d.before ? AiDraft.get("chat-a").text : composer.text, d.commit)
            if (d.before)
                compare(composer.text, d.draftB || "")
        }

        function test_press_and_release_with_a_change_between_data() {
            return [
                { tag: "nothing-changed", sends: ["xin chào"] },
                { tag: "another-chat", to: "chat-b", draft: "nháp của b" },
                { tag: "another-chat-same-text", to: "chat-b", draft: "xin chào" },
                { tag: "another-view", view: 2 },
                { tag: "other-files", items: "a1" },
                { tag: "to-a-streaming-chat", to: "chat-b", draft: "nháp của b", state: "streaming" },
                { tag: "pressed-as-stop", was: "streaming" }
            ]
        }

        function test_press_and_release_with_a_change_between(d) {
            const chat = composingChat("xin chào", "")
            chat.composing = false
            const sendBtn = findByName(chat, "aiSend", [], false)
            if (d.was)
                showOnScreen(chat, 1, "chat-a", null, d.was)
            if (d.draft)
                AiDraft.set("chat-b", d.draft, d.draft.length)
            scene.sentRequests = []
            mousePress(sendBtn)
            showOnScreen(chat, d.view || 1, d.to || "chat-a",
                         d.items ? { Items: fileItems(d.items) } : null, d.state)
            mouseRelease(sendBtn)
            wait(50)
            compare(turnsSent(), d.sends || [])
            compare(scene.sentRequests.filter(r => r === chat.stopCommand), [], "nothing is stopped")
        }

        function test_leaving_forgets_a_waiting_click_data() {
            return [
                { tag: "tab-hidden" },
                { tag: "tab-hidden-and-shown-again" },
                { tag: "open-chat-refused" },
                { tag: "new-chat-refused" }
            ]
        }

        function test_leaving_forgets_a_waiting_click(d) {
            const chat = composingChat("xin ", "chào")
            mouseClick(findByName(chat, "aiSend", [], false))
            if (d.tag === "open-chat-refused" || d.tag === "new-chat-refused") {
                scene.queuedReplies.unshift({ isError: true, value: "",
                                              error: { name: "org.example.InvalidAction" } })
                verify(d.tag === "open-chat-refused" ? chat.openChat("chat-b") : chat.newChat(false))
                tryVerify(() => !chat.pending, 2000)
            } else {
                chat.visible = false
                if (d.tag === "tab-hidden-and-shown-again") {
                    chat.visible = true
                    tryVerify(() => !chat.pending, 2000)
                }
            }
            commit(chat, "xin chào")
            wait(50)
            compare(turnsSent(), [])
        }

        function test_send_takes_the_keyboard_only_by_tab() {
            const chat = composingChat("xin ", "chào")
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            composer.forceActiveFocus()
            mouseClick(sendBtn)
            compare(composer.activeFocus, true, "a click leaves the focus where it was")
            commit(chat, "xin chào")
            tryVerify(() => !chat.pending, 2000)
            compare(turnsSent(), ["xin chào"])
        }

        function test_send_by_keyboard_data() {
            return [
                { tag: "return", key: Qt.Key_Return },
                { tag: "enter", key: Qt.Key_Enter },
                { tag: "space", key: Qt.Key_Space }
            ]
        }

        function test_send_by_keyboard(d) {
            const chat = composingChat("xin chào", "")
            chat.composing = false
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(sendBtn.activeFocusOnTab)
            sendBtn.forceActiveFocus(Qt.TabFocusReason)
            compare(sendBtn.visualFocus, true)
            keyClick(d.key)
            tryVerify(() => !chat.pending, 2000)
            compare(turnsSent(), ["xin chào"])
        }

        function test_enqueue_reads_only_a_turn_request() {
            const chat = composingChat("xin chào", "")
            chat.turnUnsettled = true
            compare(chat.enqueue("send:xin chào"), false)
            compare(chat.enqueue("turn:{"), false)
        }

        function test_share_notice_while_composing_sends_once_after_consent_data() {
            return [
                { tag: "new-chat", chatId: "" },
                { tag: "stored-chat", chatId: "chat-a" }
            ]
        }

        function test_share_notice_while_composing_sends_once_after_consent(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, d.chatId, "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Xem tệp"
            scene.holdReplies = true
            scene.sentRequests = []
            scene.queuedReplies = standInBroker(1, d.chatId, ["org.example.ConsentRequired"])
            chat.submit()
            chat.composing = true
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => !chat.pending && chat.shareNoticeOpen, 2000)
            chat.acceptShareNotice()
            tryVerify(() => turnsSent().length > 1 && !chat.pending, 2000)
            wait(50)
            compare(turnsSent(), ["Xem tệp", "Xem tệp"], "refused once, then sent once after the consent")
            compare(scene.sentRequests.filter(r => r === "share-accept").length, 1)
        }

        function test_releasing_a_turn_keeps_selection_and_scroll() {
            let chat = loadChat(false)
            chat.transportEnabled = true
            let composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Một\nHai\nBa\nBốn\nNăm\nSáu\nBảy\nTám\nChín\nMười"
            scene.holdReplies = true
            chat.submit()
            loader.setSource("")
            wait(20)
            scene.holdReplies = false
            scene.heldCallbacks = []
            chat = loadChat(false)
            composer = findComposer(chat, [])
            composer.select(2, 6)
            let flick = composer.parent
            while (flick && flick.contentY === undefined)
                flick = flick.parent
            verify(flick !== null, "the composer scrolls")
            flick.contentY = 20
            chat.transportEnabled = true
            // The broker never had the turn.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.sent, null)
            compare(composer.selectionStart, 2)
            compare(composer.selectionEnd, 6)
            compare(flick.contentY, 20)
        }

        function test_next_reply_after_a_broken_one_settles_the_turn() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Chưa gửi"
            scene.queuedReplies = [{ isError: false, value: "not-json" }]
            chat.submit()
            tryVerify(() => !chat.pending && chat.phase === "failed", 2000)

            // The broker that answers next was restarted: it names no turn.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "chat-b") },
                { isError: false, value: pollViewReply("ready", 2, "chat-b", "0:0", null) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b", 2000)
            compare(AiDraft.get("new").text, "Chưa gửi", "the unsent text must be reachable in the new chat")
            compare(composer.text, "")
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "") },
                { isError: false, value: pollViewReply("ready", 3, "", "0:0", null) }
            ]
            verify(chat.newChat(false))
            tryVerify(() => !chat.pending && chat.viewNo === 3, 2000)
            compare(composer.text, "Chưa gửi")
            compare(AiDraft.sent, null)
        }

        function test_poll_after_a_broken_reply_reads_the_page_from_the_start() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "1:0", longBlocks("A", 1)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: "not-json" }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "failed", 2000)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "1:0", longBlocks("A", 1)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests[0], "poll:1:0:0", "the page is cleared, so it must be read from the start")
        }

        function test_send_is_locked_while_a_turn_is_unsettled() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Câu một"
            let tok = ""
            scene.queuedReplies = [
                { fn: function(req) {
                    tok = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: turnReply("opening", { view: 1, chat: "chat-a", token: tok }) }
                } },
                { fn: function(req) {
                    return { isError: false, value: turnReply("opening", { poll: true, view: 1, chat: "chat-a", token: tok }) }
                } }
            ]
            chat.submit()
            tryVerify(() => !chat.pending && scene.queuedReplies.length === 0, 2000)
            // Nothing has settled the turn, whatever the phase says.
            findByName(chat, "aiPollTimer", [], true).stop()
            chat.phase = "ready"
            scene.sentRequests = []
            compare(sendBtn.enabled, false, "Send must look locked")
            compare(sendBtn.Accessible.name, "Chưa thể gửi")
            chat.submit()
            chat.enqueue("turn:" + JSON.stringify({ Text: "Câu một", Items: [], Confirm: false, Token: "other", Chat: "chat-a" }))
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0), [])
            compare(composer.text, "Câu một")
            scene.queuedReplies = [{ isError: false, value: turnReply("refused-history", { poll: true, view: 1, chat: "chat-a", token: tok }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(sendBtn.enabled, true)
            compare(composer.text, "Câu một")
        }

        function test_switch_queued_before_send_keeps_each_draft() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const sendBtn = findByName(chat, "aiSend", [], false)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Draft New"
            AiDraft.set("chat-b", "Draft B", 7)

            scene.holdReplies = true
            scene.sentRequests = []
            // history.go refuses a turn whose Chat is not the viewed one.
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("ready", 1, "", "0:0", null) },
                { isError: false, value: viewReply("ready", 2, "chat-b") },
                { fn: function(req) {
                    if (req.indexOf("turn:") === 0)
                        return { isError: true, value: "", error: { name: "org.example.InvalidTurn" } }
                    return { isError: false, value: pollViewReply("ready", 2, "chat-b", "0:0", null) }
                } }
            ]
            chat.pollNow()
            verify(chat.openChat("chat-b"))
            const lockedWhileQueued = !sendBtn.enabled
            chat.submit()
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => !chat.pending && chat.queuedCount === 0 && chat.viewedChat === "chat-b", 2000)
            wait(100)
            compare(composer.text, "Draft B")
            compare(chat.currentDraftKey(), "chat-b")
            compare(AiDraft.get("chat-b").text, "Draft B")
            compare(AiDraft.get("new").text, "Draft New")
            compare(lockedWhileQueued, true, "Send must look locked while a switch is queued")
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0), [])
        }

        function test_composing_through_replies_keeps_the_committed_word() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 5, "", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Câu"
            let tok = ""
            scene.queuedReplies = [{ fn: function(req) {
                tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 5, chat: "", token: tok }) }
            } }]
            chat.submit()
            tryVerify(() => !chat.pending && tok.length > 0, 2000)

            chat.composing = true
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.viewNo === 1, 2000)
            compare(composer.text, "Câu", "a reply must not rewrite a composing composer")
            composer.text = "Câu thêm"
            chat.composing = false
            compare(composer.text, "Câu thêm", "the committed word must stay")
            compare(AiDraft.get("new").text, "Câu thêm")
            compare(AiDraft.sent, null)

            // "sent" arrives and the user switches away before the composition ends.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "chat-a") },
                { isError: false, value: pollViewReply("ready", 2, "chat-a", "0:0", null) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a", 2000)
            composer.text = "Hỏi A"
            let tokA = ""
            scene.queuedReplies = [{ fn: function(req) {
                tokA = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 2, chat: "chat-a", token: tokA }) }
            } }]
            chat.phase = "ready"
            chat.submit()
            tryVerify(() => !chat.pending && tokA.length > 0, 2000)
            chat.composing = true
            scene.queuedReplies = [{ isError: false, value: turnReply("done", { poll: true, view: 2, chat: "chat-a", token: tokA }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "chat-c") },
                { isError: false, value: pollViewReply("ready", 3, "chat-c", "0:0", null) }
            ]
            verify(chat.openChat("chat-c"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-c", 2000)
            chat.composing = false
            compare(chat.currentDraftKey(), "chat-c")
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "")
            compare(AiDraft.sent, null)
        }

        function hexId(n) {
            return ("00000000000000000000000000000000" + Number(n).toString(16)).slice(-32)
        }

        function historyRowObj(n, title, group, opts) {
            const o = opts || {}
            return {
                ID: hexId(n),
                Title: title,
                Model: o.model !== undefined ? o.model : "Hydrogen",
                Time: o.time !== undefined ? o.time : "14:32",
                Group: group,
                Pinned: Boolean(o.pinned),
                State: o.state !== undefined ? o.state : ""
            }
        }

        function historyListJson(rows, opts) {
            const o = opts || {}
            return JSON.stringify({
                Rows: rows,
                Next: o.next !== undefined ? o.next : "",
                Archived: o.archived !== undefined ? o.archived : 0,
                Total: o.total !== undefined ? o.total : rows.length,
                Rev: o.rev !== undefined ? o.rev : 0
            })
        }

        function findTimers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (node instanceof T.ScrollBar)
                return out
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

        function collectHistoryPage(chat) {
            return findByName(chat, "aiHistoryPage", [], true)
        }

        function collectHistoryLoader(chat) {
            return findByName(chat, "aiHistoryLoader", [], true)
        }

        function test_history_page_open_row_back_and_esc() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const transcriptPanel = findAgentPanel(chat, [])
            const idA = hexId(1)
            const idB = hexId(2)
            const rows = [
                historyRowObj(1, "Cuộc trò chuyện A", "today", { state: "current" }),
                historyRowObj(2, "Cuộc trò chuyện B", "today")
            ]

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "24:0", longBlocks("A", 24), { Title: "Cuộc trò chuyện A", Rev: 3 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            const transcript = findByName(transcriptPanel, "transcript", [], false)
            verify(transcript !== null)
            tryVerify(() => transcript.contentHeight > transcript.height, 1000)
            transcript.contentY = transcript.originY + 42
            const keptY = transcript.contentY
            composer.text = "Bản nháp giữ nguyên"
            composer.cursorPosition = 8

            // Opening "Lịch sử" creates the page under the same header and hides conversation.
            const histBtn = findByName(chat, "aiHeaderHistory", [], false)
            verify(histBtn !== null)
            verify(collectHistoryLoader(chat) !== null, "TrialChat must have aiHistoryLoader")
            compare(collectHistoryLoader(chat).active, false, "history page must not exist before opening")

            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 3 }) }]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryLoader(chat).active && collectHistoryPage(chat) !== null, 1000, "clicking Lịch sử must create AiHistory")
            const page = collectHistoryPage(chat)
            tryCompare(findByName(page, "aiHistorySearchInput", [], false), "activeFocus", true, 500)
            compare(composer.activeFocus, false, "composer must lose focus when history opens")
            compare(transcriptPanel.visible, false, "history page must replace conversation")
            compare(findByName(chat, "aiComposer", [], true).visible, false, "history page must hide composer")
            compare(page.rev, 3, "rev must be bound")
            compare(page.access, "open", "access must be bound")
            compare(page.phase, "ready", "phase must be bound")
            compare(page.viewedChat, idA, "viewedChat must be bound")
            compare(page.liveChat, "", "liveChat must be bound")
            tryVerify(() => page.rowCount === 2, 2000)

            // Back returns to the conversation at the same scroll position with its draft and destroys the page.
            const backBtn = findByName(chat, "aiHeaderBack", [], false)
            verify(backBtn !== null, "aiHeaderBack must be visible in history header")
            mouseClick(backBtn)
            tryVerify(() => !collectHistoryLoader(chat).active && collectHistoryLoader(chat).item === null, 1000, "Back must destroy AiHistory")
            tryCompare(histBtn, "activeFocus", true, 500)
            compare(transcriptPanel.visible, true)
            fuzzyCompare(transcript.contentY, keptY, 1, "Back must keep scroll position")
            compare(composer.text, "Bản nháp giữ nguyên")
            compare(composer.cursorPosition, 8)

            // Reopen and press Esc without manually focusing search: returns focus to Lịch sử and destroys page.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 3 }) }]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            tryCompare(findByName(collectHistoryPage(chat), "aiHistorySearchInput", [], false), "activeFocus", true, 500)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !collectHistoryLoader(chat).active && collectHistoryLoader(chat).item === null, 1000, "Esc must close and destroy AiHistory")
            tryCompare(histBtn, "activeFocus", true, 500)
            fuzzyCompare(transcript.contentY, keptY, 1)
            compare(composer.text, "Bản nháp giữ nguyên")

            // Clicking a row opens that conversation (chat-open:<id>), closes the page, and focuses the composer.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: historyListJson(rows, { rev: 3 }) },
                { isError: false, value: viewReply("ready", 2, idB, { Title: "Cuộc trò chuyện B", Rev: 3 }) },
                { isError: false, value: pollViewReply("ready", 2, idB, "1:0", longBlocks("B", 1), { Title: "Cuộc trò chuyện B", Rev: 3 }) }
            ]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const rowItems = []
            const gatherRows = (node, seen) => {
                if (!node || seen.indexOf(node) !== -1) return
                seen.push(node)
                if (node.objectName === "aiHistoryRow" && node.visible) rowItems.push(node)
                if (node.contentItem) gatherRows(node.contentItem, seen)
                for (let i = 0; node.data && i < node.data.length; ++i) gatherRows(node.data[i], seen)
                for (let i = 0; node.children && i < node.children.length; ++i) gatherRows(node.children[i], seen)
            }
            waitForPolish(popupLayout)
            gatherRows(collectHistoryPage(chat), [])
            rowItems.sort((a, b) => a.mapToItem(chat, 0, 0).y - b.mapToItem(chat, 0, 0).y)
            verify(rowItems.length >= 2, "must render both history rows")
            mouseClick(rowItems[1], 40, rowItems[1].height / 2)
            tryVerify(() => !collectHistoryLoader(chat).active && !chat.pending && chat.viewedChat === idB, 2000)
            verify(scene.sentRequests.indexOf("chat-open:" + idB) !== -1, "row click must send chat-open:<id>")
            tryCompare(composer, "activeFocus", true, 500)

            // Opening "Cuộc mới" from the empty history page sends chat-new, closes the page, and focuses the composer.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: historyListJson([], { rev: 3 }) },
                { isError: false, value: viewReply("ready", 3, "", { Rev: 3 }) },
                { isError: false, value: pollViewReply("ready", 3, "", "0:0", null, { Rev: 3 }) }
            ]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).shown.loaded, 2000)
            const newAction = findByName(collectHistoryPage(chat), "aiHistoryNewChatAction", [], false)
            verify(newAction !== null, "empty history must show Bắt đầu cuộc mới")
            mouseClick(newAction)
            tryVerify(() => !collectHistoryLoader(chat).active && !chat.pending && chat.viewedChat === "", 2000)
            verify(scene.sentRequests.indexOf("chat-new") !== -1, "Bắt đầu cuộc mới from history must send chat-new")
            tryCompare(composer, "activeFocus", true, 500)
        }

        function test_history_matches_drawing_data() {
            return drawnStates([
                "history", "history-older", "history-search", "no-results",
                "history-empty", "loading", "history-error", "history-menu",
                "archive", "archive-menu", "elsewhere"
            ])
        }

        function test_history_matches_drawing(d) {
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const chat = loadDrawn(d)
            const byName = name => findByName(chat, name, [], false)
            chat.transportEnabled = true
            let extra = Object.assign({ Title: "Lịch sử", Rev: 1 }, sampleCatalog())
            let replyState = "ready"
            if (d.of === "elsewhere") {
                replyState = "streaming"
                extra.Live = hexId(99)
                extra.Access = "open"
            }
            scene.queuedReplies = [{ isError: false, value: pollViewReply(replyState, 2, hexId(1), "0:0", null, extra) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            if (d.of === "elsewhere") {
                const pt = findTimers(chat, [], []).find(t => t.objectName === "aiPollTimer")
                if (pt)
                    pt.stop()
            }

            const sampleRows = [
                historyRowObj(2, "Lịch đi Đà Lạt cuối tuần", "pinned", { time: "20:48", pinned: true }),
                historyRowObj(1, "Lọc tên trùng trong Python", "today", { time: "14:32", state: "current" })
            ]
            if (d.of === "loading") {
                scene.holdReplies = true
                scene.queuedReplies = [{ isError: false, value: historyListJson(sampleRows, { rev: 1 }) }]
            } else if (d.of === "history-error") {
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.HistoryError" } }]
            } else if (d.of === "history-empty") {
                scene.queuedReplies = [{ isError: false, value: historyListJson([], { rev: 1 }) }]
            } else {
                scene.queuedReplies = [{ isError: false, value: historyListJson(sampleRows, { rev: 1, archived: 1 }) }]
            }

            const histBtn = byName("aiHeaderHistory")
            verify(histBtn !== null)
            mouseClick(histBtn)
            tryVerify(() => collectHistoryLoader(chat).active && collectHistoryPage(chat) !== null, 1000, "history page must open")
            const page = collectHistoryPage(chat)
            if (d.of !== "loading")
                tryVerify(() => !page.busy && (page.shown.loaded || page.hasError), 2000)

            const isArchive = d.of === "archive" || d.of === "archive-menu"
            if (isArchive) {
                scene.queuedReplies = [{ isError: false, value: historyListJson(sampleRows, { rev: 1, archived: 1 }) }]
                page.setArchived(true)
                tryVerify(() => !page.busy && page.shown.archived, 2000)
            }
            if (d.of === "history-menu") {
                const more = byName("aiHeaderMore")
                verify(more !== null, "aiHeaderMore must exist on main history page")
                mouseClick(more)
                tryCompare(page, "historyMenuOpen", true, 1000)
            }
            waitForPolish(popupLayout)
            wait(30)

            const found = []
            const check = (item, name) => {
                const diff = drawing.differences(item, state, name)
                if (diff)
                    found.push(diff)
            }
            check(byName("aiFrame"), "panel")
            check(byName("aiHeader"), "head")
            check(byName("aiHeaderBack"), "back")
            compare(byName("aiHeaderBack").Accessible.name, isArchive ? "Quay lại lịch sử" : "Quay lại")
            check(byName("aiHeaderBrand"), "title")
            check(byName("aiHeaderTitle"), "titleText")
            if (drawn.more) {
                const moreBtn = byName("aiHeaderMore")
                verify(moreBtn !== null, state + ": aiHeaderMore must be visible")
                compare(moreBtn.Accessible.name, "Tùy chọn lịch sử")
                check(moreBtn, "more")
            } else {
                compare(byName("aiHeaderMore"), null, state + ": aiHeaderMore must be hidden in archive")
            }
            if (d.of === "elsewhere") {
                verify(chat.waitingStripSpec !== undefined && chat.waitingStripSpec !== null, "waitingStripSpec must exist for elsewhere")
                const strip = createTemporaryObject(stripComponent, drawnPanel, {
                    x: drawn.strip.x,
                    y: drawn.strip.y,
                    width: drawn.strip.w,
                    theme: chat.theme,
                    kind: chat.waitingStripSpec.kind,
                    text: chat.waitingStripSpec.text,
                    actions: chat.waitingStripSpec.actions
                })
                verify(strip !== null)
                waitForPolish(strip)
                wait(20)
                check(strip, "strip")
                check(findByName(strip, "aiStripText", [], false), "stripText")
                const acts = []
                for (let i = 0; i < strip.children.length; ++i) {
                    const c = strip.children[i]
                    for (let j = 0; c.children && j < c.children.length; ++j)
                        if (c.children[j].objectName === "aiStripAction")
                            acts.push(c.children[j])
                }
                compare(acts.length, 2, "elsewhere strip must have Quay lại and Dừng")
                check(acts[0], "stripAction0")
                check(acts[1], "stripAction1")
                strip.destroy()
            }
            if (d.of === "history-menu")
                page.closeMenus()
            if (d.of === "loading") {
                scene.holdReplies = false
                scene.flushHeldReplies()
            }
            verify(found.length === 0, found.join("\n"))
        }

        function test_history_queue_is_slow_and_serial_lifecycle() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            // isSlow keeps mutating history requests; read-only list requests stay off the queue.
            for (const req of [
                'chat-rename:{"ID":"' + hexId(1) + '","Title":"A"}',
                'chat-pin:{"ID":"' + hexId(1) + '","On":true}',
                'chat-archive:{"IDs":["' + hexId(1) + '"],"On":true}',
                'chat-delete:{"IDs":["' + hexId(1) + '"]}',
                "chat-delete-all"
            ])
                verify(chat.isSlow(req), "isSlow must recognize " + req)
            verify(!chat.isSlow('history:{"Search":"","Archived":false,"Cursor":""}'),
                "isSlow must not include read-only history: list requests")

            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 1, hexId(1), "0:0", null, { Live: hexId(1), Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Opening history while a poll is in flight sends history: on its own slot, never queuing it.
            scene.holdReplies = true
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("streaming", 1, hexId(1), "0:0", null, { Live: hexId(1), Rev: 1 }) },
                { isError: false, value: historyListJson([historyRowObj(1, "A", "today")], { rev: 1 }) }
            ]
            chat.pollNow()
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && scene.sentRequests.some(r => r.indexOf("history:") === 0), 1000)
            compare(chat.requestQueue.filter(r => r.indexOf("history:") === 0).length, 0, "history: must never enter requestQueue")
            compare(chat.inFlightRequest.indexOf("poll:"), 0, "history: must not overwrite inFlightRequest")

            // Closing while history: is in flight drops the late reply cleanly.
            collectHistoryPage(chat).close()
            tryVerify(() => !collectHistoryLoader(chat).active, 1000)
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "streaming")

            // Logout closes history and drops any unanswered history: reply.
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: historyListJson([historyRowObj(1, "A", "today")], { rev: 1 }) },
                { isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 0 }) }
            ]
            chat.phase = "ready"
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && scene.sentRequests.some(r => r.indexOf("history:") === 0), 1000)
            verify(chat.enqueue("logout"))
            verify(scene.sentRequests.indexOf("logout") !== -1, "logout must send immediately while history: is in flight")
            compare(collectHistoryLoader(chat).active, false, "logout must close history page")
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)

            // Reconnect and poll so brokerConnected is true again.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, hexId(1), "0:0", null, { Rev: 2 }) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)

            // org.example.HistoryError turns into page error without disconnecting chat.
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.HistoryError" } }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).hasError, 2000)
            compare(chat.phase, "ready", "HistoryError must not disconnect conversation")

            // Non-org.example.* D-Bus error on history: is a page error only; it must not disconnect the tab.
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
            collectHistoryPage(chat).retry()
            tryVerify(() => !collectHistoryPage(chat).busy && collectHistoryPage(chat).hasError, 2000)
            compare(chat.phase, "ready", "failed list call must not mark tab offline")
        }

        function test_parse_reply_validates_history_list() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const goodRow = historyRowObj(1, "Tiêu đề", "today", { model: "Hydrogen", time: "09:05", pinned: true, state: "live" })
            const good = { Rows: [goodRow], Next: "cur-1", Archived: 2, Total: 5, Rev: 4 }
            verify(chat.parseReply(JSON.stringify(good), false, true) !== null, "valid history list reply must pass")
            compare(chat.parseReply(JSON.stringify(good), false), null, "poll/view parseReply must reject history list reply")
            verify(chat.parseReply(historyListJson([], { rev: 0 }), false, true) !== null, "empty valid history list must pass")
            verify(chat.parseReply(JSON.stringify({ Rows: [historyRowObj(2, "Cũ", "2026-11", { state: "current" })], Next: "", Archived: 0, Total: 1, Rev: 1 }), false, true) !== null)

            const mutations = [
                ["missing Rows", o => delete o.Rows],
                ["null Rows", o => { o.Rows = null }],
                ["non-array Rows", o => { o.Rows = {} }],
                ["51 Rows", o => { o.Rows = Array.from({ length: 51 }, (_, i) => historyRowObj(i + 1, "x", "today")) }],
                ["missing Next", o => delete o.Next],
                ["non-string Next", o => { o.Next = 1 }],
                ["NUL Next", o => { o.Next = "a\u0000b" }],
                ["too long Next", o => { o.Next = "x".repeat(129) }],
                ["missing Archived", o => delete o.Archived],
                ["negative Archived", o => { o.Archived = -1 }],
                ["float Archived", o => { o.Archived = 1.5 }],
                ["missing Total", o => delete o.Total],
                ["string Total", o => { o.Total = "5" }],
                ["missing Rev", o => delete o.Rev],
                ["negative Rev", o => { o.Rev = -1 }],
                ["null row", o => { o.Rows = [null] }],
                ["bad ID short", o => { o.Rows[0].ID = "chat-a" }],
                ["bad ID uppercase", o => { o.Rows[0].ID = hexId(10).toUpperCase() }],
                ["missing Title", o => delete o.Rows[0].Title],
                ["non-string Model", o => { o.Rows[0].Model = 42 }],
                ["bad Time hour", o => { o.Rows[0].Time = "25:00" }],
                ["bad Time format", o => { o.Rows[0].Time = "9:05" }],
                ["bad Group name", o => { o.Rows[0].Group = "old" }],
                ["bad Group month", o => { o.Rows[0].Group = "2026-13" }],
                ["non-bool Pinned", o => { o.Rows[0].Pinned = 1 }],
                ["bad State", o => { o.Rows[0].State = "running" }]
            ]
            for (const [label, mutate] of mutations) {
                const copy = JSON.parse(JSON.stringify(good))
                mutate(copy)
                compare(chat.parseReply(JSON.stringify(copy), false, true), null, "must reject: " + label)
            }

            // Over the bus, a malformed history reply turns into an error for the page without failing the chat.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ Rows: [{ ID: "bad" }], Next: "", Archived: 0, Total: 1, Rev: 1 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).hasError, 2000)
            compare(chat.phase, "ready", "malformed history reply must not call protocolError on chat")
            compare(collectHistoryPage(chat).hasError, true, "malformed history reply must become page error")
        }

        function test_history_works_in_failed_limit_ended_and_background_conversation() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const transcriptPanel = findAgentPanel(chat, [])
            const composer = findComposer(chat, [])
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Works in failed, limit, and ended (including while a failed poll is in flight).
            for (const st of [
                { tag: "failed", phase: "failed", used: 1, access: "open" },
                { tag: "limit", phase: "limit", used: 5, access: "open" },
                { tag: "ended", phase: "ready", used: 2, access: "ended" }
            ]) {
                chat.phase = st.phase
                chat.used = st.used
                chat.setChatAccess(st.access)
                scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
                mouseClick(findByName(chat, "aiHeaderHistory", [], false))
                tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1,
                    2000, "history must work in " + st.tag)
                if (st.tag === "failed") {
                    scene.sentRequests = []
                    scene.holdReplies = true
                    scene.queuedReplies = [
                        { isError: false, value: pollViewReply("failed", 1, idA, "0:0", null, { Rev: 1 }) },
                        { isError: false, value: historyListJson(rows, { rev: 1 }) }
                    ]
                    chat.pollNow()
                    collectHistoryPage(chat).retry()
                    scene.holdReplies = false
                    scene.flushHeldReplies()
                    tryVerify(() => !chat.pending && !collectHistoryPage(chat).busy, 2000)
                    verify(scene.sentRequests.indexOf('history:{"Search":"","Archived":false,"Cursor":""}') !== -1,
                        "history: must work while poll in failed phase is in flight")
                }
                mouseClick(findByName(chat, "aiHeaderBack", [], false))
                tryVerify(() => !collectHistoryLoader(chat).active, 1000)
            }

            // Conversation behind history goes on (streaming, draft, phase update) and shows right state on return.
            chat.phase = "ready"
            chat.used = 0
            chat.setChatAccess("open")
            const startBlock = [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi trực tiếp", Language: "" }]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 3, idA, "1:0", startBlock, { Live: idA, Rev: 2 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            composer.text = "Nháp đang soạn"
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 2 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).shown.loaded, 2000)
            const doneBlocks = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi trực tiếp", Language: "" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời xong khi ở lịch sử", Language: "", Status: "done" }
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 3, idA, "2:0", doneBlocks, { Rev: 3 }) }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            mouseClick(findByName(chat, "aiHeaderBack", [], false))
            tryVerify(() => !collectHistoryLoader(chat).active, 1000)
            compare(chat.phase, "ready")
            compare(composer.text, "Nháp đang soạn")
            compare(transcriptPanel.countText("Trả lời xong khi ở lịch sử"), 1, "background answer must appear after returning")

            // A share notice closes an open history page and keeps it closed while open.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 3 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).shown.loaded, 2000)
            chat.openShareNotice("consent", { Text: "x", Items: [], Confirm: false })
            tryVerify(() => !collectHistoryLoader(chat).active && chat.shareNoticeOpen, 1000, "share notice must close history page")
            chat.openHistory()
            compare(collectHistoryLoader(chat).active, false, "share notice must keep history page closed")
        }

        function test_one_menu_across_tab_and_history() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const cat = sampleCatalog()
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, Object.assign({ Rev: 1 }, cat)) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Conversation menu open -> opening history closes it.
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            mouseClick(gear)
            tryCompare(findByName(chat, "aiSettingsMenu", [], true), "opened", true, 1000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null, 1000)
            compare(findByName(chat, "aiSettingsMenu", [], true).opened, false, "opening history must close settingsMenu")

            const page = collectHistoryPage(chat)
            scene.queuedReplies = [{ isError: false, value: historyListJson([historyRowObj(1, "Row 1", "today")], { rev: 1 }) }]
            page.refresh()
            tryVerify(() => !chat.pending && page.rowCount === 1, 2000)

            // History menu opens, second click closes without reopening, Esc restores focus to more button.
            const more = findByName(chat, "aiHeaderMore", [], false)
            verify(more !== null)
            mouseClick(more)
            tryCompare(page, "historyMenuOpen", true, 1000)
            mouseClick(more)
            tryCompare(page, "historyMenuOpen", false, 1000)
            wait(40)
            compare(page.historyMenuOpen, false, "second click on more must not reopen historyMenu")

            more.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(page, "historyMenuOpen", true, 1000)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "historyMenuOpen", false, 1000)
            tryCompare(more, "activeFocus", true, 1000)

            // Opening a conversation menu via closeMenus closes historyMenu.
            mouseClick(more)
            tryCompare(page, "historyMenuOpen", true, 1000)
            chat.closeMenus(findByName(chat, "aiAttachMenu", [], true))
            tryCompare(page, "historyMenuOpen", false, 1000)
        }

        function test_history_100_open_close_leave_no_objects() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            let destroyed = 0
            for (let i = 0; i < 100; ++i) {
                scene.holdReplies = (i % 3 === 0)
                scene.queuedReplies = [{ isError: false, value: historyListJson([historyRowObj(1, "Item " + i, "today")], { rev: 1 }) }]
                chat.openHistory()
                verify(collectHistoryLoader(chat).active && collectHistoryLoader(chat).item !== null)
                const page = collectHistoryLoader(chat).item
                page.Component.destruction.connect(() => { destroyed += 1 })
                if (!scene.holdReplies) {
                    wait(0)
                    if (i % 5 === 0)
                        page.openHistoryMenu(findByName(chat, "aiHeaderMore", [], false))
                }
                chat.closeHistory(false)
                verify(!collectHistoryLoader(chat).active && collectHistoryLoader(chat).item === null)
                scene.holdReplies = false
                scene.flushHeldReplies()
            }
            gc()
            wait(20)
            compare(destroyed, 100, "all 100 AiHistory instances must be destroyed")
            compare(chat.queuedCount, 0, "no history request may remain queued")
            compare(findByName(chat, "aiDeferredHistoryTimer", [], true), null, "deferredHistoryTimer must be removed")
            const timers = findTimers(chat, [], [])
            for (let i = 0; i < timers.length; ++i)
                verify(!timers[i].running, "no timer may keep running: " + timers[i].objectName)
            // Destroying the tab on the tick after closeHistory(true) must not throw a null-context TypeError.
            scene.queuedReplies = [{ isError: false, value: historyListJson([historyRowObj(1, "Last", "today")], { rev: 1 }) }]
            chat.openHistory()
            chat.closeHistory(true)
            loader.setSource("")
            wait(20)
        }

        function test_history_hides_and_deactivates_dock_focus_ime_dialogs_and_recording() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1, CanRecord: true }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // 1. Focus moves from composer into search; typing and Enter change and send nothing.
            composer.text = "Giữ nguyên"
            composer.forceActiveFocus()
            tryCompare(composer, "activeFocus", true, 500)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            const page = collectHistoryPage(chat)
            const searchInput = findByName(page, "aiHistorySearchInput", [], false)
            verify(searchInput !== null)
            tryCompare(searchInput, "activeFocus", true, 500)
            compare(composer.activeFocus, false, "composer must not hold focus behind history")
            keyClick(Qt.Key_X)
            keyClick(Qt.Key_Return)
            wait(20)
            compare(composer.text, "Giữ nguyên", "typing with history open must not change draft")
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0, "Enter with history open must send nothing")

            // 2. focusComposer() while open leaves composer unfocused; typing/Enter send nothing.
            chat.focusComposer()
            compare(composer.activeFocus, false, "focusComposer must do nothing while history is open")
            chat.resumeMention()
            compare(composer.activeFocus, false, "resumeMention must not focus composer while history is open")
            chat.restoreFocusFromStrip()
            compare(composer.activeFocus, false, "restoreFocusFromStrip must not focus composer while history is open")
            keyClick(Qt.Key_Return)
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0)
            mouseClick(findByName(chat, "aiHeaderBack", [], false))
            tryVerify(() => !collectHistoryLoader(chat).active, 1000)

            // 3. Pending IME sendWanted is cleared on open and never fires behind history.
            chat.composing = true
            chat.sendWanted = chat.screenPicture()
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            compare(chat.sendWanted, "", "openHistory must clear pending sendWanted")
            chat.composing = false
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0, "ending IME behind history must not send turn")
            chat.closeHistory(false)
            tryVerify(() => !collectHistoryLoader(chat).active, 1000)

            // 4. Recording running while history opens sends rec-stop, keeps Esc for history, and never steals focus.
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 1, idA, { Rev: 1, CanRecord: true, Recording: { Seconds: 2, Level: 0.2 } }) }]
            chat.startRecording()
            tryVerify(() => chat.recording === true && !chat.pending, 2000)
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { fn: req => ({ isError: false, value: req.indexOf("history:") === 0
                    ? historyListJson(rows, { rev: 1 })
                    : viewReply("ready", 1, idA, { Rev: 1, CanRecord: true }) }) },
                { fn: req => ({ isError: false, value: req.indexOf("history:") === 0
                    ? historyListJson(rows, { rev: 1 })
                    : viewReply("ready", 1, idA, { Rev: 1, CanRecord: true }) }) }
            ]
            chat.openHistory()
            verify(scene.sentRequests.indexOf("rec-stop") !== -1, "opening history while recording must send rec-stop")
            compare(scene.sentRequests.indexOf("rec-cancel"), -1, "opening history must keep clip (rec-stop, not rec-cancel)")
            const pageRec = collectHistoryPage(chat)
            const searchRec = findByName(pageRec, "aiHistorySearchInput", [], false)
            tryCompare(searchRec, "activeFocus", true, 500)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !collectHistoryLoader(chat).active, 1000, "Esc while rec-stop is in flight must close history")
            compare(scene.sentRequests.indexOf("rec-cancel"), -1, "Esc shortcut must not hijack history page to send rec-cancel")
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => !chat.pending && !chat.recording, 2000)

            // 5. dragActive, dialogs, and mentionAwaitsFolder close on open; drops are rejected.
            chat.dragActive = true
            chat.mentionAwaitsFolder = true
            chat.openFileDialog()
            chat.openHistory()
            compare(chat.dragActive, false, "openHistory must clear dragActive")
            compare(chat.mentionAwaitsFolder, false, "openHistory must clear mentionAwaitsFolder")
            compare(findByName(chat, "aiFileDialogLoader", [], true).active, false, "openHistory must close file dialog")
            compare(findByName(chat, "aiFolderDialogLoader", [], true).active, false, "openHistory must close folder dialog")
            const dropEv = { hasUrls: true, urls: ["file:///tmp/a.txt"], accepted: true, accept: function() { this.accepted = true } }
            const dropArea = findByName(chat, "aiDropArea", [], true)
            dropArea.handleDragEnter(dropEv)
            compare(dropEv.accepted, false, "drag enter must be refused while history is open")
            compare(chat.dragActive, false)
            chat.closeHistory(false)
            tryVerify(() => !collectHistoryLoader(chat).active, 1000)
        }

        function test_history_dedicated_slot_unblocks_stop_turn_open_logout_and_double_reply() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const idB = hexId(2)
            const composer = findComposer(chat, [])
            const rows = [historyRowObj(1, "A", "today", { state: "current" }), historyRowObj(2, "B", "today")]

            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 1, idA, "0:0", null, { Live: idA, Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Hold history: unanswered and verify Stop works immediately.
            let heldHistoryDeliver = null
            let heldHistoryReply = null
            const baseBus = scene.fakeBus
            chat.sessionBus = ({
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        scene.sentRequests.push(req)
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(rows, { rev: 1 }) })
                        heldHistoryReply = r
                        heldHistoryDeliver = () => resolve(r)
                        return
                    }
                    baseBus.asyncCall(msg, resolve, reject)
                }
            })

            scene.sentRequests = []
            chat.openHistory()
            tryVerify(() => heldHistoryDeliver !== null, 1000, "history: must be dispatched")
            compare(chat.pending, false, "unanswered history: must not set pending")
            compare(chat.sendLocked, false, "unanswered history: must not lock send")
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 1, idA, { Rev: 1 }) }]
            verify(chat.requestStop() || scene.sentRequests.indexOf(chat.stopCommand) !== -1, "Stop must run while history: is unanswered")
            verify(scene.sentRequests.indexOf(chat.stopCommand) !== -1, "Stop must go out while history: is unanswered")
            tryCompare(chat, "pending", false, 2000)

            // A turn sends immediately while history: stays unanswered.
            composer.text = "Tin nhắn khi history treo"
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: viewReply("streaming", 1, idA, { Rev: 1, Live: idA }) }]
            // Close history briefly just so submit() is allowed by dockActive, keeping history call unanswered?
            // No: test direct enqueue/send path while history: stays unanswered on the wire via openChat first, then close and send turn.
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 2, idB, { Rev: 1 }) }]
            verify(chat.openChat(idB), "openChat must run while history: is unanswered")
            verify(scene.sentRequests.indexOf("chat-open:" + idB) !== -1, "chat-open: must go out while history: is unanswered")
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active, 2000)

            // Reopen with a new unanswered history: call, close page, then send turn via submit().
            heldHistoryDeliver = null
            scene.sentRequests = []
            chat.openHistory()
            tryVerify(() => heldHistoryDeliver !== null, 1000)
            chat.closeHistory(false)
            scene.queuedReplies = [{ isError: false, value: viewReply("streaming", 2, idB, { Rev: 1, Live: idB, Turn: { Token: "t1", State: "sent" } }) }]
            composer.text = "Gửi lượt"
            chat.submit()
            verify(scene.sentRequests.some(r => r.indexOf("turn:") === 0), "turn: must go out while history: stays unanswered")
            heldHistoryDeliver()
            tryCompare(chat, "pending", false, 2000)

            // Logout while history: stays unanswered closes page and drops late reply.
            heldHistoryDeliver = null
            chat.phase = "ready"
            scene.sentRequests = []
            chat.openHistory()
            tryVerify(() => heldHistoryDeliver !== null, 1000)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 0 }) }]
            verify(chat.enqueue("logout"))
            verify(scene.sentRequests.indexOf("logout") !== -1)
            compare(collectHistoryLoader(chat).active, false)
            heldHistoryDeliver()
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)

            // Double-answered history: call drops the second reply (even an error) without going offline.
            let cbResolve = null
            let cbReject = null
            let replyObj1 = null
            let replyObj2 = null
            chat.sessionBus = ({
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        scene.sentRequests.push(req)
                        replyObj1 = replyObj.createObject(scene, { isError: false, value: historyListJson(rows, { rev: 2 }) })
                        replyObj2 = replyObj.createObject(scene, { isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } })
                        cbResolve = resolve
                        cbReject = reject
                        return
                    }
                    baseBus.asyncCall(msg, resolve, reject)
                }
            })
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 3, idA, "0:0", null, { Rev: 2 }) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            chat.openHistory()
            tryVerify(() => cbResolve !== null, 1000)
            cbResolve(replyObj1)
            compare(collectHistoryPage(chat).rowCount, 2)
            cbReject(replyObj2)
            compare(chat.phase, "ready", "second reply error on history: must be ignored")
            compare(collectHistoryPage(chat).hasError, false, "second reply error must not flip page to error")
            chat.sessionBus = baseBus
        }

        function test_history_polling_continues_in_failed_and_after_action() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const idB = hexId(2)
            const rows = [historyRowObj(1, "A", "today"), historyRowObj(2, "B", "today")]

            // Part A: failed + morePending keeps polling while history: is held in flight.
            const baseBus = scene.fakeBus
            let releaseHistory = null
            chat.sessionBus = ({
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        scene.sentRequests.push(req)
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(rows, { rev: 1 }) })
                        releaseHistory = () => resolve(r)
                        return
                    }
                    baseBus.asyncCall(msg, resolve, reject)
                }
            })
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("failed", 1, idA, "1:0", longBlocks("A", 1), { More: true, Rev: 1 }) }
            ]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "failed" && chat.morePending, 2000)
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("failed", 1, idA, "2:0", longBlocks("A", 2), { More: false, Rev: 1 }) }
            ]
            chat.openHistory()
            tryVerify(() => releaseHistory !== null, 1000)
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("poll:") === 0), 1000,
                "pollTimer in failed+morePending must fire while history: is in flight")
            tryCompare(chat, "morePending", false, 1000)
            releaseHistory()

            // Part B: post-action poll after chat-open: fires while history: is in flight.
            chat.closeHistory(false)
            releaseHistory = null
            chat.phase = "ready"
            scene.sentRequests = []
            chat.openHistory()
            tryVerify(() => releaseHistory !== null, 1000)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, idB, { Rev: 1 }) },
                { isError: false, value: pollViewReply("ready", 2, idB, "1:0", longBlocks("B", 1), { Rev: 1 }) }
            ]
            verify(chat.openChat(idB))
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("poll:") === 0), 1000,
                "post-action poll after chat-open: must fire while history: is in flight")
            releaseHistory()
            chat.sessionBus = baseBus
        }

        function test_history_open_waits_for_broker_refusal_same_row_and_second_click() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const transcriptPanel = findAgentPanel(chat, [])
            const idA = hexId(1)
            const idB = hexId(2)
            const rows = [
                historyRowObj(1, "Cuộc A", "today", { state: "current" }),
                historyRowObj(2, "Cuộc B", "today")
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // Hold chat-open:idB -> page stays open; second click (other row / same row / newChat) does nothing.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: true, value: "", error: { name: "org.example.InvalidAction" } },
                { isError: false, value: historyListJson([rows[0]], { rev: 2 }) }
            ]
            page.open(idB)
            compare(collectHistoryLoader(chat).active, true, "history page must stay open until broker switches view")
            page.open(idA)
            page.open(idB)
            page.newChatRequested()
            compare(scene.sentRequests.filter(r => r.indexOf("chat-open:") === 0 || r === "chat-new").length, 1,
                "second click while opening is in flight must do nothing")
            // Broker refuses opening -> page stays open and refreshes list.
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("history:") === 0) && page.rowCount === 1, 2000,
                "refused chat-open: must keep page open and refresh list")
            compare(collectHistoryLoader(chat).active, true, "refused chat-open: must keep page open")

            // Clicking the already-shown row closes at once with no chat-open: and focuses composer (editable).
            scene.sentRequests = []
            page.open(idA)
            compare(collectHistoryLoader(chat).active, false, "choosing already-shown chat must close immediately")
            compare(scene.sentRequests.filter(r => r.indexOf("chat-open:") === 0).length, 0)
            tryCompare(composer, "activeFocus", true, 500)

            // Queue full -> enqueue refuses -> page stays open.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 2 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page2 = collectHistoryPage(chat)
            chat.setQueue(["a", "b", "c", "d", "e", "f", "g", "h"])
            page2.open(idB)
            compare(collectHistoryLoader(chat).active, true, "refused enqueue must keep history page open")
            chat.clearQueue()

            // Opening a read-only conversation closes page on view change and focuses transcriptFocus with its ring.
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, idB, { Access: "ended", Rev: 2 }) },
                { isError: false, value: pollViewReply("ready", 2, idB, "0:0", null, { Access: "ended", Rev: 2 }) }
            ]
            page2.open(idB)
            tryVerify(() => !collectHistoryLoader(chat).active && chat.viewedChat === idB, 2000)
            const transcriptFocus = findByName(transcriptPanel, "transcriptFocus", [], false)
            const transcriptOutline = findByName(transcriptPanel, "transcriptFocusOutline", [], true)
            verify(transcriptFocus !== null && transcriptOutline !== null)
            tryCompare(transcriptFocus, "activeFocus", true, 500)
            compare(transcriptOutline.visible, true, "read-only transcript focus ring must be visible")
            compare(composer.activeFocus, false, "read-only chat must not focus composer")
            // Tab advances from transcriptFocus to the strip action or dock, never backwards to aiHeaderHistory.
            keyClick(Qt.Key_Tab)
            const histBtn = findByName(chat, "aiHeaderHistory", [], false)
            verify(histBtn !== null)
            compare(histBtn.activeFocus, false, "Tab from read-only transcript must not jump back to Lịch sử")
            const win = chat.Window.window
            verify(win && win.activeFocusItem !== null && win.activeFocusItem.visible)
            compare(win.activeFocusItem.objectName, "aiStripAction", "Tab from ended chat transcript must reach strip action")

            // Clicking already-shown read-only row closes at once and focuses transcriptFocus with its ring.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 2 }) }]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            collectHistoryPage(chat).open(idB)
            compare(collectHistoryLoader(chat).active, false)
            tryCompare(transcriptFocus, "activeFocus", true, 500)
            compare(transcriptOutline.visible, true, "already-shown read-only chat must show transcript focus ring")

            // Damaged read-only chat has no strip action, so Tab advances from transcriptFocus to the dock.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 2 }) }]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, idA, { Access: "damaged", Rev: 2 }) },
                { isError: false, value: pollViewReply("ready", 3, idA, "0:0", null, { Access: "damaged", Rev: 2 }) }
            ]
            collectHistoryPage(chat).open(idA)
            tryVerify(() => !collectHistoryLoader(chat).active && chat.viewedChat === idA, 2000)
            tryCompare(transcriptFocus, "activeFocus", true, 500)
            compare(transcriptOutline.visible, true, "damaged read-only chat must show transcript focus ring")
            keyClick(Qt.Key_Tab)
            compare(histBtn.activeFocus, false, "Tab from damaged chat transcript must not jump back to Lịch sử")
            compare(composer.activeFocus, true, "Tab from damaged chat transcript must advance to the dock")
        }

        function test_history_disconnect_reconnect_offline_and_hidden_lifecycle() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 3 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // disconnected() with chatRev > 0 and history: in flight closes page without retry.
            scene.holdReplies = true
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 3 }) }]
            chat.openHistory()
            tryVerify(() => scene.sentRequests.filter(r => r.indexOf("history:") === 0).length === 1, 1000)
            chat.disconnected()
            compare(collectHistoryLoader(chat).active, false, "disconnected must close history page")
            scene.holdReplies = false
            scene.flushHeldReplies()
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("history:") === 0).length, 1,
                "disconnected with chatRev > 0 must not trigger a retry history: request")

            // reconnect() from empty chat (viewNo === 1, viewedChat === "") closes history page.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null, { Rev: 1 }) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.phase === "ready" && chat.viewNo === 1 && chat.viewedChat === "", 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            verify(collectHistoryLoader(chat).active)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null, { Rev: 1 }) }]
            chat.reconnect()
            compare(collectHistoryLoader(chat).active, false, "reconnect from empty chat must close history page")
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)

            // phase === "offline" closes open history page.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            verify(collectHistoryLoader(chat).active)
            chat.phase = "offline"
            compare(collectHistoryLoader(chat).active, false, "offline phase must close history page")

            // No list request while tab is hidden or broker is not connected.
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            scene.sentRequests = []
            host.visible = false
            tryCompare(chat, "isShown", false, 500)
            collectHistoryPage(chat).refresh()
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("history:") === 0).length, 0, "no history: while hidden")
            host.visible = true
            tryCompare(chat, "isShown", true, 500)
            scene.sentRequests = []
            chat.brokerConnected = false
            compare(collectHistoryLoader(chat).active, false, "brokerConnected=false must close history page")
            compare(collectHistoryPage(chat), null)
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("history:") === 0).length, 0, "no history: while broker disconnected")
        }

        function test_history_protocol_error_closes_and_recovers() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            const baseBus = scene.fakeBus
            let heldDeliver = null
            chat.sessionBus = ({
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        scene.sentRequests.push(req)
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(rows, { rev: 1 }) })
                        heldDeliver = () => resolve(r)
                        return
                    }
                    baseBus.asyncCall(msg, resolve, reject)
                }
            })

            scene.sentRequests = []
            chat.openHistory()
            tryVerify(() => heldDeliver !== null, 1000)
            chat.protocolError()
            compare(collectHistoryLoader(chat).active, false, "protocolError must close history page")
            compare(chat.note, chat.protocolErrorNote, "protocolErrorNote must be visible after closing history")
            heldDeliver()
            wait(20)
            compare(collectHistoryLoader(chat).active, false)

            // Setting protocolErrorNote directly also closes history via historyAllowed.
            chat.sessionBus = baseBus
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, idA, "0:0", null, { Rev: 1 }) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.brokerConnected && chat.note === "", 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            chat.note = chat.protocolErrorNote
            compare(collectHistoryLoader(chat).active, false, "protocolErrorNote must close history page")

            // Recovery lets the next list request work cleanly.
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 3, idA, "0:0", null, { Rev: 1 }) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.brokerConnected && chat.note === "", 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && !collectHistoryPage(chat).busy && collectHistoryPage(chat).rowCount === 1, 2000)
        }

        function test_history_header_buttons_and_archive_focus() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const header = findByName(chat, "aiHeader", [], true)
            const backBtn = findByName(header, "aiHeaderBack", [], true)
            const histBtn = findByName(header, "aiHeaderHistory", [], true)
            const newBtn = findByName(header, "aiHeaderNew", [], true)
            const moreBtn = findByName(header, "aiHeaderMore", [], true)
            const gearBtn = findByName(header, "aiHeaderSettings", [], true)
            verify(backBtn && histBtn && newBtn && moreBtn && gearBtn)

            function checkHeaderEnabled(label) {
                compare(backBtn.enabled, backBtn.visible, label + ": back enabled follows visible")
                compare(histBtn.enabled, histBtn.visible, label + ": history enabled follows visible")
                compare(newBtn.enabled, newBtn.visible && header.newEnabled, label + ": new enabled follows visible && newEnabled")
                compare(moreBtn.enabled, moreBtn.visible, label + ": more enabled follows visible")
                compare(gearBtn.enabled, gearBtn.visible, label + ": gear enabled follows visible")
            }

            checkHeaderEnabled("offline")
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            checkHeaderEnabled("ready")

            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, archived: 1 }) }]
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            const page = collectHistoryPage(chat)
            const searchInput = findByName(page, "aiHistorySearchInput", [], false)
            checkHeaderEnabled("history")

            // Enter Archive from historyMenu using the keyboard.
            moreBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(page, "historyMenuOpen", true, 1000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, archived: 1 }) }]
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => page.archived === true && !page.busy, 2000)
            checkHeaderEnabled("archive")
            compare(moreBtn.visible, false, "more button must be hidden in archive")
            compare(moreBtn.enabled, false, "more button must be disabled when hidden in archive")
            compare(moreBtn.activeFocus, false, "hidden more button must not keep activeFocus")
            tryCompare(searchInput, "activeFocus", true, 500)

            // Pressing Return/Down and emitting historyMoreClicked in Archive must not open historyMenu.
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Down)
            header.historyMoreClicked(moreBtn)
            wait(20)
            compare(page.historyMenuOpen, false, "historyMenu must not open inside Archive")

            // Leave Archive via Back: focus returns to search field and more is enabled again.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, archived: 1 }) }]
            mouseClick(backBtn)
            tryVerify(() => page.archived === false && !page.busy, 2000)
            checkHeaderEnabled("history-after-archive-back")
            tryCompare(searchInput, "activeFocus", true, 500)

            // Re-enter and leave Archive via Esc: focus stays in search field.
            moreBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(page, "historyMenuOpen", true, 1000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, archived: 1 }) }]
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => page.archived === true && !page.busy, 2000)
            tryCompare(searchInput, "activeFocus", true, 500)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, archived: 1 }) }]
            keyClick(Qt.Key_Escape)
            tryVerify(() => page.archived === false && !page.busy, 2000)
            tryCompare(searchInput, "activeFocus", true, 500)
        }

        function test_history_view_change_starts_no_list_request() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const idB = hexId(2)
            const rows = [
                historyRowObj(1, "A", "today", { state: "current" }),
                historyRowObj(2, "B", "today")
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)

            // A poll that changes View and grows Rev must close history without starting any history: request.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, idB, "0:0", null, { Rev: 5 }) }]
            chat.pollNow()
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active && chat.viewedChat === idB, 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("history:") === 0).length, 0,
                "view change with higher Rev must start no history: request")

            // A same-view login reply with higher Rev also closes history without starting any history: request.
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 5 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply("login", 2, idB, "0:0", null, { Rev: 8 }) }]
            chat.pollNow()
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active && chat.phase === "login", 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("history:") === 0).length, 0,
                "login reply with higher Rev must start no history: request")
        }

        function test_history_refused_new_chat_closes_and_shows_dock_notice() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const idA = hexId(1)
            const rows = [historyRowObj(1, "A", "today", { state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            const page = collectHistoryPage(chat)

            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.InvalidAction" } }]
            page.newChatRequested()
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active, 2000,
                "refused chat-new must close history page")
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null, "refused chat-new notice must be visible in the dock")
            compare(chat.dockNoticeLines[0], "Thao tác không hợp lệ.")
            tryCompare(findByName(chat, "aiHeaderHistory", [], false), "activeFocus", true, 500)
        }

        function test_history_all_ways_out_data() {
            return [
                { tag: "back", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "esc", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "row", stayOpen: false, focus: "composer" },
                { tag: "row-readonly", stayOpen: false, focus: "transcriptFocus", ring: true },
                { tag: "current-row", stayOpen: false, focus: "composer" },
                { tag: "current-row-readonly", stayOpen: false, focus: "transcriptFocus", ring: true },
                { tag: "new-chat", stayOpen: false, focus: "composer" },
                { tag: "refused-open", stayOpen: true, focus: "aiHistorySearchInput" },
                { tag: "refused-new-chat", stayOpen: false, focus: "aiHeaderHistory", notice: "Thao tác không hợp lệ." },
                { tag: "sign-out", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "offline", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "offline-phase", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "login-phase", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "protocol-error", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "reconnect", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "share-notice", stayOpen: false, focus: "aiShareCancel" },
                { tag: "transport-off", stayOpen: false, focus: "aiHeaderHistory" },
                { tag: "tab-hidden-shown", stayOpen: true, focus: "aiHistorySearchInput" }
            ]
        }

        function test_history_all_ways_out(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const transcriptPanel = findAgentPanel(chat, [])
            const idA = hexId(1)
            const idB = hexId(2)
            const rows = [
                historyRowObj(1, "Cuộc A", "today", { state: "current" }),
                historyRowObj(2, "Cuộc B", "today")
            ]
            const startAccess = d.tag === "current-row-readonly" ? "ended" : "open"
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1, Access: startAccess }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            const baseBus = scene.fakeBus
            const heldList = []
            let listMode = "normal"
            let listReplyRev = 1
            chat.sessionBus = ({
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        scene.sentRequests.push(req)
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(rows, { rev: listReplyRev }) })
                        if (listMode === "hold") {
                            heldList.push(() => resolve(r))
                        } else {
                            Qt.callLater(() => resolve(r))
                        }
                        return
                    }
                    baseBus.asyncCall(msg, resolve, reject)
                }
            })

            const histBtn = findByName(chat, "aiHeaderHistory", [], false)
            mouseClick(histBtn)
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)
            const searchInput = findByName(page, "aiHistorySearchInput", [], false)
            tryCompare(searchInput, "activeFocus", true, 500)

            // Leave a history: request open in flight before triggering the exit (except refused-open where reply feeds refresh).
            if (d.tag !== "refused-open") {
                listMode = "hold"
                page.refresh()
                tryVerify(() => heldList.length === 1 && page.busy, 1000)
            }
            listMode = "normal"
            scene.sentRequests = []

            switch (d.tag) {
            case "back":
                mouseClick(findByName(chat, "aiHeaderBack", [], false))
                break
            case "esc":
                keyClick(Qt.Key_Escape)
                break
            case "row":
                scene.queuedReplies = [
                    { isError: false, value: viewReply("ready", 2, idB, { Rev: 1, Access: "open" }) },
                    { isError: false, value: pollViewReply("ready", 2, idB, "0:0", null, { Rev: 1, Access: "open" }) }
                ]
                page.open(idB)
                break
            case "row-readonly":
                scene.queuedReplies = [
                    { isError: false, value: viewReply("ready", 2, idB, { Rev: 1, Access: "ended" }) },
                    { isError: false, value: pollViewReply("ready", 2, idB, "0:0", null, { Rev: 1, Access: "ended" }) }
                ]
                page.open(idB)
                break
            case "current-row":
            case "current-row-readonly":
                page.open(idA)
                break
            case "new-chat":
                scene.queuedReplies = [
                    { isError: false, value: viewReply("ready", 2, "", { Rev: 1 }) },
                    { isError: false, value: pollViewReply("ready", 2, "", "0:0", null, { Rev: 1 }) }
                ]
                page.newChatRequested()
                break
            case "refused-open":
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.InvalidAction" } }]
                page.open(idB)
                break
            case "refused-new-chat":
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.InvalidAction" } }]
                page.newChatRequested()
                break
            case "sign-out":
                scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 0 }) }]
                verify(chat.enqueue("logout"))
                break
            case "offline":
                chat.disconnected()
                break
            case "offline-phase":
                chat.phase = "offline"
                break
            case "login-phase":
                chat.phase = "login"
                break
            case "protocol-error":
                chat.protocolError()
                break
            case "reconnect":
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 2, idA, "0:0", null, { Rev: 1 }) }]
                chat.reconnect()
                break
            case "share-notice":
                chat.openShareNotice("consent", { Text: "x", Items: [], Confirm: false })
                break
            case "transport-off":
                chat.transportEnabled = false
                break
            case "tab-hidden-shown":
                host.visible = false
                tryCompare(chat, "isShown", false, 500)
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
                host.visible = true
                tryCompare(chat, "isShown", true, 500)
                break
            }

            // Deliver any held pre-exit list call and wait for async state to settle.
            while (heldList.length > 0)
                heldList.shift()()
            if (d.stayOpen) {
                tryVerify(() => collectHistoryLoader(chat).active && collectHistoryPage(chat) !== null
                    && !collectHistoryPage(chat).busy && !chat.pending, 2000)
            } else {
                tryVerify(() => !collectHistoryLoader(chat).active && !chat.pending, 2000)
            }
            wait(20)

            compare(collectHistoryLoader(chat).active, d.stayOpen, d.tag + ": open/closed state")
            const win = chat.Window.window
            verify(win && win.activeFocusItem !== null, d.tag + ": activeFocusItem must not be null")
            verify(win.activeFocusItem !== collectHistoryLoader(chat), d.tag + ": hidden aiHistoryLoader must not hold focus")
            compare(win.activeFocusItem.visible, true, d.tag + ": focused item must be visible, got " + win.activeFocusItem.objectName)
            if (d.focus === "composer") {
                compare(composer.activeFocus, true, d.tag + ": focus must be on composer")
            } else if (d.focus === "transcriptFocus") {
                const tf = findByName(transcriptPanel, "transcriptFocus", [], false)
                const outline = findByName(transcriptPanel, "transcriptFocusOutline", [], true)
                compare(tf.activeFocus, true, d.tag + ": focus must be on transcriptFocus")
                if (d.ring)
                    compare(outline.visible, true, d.tag + ": transcriptFocus ring must be visible")
            } else {
                compare(win.activeFocusItem.objectName, d.focus, d.tag + ": unexpected focus item")
            }
            if (d.notice) {
                verify(findByName(chat, "aiDockNotice", [], false) !== null, d.tag + ": dock notice must be visible")
                compare(chat.dockNoticeLines[0], d.notice, d.tag + ": dock notice text")
            }
            if (d.stayOpen) {
                compare(collectHistoryPage(chat).busy, false, d.tag + ": no list call may remain open")
            } else {
                compare(collectHistoryPage(chat), null, d.tag + ": closed page must be destroyed")
            }

            // Recover where needed and verify the next list request works.
            if (d.tag === "transport-off") {
                chat.transportEnabled = true
            } else if (d.tag === "share-notice") {
                chat.closeShareNotice(false)
            } else if (d.tag === "offline-phase" || d.tag === "login-phase") {
                chat.phase = "ready"
            } else if (d.tag === "sign-out" || d.tag === "offline" || d.tag === "protocol-error") {
                scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 3, idA, "0:0", null, { Rev: 2 }) }]
                chat.reconnect()
                tryVerify(() => !chat.pending && chat.brokerConnected && chat.phase === "ready", 2000)
            }
            scene.sentRequests = []
            listReplyRev = 2
            if (!collectHistoryLoader(chat).active)
                mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            else
                collectHistoryPage(chat).refresh()
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("history:") === 0)
                && collectHistoryPage(chat) !== null && !collectHistoryPage(chat).busy
                && !collectHistoryPage(chat).hasError && collectHistoryPage(chat).rowCount === 2, 2000,
                d.tag + ": next list request must work")
            chat.sessionBus = baseBus
        }

        function test_end_composing_before_preedit_cleared_sends_once_data() {
            return [
                { tag: "at-end", text: "xin ", at: 4, preedit: "chào", want: "xin chào" },
                { tag: "in-middle", text: "xin  nhé", at: 4, preedit: "chào", want: "xin chào nhé" }
            ]
        }

        function test_end_composing_before_preedit_cleared_sends_once(d) {
            const chat = composingChat(d.text, d.preedit)
            const composer = findComposer(chat, [])
            composer.cursorPosition = d.at
            mouseClick(findByName(chat, "aiSend", [], false))
            compare(turnsSent(), [], "nothing goes while composing")
            // End composing BEFORE clearing preedit.
            composer.text = d.want
            chat.composing = false
            chat.preedit = ""
            tryVerify(() => !chat.pending, 2000)
            compare(turnsSent(), [d.want], "ending composing before clearing preedit must send once with the word once")
        }
    }
}
