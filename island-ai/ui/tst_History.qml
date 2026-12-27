import QtCore
import QtQuick
import QtQuick.Controls as C
import QtQuick.Dialogs as Dialogs
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import org.kde.kquickcontrolsaddons as KAddons
import "AiDraft.js" as AiDraft
import "drawing.js" as Drawing

Item {
    id: scene
    width: 620
    height: 520

    property var sentRequests: []
    property var queuedReplies: []
    // When set, answers every poll and leaves the queue to the other calls.
    property var pollReply: null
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

    // What the broker last said, for a poll that no test scripted: a live answer is
    // polled on its own, whenever the machine gets to it, and an empty reply is invalid.
    property var lastState: null
    // Only a page is remembered: a row of the history has a State of its own, inside.
    function remember(value) {
        try {
            const s = JSON.parse(String(value))
            if (s && typeof s.State === "string" && typeof s.Used === "number")
                lastState = s
        } catch (e) {
        }
    }
    function unchanged(req) {
        const at = /(\d+:\d+)$/.exec(req)
        if (!lastState || !at || req.indexOf("poll:") !== 0)
            return undefined
        return { value: JSON.stringify(Object.assign({}, lastState,
            { Next: at[1], More: false, Blocks: null, Delta: "", Rejected: null, Items: undefined })) }
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sentRequests.push(req)
            let queued = scene.pollReply && req.indexOf("poll:") === 0 ? scene.pollReply : scene.queuedReplies.shift()
            if (queued === undefined)
                queued = scene.unchanged(req)
            const next = queued && typeof queued.fn === "function" ? queued.fn(req) : queued
            const reply = replyObj.createObject(scene, {
                isError: Boolean(next && next.isError),
                value: next ? next.value : "",
                error: next && next.error !== undefined ? next.error : ({ name: "" })
            })
            const deliver = function() {
                if (!reply.isError)
                    scene.remember(reply.value)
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
        // The plasmoid popup closes on Esc.
        Keys.onEscapePressed: scene.hostEscapes += 1
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader { id: loader; Layout.fillWidth: true }
        }
    }

    property int hostEscapes: 0

    Item { id: drawnPanel }
    // grabImage crops at a screen scale above 1.
    Canvas {
        id: pixelSampler
        visible: false
        width: 1200
        height: 1000
        renderTarget: Canvas.Image
        renderStrategy: Canvas.Immediate
    }
    DrawingCheck { id: drawing; test: historyTest; panel: drawnPanel }
    Component { id: stripComponent; AiStrip {} }
    Component { id: boardComponent; KAddons.Clipboard {} }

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
            scene.pollReply = null
            scene.lastState = null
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

        // Layouts place their items in polishes that no fixed wait promises.
        function waitUntilLaidOut() {
            let top = popupLayout
            while (top.parent)
                top = top.parent
            const owes = item => isPolishScheduled(item) || Array.prototype.some.call(item.children, owes)
            tryVerify(() => !owes(top), 1000)
        }

        // Wait for transcript hydration and queued tailLayout to settle at the end before simulating scroll.
        function waitForTranscriptAtTail(panel, minOffset) {
            const list = findByName(panel, "transcript", [], false)
            verify(list !== null, "transcript must exist")
            const tailTimer = findByName(panel, "tailLayout", [], true)
            verify(tailTimer !== null, "tailLayout timer must exist")
            const offset = minOffset || 0
            tryVerify(() => !isPolishScheduled(popupLayout)
                && !isPolishScheduled(panel)
                && !isPolishScheduled(list)
                && (!list.footerItem || !isPolishScheduled(list.footerItem))
                && !tailTimer.running
                && !panel.needsLayoutPass
                && !panel.autoScrolling
                && list.count > 0
                && list.height > 0
                && list.contentHeight > list.height
                && panel.atTail
                && panel.endShown()
                && panel.isExactlyAtEnd()
                && Math.abs(panel.lastContentY - list.contentY) <= 0.5
                && list.contentY > list.originY + offset + 1, 2000)
            return list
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

        // Builds only turn reply states that island-ai/internal/broker/history.go emits.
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
            compare(scene.sentRequests[1], "poll:edit:2:0:0")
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
            compare(scene.sentRequests[1], "poll:edit:3:0:0")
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
            compare(scene.sentRequests[0], "poll:edit:2:0:0", "reloaded tab must poll with saved View")
            compare(composer.text, "Giữ qua tải lại")
            compare(composer.cursorPosition, 6)
        }

        // Every answer, the poll's among them, until nothing more is asked.
        function answerAll() {
            for (let i = 0; i < 20 && scene.heldCallbacks.length > 0; ++i) {
                scene.flushHeldReplies()
                wait(20)
            }
            scene.holdReplies = false
        }

        function test_a_sign_out_notice_is_forgotten_with_its_broker() {
            let chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const lockNotice = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            const page = () => ({ isError: false, value: pollViewReply("failed", 2, "", "1:0", [errorRow(1, lockNotice)]) })
            scene.holdReplies = true
            scene.queuedReplies = [ { isError: false, value: viewReply("failed", 2, "") } ]
            verify(chat.enqueue("logout"))
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            // The broker is gone before its page arrives.
            chat.disconnected()
            scene.heldCallbacks = []
            scene.holdReplies = false
            loader.setSource("")
            wait(20)
            // The new broker counts its Views from the start again.
            scene.queuedReplies = [page()]
            chat = loadChat(true)
            const panel = findAgentPanel(chat, [])
            tryCompare(panel, "lastErrorNotice", lockNotice, 2000)
            wait(40)
            compare(panel.said, "")
        }

        // Island's tabs unload the chat: what was still to be said goes to the next one.
        function test_a_sign_out_notice_is_said_by_the_tab_that_comes_back_data() {
            return [ { tag: "page-on-its-way", when: "page", view: 2 },
                     { tag: "sign-out-on-its-way", when: "answer", view: 2 },
                     { tag: "read-while-hidden", when: "hidden", view: 2 },
                     { tag: "sign-out-behind-a-poll", when: "queued", view: 2 },
                     { tag: "another-view-since", when: "page", view: 3 } ]
        }
        function test_a_sign_out_notice_is_said_by_the_tab_that_comes_back(d) {
            let chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const lockNotice = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            const page = view => ({ isError: false, value: pollViewReply("failed", view, "", "1:0", [errorRow(1, lockNotice)]) })
            scene.holdReplies = true
            scene.queuedReplies = [ { isError: false, value: viewReply("failed", 2, "") }, page(2) ]
            if (d.when === "queued") {
                scene.queuedReplies.unshift({ isError: false, value: "{}" })
                chat.pollNow()
            }
            verify(chat.enqueue("logout"))
            if (d.when !== "answer" && d.when !== "queued") {
                scene.flushHeldReplies()
                tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            }
            if (d.when === "hidden") {
                chat.visible = false
                scene.flushHeldReplies()
                wait(40)
            }
            loader.setSource("")
            wait(20)
            answerAll()

            scene.queuedReplies = [page(d.view)]
            chat = loadChat(true)
            let panel = findAgentPanel(chat, [])
            tryCompare(panel, "lastErrorNotice", lockNotice, 2000)
            wait(40)
            compare(panel.said, d.view === 2 ? lockNotice : "")

            // Used up: the next tab only shows it.
            loader.setSource("")
            wait(20)
            scene.queuedReplies = [page(d.view)]
            chat = loadChat(true)
            panel = findAgentPanel(chat, [])
            tryCompare(panel, "lastErrorNotice", lockNotice, 2000)
            wait(40)
            compare(panel.said, "")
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
            const list = waitForTranscriptAtTail(panel)
            const tailY = list.contentY
            list.contentY = list.originY
            verify(list.contentY < tailY - 1, "simulated scroll must move away from tail")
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

            // Send with turn:, Token and Chat.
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
            compare(composer.text, "", "opening turn clears composer within a frame")
            compare(AiDraft.sent.text, "Câu hỏi A")
            compare(AiDraft.get("chat-a").text, "")
            verify(findByName(panel, "pendingUserBubble", [], false) !== null, "opening turn stands in conversation")
            compare(panel.atTail, true, "Send scrolls immediately")

            // Switch to chat-b before Turn.State "sent" arrives, and type a draft in B.
            pollFallback = () => turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("opening", { view: 2, chat: "chat-b", live: "chat-a", token: tok }) },
                { isError: false, value: turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: tok, next: "24:0", blocks: longBlocks("B", 24) }) }
            ]
            verify(chat.openChat("chat-b"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-b" && panel.countText("B dòng số 1 ") === 1, 2000)
            composer.text = "Nháp B"
            const listB = waitForTranscriptAtTail(panel)
            const tailYB = listB.contentY
            listB.contentY = listB.originY
            verify(listB.contentY < tailYB - 1, "simulated scroll must move away from tail")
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
            const listA = waitForTranscriptAtTail(panel)
            const tailYA = listA.contentY
            listA.contentY = listA.originY
            verify(listA.contentY < tailYA - 1, "simulated scroll must move away from tail")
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
            compare(panel.atTail, true, "Send shows the pending bubble")
            pollFallback = () => turnReply("streaming", { poll: true, view: 3, chat: "chat-a", live: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) })
            scene.queuedReplies = [
                { isError: false, value: turnReply("streaming", { poll: true, view: 3, chat: "chat-a", live: "chat-a", token: tok2, used: 2, next: "24:0", blocks: longBlocks("A", 24) }) }
            ]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "")
            tryCompare(panel, "atTail", true, 1000)
            const tailYA2 = waitForTranscriptAtTail(panel).contentY
            listA.contentY = listA.originY
            verify(listA.contentY < tailYA2 - 1, "simulated scroll must move away from tail")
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
            // Simulated review mode stays hidden until the first non-desktop reply arrives.
            compare(findByName(chat, "aiReviewMode", [], false), null)

            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "chat-a", "0:0", null) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            const reviewBox = findByName(chat, "aiReviewMode", [], false)
            verify(reviewBox !== null)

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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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

        function test_a_short_view_keeps_the_last_answer_whole_data() {
            return drawnStates(["opened", "ended", "resume-failed"])
        }

        // The drawing gives the last answer the whole of a view it just fills.
        function test_a_short_view_keeps_the_last_answer_whole(d) {
            const drawn = Drawing.states[d.of + d.suffix]
            const chat = loadDrawn(d)
            chat.transportEnabled = true
            const extra = Object.assign({ Title: drawn.titleText.text, CanRecord: true,
                Access: d.of === "ended" ? "ended" : d.of === "resume-failed" ? "failed" : "open" }, sampleCatalog())
            const blocks = question([{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Message: 2,
                Text: drawn.reply0.text, Ended: Date.now(), Millis: 8000, Status: "done", Rating: "" }])
            blocks[0].Text = drawn.question0.text
            scene.pollReply = { isError: false, value: pollViewReply("ready", 2, "chat-view", "2:0", blocks, extra) }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(80)
            for (const [name, box] of [["assistantLabel", drawn.gemini0], ["answerCopy", drawn.copy0]]) {
                const item = findByName(chat, name, [], false)
                verify(item !== null, name)
                fuzzyCompare(item.mapToItem(chat, 0, 0).y, box.y, 1, name)
            }
        }

        // Two questions, a list and a code block; the last answer is the drawn one.
        function longTalk() {
            const row = (id, role, kind, text) => ({ ID: id, Conversation: 1, Role: role, Kind: kind, Text: text, Language: "" })
            const talk = [row(1, "user", "text", "So sánh hai cách lưu lịch sử trò chuyện giúp mình"),
                row(2, "assistant", "heading", "Hai cách lưu"),
                row(2, "assistant", "text", "Cách thứ nhất ghi mỗi cuộc vào một tệp riêng, dễ xoá từng cuộc."),
                row(2, "assistant", "list", "Tệp riêng: đơn giản, dễ sao lưu"),
                row(2, "assistant", "list", "Cơ sở dữ liệu: tìm nhanh, khó hỏng khi tắt máy đột ngột"),
                row(2, "assistant", "code", "db, err := sql.Open(\"sqlite\", path)\nif err != nil {\n    return err\n}"),
                row(3, "user", "text", "Cách nào an toàn hơn khi mất điện?"),
                row(4, "assistant", "text", "Cơ sở dữ liệu, vì mỗi lần ghi là một giao dịch trọn vẹn.")]
            Object.assign(talk[7], { Message: 4, Ended: Date.now(), Millis: 8000, Status: "done", Rating: "" })
            return talk
        }

        function showTalk(chat, access, blocks) {
            const extra = Object.assign({ Title: "Hai cách lưu", CanRecord: true, Access: access }, sampleCatalog())
            scene.pollReply = { isError: false, value: pollViewReply("ready", 1, "chat-view",
                blocks.length + ":0", blocks, extra) }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(100)
        }

        function lastAnswerTop(chat, name) {
            const list = findByName(chat, "transcript", [], false)
            const item = findByName(list.itemAtIndex(7), name, [], false)
            return item.mapToItem(chat, 0, 0).y
        }

        function test_rows_that_arrive_in_a_short_view_keep_the_last_answer_whole_data() {
            return drawnStates(["ended", "resume-failed"]).filter(d => d.tag.endsWith("-366"))
        }
        // The Island puts the rows and the strip up together, so the rows that are
        // measured for the room after them do not exist yet.
        function test_rows_that_arrive_in_a_short_view_keep_the_last_answer_whole(d) {
            const drawn = Drawing.states[d.of + d.suffix]
            const access = d.of === "ended" ? "ended" : "failed"
            const chat = loadDrawn(d)
            chat.transportEnabled = true
            showTalk(chat, access, [])
            showTalk(chat, access, longTalk())
            fuzzyCompare(lastAnswerTop(chat, "assistantLabel"), drawn.gemini0.y, 1, "heading")
            fuzzyCompare(lastAnswerTop(chat, "answerCopy"), drawn.copy0.y, 1, "actions")

            const list = findByName(chat, "transcript", [], false)
            const shortHeight = list.height
            const endGap = () => list.footerItem.y + list.footerItem.height - list.contentY - list.height
            showTalk(chat, "open", longTalk())
            verify(list.height > shortHeight, "the view grows again")
            fuzzyCompare(endGap(), 0, 0.5, "the end is still in view")
            compare(list.footerItem.height, 8, "with the room after the last row")

            // A reader who has scrolled up stays where they are.
            list.contentY -= 150
            waitForPolish(popupLayout)
            wait(60)
            const held = list.itemAtIndex(3) ? 3 : 5
            const before = list.itemAtIndex(held).mapToItem(list, 0, 0).y
            showTalk(chat, access, longTalk())
            fuzzyCompare(list.itemAtIndex(held).mapToItem(list, 0, 0).y, before, 1, "after the strip comes")
            showTalk(chat, "open", longTalk())
            fuzzyCompare(list.itemAtIndex(held).mapToItem(list, 0, 0).y, before, 1, "after the strip goes")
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

            // A streaming conversation is polled again after 40 ms: an unanswered poll would end it in an error.
            scene.pollReply = { isError: false, value: pollViewReply(replyState, 2, "chat-view", "1:0", blocks, extra) }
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 6, "chat-r", { Access: "open", Title: "Thử lại mở" }) },
                { isError: false, value: pollViewReply("ready", 6, "chat-r", "0:0", null, { Access: "open", Title: "Thử lại mở" }) }
            ]
            verify(chat.openChat("chat-r"), "re-opening a failed conversation must be allowed")
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            compare(scene.sentRequests[0], "chat-open:chat-r")
            compare(scene.sentRequests[1], "poll:edit:6:0:0")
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
                  text: "Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.", action: "" },
                { tag: "open", replyKind: "refused-open", reason: "open", state: "ready", access: "failed", kind: "error", readOnly: true,
                  text: "Không tiếp tục được phiên này. Tin nhắn chưa được gửi và vẫn còn ở dưới.", action: "Bắt đầu cuộc mới" },
                { tag: "worker", replyKind: "refused-worker-failed", reason: "worker", state: "failed", access: "ended", kind: "error", readOnly: true,
                  text: "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp.", action: "" },
                { tag: "worker-interrupted", replyKind: "refused-worker-interrupted", reason: "worker", state: "interrupted", access: "open", kind: "warning", readOnly: true,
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
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "")
            compare(AiDraft.sent.text, "Bản nháp giữ nguyên")
            compare(AiDraft.sent.cursor, 4)
            verify(findByName(chat, "pendingUserBubble", [], false) !== null)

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

        readonly property string limitSentence: "Đã dùng hết 5/5 lượt. Bạn vẫn đọc được lịch sử."
        readonly property string failedSentence: "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp."
        readonly property string interruptedSentence: "Phiên bị ngắt. Bắt đầu cuộc mới để hỏi tiếp."

        function question(extra) {
            const blocks = [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi còn đọc được" }]
            return blocks.concat(extra || [])
        }

        function errorRow(id, text) {
            return { ID: id, Conversation: 1, Role: "notice", Kind: "error", Text: text }
        }

        function showPage(chat, state, view, chatId, blocks, extra) {
            const fields = Object.assign({ Used: state === "limit" ? 5 : 1 }, sampleCatalog(), extra || {})
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: pollViewReply(state, view, chatId, blocks.length + ":0", blocks, fields) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(40)
            // A live page owes a poll, which goes out when the machine gets to it: none
            // may be out, or go out, under the step that follows.
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", [], true).stop()
        }

        function visibleActions(chat) {
            const out = []
            const walk = (node, seen) => {
                if (!node || node.visible === false || seen.indexOf(node) !== -1)
                    return
                seen.push(node)
                if (node.objectName === "aiStripAction")
                    out.push(node)
                const next = [node.contentItem, node.footerItem].concat(Array.from(node.data || []), Array.from(node.children || []))
                for (const child of next)
                    walk(child, seen)
            }
            walk(chat, [])
            return out
        }

        function test_a_session_that_cannot_go_on_says_why_and_offers_nothing_data() {
            const rows = []
            for (const state of ["limit", "failed"])
                for (const access of ["ended", "open", "empty"])
                    rows.push({ tag: state + "-" + access, state: state, access: access })
            return rows
        }
        function test_a_session_that_cannot_go_on_says_why_and_offers_nothing(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const empty = d.access === "empty"
            showPage(chat, d.state, 1, empty ? "" : "chat-a", empty ? [] : question(),
                     { Access: empty ? undefined : d.access })

            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "a strip")
            compare(findByName(strip, "aiStripText", [], false).text, d.state === "limit" ? limitSentence : failedSentence)
            compare(strip.kind, d.state === "limit" ? "warning" : "error")
            compare(visibleActions(chat).length, 0, "no way out is offered that leads nowhere")
            compare(composer.readOnly, true)
            compare(composer.placeholderText, "Chỉ đọc")
            compare(findByName(chat, "aiEmptyText", [], false), null, "nothing else is said")
            verify(findByName(chat, "aiModelLock", [], false) !== null, "the model chip looks locked")
            compare(findByName(chat, "aiModelCaret", [], false), null)
            verify(findByName(chat, "aiReviewLock", [], false) !== null, "so does the review mode")
            compare(findByName(chat, "aiReviewMode", [], false).enabled, false)
        }

        function test_an_interrupted_session_locks_the_model_and_the_review_mode() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            showPage(chat, "interrupted", 1, "chat-a", question())
            verify(findByName(chat, "aiModelLock", [], false) !== null)
            verify(findByName(chat, "aiReviewLock", [], false) !== null)
            compare(findByName(chat, "aiReviewMode", [], false).enabled, false)
            compare(composer.readOnly, true)
        }

        // Nothing more can be sent here. What was made waits for the new conversation.
        function test_an_interrupted_session_takes_nothing_more_and_carries_what_was_made() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const items = [{ ID: "a", Kind: "text", Name: "a.txt", Bytes: 4096, Warn: "", Thumb: "" }]
            showPage(chat, "ready", 1, "chat-a", question(), { Items: items })
            composer.text = "Nháp mang theo"
            composer.cursorPosition = 4
            const attach = findByName(chat, "aiAttach", [], false)

            showPage(chat, "interrupted", 1, "chat-a", question(), { Items: items })
            compare(composer.readOnly, true)
            compare(composer.placeholderText, "Chỉ đọc")
            compare(attach.enabled, false)
            compare(chat.micUsable, false, "no recording")
            scene.sentRequests = []
            chat.attachUrls(["file:///home/u/b.txt"])
            compare(scene.sentRequests, [])
            compare(chat.requestQueue.length, 0)
            compare(composer.text, "Nháp mang theo")
            compare(composer.cursorPosition, 4)

            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 2, "", { Carried: true }) },
                { isError: false, value: pollViewReply("ready", 2, "", "0:0", null, { Items: items }) }
            ]
            mouseClick(visibleActions(chat)[0])
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("poll:") !== 0), ["chat-carry"])
            compare(composer.readOnly, false)
            compare(composer.text, "Nháp mang theo")
            compare(composer.cursorPosition, 4)
            tryCompare(chat, "stagedCount", 1, 2000)
            compare(attach.enabled, true)
        }

        function test_the_end_of_a_session_closes_the_attach_menu_data() {
            return [{ tag: "interrupted" }, { tag: "failed" }, { tag: "limit" }]
        }
        function test_the_end_of_a_session_closes_the_attach_menu(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            mouseClick(findByName(chat, "aiAttach", [], false))
            const menu = findByName(chat, "aiAttachMenu", [], true)
            tryCompare(menu, "opened", true, 1000)
            showPage(chat, d.tag, 1, "chat-a", question())
            tryCompare(menu, "opened", false, 1000)
        }

        // What is picked in it after the end would be dropped without a word.
        function test_the_end_of_a_session_closes_the_file_and_folder_dialogs_data() {
            const rows = []
            for (const state of ["interrupted", "failed", "limit"])
                rows.push({ tag: state + "-files", state: state, folder: false },
                          { tag: state + "-folder", state: state, folder: true })
            // One unreadable reply is not the end: the next good one brings the session back.
            rows.push({ tag: "unreadable-files", state: "", folder: false })
            return rows
        }
        function test_the_end_of_a_session_closes_the_file_and_folder_dialogs(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            if (d.folder)
                chat.openFolderDialog(true)
            else
                chat.openFileDialog()
            const loader = findByName(chat, d.folder ? "aiFolderDialogLoader" : "aiFileDialogLoader", [], true)
            tryVerify(() => loader.item !== null && loader.item.visible, 1000)
            if (d.state === "") {
                chat.protocolError()
                compare(loader.active, true)
                return
            }
            showPage(chat, d.state, 1, "chat-a", question())
            compare(loader.active, false)
            compare(chat.fileDialogOpen, false)
            compare(chat.mentionAwaitsFolder, false)
        }

        function test_an_interruption_takes_back_the_question_about_a_file_data() {
            return [{ tag: "secret" }, { tag: "consent" }]
        }
        function test_an_interruption_takes_back_the_question_about_a_file(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            chat.openShareNotice(d.tag, { Text: "x", Items: [], Confirm: false })
            compare(chat.shareNoticeOpen, true)
            showPage(chat, "interrupted", 1, "chat-a", question())
            compare(chat.shareNoticeOpen, false, "there is no sending from here")
        }

        function test_the_way_out_of_an_interrupted_session_is_a_filled_button_data() {
            return [{ tag: "in-the-notice", notice: true }, { tag: "in-the-strip", notice: false }]
        }
        function test_the_way_out_of_an_interrupted_session_is_a_filled_button(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "interrupted", 1, "chat-a",
                     question(d.notice ? [errorRow(2, interruptedSentence)] : []))
            const actions = visibleActions(chat)
            compare(actions.length, 1)
            compare(actions[0].text, "Bắt đầu cuộc mới")
            compare(actions[0].primary, true)
            compare(String(actions[0].background.color), String(chat.theme.accent))
        }

        function test_the_end_of_a_session_keeps_the_cursor_in_the_draft_data() {
            return [{ tag: "limit" }, { tag: "failed" }]
        }
        function test_the_end_of_a_session_keeps_the_cursor_in_the_draft(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            showPage(chat, "ready", 1, "chat-a", question())
            composer.text = "Bản nháp giữ nguyên"
            composer.cursorPosition = 4
            showPage(chat, d.tag, 1, "chat-a", question())
            compare(composer.readOnly, true)
            compare(composer.text, "Bản nháp giữ nguyên")
            compare(composer.cursorPosition, 4)
            compare(AiDraft.get("chat-a").cursor, 4)
        }

        function test_an_invalid_reply_is_not_the_end_of_the_session() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            showPage(chat, "ready", 1, "chat-a", question())
            scene.queuedReplies = [{ isError: false, value: "{" }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.readOnly, false, "the draft can still be written")
            composer.text = "Gõ tiếp"
            compare(composer.readOnly, false)
            compare(findByName(chat, "aiStatusStrip", [], false), null, "Gemini is not said to have stopped")
            // The session really ends later.
            showPage(chat, "failed", 1, "chat-a", question())
            compare(composer.readOnly, true)
            verify(findByName(chat, "aiStatusStrip", [], false) !== null)
        }

        function test_the_first_good_reply_after_an_invalid_one_leaves_the_composer_alone() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            showPage(chat, "ready", 1, "chat-a", question())
            chat.protocolError()
            composer.text = "Đoạn đang chọn"
            composer.select(0, 4)
            const seen = []
            const note = () => seen.push(chat.composerLocked + " " + (chat.stripSpec ? chat.stripSpec.text : ""))
            chat.composerLockedChanged.connect(note)
            chat.stripSpecChanged.connect(note)
            showPage(chat, "ready", 1, "chat-a", question())
            chat.composerLockedChanged.disconnect(note)
            chat.stripSpecChanged.disconnect(note)
            compare(seen.filter(s => s.indexOf("true") === 0 || s.indexOf(failedSentence) !== -1), [])
            compare(composer.selectedText, "Đoạn")
        }

        // Shown again after the history page or another tab, it is not news.
        function test_the_status_strip_is_announced_when_its_words_change() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "limit", 1, "chat-a", question())
            const strip = findByName(chat, "aiStatusStrip", [], false)
            tryCompare(strip, "said", limitSentence, 500)
            strip.said = ""

            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryCompare(strip, "visible", false, 500)
            waitForPolish(popupLayout)
            wait(40)
            mouseClick(findByName(chat, "aiHeaderBack", [], false))
            tryCompare(strip, "visible", true, 500)
            wait(30)
            compare(strip.said, "", "after the history page")
            chat.visible = false
            wait(30)
            chat.visible = true
            wait(30)
            compare(strip.said, "", "after another tab")

            // Gone and back: news again.
            showPage(chat, "ready", 1, "chat-a", question())
            showPage(chat, "limit", 1, "chat-a", question())
            tryCompare(findByName(chat, "aiStatusStrip", [], false), "said", limitSentence, 500)
        }

        function test_the_failed_sentence_is_said_once() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 1, "chat-a", question([errorRow(2, failedSentence)]), { Access: "ended" })
            compare(findByName(chat, "aiStatusStrip", [], false), null, "the row already says it")
            compare(visibleActions(chat).length, 0)
        }

        function test_an_interrupted_session_offers_a_new_conversation_under_its_notice_data() {
            return [{ tag: "open", access: "open" }, { tag: "ended", access: "ended" }]
        }
        function test_an_interrupted_session_offers_a_new_conversation_under_its_notice(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const panel = findAgentPanel(chat, [])
            const composer = findComposer(chat, [])
            showPage(chat, "interrupted", 1, "chat-a",
                     question([errorRow(2, "Lỗi cũ hơn."), errorRow(3, interruptedSentence)]), { Access: d.access })

            const actions = visibleActions(chat)
            compare(actions.length, 1, "one button, in the docked notice; the conversation does not repeat it")
            compare(actions[0].text, "Bắt đầu cuộc mới")
            verify(isInside(actions[0], "aiStatusStrip"))
            compare(findByName(chat, "aiStatusStrip", [], false).text, interruptedSentence)

            panel.focusTranscript()
            keyClick(Qt.Key_Tab)
            compare(actions[0].activeFocus, true, "Tab reaches it from the conversation")
            keyClick(Qt.Key_Tab, Qt.ShiftModifier)
            compare(findByName(chat, "transcriptFocus", [], false).activeFocus, true, "and goes back")
            keyClick(Qt.Key_Tab)
            scene.sentRequests = []
            keyClick(Qt.Key_Return)
            compare(scene.sentRequests[0], "chat-carry")
            tryCompare(composer, "activeFocus", true, 500)
        }

        function test_the_notice_button_goes_with_the_interruption() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const notice = [errorRow(2, interruptedSentence)]
            showPage(chat, "streaming", 1, "chat-a", question(notice))
            compare(visibleActions(chat).length, 0, "not while the session goes on")
            showPage(chat, "interrupted", 1, "chat-a", question(notice))
            compare(visibleActions(chat).length, 1)
            showPage(chat, "ready", 1, "chat-a", question(notice))
            compare(visibleActions(chat).length, 0)
            showPage(chat, "interrupted", 1, "chat-a", question(notice.concat([
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi sau đó" }])))
            const actions = visibleActions(chat)
            compare(actions.length, 1)
            verify(isInside(actions[0], "aiStatusStrip"), "an old notice in the middle gets none")
        }

        function isInside(item, name) {
            while (item && item.objectName !== name)
                item = item.parent
            return item !== null
        }

        // A conversation opened from the history has no notice rows.
        function test_an_interrupted_session_offers_a_new_conversation_over_a_stored_one_data() {
            return [ { tag: "another", chatId: "chat-old" }, { tag: "reopened", chatId: "chat-a" } ]
        }
        function test_an_interrupted_session_offers_a_new_conversation_over_a_stored_one(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            showPage(chat, "interrupted", 1, "chat-a", question([errorRow(2, interruptedSentence)]))
            compare(findByName(chat, "aiStatusStrip", [], false).text, interruptedSentence)

            showPage(chat, "interrupted", 2, d.chatId, question())
            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null)
            compare(strip.kind, "error")
            compare(strip.text, interruptedSentence)
            const actions = visibleActions(chat)
            compare(actions.length, 1)
            compare(actions[0].text, "Bắt đầu cuộc mới")
            scene.sentRequests = []
            mouseClick(actions[0])
            compare(scene.sentRequests[0], "chat-carry")
            tryCompare(composer, "activeFocus", true, 500)
        }

        function test_the_interrupted_strip_waits_for_the_whole_page() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const blocks = question([errorRow(2, interruptedSentence)])
            // Held, so that the page is looked at between its two parts.
            scene.queuedReplies = [
                { isError: false, value: pollViewReply("interrupted", 1, "chat-a", "1:0", blocks.slice(0, 1), { More: true }) },
                { isError: false, value: pollViewReply("interrupted", 1, "chat-a", "2:0", blocks.slice(1)) }
            ]
            scene.holdReplies = true
            chat.pollNow()
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            compare(findByName(chat, "aiStatusStrip", [], false), null, "the notice may still come")
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(40)
            compare(findByName(chat, "aiStatusStrip", [], false).said, "", "the conversation has said it")
            compare(visibleActions(chat).length, 1)
        }

        function test_one_new_conversation_button_after_a_session_that_did_not_reopen_data() {
            return [ { tag: "refused", refused: "open", access: "open" }, { tag: "failed-access", refused: "", access: "failed" } ]
        }
        function test_one_new_conversation_button_after_a_session_that_did_not_reopen(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "interrupted", 1, "chat-a", question([errorRow(2, interruptedSentence)]), { Access: d.access })
            chat.refusedReason = d.refused
            waitForPolish(popupLayout)
            wait(40)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null, "what was not sent is still said")
            const actions = visibleActions(chat)
            compare(actions.length, 1)
            verify(isInside(actions[0], "aiNoticeStrip"))
        }

        function test_history_is_offered_only_where_it_opens_data() {
            return [
                { tag: "offline", set: c => c.phase = "offline" },
                { tag: "login", set: c => c.phase = "login" },
                { tag: "closed", set: c => c.phase = "closed" },
                { tag: "question-before-sending", set: c => c.openShareNotice("consent", { Text: "x", Items: [], Confirm: false }) },
                { tag: "invalid-reply", set: c => c.protocolError() }
            ]
        }
        function test_history_is_offered_only_where_it_opens(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const button = findByName(chat, "aiHeaderHistory", [], false)
            compare(button.enabled, true)
            d.set(chat)
            compare(button.enabled, false)
            compare(String(findByName(button, "aiHeaderHistoryText", [], true).color), String(chat.theme.disabled))
        }

        function test_an_invalid_reply_can_be_asked_again_from_the_settings_menu_data() {
            return [{ tag: "pointer", byKey: false }, { tag: "keys", byKey: true },
                    { tag: "typed-since", byKey: false, typed: true },
                    { tag: "after-a-failure", byKey: false, state: "failed" }]
        }
        function test_an_invalid_reply_can_be_asked_again_from_the_settings_menu(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const state = d.state || "ready"
            showPage(chat, state, 1, "chat-a", question())
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            const names = () => Array.from(menu.entries).map(e => e.objectName)
            compare(names(), ["aiStatusMenuItem", "aiLogoutMenuItem"])

            scene.queuedReplies = [{ isError: false, value: "{" }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(names(), ["aiStatusMenuItem", "aiRetryMenuItem", "aiLogoutMenuItem"])
            if (d.typed) {
                // Typing takes the note away, not the way out.
                findComposer(chat, []).text = "a"
                compare(chat.note, "")
                compare(names(), ["aiStatusMenuItem", "aiRetryMenuItem", "aiLogoutMenuItem"])
            }

            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollViewReply(state, 1, "chat-a", "1:0", question(), { Access: "open" }) }]
            if (d.byKey) {
                gear.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
                tryCompare(menu, "opened", true, 1000)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(gear)
                tryCompare(menu, "opened", true, 1000)
                wait(40)
                const retry = findByName(menu.contentItem, "aiRetryMenuItem", [], false)
                const out = findByName(menu.contentItem, "aiLogoutMenuItem", [], false)
                verify(retry.mapToItem(chat, 0, retry.height).y <= out.mapToItem(chat, 0, 0).y + 0.5, "retry sits above sign-out")
                mouseClick(retry)
            }
            tryCompare(chat, "note", "", 2000)
            tryCompare(chat, "phase", state, 2000)
            verify(scene.sentRequests.length > 0)
            compare(scene.sentRequests[0].indexOf("poll:"), 0)
            compare(names(), ["aiStatusMenuItem", "aiLogoutMenuItem"])
        }

        function shownColor(item, x, y) {
            const w = Math.ceil(item.width)
            const h = Math.ceil(item.height)
            let got = null
            item.grabToImage(res => got = res, Qt.size(w, h))
            tryVerify(() => got !== null, 2000)
            const url = String(got.url)
            pixelSampler.loadImage(url)
            tryVerify(() => pixelSampler.isImageLoaded(url), 2000)
            const ctx = pixelSampler.getContext("2d")
            ctx.reset()
            ctx.drawImage(url, 0, 0, w, h)
            const d = ctx.getImageData(Math.floor(x), Math.floor(y), 1, 1).data
            pixelSampler.unloadImage(url)
            return Qt.rgba(d[0] / 255, d[1] / 255, d[2] / 255, d[3] / 255)
        }

        function test_the_tip_of_the_last_answer_leaves_the_composer_free_data() {
            return [{ tag: "composer-next", files: [] },
                    { tag: "files-between", files: [{ ID: "7", Kind: "text", Name: "a.txt", Bytes: 4, Warn: "", Thumb: "" }] }]
        }

        // Below its button while what lies there is not the composer, else above.
        function test_the_tip_of_the_last_answer_leaves_the_composer_free(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            let words = "Dòng"
            for (let i = 0; i < 60; ++i)
                words += "\nDòng " + i
            showPage(chat, "ready", 1, "chat-a", question([{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text",
                Text: words, Message: 2, Ended: Date.now(), Millis: 2000, Status: "done", Rating: "" }]), { Items: d.files })
            const panel = findAgentPanel(chat, [])
            const composer = findByName(chat, "aiComposer", [], false)
            const copy = findByName(chat, "answerCopy", [], false)
            const tip = findByName(chat, "answerTip", [], true)
            copy.forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(popupLayout)
            wait(40)
            compare(tip.visible, true)
            const button = copy.mapToItem(chat, 0, 0, copy.width, copy.height)
            const box = tip.mapToItem(chat, 0, 0, tip.width, tip.height)
            const top = composer.mapToItem(chat, 0, 0).y
            verify(button.y + button.height + chat.theme.unit + tip.height > panel.mapToItem(chat, 0, panel.height).y,
                   "the case: no room left inside the conversation")
            verify(box.y + box.height <= top + 0.5, "over the composer: " + (box.y + box.height) + " past " + top)
            if (d.files.length) {
                fuzzyCompare(box.y, button.y + button.height + chat.theme.unit, 1)
                verify(Qt.colorEqual(shownColor(chat, box.x + 3, box.y + box.height - 4), chat.theme.text),
                       "what lies between covers the tip")
            } else {
                fuzzyCompare(box.y + box.height, button.y - chat.theme.unit, 1)
            }
        }

        function test_the_word_for_locked_is_spelled_one_way() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            for (const state of ["streaming", "limit"]) {
                showPage(chat, state, 1, "chat-a", question())
                const name = findByName(chat, "aiModelChip", [], false).Accessible.name
                compare(name.indexOf("Khoá"), -1, name)
            }
            showPage(chat, "ready", 1, "chat-a", question())
            chat.openShareNotice("secret", { Text: "x", Items: [], Confirm: false })
            waitForPolish(popupLayout)
            const texts = []
            const walk = (node, seen) => {
                if (!node || seen.indexOf(node) !== -1)
                    return
                seen.push(node)
                if (typeof node.text === "string" && node.text.indexOf("mật khẩu") !== -1)
                    texts.push(node.text)
                for (const child of [node.contentItem, node.item].concat(Array.from(node.data || []), Array.from(node.children || [])))
                    walk(child, seen)
            }
            walk(chat, [])
            compare(texts.length, 1)
            verify(texts[0].indexOf("chứa khóa hoặc mật khẩu") !== -1, texts[0])
        }

        function test_the_empty_page_keeps_quiet_over_files_and_the_question_before_sending() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const staged = { Items: [{ ID: "i1", Kind: "text", Name: "ghi-chu.txt", Bytes: 12, Warn: "", Thumb: "" }] }
            const title = () => findByName(chat, "aiEmptyTitle", [], false)
            const hint = () => findByName(chat, "aiEmptyText", [], false)

            showPage(chat, "ready", 1, "", [], { Access: undefined })
            verify(title() !== null && hint() !== null, "the empty page greets")

            showPage(chat, "ready", 1, "", [], Object.assign({ Access: undefined }, staged))
            compare(chat.stagedCount, 1)
            compare(title(), null)
            compare(hint(), null)

            showPage(chat, "ready", 1, "", [], { Access: undefined, Items: [] })
            verify(title() !== null)

            chat.openShareNotice("consent", { Text: "x", Items: [], Confirm: false })
            waitForPolish(popupLayout)
            compare(title(), null)
            compare(hint(), null)
            chat.closeShareNotice(false)
            waitForPolish(popupLayout)
            verify(title() !== null)
        }

        function test_a_locked_model_chip_still_names_its_model_data() {
            return [{ tag: "streaming" }, { tag: "limit" }, { tag: "interrupted" }]
        }
        function test_a_locked_model_chip_still_names_its_model(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const chip = findByName(chat, "aiModelChip", [], false)
            const name = chip.Accessible.name
            compare(name, chat.chipTooltipText)
            compare(chip.Accessible.description, "")
            showPage(chat, d.tag, 1, "chat-a", question())
            compare(chip.Accessible.name, name + ", đã khóa")
            compare(chip.Accessible.description, chat.modelLockReason)
        }

        function test_a_strip_is_said_when_it_appears_and_old_notices_are_not() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "limit", 1, "chat-a", question([errorRow(2, "Lỗi cũ.")]), { Access: "open" })
            const strip = findByName(chat, "aiStatusStrip", [], false)
            tryCompare(strip, "said", limitSentence, 500)
            compare(strip.Accessible.name, limitSentence)
            const row = findByName(findAgentPanel(chat, []), "aiNoticeStrip", [], false)
            compare(findByName(row, "blockText", [], false).text, "Lỗi cũ.")
            compare(row.said, "", "a row of the conversation is read, not announced")

            showPage(chat, "ready", 1, "chat-a", question())
            scene.queuedReplies = [{ isError: false, value: "{" }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            const live = findByName(chat, "liveNotice", [], false)
            tryCompare(live, "said", chat.protocolErrorNote, 500)
            compare(live.Accessible.role, Accessible.AlertMessage)
        }

        function test_a_click_leaves_no_ring_on_worded_buttons_and_the_model_chip() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question(), { Access: "ended" })
            const action = visibleActions(chat)[0]
            scene.queuedReplies = []
            action.forceActiveFocus(Qt.TabFocusReason)
            verify(action.background.border.width > 0, "a key shows the ring")
            mouseClick(action)
            compare(action.background.border.width, 0, "a click does not")
            tryCompare(chat, "pending", false, 2000)

            showPage(chat, "ready", 2, "chat-b", question(), { Access: "open" })
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            chip.forceActiveFocus(Qt.TabFocusReason)
            verify(chip.background.border.width > 0)
            mouseClick(chip)
            tryCompare(menu, "opened", true, 1000)
            mouseClick(chip)
            tryCompare(menu, "visible", false, 1000)
            compare(chip.background.border.width, 0)
            // Opened and answered by key: the ring comes back with the focus.
            chip.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 1000)
            keyClick(Qt.Key_Return)
            tryCompare(menu, "visible", false, 1000)
            tryCompare(chip, "activeFocus", true, 500)
            verify(chip.background.border.width > 0, "after a key")
        }

        function confirmSignOut(chat) {
            tryVerify(() => findByName(chat, "aiSignOutConfirm", [], false) !== null, 1000)
            const confirm = findByName(chat, "aiSignOutConfirm", [], false)
            tryCompare(confirm, "guarded", false, 2000)
            waitForPolish(popupLayout)
            wait(40)
            mouseClick(confirm)
        }

        function askToSignOut(chat, byKey) {
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            if (byKey) {
                gear.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
                tryCompare(menu, "opened", true, 1000)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(gear)
                tryCompare(menu, "opened", true, 1000)
                wait(40)
                mouseClick(findByName(menu.contentItem, "aiLogoutMenuItem", [], false))
            }
            tryCompare(menu, "visible", false, 1000)
            waitForPolish(popupLayout)
            wait(40)
        }

        readonly property string signOutKeptText: "Bạn sẽ không mở lại được lịch sử hiện tại. Lịch sử này không bị xóa mà vẫn nằm trên đĩa, không mã hóa."
        // Said only where the history can be opened.
        readonly property string signOutAdviceText: " Nếu muốn xóa, hãy bấm Hủy rồi xóa lịch sử trước khi đăng xuất."

        function test_sign_out_asks_first_data() {
            const rows = []
            for (const byKey of [false, true])
                for (const answer of ["escape", "cancel", "confirm"])
                    rows.push({ tag: (byKey ? "keys-" : "pointer-") + answer, byKey: byKey, answer: answer })
            return rows
        }
        function test_sign_out_asks_first(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const composer = findComposer(chat, [])
            composer.text = "Nháp chưa gửi"
            scene.sentRequests = []
            askToSignOut(chat, d.byKey)

            const asked = findByName(chat, "aiShareNotice", [], false)
            verify(asked !== null, "the question is on the page")
            compare(findByName(asked, "aiShareTitle", [], false).text, "Đăng xuất?")
            compare(findByName(asked, "aiShareText", [], false).text, signOutKeptText + signOutAdviceText)
            const cancel = findByName(asked, "aiShareCancel", [], false)
            const confirm = findByName(asked, "aiSignOutConfirm", [], false)
            compare(findByName(asked, "aiShareConfirm", [], false), null)
            compare(cancel.text, "Hủy")
            compare(confirm.text, "Đăng xuất")
            verify(Qt.colorEqual(confirm.background.color, chat.theme.error), "red")
            compare(cancel.activeFocus, true)
            verify(cancel.background.border.width > 0)
            compare(scene.sentRequests.indexOf("logout"), -1, "nothing before the answer")
            compare(AiDraft.get("chat-a").text, "Nháp chưa gửi")

            if (d.answer === "confirm") {
                if (d.byKey) {
                    keyClick(Qt.Key_Tab)
                    compare(confirm.activeFocus, true)
                    keyClick(Qt.Key_Return)
                } else {
                    mouseClick(confirm)
                    compare(scene.sentRequests.indexOf("logout"), -1, "not by the second click of a double click")
                    tryCompare(confirm, "guarded", false, 2000)
                    mouseClick(confirm)
                }
                tryVerify(() => scene.sentRequests.indexOf("logout") !== -1, 1000)
                compare(AiDraft.get("chat-a").text, "")
                compare(composer.text, "")
            } else {
                if (d.answer === "escape")
                    keyClick(Qt.Key_Escape)
                else if (d.byKey)
                    keyClick(Qt.Key_Return)
                else
                    mouseClick(cancel)
                wait(40)
                compare(scene.sentRequests.indexOf("logout"), -1)
                compare(composer.text, "Nháp chưa gửi")
            }
            compare(chat.shareNoticeOpen, false)
            // The keyboard goes back to where the question came from, with a ring only after a key.
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            tryCompare(gear, "activeFocus", true, 500)
            compare(gear.visualFocus, d.byKey || d.answer === "escape")
        }

        function test_the_sign_out_question_offers_deletion_only_when_history_opens_data() {
            return [{ tag: "ready", offers: true }, { tag: "sign-out-unfinished", offers: false },
                    { tag: "login", offers: false }, { tag: "unreadable-reply", offers: false }]
        }
        function test_the_sign_out_question_offers_deletion_only_when_history_opens(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            if (d.tag === "sign-out-unfinished")
                showPage(chat, "failed", 2, "", [errorRow(1, chat.signOutUnfinishedText)])
            else if (d.tag === "login")
                showPage(chat, "login", 1, "chat-a", question())
            else if (d.tag === "unreadable-reply")
                chat.protocolError()
            compare(chat.historyAllowed, d.offers)
            askToSignOut(chat, false)
            compare(findByName(chat, "aiShareText", [], false).text,
                    signOutKeptText + (d.offers ? signOutAdviceText : ""))
        }

        // New words under the pointer would move the buttons.
        function test_the_sign_out_question_keeps_its_words_data() {
            return [{ tag: "opened-with", offers: true }, { tag: "opened-without", offers: false }]
        }
        function test_the_sign_out_question_keeps_its_words(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const unfinish = () => showPage(chat, "failed", 2, "", [errorRow(1, chat.signOutUnfinishedText)])
            const recover = () => showPage(chat, "ready", 3, "chat-a", question())
            if (!d.offers)
                unfinish()
            askToSignOut(chat, false)
            const words = () => findByName(chat, "aiShareText", [], false).text
            const asked = signOutKeptText + (d.offers ? signOutAdviceText : "")
            compare(words(), asked)

            if (d.offers)
                unfinish()
            else
                recover()
            compare(chat.historyAllowed, !d.offers, "the state did change")
            compare(chat.shareNoticeMode, "signout")
            compare(words(), asked)
            // Asked again from the menu: it is the same question, still open.
            askToSignOut(chat, false)
            compare(words(), asked)
            // The next one is decided anew.
            chat.closeShareNotice(false)
            askToSignOut(chat, false)
            compare(words(), signOutKeptText + (d.offers ? "" : signOutAdviceText))
        }

        function test_the_sign_out_question_can_be_read_whole_data() {
            return [{ tag: "366", w: 366, h: 350, mustScroll: false }, { tag: "600", w: 600, h: 472, mustScroll: false },
                    { tag: "200", w: 366, h: 200, mustScroll: true }]
        }
        function test_the_sign_out_question_can_be_read_whole(d) {
            const chat = loadDrawn({ theme: "light", w: d.w, h: d.h })
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            askToSignOut(chat, false)
            waitUntilLaidOut()

            const notice = findByName(chat, "aiShareNotice", [], false)
            const body = findByName(notice, "aiShareBody", [], false)
            const words = findByName(notice, "aiShareText", [], false)
            const cancel = findByName(notice, "aiShareCancel", [], false)
            const confirm = findByName(notice, "aiSignOutConfirm", [], false)
            compare(words.text, signOutKeptText + signOutAdviceText)
            const on = (item, ref) => item.mapToItem(ref, 0, 0, item.width, item.height)
            const whole = on(notice, chat)
            verify(whole.y >= 0 && whole.y + whole.height <= d.h + 0.5, "the notice is on the tab")
            const view = on(body, notice)
            for (const button of [cancel, confirm]) {
                const r = on(button, notice)
                verify(r.x >= 0 && r.x + r.width <= notice.width + 0.5
                    && r.y >= 0 && r.y + r.height <= notice.height + 0.5, button.text + " is inside the notice")
                verify(view.y + view.height <= r.y + 0.5, "the words end above " + button.text)
            }
            verify(on(cancel, notice).x + cancel.width <= on(confirm, notice).x + 0.5)
            // Across: wrapped within the view.
            verify(words.contentWidth <= words.width + 0.5 && on(words, body).x + words.width <= body.width + 0.5)
            const first = on(words, body).y
            verify(first >= -0.5 && first + chat.theme.bodyLine <= body.height + 0.5, "the first line is in view")
            // Down: all of it shows, or the keys reach the last word.
            const cut = on(words, body).y + words.height > body.height + 0.5
            if (d.mustScroll)
                verify(cut, "too short for the words")
            if (cut) {
                verify(body.interactive, "the words scroll")
                tryCompare(cancel, "activeFocus", true)
                for (let i = 0; i < 40; ++i)
                    keyClick(Qt.Key_Down)
                fuzzyCompare(on(words, body).y + words.height, body.height, 0.5, "the keys reach the last word")
            }
        }

        function test_the_question_before_sign_out_outlives_a_change_of_files() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            askToSignOut(chat, false)
            showPage(chat, "ready", 1, "chat-a", question(),
                     { Items: [{ ID: "i1", Kind: "text", Name: "ghi-chu.txt", Bytes: 12, Warn: "", Thumb: "" }] })
            compare(chat.shareNoticeMode, "signout", "it asks about the history, not about the files")
            // Signed out elsewhere: there is nothing left to ask.
            showPage(chat, "login", 1, "chat-a", question())
            compare(chat.shareNoticeOpen, false)
        }

        // "Hãy bấm Đăng xuất lại" is said while the session has failed.
        function test_the_question_before_sign_out_stands_when_the_session_stops_data() {
            return [ { tag: "failed", phase: "failed" }, { tag: "limit", phase: "limit" },
                     { tag: "invalid-reply", phase: "" } ]
        }
        function test_the_question_before_sign_out_stands_when_the_session_stops(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const stop = () => d.phase.length ? showPage(chat, d.phase, 1, "chat-a", question()) : chat.protocolError()

            askToSignOut(chat, false)
            stop()
            compare(chat.shareNoticeMode, "signout", "stopped while asking")

            chat.closeShareNotice(false)
            askToSignOut(chat, false)
            compare(chat.shareNoticeMode, "signout", "asked after it stopped")
            stop()
            compare(chat.shareNoticeMode, "signout", "the next poll")
            confirmSignOut(chat)
            tryVerify(() => scene.sentRequests.indexOf("logout") !== -1, 1000)
        }

        function test_a_failed_session_is_said_once_after_a_sign_out_that_did_not_finish_data() {
            const lock = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            const stopped = "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp."
            return [ { tag: "read-anew", texts: [lock], stopped: 0 },
                     { tag: "stopped-before", texts: [stopped, lock], stopped: 1 },
                     { tag: "stopped-after", texts: [lock, stopped], stopped: 1 } ]
        }
        function test_a_failed_session_is_said_once_after_a_sign_out_that_did_not_finish(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", d.texts.map((text, i) => errorRow(i + 1, text)))
            const panel = findAgentPanel(chat, [])
            compare(panel.countText("Hãy bấm Đăng xuất lại"), 1)
            compare(panel.countText("Phiên Gemini đã dừng"), d.stopped, "in the rows")
            compare(findByName(chat, "aiStatusStrip", [], false), null)
        }

        // "Cuộc mới", then "Đăng xuất" before the new view has arrived.
        function test_the_question_before_sign_out_outlives_a_view_on_its_way() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            askToSignOut(chat, false)
            showPage(chat, "ready", 2, "", [])
            compare(chat.shareNoticeMode, "signout")
            compare(findByName(chat, "aiShareCancel", [], false).activeFocus, true)
        }

        function test_sign_out_asked_over_a_file_question_data() {
            const rows = []
            for (const open of ["consent", "secret"])
                for (const byKey of [true, false])
                    rows.push({ tag: open + (byKey ? "-key" : "-pointer"), open: open, byKey: byKey })
            return rows
        }
        function test_sign_out_asked_over_a_file_question(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            chat.openShareNotice(d.open, { Text: "x", Items: [] })
            waitForPolish(popupLayout)
            wait(40)
            scene.sentRequests = []
            askToSignOut(chat, d.byKey)

            compare(chat.shareNoticeMode, "signout")
            const cancel = findByName(chat, "aiShareCancel", [], false)
            tryCompare(cancel, "activeFocus", true, 500)
            verify(cancel.background.border.width > 0, "its ring shows what Enter does")
            keyClick(Qt.Key_Escape)
            compare(chat.shareNoticeOpen, false)
            compare(scene.sentRequests, [])
        }

        function test_a_refused_turn_leaves_the_sign_out_question_data() {
            const rows = []
            for (const refusal of ["ConsentRequired", "SecretWarning"])
                for (const byKey of [true, false])
                    rows.push({ tag: refusal + (byKey ? "-key" : "-click"), refusal: refusal, byKey: byKey })
            return rows
        }
        function test_a_refused_turn_leaves_the_sign_out_question(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const composer = findComposer(chat, [])
            composer.text = "Đọc tệp này"
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [{ isError: true, error: { name: "com.macosglass.IslandAI1.Error." + d.refusal } }]
            mouseClick(findByName(chat, "aiSend", [], false))
            compare(scene.sentRequests.length, 1)

            askToSignOut(chat, d.byKey)
            const confirm = findByName(chat, "aiSignOutConfirm", [], false)
            tryCompare(confirm, "guarded", false, 2000)
            if (d.byKey) {
                keyClick(Qt.Key_Tab)
                compare(confirm.activeFocus, true)
            }
            scene.holdReplies = false
            scene.flushHeldReplies()
            wait(40)
            compare(chat.shareNoticeMode, "signout", "nothing takes its place")
            compare(composer.text, "Đọc tệp này", "the draft stays and Send asks again")

            if (d.byKey)
                keyClick(Qt.Key_Return)
            else
                mouseClick(confirm)
            tryVerify(() => scene.sentRequests.indexOf("logout") !== -1, 1000)
            compare(scene.sentRequests.indexOf("share-accept"), -1)
        }

        // Asking to sign out takes back the turn's permission to ask about its files.
        function test_a_late_refusal_opens_no_file_question_after_sign_out_was_asked_data() {
            const rows = []
            for (const refusal of ["ConsentRequired", "SecretWarning"])
                for (const then of ["cancelled", "hidden-and-shown", "refused-while-hidden", "queued-turn"])
                    rows.push({ tag: refusal + "-" + then, refusal: refusal, then: then })
            return rows
        }
        function test_a_late_refusal_opens_no_file_question_after_sign_out_was_asked(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const composer = findComposer(chat, [])
            composer.text = "Đọc tệp này"
            const refused = { isError: true, error: { name: "com.macosglass.IslandAI1.Error." + d.refusal } }
            scene.pollReply = { isError: false, value: pollViewReply("ready", 1, "chat-a", "1:0", null) }
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [refused]
            if (d.then === "queued-turn") {
                // Send waits behind a poll that is still out.
                chat.pollNow()
                chat.submit()
                compare(chat.turnQueued, true)
            } else {
                mouseClick(findByName(chat, "aiSend", [], false))
            }

            askToSignOut(chat, false)
            if (d.then === "cancelled" || d.then === "queued-turn") {
                mouseClick(findByName(chat, "aiShareCancel", [], false))
            } else {
                chat.visible = false
                if (d.then === "hidden-and-shown")
                    chat.visible = true
            }
            compare(chat.shareNoticeOpen, false)

            scene.flushHeldReplies()
            if (d.then === "queued-turn")
                tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            scene.holdReplies = false
            scene.flushHeldReplies()
            wait(40)
            chat.visible = true
            wait(40)
            compare(chat.shareNoticeMode, "", "no question without another Send")
            tryCompare(composer, "text", "Đọc tệp này", 500)

            // The next Send asks again.
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [refused]
            chat.submit()
            tryCompare(chat, "shareNoticeMode", d.refusal === "ConsentRequired" ? "consent" : "secret", 2000)
        }

        // A Send still held when the sign-out question comes up is not a Send any more.
        function test_a_send_held_across_the_sign_out_question_sends_nothing_data() {
            return [{ tag: "mouse" }, { tag: "space" }]
        }
        function test_a_send_held_across_the_sign_out_question_sends_nothing(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            findComposer(chat, []).text = "Đọc tệp này"
            const send = findByName(chat, "aiSend", [], false)
            scene.sentRequests = []
            if (d.tag === "mouse") {
                mousePress(send)
            } else {
                send.forceActiveFocus(Qt.TabFocusReason)
                keyPress(Qt.Key_Space)
            }
            chat.openShareNotice("signout", null)
            waitForPolish(popupLayout)
            chat.closeShareNotice(true)
            waitForPolish(popupLayout)
            wait(20)
            if (d.tag === "mouse")
                mouseRelease(findByName(chat, "aiSend", [], false))
            else
                keyRelease(Qt.Key_Space)
            wait(40)
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0), [])
        }

        // The narrower "Vẫn gửi" puts "Hủy" where "Đồng ý và gửi" was.
        function test_a_second_click_at_the_same_place_does_not_cancel_the_next_question() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const rest = () => {
                wait(Qt.styleHints.mouseDoubleClickInterval + 60)
                waitForPolish(popupLayout)
                wait(40)
            }
            chat.openShareNotice("consent", { Text: "x", Items: [] })
            rest()
            const consent = findByName(chat, "aiShareConfirm", [], false)
            const at = consent.mapToItem(chat, 4, consent.height / 2)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 1, "chat-a") },
                                   { isError: true, error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } }]
            mouseClick(chat, at.x, at.y)
            tryCompare(chat, "shareNoticeMode", "secret", 2000)
            waitForPolish(popupLayout)
            wait(40)
            const cancel = findByName(chat, "aiShareCancel", [], false)
            verify(cancel.contains(cancel.mapFromItem(chat, at.x, at.y)), "Hủy lies where the click was")
            mouseClick(chat, at.x, at.y)
            compare(chat.shareNoticeMode, "secret", "the second click of a double click")
            // A single click a moment later.
            rest()
            mouseClick(chat, at.x, at.y)
            compare(chat.shareNoticeOpen, false)
        }

        // A file question that has just come up does not take what was meant for the one before.
        function test_a_new_file_question_does_not_take_the_click_before_it_data() {
            return [ { tag: "consent", first: "", open: "consent" },
                     { tag: "secret", first: "", open: "secret" },
                     { tag: "secret-over-consent", first: "consent", open: "secret" },
                     { tag: "secret-after-consent", first: "consent-answered", open: "secret" } ]
        }
        function test_a_new_file_question_does_not_take_the_click_before_it(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const turn = { Text: "x", Items: [] }
            const confirm = () => findByName(chat, "aiShareConfirm", [], false)
            const settle = () => {
                waitForPolish(popupLayout)
                wait(40)
            }
            const rest = () => {
                wait(Qt.styleHints.mouseDoubleClickInterval + 60)
                settle()
            }
            if (d.first === "consent") {
                chat.openShareNotice("consent", turn)
                rest()
            }
            scene.sentRequests = []
            if (d.first === "consent-answered") {
                chat.openShareNotice("consent", turn)
                rest()
                scene.queuedReplies = [{ isError: false, value: viewReply("ready", 1, "chat-a") },
                                       { isError: true, error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } }]
                mouseClick(confirm())
                tryCompare(chat, "shareNoticeMode", "secret", 2000)
                scene.sentRequests = []
            } else {
                chat.openShareNotice(d.open, turn)
            }
            settle()
            mouseClick(confirm())
            compare(scene.sentRequests, [], "the second click of a double click")
            compare(chat.shareNoticeMode, d.open)
            // Nor an Enter still held from the answer before.
            confirm().forceActiveFocus(Qt.TabFocusReason)
            confirm().pressKey({ isAutoRepeat: true })
            compare(scene.sentRequests, [])

            // A single click a moment later.
            rest()
            mouseClick(confirm())
            compare(chat.shareNoticeOpen, false)
            compare(scene.sentRequests[0].indexOf(d.open === "consent" ? "share-accept" : "turn:"), 0)
        }

        function test_a_press_on_one_file_question_released_on_the_next_does_nothing() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            chat.openShareNotice("consent", { Text: "x", Items: [] })
            const rest = () => {
                wait(Qt.styleHints.mouseDoubleClickInterval + 60)
                waitForPolish(popupLayout)
                wait(40)
            }
            rest()
            scene.sentRequests = []
            mousePress(findByName(chat, "aiShareConfirm", [], false))
            chat.openShareNotice("secret", { Text: "x", Items: [] })
            rest()
            mouseRelease(findByName(chat, "aiShareConfirm", [], false))
            compare(scene.sentRequests, [])
            compare(chat.shareNoticeMode, "secret")
        }

        function test_an_answer_counts_only_for_the_question_it_was_given_to_data() {
            return [ { tag: "sign-out-to-consent", asked: "signout", open: "consent" },
                     { tag: "consent-to-sign-out", asked: "consent", open: "signout" },
                     { tag: "consent-to-secret", asked: "consent", open: "secret" } ]
        }
        function test_an_answer_counts_only_for_the_question_it_was_given_to(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            chat.openShareNotice(d.open, d.open === "signout" ? null : { Text: "x", Items: [] })
            scene.sentRequests = []
            findByName(chat, "aiShareNotice", [], false).accepted(d.asked)
            wait(40)
            compare(scene.sentRequests, [])
            compare(chat.shareNoticeMode, d.open)
        }

        function test_a_copy_that_fails_is_said() {
            const t = answerChat()
            const panel = findAgentPanel(t.chat, [])
            const tall = panel.height
            t.broker.override = req => req.indexOf("answer:") === 0 ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            mouseClick(answerButton(t.chat, "answerCopy"))
            tryVerify(() => t.chat.dockNoticeLines.length === 1, 1000)
            compare(t.chat.dockNoticeLines[0], "Không sao chép được.")
            compare(marked(t.chat), false)
            compare(clipboard(), "untouched")
            tryCompare(findByName(t.chat, "aiDockNotice", [], false), "said", "Không sao chép được.", 500)

            t.broker.override = req => undefined
            t.broker.parts[t.broker.chat + ":2"] = ["được rồi"]
            // The notice takes room from the conversation, which only then follows its end
            // again. A click in between lands where the button no longer is.
            const again = answerButton(t.chat, "answerCopy")
            tryVerify(() => panel.height < tall && again.mapToItem(panel, 0, again.height).y <= panel.height, 2000)
            mouseClick(again)
            tryVerify(() => marked(t.chat), 2000)
            compare(t.chat.dockNoticeLines.length, 0, "the old failure is not left standing")
        }

        function test_damaged_chat_is_read_only() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            const attachBtn = findByName(chat, "aiAttach", [], false)
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const sendBtn = findByName(chat, "aiSend", [], false)
            verify(composer && panel && attachBtn && modelChip && sendBtn)
            // Simulated review mode stays hidden until the first non-desktop reply arrives.
            compare(findByName(chat, "aiReviewMode", [], false), null)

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

            const reviewBox = findByName(chat, "aiReviewMode", [], false)
            verify(reviewBox !== null)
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

            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            compare(rHold.state.sent.text, "Đang soạn")
            compare(rHold.state.drafts["chat-a"], undefined)
            compare(rHold.state.sent.state, "sent")
            const rClear = AiDraft.finishComposing(rHold.state)
            compare(rClear.loadComposer, false)
            compare(rClear.state.sent, null)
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
            scene.pollReply = {
                isError: false,
                value: turnReply("opening", { poll: true, view: 2, chat: "chat-b", live: "chat-a", token: "tok-open", extra: { Title: "Cuộc B" } })
            }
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
            scene.pollReply = {
                isError: false,
                value: turnReply("refused-cancelled", { poll: true, view: 2, chat: "chat-b", token: "tok-open", extra: { Title: "Cuộc B" } })
            }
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
            scene.pollReply = { isError: false, value: pollViewReply("login", 1, "", "0:0", null) }
            chat = loadChat(true)
            composer = findComposer(chat, [])
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 1, 2000)
            compare(scene.sentRequests[0], "poll:edit:5:0:0")
            compare(chat.phase, "login", "reloaded tab must accept lower View from restarted broker instead of staying offline")
            compare(chat.viewNo, 1)
            compare(chat.viewedChat, "")
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "Nháp A")

            // Reloaded tab: broker restarts with equal View (5 === 5) and different Chat ("").
            scene.pollReply = null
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

        // The gear was pressed to sign out: its name does not stand beside the question,
        // nor over the answer once the question is gone.
        function test_the_pressed_gear_keeps_its_name_to_itself_around_the_question() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            mouseMove(gear, gear.width / 2, gear.height / 2)
            mouseClick(gear)
            const entry = findByName(chat, "aiLogoutMenuItem", [], true)
            tryVerify(() => entry.visible, 1000)
            // Chosen with the keys: the pointer rests on the gear.
            entry.triggered()
            compare(chat.shareNoticeMode, "signout")
            wait(600)
            compare(gear.tip.visible, false, "beside the question")
            keyClick(Qt.Key_Escape)
            compare(chat.shareNoticeOpen, false)
            tryCompare(gear, "activeFocus", true, 500)
            compare(gear.visualFocus, true, "the ring")
            wait(600)
            compare(gear.tip.visible, false, "after the question")
            mouseMove(scene, 1, 1)
        }

        function test_a_sign_out_notice_that_came_while_hidden_is_said_on_return_data() {
            return [{ tag: "same-view", another: false }, { tag: "another-view-since", another: true }]
        }
        function test_a_sign_out_notice_that_came_while_hidden_is_said_on_return(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const panel = findAgentPanel(chat, [])
            showPage(chat, "ready", 1, "chat-a", question())
            const lockNotice = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            panel.said = ""
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: viewReply("failed", 2, "") },
                { isError: false, value: pollViewReply("failed", 2, "", "1:0", [errorRow(1, lockNotice)]) }
            ]
            verify(chat.enqueue("logout"))
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            // The tab is left while the page is on its way.
            chat.visible = false
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(panel, "lastErrorNotice", lockNotice, 1000)
            compare(panel.said, "", "nothing is said to a hidden tab")
            if (d.another)
                panel.clearAll()
            scene.pollReply = { isError: false, value: pollViewReply("failed", 2, "", "1:0", []) }
            chat.visible = true
            wait(60)
            compare(panel.said, d.another ? "" : lockNotice)
            panel.said = ""
            chat.visible = false
            chat.visible = true
            wait(60)
            compare(panel.said, "", "said once")
            scene.pollReply = null
        }

        // Stop's answer has no rows: whether the page brings a notice is not yet known.
        function test_a_stop_answered_interrupted_waits_for_its_page_data() {
            return [ { tag: "with-notice", notice: "Đã dừng theo yêu cầu.", line: false },
                     { tag: "without-notice", notice: "", line: true } ]
        }
        function test_a_stop_answered_interrupted_waits_for_its_page(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const panel = findAgentPanel(chat, [])
            showPage(chat, "streaming", 1, "chat-a", question())
            const strip = () => findByName(chat, "aiStatusStrip", [], true)
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: viewReply("interrupted", 1, "chat-a") },
                { isError: false, value: pollViewReply("interrupted", 1, "chat-a", "2:0",
                                                       d.notice ? [errorRow(2, d.notice)] : []) }
            ]
            verify(chat.enqueue(chat.stopCommand))
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            wait(40)
            compare(scene.sentRequests[1].indexOf("poll:"), 0, "the page is fetched")
            compare(chat.phase, "interrupted")
            compare(strip().visible, false)
            compare(strip().said, "")

            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(chat, "pageOwed", false, 1000)
            wait(40)
            compare(strip().visible, d.line)
            compare(strip().said, d.line ? chat.interruptedText : "")
            compare(panel.lastErrorNotice, d.notice)
        }

        function test_the_interrupted_notice_lies_on_the_composer_data() {
            return [{ tag: "live", row: true }, { tag: "read-again", row: false }]
        }

        // One width and one gap, whether or not the conversation still holds the broker's notice.
        function test_the_interrupted_notice_lies_on_the_composer(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const blocks = question(d.row ? [errorRow(2, interruptedSentence)] : [])
            showPage(chat, "interrupted", 1, "chat-a", blocks)
            waitForPolish(popupLayout)
            wait(40)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            const composer = findByName(chat, "aiComposer", [], false)
            verify(strip !== null, "no docked notice")
            const at = strip.mapToItem(chat, 0, 0)
            const to = composer.mapToItem(chat, 0, 0)
            compare(at.x, to.x)
            compare(strip.width, composer.width)
            fuzzyCompare(at.y + strip.height + chat.theme.gap, to.y, 0.5)

            const shown = []
            const walk = node => {
                if (!node || node.visible === false)
                    return
                if ((node.textFormat !== undefined && node.text === interruptedSentence) || node.objectName === "aiStripAction")
                    shown.push(node.text)
                const kids = node.children || []
                for (let i = 0; i < kids.length; ++i)
                    walk(kids[i])
            }
            walk(chat)
            compare(shown.sort(), ["Bắt đầu cuộc mới", interruptedSentence])
            // The transcript has said a notice it showed as it came.
            compare(strip.said, d.row ? "" : interruptedSentence)
        }

        // Between the sign-out's answer and its page nothing is known yet but that it is owed.
        function test_a_failed_sign_out_says_only_its_own_notice_and_once() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const panel = findAgentPanel(chat, [])
            showPage(chat, "ready", 1, "chat-a", question())
            const strip = () => findByName(chat, "aiStatusStrip", [], true)
            const lockNotice = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            panel.said = ""
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: viewReply("failed", 2, "") },
                { isError: false, value: pollViewReply("failed", 2, "", "1:0", [errorRow(1, lockNotice)]) }
            ]
            verify(chat.enqueue("logout"))
            scene.flushHeldReplies()
            tryVerify(() => scene.heldCallbacks.length === 1, 1000)
            wait(40)
            compare(chat.phase, "failed")
            compare(strip().visible, false, "no failed line while the page is on its way")
            compare(strip().said, "")

            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(panel, "said", lockNotice, 1000)
            wait(40)
            compare(strip().visible, false)
            compare(strip().said, "")

            panel.said = ""
            scene.queuedReplies = [{ isError: false, value: pollViewReply("failed", 2, "", "1:0", []) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 1000)
            wait(40)
            compare(panel.said, "", "said once")
        }

        function test_failed_sign_out_shows_notice_and_allows_retry() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const composer = findComposer(chat, [])
            const panel = findAgentPanel(chat, [])
            verify(composer && panel)

            showPage(chat, "ready", 1, "chat-a", question([
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Câu trả lời cũ", Message: 2, Status: "done" }]))
            compare(panel.countText("Câu trả lời cũ"), 1)
            composer.text = "Nháp cần xóa"

            // Broker fails LockProfile: replies State "failed" with bumped View and puts notice in panel.
            const lockNotice = "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("failed", 2, "", { Used: 1 }) },
                // The broker's new view has this one row: it refuses a cursor past it.
                { fn: req => req !== "poll:edit:2:0:0" ? { isError: true, error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } }
                    : { isError: false, value: pollViewReply("failed", 2, "", "1:0", [errorRow(1, lockNotice)], { Used: 1 }) } }
            ]
            verify(chat.enqueue("logout"))
            tryVerify(() => !chat.pending && scene.sentRequests.length >= 2, 2000)
            compare(scene.sentRequests[0], "logout")
            compare(scene.sentRequests[1], "poll:edit:2:0:0", "failed logout must poll the bumped View to load retry notice")
            compare(chat.phase, "failed")
            compare(chat.viewNo, 2)
            compare(AiDraft.viewNo, 2)
            compare(AiDraft.get("chat-a").text, "")
            compare(panel.countText("Chưa khóa được lịch sử"), 1, "failed logout notice must be visible in panel")
            compare(panel.countText("Câu trả lời cũ"), 0, "the old conversation is gone")
            compare(chat.dockNoticeLines.length, 0)
            // "Đóng và mở lại" under "Hãy bấm Đăng xuất lại" would say the opposite.
            compare(findByName(chat, "aiStatusStrip", [], false), null)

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
            confirmSignOut(chat)
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)
            compare(scene.sentRequests[0], "logout")
            compare(panel.countText("Chưa khóa được lịch sử"), 0)
        }

        // The broker takes neither a new conversation nor the history from here on.
        function test_after_a_failed_sign_out_only_signing_out_is_left_data() {
            return [{ tag: "sign-out-unfinished", unfinished: true }, { tag: "stopped", unfinished: false }]
        }
        function test_after_a_failed_sign_out_only_signing_out_is_left(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", [errorRow(1, d.unfinished ? chat.signOutUnfinishedText : failedSentence)])
            compare(findByName(chat, "aiHeaderNew", [], false).enabled, !d.unfinished)
            compare(findByName(chat, "aiHeaderHistory", [], false).enabled, !d.unfinished)
            compare(chat.historyAllowed, !d.unfinished)
            if (!d.unfinished)
                return
            scene.sentRequests = []
            compare(chat.newChat(false), false)
            compare(chat.openChat("chat-a"), false)
            compare(scene.sentRequests, [])

            mouseClick(findByName(chat, "aiHeaderSettings", [], false))
            const logoutItem = findByName(chat, "aiLogoutMenuItem", [], true)
            compare(logoutItem.enabled, true)
            scene.queuedReplies = [{ isError: false, value: viewReply("closed", 3, "") }]
            mouseClick(logoutItem)
            confirmSignOut(chat)
            tryVerify(() => !chat.pending && chat.phase === "closed", 2000)
            compare(scene.sentRequests[0], "logout")
        }

        readonly property string unfinishedText: "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."

        // The notice asks for another press on "Đăng xuất" and has the button for it.
        function test_the_unfinished_sign_out_notice_has_its_button_data() {
            const rows = []
            for (const w of [366, 600])
                for (const by of ["pointer", "key"])
                    for (const answer of ["escape", "cancel", "confirm"])
                        rows.push({ tag: by + "-" + answer + "-" + w, byKey: by === "key", answer: answer, w: w })
            return rows
        }
        function test_the_unfinished_sign_out_notice_has_its_button(d) {
            host.width = d.w
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", [errorRow(1, unfinishedText)])
            compare(chat.noticeActions.length, 1)
            compare(chat.noticeActions[0].text, "Đăng xuất")
            compare(chat.noticeActions[0].danger, true)
            const actions = visibleActions(chat)
            compare(actions.length, 1)
            const button = actions[0]
            compare(button.text, "Đăng xuất")
            verify(Qt.colorEqual(button.contentItem.color, chat.theme.error), "red")
            compare(button.contentItem.truncated, false)
            const panel = findAgentPanel(chat, [])
            const inPanel = () => {
                const r = button.mapToItem(panel, 0, 0, button.width, button.height)
                return r.x >= -0.5 && r.x + r.width <= panel.width + 0.5 && r.y >= -0.5 && r.y + r.height <= panel.height + 0.5
            }
            verify(inPanel(), "the button is cut off")

            scene.sentRequests = []
            if (d.byKey) {
                findByName(chat, "transcriptFocus", [], false).forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Tab)
                tryCompare(button, "activeFocus", true, 500)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(button)
            }
            waitForPolish(popupLayout)
            wait(40)
            compare(chat.shareNoticeMode, "signout")
            compare(findByName(chat, "aiShareTitle", [], false).text, "Đăng xuất?")
            // The history cannot be opened any more, so nothing advises to delete it first.
            compare(findByName(chat, "aiShareText", [], false).text, signOutKeptText)
            const cancel = findByName(chat, "aiShareCancel", [], false)
            compare(cancel.activeFocus, true)
            verify(cancel.background.border.width > 0)
            compare(scene.sentRequests.indexOf("logout"), -1, "nothing before the answer")

            if (d.answer === "confirm") {
                if (d.byKey) {
                    keyClick(Qt.Key_Tab)
                    keyClick(Qt.Key_Return)
                } else {
                    confirmSignOut(chat)
                }
                tryVerify(() => scene.sentRequests.indexOf("logout") !== -1, 1000)
                // The button goes with the page: the focus rests where it stays.
                tryCompare(findByName(chat, "aiHeaderSettings", [], false), "activeFocus", true, 500)
                return
            }
            if (d.answer === "escape")
                keyClick(Qt.Key_Escape)
            else if (d.byKey)
                keyClick(Qt.Key_Return)
            else
                mouseClick(cancel)
            compare(chat.shareNoticeOpen, false)
            // Back to the button that asked, with a ring only after a key.
            tryCompare(button, "activeFocus", true, 500)
            compare(button.visualFocus, d.byKey || d.answer === "escape")
            waitForPolish(popupLayout)
            wait(40)
            verify(inPanel(), "the button that has the focus is out of sight")
            compare(scene.sentRequests.indexOf("logout"), -1)
        }

        // The menu asked last, or the button is gone by the time of the answer.
        function test_the_sign_out_question_goes_back_to_the_gear_data() {
            return [{ tag: "menu-under-the-notice", how: "menu" }, { tag: "button-then-menu", how: "both" },
                    { tag: "page-gone", how: "gone" }]
        }
        function test_the_sign_out_question_goes_back_to_the_gear(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", [errorRow(1, unfinishedText)])
            if (d.how !== "menu")
                mouseClick(visibleActions(chat)[0])
            if (d.how === "gone")
                showPage(chat, "ready", 3, "chat-a", question())
            else
                askToSignOut(chat, false)
            compare(chat.shareNoticeMode, "signout")
            mouseClick(findByName(chat, "aiShareCancel", [], false))
            compare(chat.shareNoticeOpen, false)
            tryCompare(findByName(chat, "aiHeaderSettings", [], false), "activeFocus", true, 500)
        }

        // The question is open: its button must not take the keys out of it.
        function test_a_second_press_gives_the_focus_back_to_the_question_data() {
            return [{ tag: "pointer", first: "button", again: "pointer" },
                    { tag: "key", first: "button", again: "key" },
                    { tag: "asked-by-the-menu", first: "menu", again: "pointer" }]
        }
        function test_a_second_press_gives_the_focus_back_to_the_question(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", [errorRow(1, unfinishedText)])
            const button = visibleActions(chat)[0]
            if (d.first === "menu")
                askToSignOut(chat, false)
            else
                mouseClick(button)
            waitForPolish(popupLayout)
            wait(40)
            const cancel = findByName(chat, "aiShareCancel", [], false)
            compare(cancel.activeFocus, true)
            const panel = findAgentPanel(chat, [])
            const r = button.mapToItem(panel, 0, 0, button.width, button.height)
            verify(r.y >= -0.5 && r.y + r.height <= panel.height + 0.5, "the button is out of sight")
            if (d.again === "pointer") {
                mouseClick(button)
            } else {
                button.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
            }
            tryCompare(cancel, "activeFocus", true, 500)
            verify(cancel.background.border.width > 0)
            compare(chat.shareNoticeMode, "signout")
            scene.hostEscapes = 0
            keyClick(Qt.Key_Escape)
            compare(chat.shareNoticeOpen, false)
            compare(scene.hostEscapes, 0, "Esc went past the question")
            // Who asked first is still where the focus goes back to.
            const back = d.first === "menu" ? findByName(chat, "aiHeaderSettings", [], false) : button
            tryCompare(back, "activeFocus", true, 500)
        }

        function test_the_sign_out_button_goes_with_its_notice_data() {
            return [{ tag: "a-later-notice" }, { tag: "a-later-message" }, { tag: "the-broker-is-lost" },
                    { tag: "signed-in-again" }, { tag: "offline" }, { tag: "closed" }]
        }
        function test_the_sign_out_button_goes_with_its_notice(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "failed", 2, "", [errorRow(1, unfinishedText)])
            compare(visibleActions(chat).map(b => b.text), ["Đăng xuất"])
            // Rows that are added after the one there.
            const more = (state, rows) => {
                scene.queuedReplies = [{ isError: false,
                    value: pollViewReply(state, 2, "", (1 + rows.length) + ":0", rows) }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                waitForPolish(popupLayout)
                wait(40)
            }
            if (d.tag === "a-later-notice")
                more("failed", [errorRow(2, "Không đọc được trả lời.")])
            else if (d.tag === "a-later-message")
                more("failed", [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Sau đó" }])
            else if (d.tag === "the-broker-is-lost")
                chat.disconnected()
            else if (d.tag === "signed-in-again")
                showPage(chat, "ready", 3, "chat-a", question())
            else
                more(d.tag, [])
            waitForPolish(popupLayout)
            wait(40)
            const panel = findAgentPanel(chat, [])
            if (d.tag === "offline" || d.tag === "closed") {
                compare(chat.phase, d.tag)
                compare(panel.countText(unfinishedText), 1, "the notice is still there")
            }
            compare(chat.noticeActions, [])
            compare(visibleActions(chat).filter(b => b.text === "Đăng xuất"), [])
        }

        // The button belongs to the notice and changes no strip of the dock.
        function test_the_sign_out_button_leaves_the_strip_as_it_was() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 2, "chat-a", [errorRow(1, unfinishedText)], { Access: "ended" })
            compare(findByName(chat, "aiStatusStrip", [], false).text,
                    "Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này.")
            compare(visibleActions(chat).map(b => b.text), ["Đăng xuất", "Bắt đầu cuộc mới"])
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 20, "chat-a", { Access: "ended" }) },
                { isError: false, value: pollViewReply("ready", 20, "chat-a", "0:0", null, { Access: "ended" }) }
            ]
            verify(chat.openChat("chat-a"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-a", 2000)
            composer.text = "Nháp A"
            AiDraft.set("chat-b", "Nháp B", 2)
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            compare(composer.text, "")
            compare(AiDraft.get("chat-a").text, "")
            compare(AiDraft.sent.text, "Gửi IME")
            verify(AiDraft.sent !== null, "AiDraft.sent must stay alive while clear is deferred for IME")
            compare(AiDraft.sent.state, "sent")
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
                { state: "ready", access: "ended", used: 1, name: "Gemini 4 Hydrogen · Medium, đã khóa" },
                { state: "ready", access: "damaged", used: 1, name: "Gemini 4 Hydrogen · Medium, đã khóa" },
                { state: "ready", access: "failed", used: 1, name: "Gemini 4 Hydrogen · Medium, đã khóa" },
                { state: "streaming", access: "ended", used: 1, name: "Gemini 4 Hydrogen · Medium, đã khóa", live: "chat-live" },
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
                compare(modelChip.Accessible.name, row.name, tag + " accessible name says the model, and that it is locked")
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
                        check({ shownKey: "turn:k1", newText: "", draftAt: { "turn:k1": "" }, sent: true }),
                        reply({ View: 1, Chat: "", Turn: { Token: "k1", State: "opening" } }, "turn:k1", false),
                        check({ shownKey: "turn:k1", newText: "", draftAt: { "turn:k1": "" }, shouldScroll: false }),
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
                        reply({ View: 5, Chat: "c5", Live: "c5", Turn: { Token: "k1", State: "sent" } }, "poll:5:0:0", true, false, "T1"),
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
                        reply({ View: 2, Chat: "cB", Live: "cLive", Turn: { Token: "k1", State: "sent" } }, "poll:2:0:0", false, false, "T1"),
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
                        check({ shownKey: "new", newText: "", draftAt: { "turn:k7": "" }, loadComposer: true }),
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
                        check({ shownKey: "new", newText: "CA", draftAt: { cA: "", "turn:k1": "" }, loadComposer: true }),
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
                        check({ shownKey: "new", newText: "", draftAt: { cA: "" }, sent: true }),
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
                        check({ loadComposer: false, shouldScroll: true, draftAt: { "turn:kI1": "" }, sent: true }),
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
                        finishIme("I2"),
                        check({ shownKey: "c2", draftAt: { c2: "I2x", "turn:kI2": "" }, sent: false }),
                        // 3. Restart merge while composing on "new" does not clobber older text.
                        reply({ View: 3, Chat: "" }, "chat-new", false),
                        setText("I3", 2),
                        send("kI3", "I3", ""),
                        reply({ View: 4, Chat: "", Turn: { Token: "kI3", State: "opening" } }, "chat-new", false),
                        setText("C4", 2),
                        reply({ View: 1, Chat: "" }, "poll:0:0", true, true),
                        check({ loadComposer: false, composerKey: "new", draftAt: { "turn:kI3": "", "new": "C4" } }),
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
                        check({ shownKey: "new", newText: "N1", draftAt: { cA: "" }, sent: true }),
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
                        check({ draftAt: { cA: "" }, sent: true }),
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
                    const held = st.sent ? st.sent.text.split("\n\n").filter(x => x === atom).length : 0
                    compare(countOccurrences(st.drafts, atom) + held, want,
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
                    compare(res.state.sent.text, st.sent ? st.sent.text : step.text)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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

        function test_lostTurnSurvivesAnotherSend_data() {
            return [{ tag: "stored", stored: true }, { tag: "absent", stored: false }]
        }

        function test_lostTurnSurvivesAnotherSend(d) {
            let st = AiDraft.emptyState()
            const page = (view, chat, turn) => {
                st = AiDraft.resolveDraftReply(st, { View: view, Chat: chat, Turn: turn }, "poll", false, false).state
            }
            page(1, "a")
            st = AiDraft.beginTurn(st, "one", "trước", "a").state
            st.drafts.a = { text: "sau", cursor: 3 }
            st = AiDraft.loseTurn(st, false).state
            page(2, "b")
            st.drafts.b = { text: "khác", cursor: 4 }
            st = AiDraft.beginTurn(st, "two", "khác", "b").state
            page(2, "b", { Token: "two", State: "sent" })
            page(3, "a")
            verify(st.sent && st.sent.state === "lost" && st.sent.token === "one")
            st = AiDraft.settleLost(st, d.stored, false).state
            compare(st.drafts.a.text, d.stored ? "sau" : "trước\n\nsau")
            compare(Object.keys(st.drafts), ["a"])
        }

        function test_consentResendsOnlyOriginal() {
            let st = AiDraft.beginTurn(AiDraft.emptyState(), "k", "câu", "").state
            st.drafts[st.composerKey] = { text: "sau", cursor: 3 }
            const question = AiDraft.abortTurn(st, false, true).state
            compare(AiDraft.abortTurn(question, false).state.drafts.new.text, "câu\n\nsau")
            st = AiDraft.beginTurn(question, "k", "câu", "").state
            const sent = AiDraft.resolveDraftReply(st, { State: "streaming" }, "turn:k", false, false)
            compare(sent.state.drafts.new.text, "sau")
            compare(AiDraft.abortTurn(st, false).state.drafts.new.text, "câu\n\nsau")
        }

        // Each numbered word must end up in exactly one place in its conversation.
        function test_message_conservation_data() {
            return ["question", "edited", "equal", "mixed", "edit", "cancel edit", "queue", "queue mixed"].map(tag => ({ tag: tag }))
        }

        function test_message_conservation(d) {
            let seed = 91
            const random = n => (seed = seed * 48271 % 2147483647) % n
            for (let run = 0; run < (d.tag === "mixed" ? 300 : (d.tag === "queue mixed" ? 120 : 1)); ++run) {
                let st = AiDraft.emptyState()
                let view = 1, chat = "", composing = false, lost = false
                let pending = null, returned = false, edited = false
                const expected = [], actual = []
                const record = (key, text) => {
                    for (const word of text.split("\n\n"))
                        actual.push(key + "/" + word)
                }
                const page = (state, req = "poll") => {
                    const turn = pending && !lost ? { Token: pending.token, State: state || "opening" } : null
                    st = AiDraft.resolveDraftReply(st, { View: view, Chat: chat, State: req === "logout"
                        ? "disconnected" : "idle", Turn: turn }, req, false, composing).state
                }
                const type = (word, before = AiDraft.textAt(st, st.composerKey)) => {
                    const key = st.composerKey
                    if (returned && pending && key === pending.key)
                        edited = true
                    const text = before ? before + "\n\n" + word : word
                    for (const part of word.split("\n\n"))
                        expected.push((key.startsWith("turn:") ? "new" : key) + "/" + part)
                    st.drafts[key] = { text: text, cursor: text.length }
                }
                const end = () => {
                    composing = false
                    st = AiDraft.finishComposing(st).state
                }
                const outcome = stored => {
                    if (!pending)
                        return
                    if (stored) {
                        record(pending.chat || "new", pending.text)
                        // Editing a returned message creates an independent draft.
                        if (edited) {
                            for (const part of pending.text.split("\n\n"))
                                expected.push((pending.chat || "new") + "/" + part)
                        }
                    }
                    if (lost) {
                        chat = pending.chat
                        ++view
                        page()
                        st = AiDraft.settleLost(st, stored, composing).state
                    } else {
                        page(stored ? "sent" : "refused")
                    }
                    pending = null
                    lost = returned = edited = false
                }
                const send = tok => {
                    st = AiDraft.beginTurn(st, tok, AiDraft.textAt(st, st.composerKey), chat).state
                    pending = st.sent
                }
                const accept = () => {
                    st = AiDraft.abortTurn(st, false, true).state
                    st = AiDraft.beginTurn(st, pending.token, pending.text, pending.chat).state
                }
                const lose = () => {
                    if (pending && !composing && pending.key === st.composerKey && !AiDraft.textAt(st, pending.key))
                        returned = true
                    st = AiDraft.loseTurn(st, composing).state
                    lost = Boolean(pending)
                }
                page()
                if (d.tag === "queue") {
                    chat = "a"
                    page()
                    const receive = (fields, req = "poll:0:0") => {
                        st = AiDraft.resolveDraftReply(st, Object.assign({ View: view, Chat: chat,
                            CanQueue: true, Run: "one" }, fields), req, false, composing).state
                    }
                    for (let word of ["B", "C", "D"]) {
                        type(word)
                        st = AiDraft.beginQueue(st, word, word, chat, "one", []).state
                        compare(st.sent, null)
                        compare(AiDraft.textAt(st, chat), "")
                    }
                    type("draft")
                    receive({ QueueHeld: true, Queue: [{ Token: "B" }, { Token: "C" }, { Token: "D" }] })
                    compare(st.queued.length, 3)
                    // Unrelated ready statuses omitting Queue must never wipe confirmed queued messages.
                    receive({ State: "ready" }, "chat-open:" + chat)
                    compare(st.queued.length, 3)
                    receive({ State: "ready" }, "poll:0:0")
                    compare(st.queued.length, 3)
                    receive({ State: "ready", Next: "2:0", Blocks: [] }, "poll:edit:" + view + ":2:0")
                    compare(st.queued.length, 3)
                    receive({ Turn: { Token: "B", State: "sent" } })
                    record(chat, "B")
                    composing = true
                    receive({ Dropped: { Token: "C", Text: "C" } })
                    compare(AiDraft.textAt(st, chat), "draft")
                    type("word")
                    end()
                    compare(AiDraft.textAt(st, chat), "C\n\ndraft\n\nword")
                    receive({ Run: "two" })
                    compare(st.queued.length, 0)
                    // Switch to a clean chat so E..J start with an empty composer draft.
                    chat = "b"
                    ++view
                    page()
                    // Multiple completed messages cleared by Turn naming the later one.
                    for (let word of ["E", "F"]) {
                        type(word)
                        st = AiDraft.beginQueue(st, word, word, chat, "two", []).state
                    }
                    receive({ Run: "two", State: "streaming", Queue: [{ Token: "E" }, { Token: "F" }] })
                    compare(st.queued.length, 2)
                    receive({ Run: "two", State: "ready", Turn: { Token: "F", State: "sent" } })
                    compare(st.queued.length, 0)
                    record(chat, "E")
                    record(chat, "F")
                    // Explicit Queue:[] clears confirmed entries.
                    type("G")
                    st = AiDraft.beginQueue(st, "G", "G", chat, "two", []).state
                    receive({ Run: "two", State: "streaming", Queue: [{ Token: "G" }] })
                    receive({ Run: "two", State: "ready", Queue: [] })
                    compare(st.queued.length, 0)
                    record(chat, "G")
                    // Reopened tab 0:0 page omitting Queue clears confirmed entries (panel.go sends Queue if non-empty).
                    type("H")
                    st = AiDraft.beginQueue(st, "H", "H", chat, "two", []).state
                    receive({ Run: "two", State: "streaming", Queue: [{ Token: "H" }] })
                    receive({ Run: "two", State: "ready", Next: "4:0", Blocks: [] }, "poll:edit:0:0")
                    compare(st.queued.length, 0)
                    record(chat, "H")
                    // Hidden tab catching up after multiple completed messages plus another turn (Queue omitted).
                    for (let word of ["I", "J"]) {
                        type(word)
                        st = AiDraft.beginQueue(st, word, word, chat, "two", []).state
                    }
                    receive({ Run: "two", State: "streaming", Queue: [{ Token: "I" }, { Token: "J" }] })
                    receive({ Run: "two", State: "ready", Next: "8:0",
                        Blocks: [{ ID: 5, Role: "user", Text: "I" }, { ID: 6, Role: "user", Text: "J" }] },
                        "poll:edit:" + view + ":4:0")
                    compare(st.queued.length, 0)
                    record(chat, "I")
                    record(chat, "J")
                } else if (d.tag === "queue mixed") {
                    let runTag = "run1"
                    let brokerQueue = []
                    let queueChat = ""
                    let queueView = 0
                    let held = false
                    let openingHead = ""
                    chat = "a"
                    page()
                    const receive = (fields, req = "poll:0:0") => {
                        const msg = Object.assign({ View: view, Chat: chat, CanQueue: true, Run: runTag }, fields)
                        if (held && brokerQueue.length > 0 && queueChat === chat && (queueChat !== "" || queueView === view))
                            msg.QueueHeld = true
                        st = AiDraft.resolveDraftReply(st, msg, req, false, composing).state
                    }
                    for (let step = 1; step <= 40; ++step) {
                        const op = random(11)
                        if (op < 2 && !composing) {
                            type("w" + step)
                        } else if (op === 2 && !composing) {
                            composing = true
                        } else if (op === 3 && composing) {
                            type("ime" + step)
                            end()
                        } else if (op === 4 && !composing && brokerQueue.length < 5 && (brokerQueue.length === 0 || (queueChat === chat && (queueChat !== "" || queueView === view)))) {
                            type("q" + step)
                            const body = AiDraft.textAt(st, st.composerKey)
                            const tok = "qt" + run + "-" + step
                            st = AiDraft.beginQueue(st, tok, body, chat, runTag, [], { view: view }).state
                            compare(st.sent, null)
                            compare(AiDraft.textAt(st, st.composerKey), "")
                            if (random(4) === 0) {
                                // Simulated refusal restores text.
                                st = AiDraft.abortQueue(st, tok, composing, true).state
                            } else {
                                if (brokerQueue.length === 0) {
                                    queueChat = chat
                                    queueView = view
                                }
                                brokerQueue.push({ token: tok, text: body, chat: chat, view: view })
                                receive({ State: held ? "ready" : "streaming", Queue: brokerQueue.map(m => ({ Token: m.token })) }, "queue:" + tok)
                            }
                        } else if (op === 5 && brokerQueue.length > 0 && queueChat === chat && (queueChat !== "" || queueView === view)) {
                            // Start head (either opening->sent or opening->refused->held).
                            const head = brokerQueue[0]
                            if (random(3) === 0) {
                                openingHead = head.token
                                receive({ State: "connecting", Turn: { Token: head.token, State: "opening" } })
                                held = true
                                openingHead = ""
                                receive({ State: "ready", QueueHeld: true, Turn: { Token: head.token, State: "refused", Reason: "cancelled" } })
                            } else {
                                brokerQueue.shift()
                                if (brokerQueue.length === 0)
                                    held = false
                                openingHead = ""
                                receive({ State: "streaming", Turn: { Token: head.token, State: "sent" }, Queue: brokerQueue.map(m => ({ Token: m.token })) })
                                record(head.chat || "new", head.text)
                            }
                        } else if (op === 6 && brokerQueue.length > 0 && queueChat === chat && (queueChat !== "" || queueView === view)) {
                            // Drop a waiting entry.
                            const idx = random(brokerQueue.length)
                            const victim = brokerQueue.splice(idx, 1)[0]
                            if (brokerQueue.length === 0)
                                held = false
                            receive({ State: held ? "ready" : "streaming", Dropped: { Token: victim.token, Text: victim.text }, Queue: brokerQueue.map(m => ({ Token: m.token })) }, "queue-drop:" + victim.token)
                        } else if (op === 7 && brokerQueue.length > 0) {
                            // Hold queue.
                            held = true
                            receive({ State: "ready" })
                        } else if (op === 8) {
                            // Helper gone (new Run): recovers every queued entry to its own chat.
                            runTag = "run" + (step + 1)
                            brokerQueue = []
                            held = false
                            openingHead = ""
                            receive({ State: "ready" })
                            compare(st.queued.length, 0)
                        } else if (op === 9) {
                            // Switch conversation without losing queued messages.
                            chat = chat === "a" ? "b" : "a"
                            ++view
                            receive({ State: (brokerQueue.length > 0 && !held) ? "streaming" : "ready" }, "chat-open:" + chat)
                        } else if (op === 10 && brokerQueue.length === 0 && !composing && !AiDraft.textAt(st, "new")) {
                            // Brand-new chat gets its ID after a message is queued on it.
                            chat = ""
                            ++view
                            receive({ State: "ready" }, "chat-new")
                            const w = "newq" + step
                            type(w)
                            const tok = "nt" + run + "-" + step
                            st = AiDraft.beginQueue(st, tok, w, "", runTag, [], { view: view }).state
                            brokerQueue.push({ token: tok, text: w, chat: "", view: view })
                            queueChat = ""
                            queueView = view
                            receive({ State: "connecting", Queue: [{ Token: tok }] }, "queue:" + tok)
                            // Helper assigns ID "c" on same view.
                            const assigned = "c"
                            for (let i = 0; i < expected.length; ++i) {
                                if (expected[i] === "new/" + w)
                                    expected[i] = assigned + "/" + w
                            }
                            chat = assigned
                            queueChat = assigned
                            brokerQueue[0].chat = assigned
                            receive({ State: "streaming" })
                            compare(st.queued[0].chat, assigned)
                        }
                    }
                    // Helper gone at the end recovers all remaining queued messages to their chats.
                    end()
                    st = AiDraft.recoverQueued(st, false).state
                    compare(st.queued.length, 0)
                } else if (d.tag === "edit" || d.tag === "cancel edit") {
                    chat = "a"
                    page()
                    type("draft")
                    st = AiDraft.beginEdit(st, chat, 2, "correction").state
                    if (d.tag === "cancel edit") {
                        st = AiDraft.endEdit(st, chat, false).state
                    } else {
                        expected.push("a/correction")
                        send("edit")
                        compare(pending.edits, 2)
                        type("next")
                        accept()
                        lose()
                        outcome(true)
                    }
                    compare(Object.keys(st.aside), [])
                } else if (d.tag !== "mixed") {
                    type("one")
                    send("first")
                    if (d.tag === "question") {
                        type("two", "")
                        accept()
                        compare(AiDraft.textAt(st, st.composerKey), "two")
                        type("three")
                        outcome(true)
                    } else if (d.tag === "edited") {
                        lose()
                        type("edit")
                        outcome(false)
                    } else {
                        type(pending.text, "")
                        outcome(true)
                    }
                }
                for (let step = 1; d.tag === "mixed" && step <= 60; ++step) {
                    const op = random(16)
                    if (op < 3 && !composing) {
                        type("w" + step)
                    } else if (op === 3) {
                        composing = true
                    } else if (op === 4 && composing) {
                        type("ime" + step)
                        end()
                    } else if (op === 5 && !composing && !st.sent && AiDraft.textAt(st, st.composerKey)) {
                        send("t" + step)
                    } else if (op === 6 || op === 7) {
                        outcome(op === 6)
                    } else if (op === 8 || op === 9) {
                        if (op === 9)
                            end()
                        lose()
                    } else if (op === 13 && pending && !lost && !composing && st.composerKey === pending.key) {
                        accept()
                    } else if (op === 14 && pending && !composing && st.composerKey === pending.key) {
                        type(pending.text)
                    } else if (op === 15 && returned && !composing && st.composerKey === pending.key) {
                        type("edit" + step)
                    } else if (op >= 10 && op <= 12) {
                        chat = op === 10 ? (chat === "a" ? "b" : "a") : ""
                        ++view
                        page(op === 12 ? "refused" : "", op === 12 ? "logout" : "chat-open")
                        if (op === 12 && !lost)
                            pending = null
                    }
                }
                outcome(false)
                end()
                for (const key in st.drafts)
                    record(key, st.drafts[key].text)
                compare(actual.sort(), expected.sort(), "run " + run)
            }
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
            let restoring = []
            const restore = names => {
                for (const name of names) {
                    atoms[name].state = "live"
                    ++atoms[name].copies
                }
            }
            let waiting = "" // a turn key whose text moves when the composition ends
            let carriedFrom = "" // carried while composing: its text moves when that ends
            let turn = null // { token, chat, view, key, atoms, text }
            let last = null

            const textAt = (k) => st.drafts[k] ? st.drafts[k].text : ""
            const atomsIn = (text) => text.length ? text.split("\n\n") : []
            const screen = () => panel.chat
                || (turn && turn.chat === "" && turn.view === panel.view ? turn.key : "new")
            const load = (res) => {
                st = res.state
                if (!st.sent) {
                    restore(restoring)
                    restoring = []
                }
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
                // A refusal restores the original even after a second draft was typed.
                if (kind !== "sent") {
                    if (st.sent && st.sent.state === "refused")
                        restoring = turn.atoms
                    else
                        restore(turn.atoms)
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
                    if (panel.chat)
                        carriedFrom = ""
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
            const homesOf = (key) => {
                const home = moved[key] || key
                return home === carriedFrom ? [home, "new"] : [home]
            }
            const write = (text, key) => {
                const old = atomsIn(shown)
                for (let i = 0; i < old.length; ++i)
                    if (--atoms[old[i]].copies === 0)
                        atoms[old[i]].state = "gone"
                shown = text
                const parts = atomsIn(text)
                for (const part of parts)
                    atoms[part] = { state: "live", homes: homesOf(key), copies: 0 }
                for (const part of parts)
                    ++atoms[part].copies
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
                        if (c !== a.copies)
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
                if (turn && (!st.sent || st.sent.text !== turn.text || st.sent.token !== turn.token))
                    return "missing turn backup"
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
                if (turn && !again) {
                    if (JSON.stringify([st.drafts, st.sent]) !== before)
                        return "Send did something while a turn is unsettled"
                    return ""
                }
                if (!st.sent || st.sent.token !== tok)
                    return "the turn was not recorded"
                turn = { token: tok, chat: chat, view: panel.view, key: chat || "turn:" + tok,
                         atoms: atomsIn(text), text: text }
                for (const name of turn.atoms) {
                    atoms[name].state = "sent"
                    atoms[name].copies = 0
                }
                delete moved[turn.key]
                if (waiting === turn.key)
                    waiting = ""
                if (!chat) {
                    for (const name in atoms) {
                        if ((atoms[name].state === "live" || turn.atoms.includes(name)) && atoms[name].homes.indexOf("new") !== -1)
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
                    log.push("  D-Bus com.macosglass.IslandAI1 error")
                    const retry = !again && accept && rnd(2) === 0
                    load(AiDraft.abortTurn(st, composing, retry))
                    if (retry)
                        return check() || send(chat, text, tok)
                    settle("unknown", {})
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
                carriedFrom = ""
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
                            if (composing)
                                carriedFrom = from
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
                    load(res)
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

        // Hold the cursor reset event to exercise cancellation while it is pending.
        Component {
            id: delayedInput
            QtObject {
                property bool inputMethodComposing: true
                property string preeditText: ""
                property int cursorPosition: -1
            }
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
            chat.composerInput = delayedInput.createObject(chat, { preeditText: preedit })
            compare(chat.composing, preedit.length > 0)
            waitForPolish(popupLayout)
            scene.sentRequests = []
            scene.queuedReplies = standInBroker(1, "chat-a", [])
            return chat
        }

        // What an input method does when it commits.
        function commit(chat, text) {
            findComposer(chat, []).text = text
            chat.composerInput.preeditText = ""
            chat.composerInput.inputMethodComposing = false
            wait(0)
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
            chat.composerInput.preeditText = "câu sau"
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
                { tag: "shift-enter" },
                { tag: "sign-out-asked-and-cancelled" },
                { tag: "sign-out-asked-word-ends-under-it" }
            ]
        }

        function test_send_while_composing_is_forgotten(d) {
            const chat = composingChat("", "chào")
            const composer = findComposer(chat, [])
            if (d.tag === "shift-enter") {
                composer.handleEnter({ modifiers: Qt.ShiftModifier, accepted: true, isAutoRepeat: false }, true)
                commit(chat, "chào")
            } else if (d.tag.indexOf("sign-out-") === 0) {
                mouseClick(findByName(chat, "aiSend", [], false))
                askToSignOut(chat, false)
                if (d.tag === "sign-out-asked-and-cancelled")
                    mouseClick(findByName(chat, "aiShareCancel", [], false))
                waitForPolish(popupLayout)
                commit(chat, "chào")
            } else {
                mouseClick(findByName(chat, "aiSend", [], false))
                if (d.tag === "types-on") {
                    chat.composerInput.preeditText = "chào b"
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
            chat.composerInput.preeditText = "câu sau"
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
            compare(chat.composing, false)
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
                                              error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } })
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
            compare(chat.composing, false)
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
            scene.queuedReplies = standInBroker(1, d.chatId, ["com.macosglass.IslandAI1.Error.ConsentRequired"])
            chat.submit()
            chat.preedit = "thêm"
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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
            compare(scene.sentRequests[0], "poll:edit:1:0:0", "the page is cleared, so it must be read from the start")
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
            compare(composer.text, "")
            compare(AiDraft.sent.text, "Câu một")
            compare(AiDraft.get("chat-a").text, "")
            verify(findByName(chat, "pendingUserBubble", [], false) !== null)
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
                        return { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } }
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

            chat.preedit = "thêm"
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, "", "0:0", null) }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.viewNo === 1, 2000)
            compare(composer.text, "", "a reply must not rewrite a composing composer")
            compare(findByName(chat, "pendingUserBubble", [], false), null)
            composer.text = "thêm"
            chat.preedit = ""
            wait(0)
            compare(composer.text, "Câu\n\nthêm", "the committed word must stay")
            compare(AiDraft.get("new").text, "Câu\n\nthêm")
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
            scene.queuedReplies = [{ fn: function(req) {
                tokA = JSON.parse(req.slice(5)).Token
                return { isError: false, value: turnReply("opening", { view: 2, chat: "chat-a", token: tokA }) }
            } }]
            chat.phase = "ready"
            chat.submit()
            tryVerify(() => !chat.pending && tokA.length > 0, 2000)
            chat.preedit = "thêm"
            scene.queuedReplies = [{ isError: false, value: turnReply("done", { poll: true, view: 2, chat: "chat-a", token: tokA }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 3, "chat-c") },
                { isError: false, value: pollViewReply("ready", 3, "chat-c", "0:0", null) }
            ]
            verify(chat.openChat("chat-c"))
            tryVerify(() => !chat.pending && chat.viewedChat === "chat-c", 2000)
            chat.preedit = ""
            wait(0)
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
                Rev: o.rev !== undefined ? o.rev : 0,
                Run: o.run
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
            const transcript = waitForTranscriptAtTail(transcriptPanel, 42)
            const tailTimer = findByName(transcriptPanel, "tailLayout", [], true)
            const tailY = transcript.contentY
            transcript.contentY = transcript.originY + 42
            tryCompare(transcriptPanel, "atTail", false, 1000)
            tryVerify(() => !isPolishScheduled(transcript) && !tailTimer.running, 1000)
            compare(transcriptPanel.atTail, false, "simulated scroll must stay off tail")
            verify(transcript.contentY < tailY - 1, "simulated scroll must move away from tail")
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
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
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

        function historyFullDataset(liveIndex) {
            const s = Drawing.states["history-light-600"]
            const older = Drawing.states["history-older-light-600"]
            const groupOf = i => {
                if (i === 0) return "pinned"
                if (i === 1) return "today"
                if (i >= 2 && i <= 4) return "yesterday"
                if (i === 5) return "week"
                if (i >= 6 && i <= 7) return "month"
                return "2026-11"
            }
            const titles = {
                0: s.rowTitle0.text,
                1: s.rowTitle1.text,
                2: s.rowTitle2.text,
                3: s.rowTitle3.text,
                4: s.rowTitle4.text,
                5: older.rowTitle5.text,
                6: older.rowTitle6.text,
                7: older.rowTitle7.text,
                8: older.rowTitle8.text,
                9: older.rowTitle9.text
            }
            const times = {
                0: "20:48", 1: "14:32", 2: "17:05", 3: "13:45", 4: "08:25",
                5: "09:20", 6: "16:30", 7: "11:21", 8: "11:12", 9: "10:04"
            }
            const rows = []
            for (let i = 0; i < 21; ++i) {
                const n = i === 0 ? 2 : (i === 1 ? 1 : (i + 1))
                rows.push(historyRowObj(n, titles[i] || ("Cuộc trò chuyện " + (i + 1)), groupOf(i), {
                    time: times[i] || "09:00",
                    pinned: i === 0,
                    state: i === liveIndex ? "live" : (i === 1 ? "current" : "")
                }))
            }
            return rows
        }

        function visibleHistoryRows(page, root) {
            const out = []
            const seen = []
            const walk = node => {
                if (!node || seen.indexOf(node) !== -1) return
                seen.push(node)
                if (node.objectName === "aiHistoryRow" && node.visible) out.push(node)
                if (node.contentItem) walk(node.contentItem)
                for (let i = 0; node.data && i < node.data.length; ++i) walk(node.data[i])
                for (let i = 0; node.children && i < node.children.length; ++i) walk(node.children[i])
            }
            walk(page)
            out.sort((a, b) => a.mapToItem(root, 0, 0).y - b.mapToItem(root, 0, 0).y)
            return out
        }

        function findGlyphInItem(node) {
            if (!node) return null
            if (node.paths !== undefined) return node
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const found = findGlyphInItem(node.children[i])
                if (found) return found
            }
            if (node.contentItem && node.contentItem !== node)
                return findGlyphInItem(node.contentItem)
            return null
        }

        function findMenuRowItems(menu) {
            const out = []
            const walk = node => {
                if (!node) return
                if (node instanceof T.ItemDelegate && node.visible && node.text !== ""
                        && node.Accessible.role === Accessible.MenuItem)
                    out.push(node)
                for (let i = 0; node.children && i < node.children.length; ++i)
                    walk(node.children[i])
            }
            if (menu && menu.contentItem)
                walk(menu.contentItem)
            return out
        }

        function findMenuRuleItems(menu) {
            const out = []
            const walk = node => {
                if (!node) return
                if (node instanceof Rectangle && node.visible && node.height === 1 && node.width > 10)
                    out.push(node)
                for (let i = 0; node.children && i < node.children.length; ++i)
                    walk(node.children[i])
            }
            if (menu && menu.contentItem)
                walk(menu.contentItem)
            return out
        }

        function findTextInItem(node, wanted) {
            if (!node) return null
            if (node.text !== undefined && node.font !== undefined && node.visible && node.text === wanted)
                return node
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const found = findTextInItem(node.children[i], wanted)
                if (found) return found
            }
            return null
        }

        function test_history_matches_drawing_data() {
            return drawnStates([
                "history", "history-older", "history-search", "no-results",
                "history-empty", "loading", "history-error", "history-menu",
                "archive", "archive-menu", "elsewhere",
                "row-menu", "pinned-menu", "running-menu",
                "rename", "rename-empty", "archived", "delete-one"
            ])
        }

        function test_history_matches_drawing(d) {
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const chat = loadDrawn(d)
            const byName = name => findByName(chat, name, [], false)
            chat.transportEnabled = true
            const isActionState = ["row-menu", "pinned-menu", "running-menu", "rename", "rename-empty", "archived", "delete-one"].indexOf(d.of) !== -1
            let extra = Object.assign({ Title: "Lịch sử", Rev: 1 }, sampleCatalog())
            let replyState = "ready"
            if (d.of === "elsewhere") {
                replyState = "streaming"
                extra.Live = hexId(99)
                extra.Access = "open"
            } else if (d.of === "running-menu") {
                replyState = "streaming"
                extra.Live = hexId(3)
                extra.Access = "open"
            }
            const viewedId = d.of === "running-menu" ? hexId(3) : hexId(1)
            scene.queuedReplies = [{ isError: false, value: pollViewReply(replyState, 2, viewedId, "0:0", null, extra) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            if (d.of === "elsewhere" || d.of === "running-menu") {
                const pt = findTimers(chat, [], []).find(t => t.objectName === "aiPollTimer")
                if (pt)
                    pt.stop()
            }

            const sampleRows = isActionState || d.of === "elsewhere"
                ? historyFullDataset(d.of === "running-menu" ? 2 : -1)
                : [
                    historyRowObj(2, "Lịch đi Đà Lạt cuối tuần", "pinned", { time: "20:48", pinned: true }),
                    historyRowObj(1, "Lọc tên trùng trong Python", "today", { time: "14:32", state: "current" })
                ]
            if (d.of === "loading") {
                scene.holdReplies = true
                scene.queuedReplies = [{ isError: false, value: historyListJson(sampleRows, { rev: 1 }) }]
            } else if (d.of === "history-error") {
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.HistoryError" } }]
            } else if (d.of === "history-empty") {
                scene.queuedReplies = [{ isError: false, value: historyListJson([], { rev: 1 }) }]
            } else {
                scene.queuedReplies = [{ isError: false, value: historyListJson(sampleRows, { rev: 1, archived: 1, total: sampleRows.length }) }]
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

            let targetRow = null
            if (isActionState) {
                waitForPolish(popupLayout)
                const rows = visibleHistoryRows(page, drawnPanel)
                verify(rows.length >= 3, state + ": expected at least 3 visible rows")
                if (d.of === "row-menu" || d.of === "running-menu") {
                    targetRow = rows[2]
                    mouseMove(targetRow, 40, targetRow.height / 2)
                    waitForPolish(targetRow)
                    mouseClick(targetRow.moreButton)
                    tryCompare(page, "rowMenuOpen", true, 1000)
                } else if (d.of === "pinned-menu") {
                    targetRow = rows[0]
                    mouseMove(targetRow, 40, targetRow.height / 2)
                    waitForPolish(targetRow)
                    mouseClick(targetRow.moreButton)
                    tryCompare(page, "rowMenuOpen", true, 1000)
                } else if (d.of === "rename" || d.of === "rename-empty") {
                    targetRow = rows[2]
                    mouseMove(targetRow, 40, targetRow.height / 2)
                    waitForPolish(targetRow)
                    mouseClick(targetRow.moreButton)
                    tryCompare(page, "rowMenuOpen", true, 1000)
                    const mRows = findMenuRowItems(page.rowMenuItem)
                    const ren = mRows.find(r => r.text === "Đổi tên")
                    verify(ren !== null && ren !== undefined, state + ": missing Đổi tên entry")
                    ren.clicked()
                    tryVerify(() => findByName(targetRow, "aiHistoryRenameInput", [], false) !== null, 1000, state + ": rename input missing")
                    if (d.of === "rename-empty") {
                        const inp = findByName(targetRow, "aiHistoryRenameInput", [], false)
                        inp.text = ""
                    }
                } else if (d.of === "delete-one") {
                    targetRow = rows[2]
                    mouseMove(targetRow, 40, targetRow.height / 2)
                    waitForPolish(targetRow)
                    mouseClick(targetRow.moreButton)
                    tryCompare(page, "rowMenuOpen", true, 1000)
                    const mRows = findMenuRowItems(page.rowMenuItem)
                    const del = mRows.find(r => r.text === "Xóa…")
                    verify(del !== null && del !== undefined, state + ": missing Xóa… entry")
                    del.clicked()
                    tryVerify(() => findByName(targetRow, "aiHistoryConfirmText", [], false) !== null, 1000, state + ": delete confirmation missing")
                } else if (d.of === "archived") {
                    targetRow = rows[2]
                    const afterArch = sampleRows.filter((r, i) => i !== 2)
                    scene.queuedReplies = [
                        { isError: false, value: viewReply("ready", 2, hexId(1), { Title: "Lịch sử", Rev: 2 }) },
                        { isError: false, value: historyListJson(afterArch, { rev: 2, archived: 2, total: afterArch.length }) },
                        // The poll that follows gets no answer: an empty one would change the page.
                        { fn: () => { scene.holdReplies = true; return { isError: false, value: "" } } }
                    ]
                    mouseMove(targetRow, 40, targetRow.height / 2)
                    waitForPolish(targetRow)
                    mouseClick(targetRow.moreButton)
                    tryCompare(page, "rowMenuOpen", true, 1000)
                    const mRows = findMenuRowItems(page.rowMenuItem)
                    const arch = mRows.find(r => r.text === "Lưu trữ")
                    verify(arch !== null && arch !== undefined, state + ": missing Lưu trữ entry")
                    arch.clicked()
                    mouseMove(drawnPanel, 2, 2)
                    tryVerify(() => findByName(page, "aiHistoryUndoStrip", [], false) !== null
                        && findByName(page, "aiHistoryUndoStrip", [], false).visible, 2000, state + ": undo strip missing")
                    tryVerify(() => !page.busy && page.rowCount === afterArch.length, 2000)
                }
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
                const body = findByName(page, "aiHistoryBody", [], false)
                const strip = findByName(page, "aiHistoryTopStrip", [], false)
                verify(strip !== null && strip.visible, state + ": live elsewhere strip must be rendered inside AiHistory")
                const rows = visibleHistoryRows(page, drawnPanel)
                check(rows[0].background, "row0")
                check(rows[2].background, "row2")
                check(findByName(rows[1], "aiHistoryRowMark", [], false), "rowMark1")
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
                check(body, "body")
                check(findByName(body, "aiScrollThumb", [], false), "thumb")
            }
            if (d.of === "row-menu" || d.of === "pinned-menu" || d.of === "running-menu") {
                const menu = page.rowMenuItem
                verify(menu !== null && menu.opened, state + ": row menu not open")
                const rows = visibleHistoryRows(page, drawnPanel)
                check(rows[0].background, "row0")
                check(rows[2].background, "row2")
                check(findByName(rows[0], "aiHistoryRowPin", [], false), "rowPin0")
                check(findByName(rows[0], "aiHistoryRowTitle", [], false), "rowTitle0")
                check(findByName(rows[1], "aiHistoryRowTitle", [], false), "rowTitle1")
                check(findByName(rows[2], "aiHistoryRowTitle", [], false), "rowTitle2")
                check(findByName(rows[3], "aiHistoryRowTitle", [], false), "rowTitle3")
                check(findByName(rows[0], "aiHistoryRowMeta", [], false), "rowMeta0")
                check(findByName(rows[1], "aiHistoryRowMeta", [], false), "rowMeta1")
                check(findByName(rows[3], "aiHistoryRowMeta", [], false), "rowMeta3")
                check(findByName(page, "aiHistoryBody", [], false), "body")
                check(findByName(page, "aiScrollThumb", [], false), "thumb")
                check(findByName(page, "aiHistorySearch", [], false), "search")
                check(findByName(page, "aiHistorySearchIcon", [], false), "searchIcon")
                check(findByName(page, "aiHistorySearchInput", [], false), "searchText")
                check(menu, "rowMenu")
                const mRows = findMenuRowItems(menu)
                compare(mRows.length, 5, state + ": expected 5 row menu items")
                const isRunning = d.of === "running-menu"
                const menuNames = [
                    d.of === "pinned-menu" ? "unpin" : "pin",
                    "pencil", "archive", "download", "trash"
                ]
                compare(mRows[3].enabled, true, state + ": Tải xuống… is offered")
                compare(menu.current, -1)
                for (let i = 0; i < 5; ++i) {
                    const g = findGlyphInItem(mRows[i])
                    check(mRows[i], "menuRow" + i)
                    verify(g !== null && g.name === menuNames[i], state + ": menuIcon" + i + " glyph")
                    check(g, "menuIcon" + i)
                }
                const rules = findMenuRuleItems(menu)
                compare(rules.length, 1, state + ": expected 1 rule")
                check(rules[0], "menuRule")
                if (isRunning) {
                    const noteItem = findTextInItem(menu.contentItem, "Dừng câu trả lời trước.")
                    verify(noteItem !== null, state + ": missing running note")
                    check(noteItem, "menuNote")
                    const liveItem = findByName(rows[2], "aiHistoryRowLive", [], false)
                    check(liveItem, "rowLive2")
                    check(findByName(rows[2], "aiHistoryRowMark", [], false), "rowMark2")
                    const liveMetaRow = liveItem ? liveItem.parent : null
                    const liveMetaText = liveMetaRow && liveMetaRow.children.length > 0 ? liveMetaRow.children[0] : null
                    check(liveMetaText, "rowMetaText2")
                } else {
                    check(findByName(rows[1], "aiHistoryRowMark", [], false), "rowMark1")
                    check(findByName(rows[2], "aiHistoryRowMeta", [], false), "rowMeta2")
                }
                const moreBtn = targetRow.moreButton
                const morePos = moreBtn.mapToItem(drawnPanel, 0, 0)
                if (menu.above)
                    fuzzyCompare((morePos.y) - (menu.y + menu.height), 4, 0.5, state + " rowMenu gap above")
                else
                    fuzzyCompare(menu.y - (morePos.y + moreBtn.height), 4, 0.5, state + " rowMenu gap below")
                check(moreBtn, d.of === "pinned-menu" ? "rowMore0" : "rowMore2")
                page.closeMenus()
            }
            if (d.of === "rename" || d.of === "rename-empty") {
                const rows = visibleHistoryRows(page, drawnPanel)
                check(rows[0].background, "row0")
                check(targetRow.background, "row2")
                check(findByName(rows[1], "aiHistoryRowMark", [], false), "rowMark1")
                check(findByName(page, "aiHistoryBody", [], false), "body")
                check(findByName(page, "aiScrollThumb", [], false), "thumb")
                const inp = findByName(targetRow, "aiHistoryRenameInput", [], false)
                const saveBtn = findByName(targetRow, "aiHistoryRenameSave", [], false)
                const cancelBtn = findByName(targetRow, "aiHistoryRenameCancel", [], false)
                verify(inp !== null && saveBtn !== null && cancelBtn !== null)
                check(inp, "renameField")
                check(saveBtn, "renameSave")
                check(cancelBtn, "renameCancel")
                compare(String(findGlyphInItem(saveBtn).color), drawn.renameSave.fg, state + ": renameSave icon colour")
                compare(String(findGlyphInItem(cancelBtn).color), drawn.renameCancel.fg, state + ": renameCancel icon colour")
                compare(saveBtn.Accessible.name, "Lưu tên")
                compare(cancelBtn.Accessible.name, "Hủy đổi tên")
                if (d.of === "rename") {
                    compare(saveBtn.enabled, true)
                    compare(inp.text, drawn.renameText.text, state + ": renameText text")
                    compare(inp.selectedText, drawn.renameText.text, state + ": rename text must be selected")
                    compare(inp.font.pixelSize, drawn.renameText.size, state + ": renameText font size")
                    compare(inp.font.weight, drawn.renameText.weight, state + ": renameText font weight")
                    compare(String(inp.color), drawn.renameText.fg, state + ": renameText fg")
                    compare(String(inp.selectedTextColor), drawn.renameText.fg, state + ": renameText selected fg")
                    compare(String(inp.selectionColor), drawn.renameText.bg, state + ": renameText selection bg")
                } else {
                    compare(saveBtn.enabled, false, state + ": empty rename save must be disabled")
                    const hint = findByName(targetRow, "aiHistoryRenameHint", [], false)
                    verify(hint !== null && hint.visible, state + ": renameHint must be visible")
                    // HTML .renaming .hint draws a fake caret with border-left: 2px + padding-left: 4px (6 px).
                    const hintDiff = drawing.differences(hint, state, "renameHint")
                    const rBox = hint.mapToItem(drawnPanel, 0, 0, hint.width, hint.height)
                    compare(Math.round(rBox.x), drawn.renameHint.x, state + ": renameHint x")
                    compare(Math.round(rBox.y), drawn.renameHint.y, state + ": renameHint y")
                    compare(Math.round(rBox.height), drawn.renameHint.h, state + ": renameHint height")
                    verify(Math.abs(rBox.width - (drawn.renameHint.w - 6)) <= 3, state + ": renameHint width without CSS fake caret: " + rBox.width)
                    compare(hintDiff, state + " renameHint: box expected " + drawing.place(drawn.renameHint.x, drawn.renameHint.y, drawn.renameHint.w, drawn.renameHint.h)
                            + ", got " + drawing.place(rBox.x, rBox.y, rBox.width, rBox.height))
                }
            }
            if (d.of === "delete-one") {
                const rows = visibleHistoryRows(page, drawnPanel)
                check(rows[0].background, "row0")
                check(targetRow.background, "row2")
                check(findByName(rows[1], "aiHistoryRowMark", [], false), "rowMark1")
                check(findByName(page, "aiHistoryBody", [], false), "body")
                check(findByName(page, "aiScrollThumb", [], false), "thumb")
                const txt = findByName(targetRow, "aiHistoryConfirmText", [], false)
                const cancelBtn = findByName(targetRow, "aiHistoryConfirmCancel", [], false)
                const delBtn = findByName(targetRow, "aiHistoryConfirmDelete", [], false)
                verify(txt !== null && cancelBtn !== null && delBtn !== null)
                compare(cancelBtn.activeFocus, true, state + ": focus must go to safe button Hủy")
                check(txt, "confirmText")
                check(cancelBtn, "confirmAction0")
                check(delBtn, "confirmAction1")
            }
            if (d.of === "archived") {
                const lv = findByName(page, "aiHistoryList", [], false)
                lv.forceLayout()
                lv.contentY = lv.originY
                waitForPolish(popupLayout)
                // By index: a delegate on its way out is still among the children.
                const rows = [0, 1, 2].map(i => lv.itemAtIndex(i).rowItem)
                check(rows[0].background, "row0")
                check(rows[2].background, "row2")
                check(findByName(rows[1], "aiHistoryRowMark", [], false), "rowMark1")
                const strip = findByName(page, "aiHistoryUndoStrip", [], false)
                const body = findByName(page, "aiHistoryBody", [], false)
                check(strip, "shelf")
                check(findByName(strip, "aiStripIcon", [], false), "shelfIcon")
                check(findByName(strip, "aiStripText", [], false), "shelfText")
                check(findByName(strip, "aiStripAction", [], false), "shelfAction0")
                check(body, "body")
                check(findByName(body, "aiScrollThumb", [], false), "thumb")
            }
            if (d.of === "history-menu") {
                const mRows = findMenuRowItems(page.historyMenuItem)
                compare(mRows.length, 4)
                compare(mRows[0].enabled, true, state + ": Chọn nhiều… is offered")
                compare(mRows[2].enabled, true, state + ": Tải tất cả (.zip)… is offered")
                compare(mRows[3].enabled, true, state + ": Xóa toàn bộ lịch sử… is offered")
                page.closeMenus()
            }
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

            // com.macosglass.IslandAI1.Error.HistoryError turns into page error without disconnecting chat.
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.HistoryError" } }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).hasError, 2000)
            compare(chat.phase, "ready", "HistoryError must not disconnect conversation")

            // Non-com.macosglass.IslandAI1.Error.* D-Bus error on history: is a page error only; it must not disconnect the tab.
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
            let brokerRev = 1
            let brokerRows = []
            const held = []
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(brokerRows, { rev: brokerRev, total: brokerRows.length }), error: ({ name: "" }) })
                        if (scene.holdReplies) held.push({ resolve: () => resolve(r) })
                        else Qt.callLater(() => resolve(r))
                        return
                    }
                    if (req.indexOf("chat-archive:") === 0) {
                        brokerRev += 1
                        brokerRows = []
                        const r = replyObj.createObject(scene, { isError: false, value: viewReply("ready", 1, hexId(99), { Rev: brokerRev }), error: ({ name: "" }) })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    const r = replyObj.createObject(scene, { isError: false, value: pollViewReply("ready", 1, hexId(99), "0:0", null, { Rev: brokerRev }), error: ({ name: "" }) })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            let destroyed = 0
            let undoTimersSeen = 0
            for (let i = 0; i < 100; ++i) {
                scene.holdReplies = (i % 3 === 0)
                const mode = i % 5
                brokerRows = [historyRowObj(1, "Item " + i, "today")]
                chat.openHistory()
                verify(collectHistoryLoader(chat).active && collectHistoryLoader(chat).item !== null)
                const page = collectHistoryLoader(chat).item
                page.Component.destruction.connect(() => { destroyed += 1 })
                if (!scene.holdReplies) {
                    tryVerify(() => !page.busy && page.rowCount === 1, 2000)
                    if (mode === 0) {
                        page.openHistoryMenu(findByName(chat, "aiHeaderMore", [], false))
                    } else {
                        const r0 = visibleHistoryRows(page, chat)[0]
                        if (mode === 1) page.openRowMenu(r0.moreButton, hexId(1), "Item " + i, false, false)
                        else if (mode === 2) page.beginRename(hexId(1))
                        else if (mode === 3) page.beginDelete(hexId(1))
                        else if (mode === 4) {
                            page.requestArchive(hexId(1), true)
                            tryVerify(() => !chat.pending && page.undoItem !== null, 2000)
                            const ut = findByName(page, "aiHistoryUndoTimer", [], true)
                            if (ut && ut.running) undoTimersSeen += 1
                        }
                    }
                }
                chat.closeHistory(false)
                verify(!collectHistoryLoader(chat).active && collectHistoryLoader(chat).item === null)
                scene.holdReplies = false
                while (held.length > 0) held.shift().resolve()
            }
            verify(undoTimersSeen > 0, "100-cycle test must actually start undoTimer before closing")
            chat.sessionBus = baseBus
            gc()
            wait(20)
            compare(destroyed, 100, "all 100 AiHistory instances must be destroyed")
            compare(chat.queuedCount, 0, "no history request may remain queued")
            compare(findByName(chat, "aiDeferredHistoryTimer", [], true), null, "deferredHistoryTimer must be removed")
            const timers = findTimers(chat, [], [])
            for (let i = 0; i < timers.length; ++i) {
                // A one-shot of no length may just have been started again.
                if (timers[i].objectName === "tailLayout")
                    tryCompare(timers[i], "running", false, 500)
                else
                    verify(!timers[i].running, "no timer may keep running: " + timers[i].objectName)
            }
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
            chat.preedit = "thêm"
            chat.sendWanted = chat.screenPicture()
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1 }) }]
            chat.openHistory()
            compare(chat.sendWanted, "", "openHistory must clear pending sendWanted")
            chat.preedit = ""
            wait(0)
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
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, idA, "0:0", null, { Rev: 1 }) }]
            tryVerify(() => scene.queuedReplies.length === 0 && !chat.pending, 2000)
            verify(chat.historyOpen, "History must still be open while history: is unanswered")
            scene.queuedReplies = [{ isError: false, value: viewReply("ready", 2, idB, { Rev: 1 }) }]
            verify(chat.openChat(idB), "openChat must run while history: is unanswered")
            verify(scene.sentRequests.indexOf("chat-open:" + idB) !== -1, "chat-open: must go out while history: is unanswered")
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active, 2000)

            // The new page supplies the starting message number independently of history.
            scene.queuedReplies = [{ value: pollViewReply("ready", 2, idB, "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryVerify(() => chat.hasHydrated && !chat.pending, 2000)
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
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } },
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
            // Its first poll must be answered before the next replies are queued.
            tryVerify(() => !collectHistoryLoader(chat).active && chat.viewedChat === idB && chat.hasHydrated, 2000)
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
                compare(histBtn.enabled, histBtn.visible && chat.historyAllowed && chat.dockActive,
                        label + ": history is enabled only where it opens")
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

            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } }]
            page.newChatRequested()
            tryVerify(() => !chat.pending && !collectHistoryLoader(chat).active, 2000,
                "refused chat-new must close history page")
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null, "refused chat-new notice must be visible in the dock")
            compare(chat.dockNoticeLines[0], "Chưa thực hiện được. Hãy thử lại.")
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
                { tag: "refused-new-chat", stayOpen: false, focus: "aiHeaderHistory", notice: "Chưa thực hiện được. Hãy thử lại." },
                { tag: "sign-out", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "offline", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "offline-phase", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "login-phase", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "protocol-error", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "reconnect", stayOpen: false, focus: "aiHeaderSettings" },
                { tag: "share-notice", stayOpen: false, focus: "aiShareCancel" },
                { tag: "transport-off", stayOpen: false, focus: "aiHeaderSettings" },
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
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } }]
                page.open(idB)
                break
            case "refused-new-chat":
                scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } }]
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
            chat.composerInput.inputMethodComposing = false
            compare(chat.composing, true)
            chat.composerInput.preeditText = ""
            wait(0)
            tryVerify(() => !chat.pending, 2000)
            compare(turnsSent(), [d.want], "ending composing before clearing preedit must send once with the word once")
        }

        function test_row_menu_opens_by_hover_button_right_click_and_menu_key() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = historyFullDataset(-1).slice(0, 4)
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: rows.length }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 4, 2000)
            const page = collectHistoryPage(chat)
            waitForPolish(popupLayout)
            const rItems = visibleHistoryRows(page, chat)
            verify(rItems.length === 4)

            // 1. Hover reveals the ⋯ button, click opens menu 4 px below it.
            mouseMove(rItems[2], 40, rItems[2].height / 2)
            waitForPolish(rItems[2])
            verify(rItems[2].moreButton.visible, "hover must show ⋯ button")
            mouseClick(rItems[2].moreButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            compare(page.menuRowId, hexId(3))
            const btnPos = rItems[2].moreButton.mapToItem(chat, 0, 0)
            const menu = page.rowMenuItem
            if (menu.above)
                fuzzyCompare(btnPos.y - (menu.y + menu.height), 4, 0.5, "gap above")
            else
                fuzzyCompare(menu.y - (btnPos.y + rItems[2].moreButton.height), 4, 0.5, "gap below")
            // Opening header menu closes row menu (Ruling T).
            mouseClick(findByName(chat, "aiHeaderMore", [], false))
            tryVerify(() => page.historyMenuOpen && !page.rowMenuOpen, 1000, "only one menu may stay open")
            page.closeMenus()

            // 2. Right-click opens row menu even on an unhovered row.
            mouseMove(chat, 2, 2)
            mouseClick(rItems[1], 40, rItems[1].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            compare(page.menuRowId, hexId(1))
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false, 1000)

            // 3. Menu key opens row menu on the focused row.
            rItems[0].forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(rItems[0])
            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true, 1000)
            compare(page.menuRowId, hexId(2))
            compare(findMenuRowItems(menu)[0].text, "Bỏ ghim")
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false, 1000)
            tryCompare(rItems[0].moreButton, "activeFocus", true, 500)
        }

        function test_rename_enter_saves_esc_restores_empty_disabled() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(2, "Lịch đi Đà Lạt", "pinned", { time: "20:48", pinned: true }),
                historyRowObj(1, "Lọc tên trùng", "today", { time: "14:32", state: "current" }),
                historyRowObj(3, "Viết thư mời họp nhóm", "yesterday", { time: "17:05" }),
                historyRowObj(4, "Lên lịch phỏng vấn", "yesterday", { time: "13:45" })
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            scene.queuedReplies = [
                { isError: false, value: historyListJson(rows, { rev: 1, total: 5, next: "p2" }) },
                { isError: false, value: historyListJson([historyRowObj(5, "Hàng 5", "2026-11")], { rev: 1, total: 5 }) }
            ]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 5 && !collectHistoryPage(chat).busy, 2000)
            const page = collectHistoryPage(chat)

            const openRename = rowIdx => {
                const rItems = visibleHistoryRows(page, chat)
                mouseClick(rItems[rowIdx], 40, rItems[rowIdx].height / 2, Qt.RightButton)
                tryCompare(page, "rowMenuOpen", true, 1000)
                const ren = findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên")
                verify(ren !== undefined)
                ren.clicked()
                tryVerify(() => findByName(rItems[rowIdx], "aiHistoryRenameInput", [], false) !== null, 1000)
                return rItems[rowIdx]
            }

            // Esc restores original title without sending chat-rename:.
            scene.sentRequests = []
            let row2 = openRename(2)
            let inp = findByName(row2, "aiHistoryRenameInput", [], false)
            let saveBtn = findByName(row2, "aiHistoryRenameSave", [], false)
            compare(inp.selectedText, "Viết thư mời họp nhóm")
            inp.text = "Tên nháp"
            keyClick(Qt.Key_Escape)
            tryCompare(page, "editingRowId", "", 1000)
            verify(!scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), "Esc must not send chat-rename:")
            compare(page.shown.rows[2].title, "Viết thư mời họp nhóm")

            // Empty or whitespace disables save and ignores Enter.
            scene.sentRequests = []
            row2 = openRename(2)
            inp = findByName(row2, "aiHistoryRenameInput", [], false)
            saveBtn = findByName(row2, "aiHistoryRenameSave", [], false)
            inp.text = ""
            compare(saveBtn.enabled, false, "empty rename must disable Save")
            keyClick(Qt.Key_Return)
            verify(!scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), "Enter on empty must not send")
            inp.text = "   \t  "
            compare(saveBtn.enabled, false, "whitespace rename must disable Save")
            keyClick(Qt.Key_Return)
            verify(!scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), "Enter on whitespace must not send")

            // Rename text survives a new Rev reload and an update to another row without jumping.
            inp.text = "Đang gõ dở"
            inp.cursorPosition = 5
            const updatedOther = rows.map((r, i) => i === 0 ? historyRowObj(2, "Đã đổi hàng khác", "pinned", { time: "20:48", pinned: true }) : r)
            scene.queuedReplies = [{ isError: false, value: historyListJson(updatedOther, { rev: 2, total: 4 }) }]
            chat.chatRev = 2
            tryVerify(() => !page.busy && page.shown.rows[0].title === "Đã đổi hàng khác", 2000)
            compare(page.editingRowId, hexId(3), "rename must survive Rev reload")
            compare(inp.text, "Đang gõ dở", "rename text must not jump")
            compare(inp.cursorPosition, 5, "rename cursor must not jump")

            // Enter sends chat-rename: through queue; row keeps old title until reply + reload.
            scene.sentRequests = []
            scene.holdReplies = true
            const renamedRows = updatedOther.map((r, i) => i === 2 ? historyRowObj(3, "Đang gõ dở", "yesterday", { time: "17:05" }) : r)
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 1, hexId(1), { Title: "Lọc tên trùng", Rev: 3 }) },
                { isError: false, value: historyListJson(renamedRows, { rev: 3, total: 4 }) }
            ]
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), 1000, "Enter must send chat-rename:")
            const req = scene.sentRequests.find(r => r.indexOf("chat-rename:") === 0)
            compare(JSON.parse(req.slice("chat-rename:".length)), { ID: hexId(3), Title: "Đang gõ dở" })
            compare(page.shown.rows[2].title, "Viết thư mời họp nhóm", "shown must not change before reply")
            compare(page.editingRowId, hexId(3), "rename stays open until broker replies")
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryVerify(() => !chat.pending && !page.busy && page.shown.rows[2].title === "Đang gõ dở", 2000)
            compare(page.editingRowId, "", "rename closes after reply")
        }

        function openImeHistory() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Tiêu đề cũ", "today", { time: "14:32", state: "current" })
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: 1 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            return chat
        }

        function test_history_search_limits_text_when_preedit_ends_last() {
            const chat = openImeHistory()
            const page = chat.historyPage
            const input = findByName(page, "aiHistorySearchInput", [], false)
            const ime = delayedInput.createObject(page, { preeditText: "nay" })
            page.searchIme = ime
            const prefix = "a".repeat(1021)
            input.text = prefix + "nay!"
            compare(input.text, prefix + "nay!", "leave the word alone until the commit ends")
            ime.preeditText = ""
            tryCompare(input, "text", prefix + "nay", 300)
        }

        function test_history_word_data() {
            const rows = []
            for (const action of ["save", "cancel", "search"]) {
                for (const underlined of [false, true])
                    rows.push({ tag: action + (underlined ? "-underlined" : "-committed"), action, underlined })
            }
            return rows
        }

        function test_history_word(d) {
            const chat = openImeHistory()
            const page = chat.historyPage
            const search = d.action === "search"
            if (!search)
                page.beginRename(hexId(1))
            const row = visibleHistoryRows(page, chat)[0]
            const input = findByName(page, search ? "aiHistorySearchInput" : "aiHistoryRenameInput", [], false)
            const ime = delayedInput.createObject(page, { preeditText: d.underlined ? "nay" : "" })
            if (search)
                page.searchIme = ime
            else
                row.renameIme = ime
            input.text = d.underlined ? "hôm " : "hôm nay"
            input.cursorPosition = input.length
            input.forceActiveFocus()
            scene.sentRequests = []
            scene.holdReplies = true
            const renames = () => scene.sentRequests.filter(r => r.startsWith("chat-rename:"))
            let commits = 0
            chat.commitInput = () => ++commits
            keyClick(d.action === "save" ? Qt.Key_Return : Qt.Key_Escape)
            if (d.underlined) {
                compare(commits, 1)
                compare(renames(), [])
                compare(input.text, "hôm ")
                input.insert(4, "nay")
                ime.preeditText = ""
                wait(0)
                if (d.action !== "save")
                    keyClick(Qt.Key_Escape)
            }
            if (d.action === "save") {
                tryVerify(() => renames().length === 1, 500)
                compare(JSON.parse(renames()[0].slice(12)), { ID: hexId(1), Title: "hôm nay" })
            } else {
                compare(renames(), [])
                compare(page.editingRowId, "")
                compare(chat.historyOpen, true)
                if (search)
                    compare(input.text, "")
            }
        }

        function test_ime_enter_does_not_commit() {
            const chat = openImeHistory()
            const page = chat.historyPage
            const rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[0], 40, rItems[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên").clicked()
            tryVerify(() => findByName(rItems[0], "aiHistoryRenameInput", [], false) !== null, 1000)

            const inp = findByName(rItems[0], "aiHistoryRenameInput", [], false)
            inp.text = "Tiêu đề mới"
            rItems[0].renameIme = delayedInput.createObject(page, { preeditText: "nay" })
            scene.sentRequests = []
            let acceptedByField = 0
            inp.accepted.connect(() => { acceptedByField += 1 })
            const escSeen = []
            page.Keys.escapePressed.connect(e => escSeen.push(e.accepted))
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            keyClick(Qt.Key_Escape)
            wait(20)
            verify(!scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), "Enter while composing must not save")
            compare(page.editingRowId, hexId(1), "rename must stay open on IME Enter and Esc")
            compare(chat.historyOpen, true, "Esc while composing must not close history page")
            compare(acceptedByField, 2, "TextField must receive Return and Enter while composing")
            compare(JSON.stringify(escSeen), JSON.stringify([false]), "row and page must leave Esc unaccepted while composing")

            // Ending composition allows Enter to commit.
            rItems[0].renameIme.preeditText = ""
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 1, hexId(1), { Title: "Tiêu đề mới", Rev: 2 }) },
                { isError: false, value: historyListJson([historyRowObj(1, "Tiêu đề mới", "today", { time: "14:32", state: "current" })], { rev: 2, total: 1 }) },
                // The poll that follows: unanswered, it would close the page under the checks below.
                { isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Title: "Tiêu đề mới", Rev: 2 }) }
            ]
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !page.busy && page.shown.rows[0].title === "Tiêu đề mới", 2000)
            compare(page.editingRowId, "")

            // Esc in search while composing does not clear search or close page.
            const searchInp = findByName(page, "aiHistorySearchInput", [], false)
            searchInp.forceActiveFocus(Qt.TabFocusReason)
            searchInp.text = "tiêu"
            page.searchIme = delayedInput.createObject(page, { preeditText: "đề" })
            keyClick(Qt.Key_Escape)
            wait(20)
            compare(searchInp.text, "tiêu", "Esc while search composing must not clear search")
            compare(chat.historyOpen, true, "Esc while search composing must not close page")
        }

        function test_undo_strip_lasts_6s_and_waits_while_hovered() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Cuộc A", "today", { time: "14:32", state: "current" }),
                historyRowObj(2, "Cuộc B", "yesterday", { time: "17:05" })
            ]
            let brokerRev = 1
            let brokerRows = rows.slice()
            let brokerArchived = 0
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    scene.sentRequests.push(req)
                    let value = ""
                    if (req.indexOf("poll:") === 0) {
                        value = pollViewReply("streaming", 1, hexId(1), "0:0", null, { Live: hexId(99), Rev: brokerRev })
                    } else if (req.indexOf("history:") === 0) {
                        value = historyListJson(brokerRows, { rev: brokerRev, archived: brokerArchived, total: brokerRows.length })
                    } else if (req.indexOf("chat-archive:") === 0) {
                        brokerRev += 1
                        brokerArchived = 1
                        brokerRows = [rows[0]]
                        value = viewReply("streaming", 1, hexId(1), { Live: hexId(99), Rev: brokerRev })
                    }
                    const reply = replyObj.createObject(scene, { isError: false, value: value, error: ({ name: "" }) })
                    Qt.callLater(() => resolve(reply))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)
            // Elsewhere strip shows first.
            const strip0 = findByName(page, "aiHistoryTopStrip", [], false)
            verify(strip0 !== null && strip0.visible)
            compare(strip0.text, "Gemini đang trả lời ở cuộc khác")

            // Archive row B; undo strip appears below the list while elsewhere stays at the top.
            const rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[1], 40, rItems[1].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Lưu trữ").clicked()
            mouseMove(chat, 2, 2)
            tryVerify(() => page.undoItem !== null && !page.busy && page.rowCount === 1, 2000)
            const topStrip = findByName(page, "aiHistoryTopStrip", [], false)
            const strip = findByName(page, "aiHistoryUndoStrip", [], false)
            verify(topStrip !== null && topStrip.visible, "elsewhere strip must stay visible at top")
            compare(topStrip.text, "Gemini đang trả lời ở cuộc khác")
            verify(strip !== null && strip.visible, "undo strip must show below list")
            compare(strip.text, "Đã lưu trữ “Cuộc B”")
            const body = findByName(page, "aiHistoryBody", [], false)
            verify(body.mapToItem(chat, 0, body.height).y <= strip.mapToItem(chat, 0, 0).y, "undo strip must sit below list")

            // Hover pauses the 6 s timer; leaving resumes it.
            const undoTimer = findTimers(page, [], []).find(t => t.objectName === "aiHistoryUndoTimer")
            verify(undoTimer !== null, "aiHistoryUndoTimer missing")
            compare(undoTimer.running, true)
            wait(120)
            mouseMove(strip, strip.width / 2, strip.height / 2)
            tryCompare(undoTimer, "running", false, 500)
            wait(250)
            verify(page.undoItem !== null, "undo strip must stay while hovered")
            const pausedLeft = page.undoRemainingMs
            verify(pausedLeft > 5000 && pausedLeft < 6000, "remaining time must reflect elapsed time before hover: " + pausedLeft)
            mouseMove(chat, 2, 2)
            tryCompare(undoTimer, "running", true, 500)
            // Shorten remaining for deterministic expiry check after proving 6000 ms default.
            compare(page.undoDurationMs, 6000)
            undoTimer.interval = 80
            undoTimer.restart()
            tryCompare(page, "undoItem", null, 500)
            // Elsewhere strip stays at top after undo expires.
            verify(topStrip.visible)
            compare(topStrip.text, "Gemini đang trả lời ở cuộc khác")
            chat.sessionBus = baseBus
        }

        function test_undo_restores_place_and_pin() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            AiDraft.set(hexId(2), "Nháp của cuộc ghim", 5)
            const rows = [
                historyRowObj(2, "Ghim một", "pinned", { time: "20:48", pinned: true }),
                historyRowObj(1, "Đang mở", "today", { time: "14:32", state: "current" }),
                historyRowObj(3, "Hôm qua", "yesterday", { time: "17:05" })
            ]
            let brokerRev = 1
            let brokerView = 1
            let brokerChat = hexId(1)
            let brokerRows = rows.slice()
            let brokerArchived = 0
            let nextError = ""
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    scene.sentRequests.push(req)
                    if (nextError && (req.indexOf("chat-archive:") === 0 || req.indexOf("chat-pin:") === 0 || req.indexOf("chat-delete:") === 0)) {
                        const err = nextError
                        nextError = ""
                        const reply = replyObj.createObject(scene, { isError: true, value: "", error: ({ name: err }) })
                        Qt.callLater(() => reject(reply))
                        return
                    }
                    let value = ""
                    if (req.indexOf("poll:") === 0) {
                        value = pollViewReply("ready", brokerView, brokerChat, "0:0", null, { Rev: brokerRev })
                    } else if (req.indexOf("history:") === 0) {
                        value = historyListJson(brokerRows, { rev: brokerRev, archived: brokerArchived, total: brokerRows.length })
                    } else if (req.indexOf("chat-archive:") === 0) {
                        const p = JSON.parse(req.slice("chat-archive:".length))
                        brokerRev += 1
                        if (p.On) {
                            brokerArchived = 1
                            brokerRows = [rows[1], rows[2]]
                        } else {
                            brokerArchived = 0
                            brokerRows = rows.slice()
                        }
                        value = viewReply("ready", brokerView, brokerChat, { Rev: brokerRev })
                    } else if (req.indexOf("chat-delete:") === 0) {
                        brokerRev += 1
                        brokerView = 2
                        brokerChat = ""
                        brokerRows = [rows[0], rows[2]]
                        value = viewReply("ready", brokerView, brokerChat, { Rev: brokerRev })
                    }
                    const reply = replyObj.createObject(scene, { isError: false, value: value, error: ({ name: "" }) })
                    Qt.callLater(() => resolve(reply))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 3, 2000)
            const page = collectHistoryPage(chat)

            // Archive pinned row 0; draft stays intact.
            scene.sentRequests = []
            let rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[0], 40, rItems[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Lưu trữ").clicked()
            tryVerify(() => !chat.pending && !page.busy && page.rowCount === 2, 2000)
            verify(scene.sentRequests.indexOf('chat-archive:{"IDs":["' + hexId(2) + '"],"On":true}') !== -1)
            compare(AiDraft.get(hexId(2)).text, "Nháp của cuộc ghim", "archiving must keep QML draft")

            // Click Hoàn tác: restores row 0 at index 0 with pinned=true and group="pinned".
            scene.sentRequests = []
            const undoBtn = findByName(findByName(page, "aiHistoryUndoStrip", [], false), "aiStripAction", [], false)
            verify(undoBtn !== null && undoBtn.text === "Hoàn tác")
            mouseClick(undoBtn)
            tryVerify(() => !chat.pending && !page.busy && page.rowCount === 3 && page.undoItem === null, 2000)
            verify(scene.sentRequests.indexOf('chat-archive:{"IDs":["' + hexId(2) + '"],"On":false}') !== -1)
            compare(page.shown.rows[0].id, hexId(2))
            compare(page.shown.rows[0].pinned, true)
            compare(page.shown.rows[0].group, "pinned")

            // ChatBusy leaves row untouched, drops no draft, and shows approved error words below the list.
            nextError = "com.macosglass.IslandAI1.Error.ChatBusy"
            rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[0], 40, rItems[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Lưu trữ").clicked()
            tryVerify(() => !chat.pending && !page.busy && page.rowCount === 3, 2000)
            compare(page.undoItem, null, "ChatBusy must not show undo strip")
            compare(AiDraft.get(hexId(2)).text, "Nháp của cuộc ghim")
            const errStrip = findByName(page, "aiHistoryActionError", [], false)
            verify(errStrip !== null && errStrip.visible, "ChatBusy must show bottom action error strip")
            compare(errStrip.text, "Dừng câu trả lời trước.")

            // Lost reply clears error from previous action, reloads list, shows no error strip, and does not repeat.
            scene.sentRequests = []
            nextError = "org.freedesktop.DBus.Error.NoReply"
            rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[0], 40, rItems[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Ghim" || r.text === "Bỏ ghim").clicked()
            tryVerify(() => !chat.pending && !page.busy && scene.sentRequests.some(r => r.indexOf("history:") === 0), 2000)
            compare(scene.sentRequests.filter(r => r.indexOf("chat-pin:") === 0).length, 1, "lost reply must not repeat action")
            compare(errStrip.visible, false, "next action must clear previous action error strip")

            // Deleting the currently viewed chat drops its draft, keeps history open, and focuses next row.
            AiDraft.set(hexId(1), "Nháp đang mở", 3)
            scene.sentRequests = []
            rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[1], 40, rItems[1].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Xóa…").clicked()
            tryVerify(() => findByName(rItems[1], "aiHistoryConfirmCancel", [], false) !== null, 1000)
            compare(findByName(rItems[1], "aiHistoryConfirmCancel", [], false).activeFocus, true)
            mouseClick(findByName(rItems[1], "aiHistoryConfirmDelete", [], false))
            tryVerify(() => !chat.pending && !page.busy && page.rowCount === 2, 2000)
            compare(chat.historyOpen, true, "deleting viewed chat must keep history open")
            compare(AiDraft.get(hexId(1)).text, "", "deleting chat must drop its QML draft")
            const afterRows = visibleHistoryRows(page, chat)
            tryCompare(afterRows[1], "activeFocus", true, 500)
            chat.sessionBus = baseBus
        }

        function test_keyboard_reaches_every_action() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Cuộc 1", "today", { time: "14:32", state: "current" }),
                historyRowObj(2, "Cuộc 2", "yesterday", { time: "17:05" })
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: 2 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)
            const searchInp = findByName(page, "aiHistorySearchInput", [], false)
            tryCompare(searchInp, "activeFocus", true, 500)

            // Tab from search reaches row 0; Down arrow moves to row 1; Up moves back to row 0.
            keyClick(Qt.Key_Tab)
            let rItems = visibleHistoryRows(page, chat)
            tryCompare(rItems[0], "activeFocus", true, 500)
            keyClick(Qt.Key_Down)
            tryCompare(rItems[1], "activeFocus", true, 500)
            keyClick(Qt.Key_Up)
            tryCompare(rItems[0], "activeFocus", true, 500)

            // Tab reaches ⋯ button; Return opens row menu; Down walks menu; Esc returns to ⋯.
            keyClick(Qt.Key_Tab)
            tryCompare(rItems[0].moreButton, "activeFocus", true, 500)
            keyClick(Qt.Key_Return)
            tryCompare(page, "rowMenuOpen", true, 1000)
            keyClick(Qt.Key_Down)
            compare(page.rowMenuItem.current, 1)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false, 1000)
            tryCompare(rItems[0].moreButton, "activeFocus", true, 500)

            // Menu -> Rename -> Tab reaches Save and Cancel -> Esc returns to row.
            keyClick(Qt.Key_Return)
            tryCompare(page, "rowMenuOpen", true, 1000)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryVerify(() => findByName(rItems[0], "aiHistoryRenameInput", [], false) !== null, 1000)
            const rInp = findByName(rItems[0], "aiHistoryRenameInput", [], false)
            const rSave = findByName(rItems[0], "aiHistoryRenameSave", [], false)
            const rCancel = findByName(rItems[0], "aiHistoryRenameCancel", [], false)
            tryCompare(rInp, "activeFocus", true, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(rSave, "activeFocus", true, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(rCancel, "activeFocus", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "editingRowId", "", 1000)
            tryCompare(rItems[0], "activeFocus", true, 500)

            // Delete confirm: focus lands on safe button Hủy; Tab reaches Xóa; Esc returns to row.
            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Xóa…").clicked()
            tryVerify(() => findByName(rItems[0], "aiHistoryConfirmCancel", [], false) !== null, 1000)
            const cCancel = findByName(rItems[0], "aiHistoryConfirmCancel", [], false)
            const cDel = findByName(rItems[0], "aiHistoryConfirmDelete", [], false)
            tryCompare(cCancel, "activeFocus", true, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(cDel, "activeFocus", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "confirmRowId", "", 1000)
            tryCompare(rItems[0], "activeFocus", true, 500)

            // Esc closes innermost thing: search text first, then page.
            searchInp.forceActiveFocus(Qt.TabFocusReason)
            searchInp.text = "Cuộc"
            keyClick(Qt.Key_Escape)
            compare(searchInp.text, "")
            compare(chat.historyOpen, true)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "historyOpen", false, 1000)
        }

        function test_rename_recreated_delegate_keeps_draft_cursor_and_selection() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = []
            for (let i = 1; i <= 30; ++i)
                rows.push(historyRowObj(i, "Cuộc " + i, "today", { time: "14:00" }))
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: 30 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 30, 2000)
            const page = collectHistoryPage(chat)
            const lv = findByName(page, "aiHistoryList", [], false)

            const r0 = visibleHistoryRows(page, chat)[0]
            mouseClick(r0, 40, r0.height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên").clicked()
            tryVerify(() => findByName(r0, "aiHistoryRenameInput", [], false) !== null, 1000)
            let inp = findByName(r0, "aiHistoryRenameInput", [], false)
            inp.text = "Đang sửa dở nhé"
            inp.select(5, 11)
            waitForPolish(page)

            // Scroll far down (after moving focus off the row) so delegate 0 is destroyed, then back up.
            const oldSlot0 = lv.itemAtIndex(0)
            const oldRow0 = oldSlot0.rowItem
            let oldDestroyed = false
            oldSlot0.Component.onDestruction.connect(() => { oldDestroyed = true })
            findByName(page, "aiHistorySearchInput", [], false).forceActiveFocus(Qt.TabFocusReason)
            lv.currentIndex = -1
            lv.contentY = lv.originY + lv.contentHeight - lv.height
            lv.forceLayout()
            waitForPolish(page)
            wait(50)
            tryVerify(() => oldDestroyed || lv.itemAtIndex(0) === null, 1000, "row 0 delegate must leave view")
            lv.positionViewAtIndex(0, ListView.Beginning)
            lv.forceLayout()
            waitForPolish(page)
            tryVerify(() => lv.itemAtIndex(0) !== null, 1000)
            const newRow0 = lv.itemAtIndex(0).rowItem
            verify(oldDestroyed || newRow0 !== oldRow0, "row 0 delegate must have been recreated (oldDestroyed=" + oldDestroyed + ")")
            inp = findByName(newRow0, "aiHistoryRenameInput", [], false)
            compare(inp.text, "Đang sửa dở nhé", "recreated delegate must keep exact draft text, not 'false'")
            compare(inp.selectionStart, 5, "recreated delegate must keep selectionStart")
            compare(inp.selectionEnd, 11, "recreated delegate must keep selectionEnd")
            compare(inp.cursorPosition, 11, "recreated delegate must keep cursorPosition")

            // Empty draft also survives recreation without turning into 'false'.
            inp.text = ""
            waitForPolish(page)
            let oldDestroyed2 = false
            const oldSlot0b = lv.itemAtIndex(0)
            oldSlot0b.Component.onDestruction.connect(() => { oldDestroyed2 = true })
            findByName(page, "aiHistorySearchInput", [], false).forceActiveFocus(Qt.TabFocusReason)
            lv.currentIndex = -1
            lv.contentY = lv.originY + lv.contentHeight - lv.height
            lv.forceLayout()
            waitForPolish(page)
            wait(50)
            tryVerify(() => oldDestroyed2, 1000)
            lv.positionViewAtIndex(0, ListView.Beginning)
            lv.forceLayout()
            tryVerify(() => lv.itemAtIndex(0) !== null, 1000)
            inp = findByName(lv.itemAtIndex(0).rowItem, "aiHistoryRenameInput", [], false)
            compare(inp.text, "", "empty draft must stay empty after recreation")
            compare(findByName(lv.itemAtIndex(0).rowItem, "aiHistoryRenameSave", [], false).enabled, false)
        }

        function test_rename_counts_emoji_characters_not_utf16() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [historyRowObj(1, "Cũ", "today", { time: "14:00", state: "current" })]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: 1 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 1, 2000)
            const page = collectHistoryPage(chat)
            const r0 = visibleHistoryRows(page, chat)[0]
            mouseClick(r0, 40, r0.height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên").clicked()
            tryVerify(() => findByName(r0, "aiHistoryRenameInput", [], false) !== null, 1000)

            const inp = findByName(r0, "aiHistoryRenameInput", [], false)
            const saveBtn = findByName(r0, "aiHistoryRenameSave", [], false)
            const emoji80 = "😀".repeat(80)
            const emoji81 = "😀".repeat(81)

            // 81 emoji cannot be saved.
            inp.text = emoji81
            compare(saveBtn.enabled, false, "81 emoji must disable Save")
            scene.sentRequests = []
            keyClick(Qt.Key_Return)
            wait(20)
            verify(!scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), "81 emoji must not send")

            // 80 emoji (160 UTF-16 units) must fit completely and save.
            inp.text = emoji80
            compare(inp.text.length, 160, "80 emoji must not be truncated at 80 UTF-16 units")
            compare(saveBtn.enabled, true, "80 emoji must enable Save")
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: viewReply("ready", 1, hexId(1), { Title: emoji80, Rev: 2 }) },
                { isError: false, value: historyListJson([historyRowObj(1, emoji80, "today", { time: "14:00", state: "current" })], { rev: 2, total: 1 }) }
            ]
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("chat-rename:") === 0), 1000)
            const req = scene.sentRequests.find(r => r.indexOf("chat-rename:") === 0)
            compare(JSON.parse(req.slice("chat-rename:".length)).Title, emoji80)
            tryVerify(() => !chat.pending && !page.busy && page.shown.rows[0].title === emoji80, 2000)
        }

        function test_action_errors_and_bottom_strips_never_overlap() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = []
            for (let i = 1; i <= 55; ++i)
                rows.push(historyRowObj(i, "Cuộc " + i, "today", { time: "14:00", state: i === 1 ? "current" : "" }))
            let brokerRev = 1
            let brokerRows = rows.slice(0, 51)
            let nextErr = ""
            let nextFailList = false
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    scene.sentRequests.push(req)
                    if (req.indexOf("history:") === 0) {
                        const p = JSON.parse(req.slice("history:".length))
                        if (nextFailList && p.Cursor === "p2") {
                            const reply = replyObj.createObject(scene, { isError: true, value: "", error: ({ name: "com.macosglass.IslandAI1.Error.HistoryError" }) })
                            Qt.callLater(() => reject(reply))
                            return
                        }
                        const outRows = p.Cursor === "p2" ? rows.slice(51) : brokerRows.slice(0, 50)
                        const reply = replyObj.createObject(scene, { isError: false, value: historyListJson(outRows, { rev: brokerRev, total: 55, next: p.Cursor === "p2" ? "" : "p2" }), error: ({ name: "" }) })
                        Qt.callLater(() => resolve(reply))
                        return
                    }
                    if (nextErr && /^(chat-rename:|chat-pin:|chat-archive:|chat-delete:)/.test(req)) {
                        const e = nextErr
                        nextErr = ""
                        const reply = replyObj.createObject(scene, { isError: true, value: "", error: ({ name: e }) })
                        Qt.callLater(() => reject(reply))
                        return
                    }
                    let value = pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: brokerRev })
                    if (req.indexOf("chat-archive:") === 0) {
                        brokerRev += 1
                        brokerRows = rows.slice(0, 51).filter(r => r.ID !== hexId(2))
                        value = viewReply("ready", 1, hexId(1), { Rev: brokerRev })
                    }
                    const reply = replyObj.createObject(scene, { isError: false, value: value, error: ({ name: "" }) })
                    Qt.callLater(() => resolve(reply))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 50, 2000)
            const page = collectHistoryPage(chat)
            const lv = findByName(page, "aiHistoryList", [], false)

            // Trigger nextError strip at bottom.
            nextFailList = true
            lv.positionViewAtIndex(49, ListView.End)
            lv.forceLayout()
            tryVerify(() => page.nextError, 2000)

            // Trigger NoRoom error strip below the list; verify words.
            nextErr = "com.macosglass.IslandAI1.Error.NoRoom"
            page.requestPin(hexId(1), true)
            tryVerify(() => !chat.pending && !page.busy && page.actionErrorText !== "", 2000)
            compare(page.actionErrorText, "Lịch sử đã đầy 50 MB.")

            // Trigger other refusal -> "Không lưu được lịch sử."
            nextErr = "com.macosglass.IslandAI1.Error.HistoryError"
            page.requestPin(hexId(1), true)
            tryVerify(() => !chat.pending && !page.busy && page.actionErrorText === "Không lưu được lịch sử.", 2000)

            // Archive row 2 -> clears error strip and shows undoStrip.
            page.requestArchive(hexId(2), true)
            tryVerify(() => !chat.pending && !page.busy && page.undoItem !== null && page.actionErrorText === "", 2000)
            // Trigger nextError while undoStrip is visible (and an action error too) -> all sit below list, none overlaps.
            nextFailList = true
            lv.positionViewAtIndex(lv.count - 1, ListView.End)
            lv.forceLayout()
            tryVerify(() => page.nextError, 2000)
            // Pin fails with ChatBusy, then next page fails too; verify all 3 bottom strips stack without overlap.
            nextErr = "com.macosglass.IslandAI1.Error.ChatBusy"
            nextFailList = true
            page.requestPin(hexId(1), true)
            tryVerify(() => !chat.pending && !page.busy && page.actionErrorText === "Dừng câu trả lời trước.", 2000)
            tryVerify(() => page.nextError, 2000)
            waitForPolish(page)
            const body = findByName(page, "aiHistoryBody", [], false)
            const nextStrip = findByName(page, "aiHistoryNextError", [], true)
            const errStrip = findByName(page, "aiHistoryActionError", [], true)
            const undoStrip = findByName(page, "aiHistoryUndoStrip", [], true)
            const top = item => item.mapToItem(chat, 0, 0).y
            const stacked = items => {
                for (let i = 1; i < items.length; ++i)
                    verify(top(items[i - 1]) + items[i - 1].height <= top(items[i]), items[i - 1].objectName + " overlaps " + items[i].objectName)
            }
            const gap = page.theme.gap
            // In this window the paging error does not fit beside the other two: it waits.
            verify(errStrip.visible && undoStrip.visible)
            verify(page.stripRoom - (errStrip.height + gap) - (undoStrip.height + gap) < nextStrip.implicitHeight + gap,
                   "there is room for the paging error after all")
            compare(nextStrip.visible, false)
            stacked([body, errStrip, undoStrip])

            // A taller window holds all three.
            const low = chat.height
            loader.Layout.preferredHeight = 600
            chat.availableHeight = 600
            tryVerify(() => nextStrip.visible, 1000)
            waitForPolish(popupLayout)
            stacked([body, nextStrip, errStrip, undoStrip])

            // Small again, it waits until the undo strip goes.
            loader.Layout.preferredHeight = low
            tryVerify(() => !nextStrip.visible, 1000)
            page.clearUndo()
            tryVerify(() => nextStrip.visible, 1000)
            waitForPolish(popupLayout)
            stacked([body, nextStrip, errStrip])
            chat.sessionBus = baseBus
        }

        function test_critic_double_enter_two_actions_live_end_and_failed_phase() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Cuộc 1", "today", { time: "14:00", state: "live" }),
                historyRowObj(2, "Cuộc 2", "today", { time: "14:01" })
            ]
            const held = []
            let brokerRev = 1
            let brokerRows = rows.slice()
            let brokerLive = hexId(1)
            let brokerState = "failed"
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    scene.sentRequests.push(req)
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(brokerRows, { rev: brokerRev, total: brokerRows.length }), error: ({ name: "" }) })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    if (/^(chat-rename:|chat-pin:|chat-archive:|chat-delete:)/.test(req)) {
                        held.push({ req: req, resolve: resolve })
                        return
                    }
                    const r = replyObj.createObject(scene, { isError: false, value: pollViewReply(brokerState, 1, hexId(1), "0:0", null, { Live: brokerLive, Rev: brokerRev }), error: ({ name: "" }) })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)

            // 1. Live conversation ends while its row menu is open.
            let rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[0], 40, rItems[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            verify(findTextInItem(page.rowMenuItem.contentItem, "Dừng câu trả lời trước.") !== null)
            chat.liveChat = ""
            waitForPolish(popupLayout)
            verify(findTextInItem(page.rowMenuItem.contentItem, "Dừng câu trả lời trước.") === null, "note must vanish when live ends")
            const mRows = findMenuRowItems(page.rowMenuItem)
            compare(mRows[2].enabled, true, "Lưu trữ must become enabled when live ends")
            compare(mRows[4].enabled, true, "Xóa… must become enabled when live ends")
            page.closeMenus()

            // 2. Enter twice while rename is in flight sends only one chat-rename:.
            scene.sentRequests = []
            rItems = visibleHistoryRows(page, chat)
            mouseClick(rItems[1], 40, rItems[1].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên").clicked()
            tryVerify(() => findByName(rItems[1], "aiHistoryRenameInput", [], false) !== null, 1000)
            findByName(rItems[1], "aiHistoryRenameInput", [], false).text = "Tên mới"
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)
            // Also try archiving the same row while rename is in flight.
            page.requestArchive(hexId(2), true)
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("chat-rename:") === 0).length, 1, "Enter twice must send only one rename")
            compare(scene.sentRequests.filter(r => r.indexOf("chat-archive:") === 0).length, 0, "second action on same row must be blocked")

            // 3. Action queued during phase==="failed" is NOT dropped by drainQueue().
            page.requestPin(hexId(1), true)
            compare(held.length, 1)
            brokerRev += 1
            brokerRows = [rows[0], historyRowObj(2, "Tên mới", "today", { time: "14:01" })]
            const first = held.shift()
            first.resolve(replyObj.createObject(scene, { isError: false, value: viewReply("failed", 1, hexId(1), { Rev: brokerRev }), error: ({ name: "" }) }))
            tryVerify(() => held.length === 1, 1000, "queued pin during failed phase must survive drainQueue")
            compare(held[0].req.indexOf("chat-pin:") === 0, true)
            const second = held.shift()
            second.resolve(replyObj.createObject(scene, { isError: false, value: viewReply("failed", 1, hexId(1), { Rev: brokerRev }), error: ({ name: "" }) }))
            tryVerify(() => !chat.pending && !page.busy, 2000)

            // 4. Undo is gone after closing and reopening the page, and no timer keeps running.
            page.showUndo(hexId(2), "Cuộc 2")
            verify(page.undoItem !== null)
            chat.closeHistory(true)
            tryCompare(chat, "historyOpen", false, 1000)
            scene.queuedReplies = [{ isError: false, value: historyListJson(brokerRows, { rev: brokerRev, total: 2 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            compare(collectHistoryPage(chat).undoItem, null, "reopened page must not show stale undo strip")
            chat.sessionBus = baseBus
        }

        // An action chosen while a poll is out does not wait for that poll's answer, and
        // the keys stay on the rows meanwhile and afterwards.
        function test_a_row_action_chosen_while_a_poll_is_out_is_sent_at_once() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [1, 2, 3].map(n => historyRowObj(n, "Cuộc " + n, "today", { time: "14:0" + n }))
            let brokerRows = rows.slice()
            let brokerRev = 1
            let holdPolls = false
            const polls = []
            const actions = []
            const reply = value => replyObj.createObject(scene, { isError: false, value: value, error: ({ name: "" }) })
            const status = () => ({ Live: hexId(99), Rev: brokerRev })
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve) {
                    const req = String(msg.arguments[0])
                    if (/^(chat-archive:|chat-delete:)/.test(req)) {
                        actions.push({ req: req, resolve: resolve })
                        return
                    }
                    const r = reply(req.indexOf("history:") === 0
                        ? historyListJson(brokerRows, { rev: brokerRev, total: brokerRows.length })
                        : pollViewReply("streaming", 1, hexId(1), "0:0", null, status()))
                    if (holdPolls && req.indexOf("poll:") === 0)
                        polls.push(() => resolve(r))
                    else
                        Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 3, 2000)
            const page = collectHistoryPage(chat)
            waitForPolish(page)

            // Chosen from the row menu with the keys.
            holdPolls = true
            tryVerify(() => polls.length === 1, 1000)
            const row = visibleHistoryRows(page, chat)[1]
            row.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true, 1000)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(page, "rowMenuOpen", false, 1000)
            wait(50)
            compare(actions.length, 1, "sent while the poll is out")
            compare(row.activeFocus, true)
            compare(row.visualFocus, true)

            holdPolls = false
            polls.shift()()
            compare(actions.length, 1)
            compare(actions[0].req.indexOf("chat-archive:"), 0)
            brokerRows = [rows[0], rows[2]]
            brokerRev += 1
            actions[0].resolve(reply(viewReply("streaming", 1, hexId(1), status())))
            tryVerify(() => !page.busy && page.rowCount === 2, 2000)
            tryVerify(() => visibleHistoryRows(page, chat).some(r => r.activeFocus && r.visualFocus), 1000,
                      "the keys stay on a row")

            // Confirmed, and the page left before the poll answers.
            holdPolls = true
            tryVerify(() => polls.length === 1, 1000)
            page.beginDelete(hexId(3))
            page.confirmDelete()
            chat.closeHistory(true)
            tryCompare(chat, "historyOpen", false, 1000)
            compare(actions.length, 2)
            compare(actions[1].req.indexOf("chat-delete:"), 0)
            holdPolls = false
            polls.shift()()
            compare(actions.length, 2)
            chat.sessionBus = baseBus
        }

        function test_critic_vanish_sizes_titles_late_replies_counts_and_a11y() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const wide80 = "字".repeat(80)
            const rtlTitle = "مرحبا بالعالم تجربة نص طويل من اليمين إلى اليسار"
            const longWord = "W".repeat(80)
            const rows = [
                historyRowObj(1, wide80, "today", { time: "14:00", state: "current" }),
                historyRowObj(2, rtlTitle, "today", { time: "14:01" }),
                historyRowObj(3, longWord, "today", { time: "14:02" })
            ]
            let brokerRev = 1
            let brokerRows = rows.slice()
            let brokerArchived = false
            const heldActions = []
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, { isError: false, value: historyListJson(brokerRows, { rev: brokerRev, total: brokerRows.length, archived: brokerArchived ? 1 : 0 }), error: ({ name: "" }) })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    if (/^(chat-rename:|chat-pin:|chat-archive:|chat-delete:)/.test(req)) {
                        heldActions.push({ req: req, resolve: resolve })
                        return
                    }
                    const r = replyObj.createObject(scene, { isError: false, value: pollViewReply("streaming", 1, hexId(1), "0:0", null, { Live: hexId(99), Rev: brokerRev }), error: ({ name: "" }) })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 3, 2000)
            const page = collectHistoryPage(chat)
            waitForPolish(page)

            // 1. Accessible names of every icon button.
            compare(findByName(chat, "aiHeaderBack", [], false).Accessible.name, "Quay lại")
            compare(findByName(chat, "aiHeaderMore", [], false).Accessible.name, "Tùy chọn lịch sử")
            const searchInp = findByName(page, "aiHistorySearchInput", [], false)
            searchInp.text = "x"
            waitForPolish(page)
            compare(findByName(page, "aiHistorySearchClear", [], false).Accessible.name, "Xóa tìm kiếm")
            searchInp.text = ""
            waitForPolish(page)

            // 2. 80 wide CJK chars, RTL, and unbroken word at 366 px stay inside row width.
            const rItems = visibleHistoryRows(page, chat)
            for (let i = 0; i < 3; ++i) {
                const tItem = findByName(rItems[i], "aiHistoryRowTitle", [], false)
                verify(tItem !== null && tItem.x + tItem.width <= rItems[i].width, "row " + i + " title overflowed")
            }
            page.showUndo(hexId(1), wide80)
            waitForPolish(page)
            const undoStrip = findByName(page, "aiHistoryUndoStrip", [], false)
            const undoTxt = findByName(undoStrip, "aiStripText", [], false)
            const undoAct = findByName(undoStrip, "aiStripAction", [], false)
            verify(undoTxt.x + undoTxt.width <= undoAct.parent.x, "undo text overlapped Hoàn tác")
            page.clearUndo()

            // 3. Smallest size (366x200) and large size (600x800) with both top and bottom strips.
            for (const sz of [{ w: 366, h: 200 }, { w: 600, h: 800 }]) {
                host.width = sz.w
                host.height = sz.h
                page.showUndo(hexId(2), rtlTitle)
                waitForPolish(chat)
                const body = findByName(page, "aiHistoryBody", [], false)
                const topS = findByName(page, "aiHistoryTopStrip", [], false)
                const botS = findByName(page, "aiHistoryUndoStrip", [], false)
                verify(body.height >= 0 && body.width > 0, "bad body size at " + sz.w + "x" + sz.h)
                verify(topS.mapToItem(chat, 0, topS.height).y <= body.mapToItem(chat, 0, 0).y, "top strip overlapped body at " + sz.w + "x" + sz.h)
                verify(body.mapToItem(chat, 0, body.height).y <= botS.mapToItem(chat, 0, 0).y, "body overlapped undo at " + sz.w + "x" + sz.h)
                page.clearUndo()
            }
            host.width = 366
            host.height = 350
            waitForPolish(chat)

            // 4. Row disappears while menu, rename, or confirmation is open -> closes & keeps visible focus.
            mouseClick(rItems[2], 40, rItems[2].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            brokerRows = rows.slice(0, 2)
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 2, 2000)
            compare(page.rowMenuOpen, false, "menu must close when row vanishes")

            let curRows = visibleHistoryRows(page, chat)
            mouseClick(curRows[1], 40, curRows[1].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Đổi tên").clicked()
            tryVerify(() => page.editingRowId === hexId(2), 1000)
            brokerRows = rows.slice(0, 1)
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 1, 2000)
            compare(page.editingRowId, "", "rename must close when row vanishes")
            compare(visibleHistoryRows(page, chat)[0].activeFocus, true, "focus must move to previous row when renamed row vanishes")
            compare(visibleHistoryRows(page, chat)[0].visualFocus, true, "focus ring must be visible when renamed row vanishes")

            curRows = visibleHistoryRows(page, chat)
            mouseClick(curRows[0], 40, curRows[0].height / 2, Qt.RightButton)
            tryCompare(page, "rowMenuOpen", true, 1000)
            findMenuRowItems(page.rowMenuItem).find(r => r.text === "Xóa…").clicked()
            tryVerify(() => page.confirmRowId === hexId(1), 1000)
            brokerRows = []
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 0, 2000)
            compare(page.confirmRowId, "", "confirm must close when row vanishes")
            compare(searchInp.activeFocus, true, "focus must return to searchInput when confirmed row vanishes")

            // 5. Action reply arriving after switching into Archive does not show undo strip in Archive.
            brokerRows = rows.slice()
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 3, 2000)
            page.requestArchive(hexId(2), true)
            // Behind a poll that is out it goes when that has answered.
            tryVerify(() => heldActions.length === 1, 1000)
            brokerArchived = true
            page.setArchived(true)
            tryVerify(() => !page.busy && page.shown.archived, 2000)
            brokerRev += 1
            heldActions.shift().resolve(replyObj.createObject(scene, { isError: false, value: viewReply("streaming", 1, hexId(1), { Live: hexId(99), Rev: brokerRev }), error: ({ name: "" }) }))
            tryVerify(() => !chat.pending && !page.busy, 2000)
            compare(page.undoItem, null, "archive reply arriving inside Archive must not show undo strip")
            compare(findByName(chat, "aiHeaderBack", [], false).Accessible.name, "Quay lại lịch sử")

            // 6. Delete reply arriving after page closed still drops QML draft cleanly.
            AiDraft.set(hexId(3), "Nháp sẽ xóa", 4)
            page.beginDelete(hexId(3))
            page.confirmDelete()
            tryVerify(() => heldActions.length === 1, 1000)
            chat.closeHistory(true)
            tryCompare(chat, "historyOpen", false, 1000)
            brokerRev += 1
            heldActions.shift().resolve(replyObj.createObject(scene, { isError: false, value: viewReply("streaming", 1, hexId(1), { Live: hexId(99), Rev: brokerRev }), error: ({ name: "" }) }))
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.get(hexId(3)).text, "", "delete reply after close must still drop draft")

            // 7. Counts: 0, 1, 50, 51, 150.
            brokerArchived = false
            for (const cnt of [0, 1, 50, 51, 150]) {
                const full = []
                for (let i = 1; i <= cnt; ++i)
                    full.push(historyRowObj(i, "Cuộc " + i, "today", { time: "10:00" }))
                chat.sessionBus = {
                    asyncCall: function(msg, resolve) {
                        const req = String(msg.arguments[0])
                        if (req.indexOf("history:") === 0) {
                            const p = JSON.parse(req.slice("history:".length))
                            const start = p.Cursor === "" ? 0 : Number(p.Cursor)
                            const slice = full.slice(start, start + 50)
                            const next = start + 50 < cnt ? String(start + 50) : ""
                            const r = replyObj.createObject(scene, { isError: false, value: historyListJson(slice, { rev: brokerRev, total: cnt, next: next }), error: ({ name: "" }) })
                            Qt.callLater(() => resolve(r))
                            return
                        }
                        const r = replyObj.createObject(scene, { isError: false, value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: brokerRev }), error: ({ name: "" }) })
                        Qt.callLater(() => resolve(r))
                    }
                }
                chat.openHistory()
                tryVerify(() => collectHistoryPage(chat) !== null && !collectHistoryPage(chat).busy, 2000)
                const p = collectHistoryPage(chat)
                const lv = findByName(p, "aiHistoryList", [], false)
                while (p.shown.next !== "" && !p.shown.stalled) {
                    lv.positionViewAtIndex(lv.count - 1, ListView.End)
                    lv.forceLayout()
                    tryVerify(() => p.busy, 1000)
                    tryVerify(() => !p.busy, 2000)
                }
                compare(p.rowCount, cnt, "count mismatch for " + cnt)
                chat.closeHistory(false)
                tryCompare(chat, "historyOpen", false, 1000)
            }
            chat.sessionBus = baseBus
        }

        function test_keyboard_action_focus_strip_and_rows_data() {
            const actions = ["rename", "pin", "unpin", "archive", "unarchive", "undo", "delete"]
            const outcomes = ["accepted", "refused", "lost"]
            const out = []
            for (const act of actions) {
                for (const outcome of outcomes)
                    out.push({ tag: act + "-" + outcome, act: act, outcome: outcome })
            }
            return out
        }

        function test_keyboard_action_focus_strip_and_rows(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const isUnpin = d.act === "unpin"
            const isArchiveView = d.act === "unarchive"
            const baseRows = []
            if (isUnpin) {
                baseRows.push(historyRowObj(1, "Cuộc ghim", "pinned", { time: "20:00", pinned: true }))
                for (let i = 2; i <= 16; ++i)
                    baseRows.push(historyRowObj(i, "Cuộc " + i, i <= 12 ? "today" : "week", { time: "14:" + (i < 10 ? "0" : "") + i }))
            } else {
                baseRows.push(historyRowObj(1, "Cuộc 1", isArchiveView ? "today" : "pinned", { time: "20:00", pinned: !isArchiveView }))
                baseRows.push(historyRowObj(2, "Cuộc 2", "today", { time: "14:32" }))
                baseRows.push(historyRowObj(3, "Cuộc 3", "yesterday", { time: "17:05" }))
            }

            let brokerRev = 1
            let brokerRows = baseRows.slice()
            let brokerArchived = isArchiveView ? 3 : 0
            let failNext = d.outcome === "refused" ? "com.macosglass.IslandAI1.Error.ChatBusy"
                : d.outcome === "lost" ? "org.freedesktop.DBus.Error.NoReply" : ""
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    scene.sentRequests.push(req)
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: historyListJson(brokerRows, { rev: brokerRev, archived: brokerArchived, total: brokerRows.length }),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    if (/^(chat-rename:|chat-pin:|chat-archive:|chat-delete:)/.test(req)) {
                        if (failNext !== "") {
                            const e = failNext
                            failNext = ""
                            const r = replyObj.createObject(scene, { isError: true, value: "", error: ({ name: e }) })
                            Qt.callLater(() => reject(r))
                            return
                        }
                        brokerRev += 1
                        if (req.indexOf("chat-rename:") === 0) {
                            const p = JSON.parse(req.slice("chat-rename:".length))
                            brokerRows = brokerRows.map(x => x.ID === p.ID ? Object.assign({}, x, { Title: p.Title }) : x)
                        } else if (req.indexOf("chat-pin:") === 0) {
                            const p = JSON.parse(req.slice("chat-pin:".length))
                            if (p.On) {
                                const hit = brokerRows.find(x => x.ID === p.ID)
                                const rest = brokerRows.filter(x => x.ID !== p.ID)
                                brokerRows = [Object.assign({}, hit, { Pinned: true, Group: "pinned" })].concat(rest)
                            } else {
                                const hit = brokerRows.find(x => x.ID === p.ID)
                                const rest = brokerRows.filter(x => x.ID !== p.ID)
                                const upd = Object.assign({}, hit, { Pinned: false, Group: "week" })
                                brokerRows = rest.slice(0, 12).concat([upd], rest.slice(12))
                            }
                        } else if (req.indexOf("chat-archive:") === 0) {
                            const p = JSON.parse(req.slice("chat-archive:".length))
                            if ((p.On && !isArchiveView) || (!p.On && isArchiveView)) {
                                brokerRows = brokerRows.filter(x => x.ID !== p.IDs[0])
                                brokerArchived += p.On ? 1 : -1
                            } else if (!p.On && !isArchiveView) {
                                brokerRows = baseRows.slice()
                                brokerArchived = 0
                            }
                        } else if (req.indexOf("chat-delete:") === 0) {
                            const p = JSON.parse(req.slice("chat-delete:".length))
                            brokerRows = brokerRows.filter(x => x.ID !== p.IDs[0])
                        }
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: viewReply("ready", 1, hexId(99), { Rev: brokerRev }),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    const r = replyObj.createObject(scene, {
                        isError: false,
                        value: pollViewReply("ready", 1, hexId(99), "0:0", null, { Rev: brokerRev }),
                        error: ({ name: "" })
                    })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === baseRows.length, 2000)
            const page = collectHistoryPage(chat)
            const lv = findByName(page, "aiHistoryList", [], false)

            if (isArchiveView) {
                page.setArchived(true)
                tryVerify(() => !page.busy && page.shown.archived && page.rowCount === 3, 2000)
            }

            if (d.act === "undo") {
                // First archive row 1 (Cuộc 2) so undoStrip appears, then activate Hoàn tác by keyboard.
                const saveFail = failNext
                failNext = ""
                brokerRev += 1
                page.requestArchive(hexId(2), true)
                tryVerify(() => !chat.pending && !page.busy && page.undoItem !== null && page.rowCount === 2, 2000)
                failNext = saveFail
                const undoBtn = findByName(findByName(page, "aiHistoryUndoStrip", [], false), "aiStripAction", [], false)
                undoBtn.forceActiveFocus(Qt.TabFocusReason)
                tryCompare(undoBtn, "visualFocus", true, 500)
                keyClick(Qt.Key_Return)
            } else {
                const searchInp = findByName(page, "aiHistorySearchInput", [], false)
                searchInp.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Tab)
                if (!isUnpin)
                    keyClick(Qt.Key_Down)
                waitForPolish(page)
                keyClick(Qt.Key_Menu)
                tryCompare(page, "rowMenuOpen", true, 1000)
                if (d.act === "pin" || d.act === "unpin") {
                    keyClick(Qt.Key_Return)
                } else if (d.act === "rename") {
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Return)
                    tryVerify(() => page.editingRowId === hexId(2), 1000)
                    const inp = findByName(lv.itemAtIndex(1).rowItem, "aiHistoryRenameInput", [], false)
                    inp.text = "Tên mới"
                    keyClick(Qt.Key_Return)
                } else if (d.act === "archive") {
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Return)
                } else if (d.act === "unarchive") {
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Return)
                } else if (d.act === "delete") {
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Down)
                    keyClick(Qt.Key_Return)
                    tryVerify(() => page.confirmRowId === hexId(2), 1000)
                    keyClick(Qt.Key_Tab)
                    keyClick(Qt.Key_Return)
                }
            }

            tryVerify(() => !chat.pending && !page.busy, 2000)
            wait(20)
            waitForPolish(page)

            const errStrip = findByName(page, "aiHistoryActionError", [], true)
            const undoStrip = findByName(page, "aiHistoryUndoStrip", [], true)
            const activeItem = chat.Window.window.activeFocusItem
            verify(activeItem !== null, d.tag + ": activeFocusItem must not be null")

            // Strip assertions.
            if (d.outcome === "refused") {
                verify(errStrip.visible, d.tag + ": error strip must be visible")
                compare(errStrip.text, "Dừng câu trả lời trước.", d.tag + ": error strip text")
                compare(undoStrip.visible, d.act === "undo", d.tag + ": undo strip visibility")
            } else if (d.outcome === "lost") {
                compare(errStrip.visible, false, d.tag + ": lost reply must show no error strip")
                compare(undoStrip.visible, d.act === "undo", d.tag + ": undo strip visibility")
            } else {
                compare(errStrip.visible, false, d.tag + ": accepted action must show no error strip")
                compare(undoStrip.visible, d.act === "archive", d.tag + ": undo strip only on accepted archive")
                if (d.act === "archive")
                    compare(findByName(undoStrip, "aiStripText", [], false).text, "Đã lưu trữ “Cuộc 2”")
            }

            // Row and focus assertions.
            // An accepted undo ends the strip at once, before the row is listed again:
            // the focus goes to the next row and stays there.
            const wantRowId = (d.outcome === "accepted" && (d.act === "archive" || d.act === "unarchive" || d.act === "delete" || d.act === "undo"))
                ? hexId(3) : (isUnpin ? hexId(1) : hexId(2))
            if (d.act === "rename" && d.outcome !== "accepted") {
                compare(page.editingRowId, hexId(2), d.tag + ": rename stays open on " + d.outcome)
                const del = lv.itemAtIndex(1)
                const inp = findByName(del.rowItem, "aiHistoryRenameInput", [], false)
                compare(inp.activeFocus, true, d.tag + ": focus stays on renameInput")
                compare(del.rowItem.background.border.width, chat.theme.focus, d.tag + ": rename ring visible")
                compare(page.shown.rows[1].title, "Cuộc 2", d.tag + ": row title unchanged")
            } else if (d.act === "undo" && d.outcome !== "accepted") {
                const undoBtn = findByName(undoStrip, "aiStripAction", [], false)
                compare(undoBtn.activeFocus, true, d.tag + ": Hoàn tác keeps focus")
                compare(undoBtn.visualFocus, true, d.tag + ": Hoàn tác keeps visible ring")
                compare(page.rowCount, 2, d.tag + ": row stays archived")
            } else {
                const idx = page.findRowIndex(wantRowId)
                verify(idx >= 0, d.tag + ": expected target row in list: " + wantRowId)
                const del = lv.itemAtIndex(idx)
                verify(del !== null && del.rowItem !== null, d.tag + ": focused row delegate must exist")
                compare(del.rowItem.activeFocus, true, d.tag + ": focus must be on row " + wantRowId)
                compare(del.rowItem.visualFocus, true, d.tag + ": focus ring must be visible on row " + wantRowId)
                if (d.act === "rename")
                    compare(page.shown.rows[idx].title, "Tên mới")
                if (d.act === "pin")
                    compare(page.shown.rows[idx].pinned, d.outcome === "accepted")
                if (d.act === "unpin")
                    compare(page.shown.rows[idx].pinned, d.outcome !== "accepted")
                if (d.act === "archive" || d.act === "unarchive" || d.act === "delete")
                    compare(page.rowCount, d.outcome === "accepted" ? 2 : 3)
                if (d.act === "undo")
                    compare(page.rowCount, 3)
            }
            chat.sessionBus = baseBus
        }

        function test_late_reply_and_archive_switch_clear_state() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Cuộc A", "today", { time: "14:00", state: "current" }),
                historyRowObj(2, "Cuộc B", "today", { time: "14:01" })
            ]
            const held = []
            let brokerRev = 1
            let brokerRows = rows.slice()
            let brokerArchived = false
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: historyListJson(brokerArchived ? [rows[1]] : brokerRows, { rev: brokerRev, archived: brokerArchived ? 1 : 0, total: brokerRows.length }),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    if (/^(chat-archive:|chat-pin:|chat-rename:|chat-delete:)/.test(req)) {
                        held.push({ req: req, resolve: resolve })
                        return
                    }
                    const r = replyObj.createObject(scene, {
                        isError: false,
                        value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Rev: brokerRev }),
                        error: ({ name: "" })
                    })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)

            // 1. Archive, close and reopen before reply arrives: late reply must NOT show blank undo strip.
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            let page = collectHistoryPage(chat)
            page.requestArchive(hexId(2), true)
            compare(held.length, 1)
            chat.closeHistory(true)
            tryCompare(chat, "historyOpen", false, 1000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            page = collectHistoryPage(chat)
            brokerRev += 1
            brokerRows = [rows[0]]
            held.shift().resolve(replyObj.createObject(scene, { isError: false, value: viewReply("ready", 1, hexId(1), { Rev: brokerRev }), error: ({ name: "" }) }))
            tryVerify(() => !chat.pending && !page.busy && page.rowCount === 1, 2000)
            compare(page.undoItem, null, "late reply without open action must not show blank undo strip")

            // 2. Archive, call setArchived(true) before reply arrives (while shown.archived is still false): no undo inside Archive.
            brokerRows = rows.slice()
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 2, 2000)
            page.requestArchive(hexId(2), true)
            compare(held.length, 1)
            brokerArchived = true
            page.setArchived(true)
            // Deliver archive reply before the Archive history: list finishes.
            brokerRev += 1
            held.shift().resolve(replyObj.createObject(scene, { isError: false, value: viewReply("ready", 1, hexId(1), { Rev: brokerRev }), error: ({ name: "" }) }))
            compare(page.undoItem, null, "archive reply after setArchived(true) must not open undo strip even before list loads")
            tryVerify(() => !chat.pending && !page.busy && page.shown.archived, 2000)
            compare(page.undoItem, null, "undo strip must stay absent inside Archive")

            // 3. Entering and leaving Archive clears undo, error, rename and confirmation.
            brokerArchived = false
            page.setArchived(false)
            tryVerify(() => !page.busy && !page.shown.archived && page.rowCount === 2, 2000)
            page.showUndo(hexId(2), "Cuộc B")
            page.actionErrorText = "Dừng câu trả lời trước."
            page.beginRename(hexId(1))
            brokerArchived = true
            page.setArchived(true)
            compare(page.undoItem, null, "entering Archive clears undo")
            compare(page.actionErrorText, "", "entering Archive clears error")
            compare(page.editingRowId, "", "entering Archive clears rename")
            tryVerify(() => !page.busy && page.shown.archived, 2000)
            page.beginDelete(hexId(2))
            compare(page.confirmRowId, hexId(2))
            page.actionErrorText = "Không lưu được lịch sử."
            page.showUndo(hexId(1), "Cuộc A")
            brokerArchived = false
            page.setArchived(false)
            compare(page.undoItem, null, "leaving Archive clears undo")
            compare(page.actionErrorText, "", "leaving Archive clears error")
            compare(page.confirmRowId, "", "leaving Archive clears confirm")
            tryVerify(() => !page.busy && !page.shown.archived, 2000)
            chat.sessionBus = baseBus
        }

        function test_hiding_strips_moves_focus_to_search() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const rows = [
                historyRowObj(1, "Cuộc A", "today", { time: "14:00", state: "current" }),
                historyRowObj(2, "Cuộc B", "today", { time: "14:01" })
            ]
            scene.queuedReplies = [{ isError: false, value: pollViewReply("streaming", 1, hexId(1), "0:0", null, { Live: hexId(99), Rev: 1 }) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            const pt = findTimers(chat, [], []).find(t => t.objectName === "aiPollTimer")
            if (pt) pt.stop()
            scene.queuedReplies = [{ isError: false, value: historyListJson(rows, { rev: 1, total: 2 }) }]
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 2, 2000)
            const page = collectHistoryPage(chat)
            const searchInp = findByName(page, "aiHistorySearchInput", [], false)

            // 1. undoTimer expires while Hoàn tác holds keyboard focus (archived row is no longer in list).
            page.showUndo(hexId(99), "Cuộc đã lưu trữ")
            waitForPolish(page)
            const undoBtn = findByName(findByName(page, "aiHistoryUndoStrip", [], false), "aiStripAction", [], false)
            undoBtn.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(undoBtn, "activeFocus", true, 500)
            const undoTimer = findByName(page, "aiHistoryUndoTimer", [], true)
            undoTimer.triggered()
            waitForPolish(page)
            compare(page.undoItem, null)
            compare(undoBtn.activeFocus, false, "hidden Hoàn tác must not keep activeFocus")
            compare(searchInp.activeFocus, true, "focus must move to searchInput when undoTimer expires")

            // 2. waitingStripSpec becomes null while Dừng holds keyboard focus.
            const topStrip = findByName(page, "aiHistoryTopStrip", [], false)
            verify(topStrip.visible)
            const acts = []
            for (let i = 0; i < topStrip.children.length; ++i) {
                const c = topStrip.children[i]
                for (let j = 0; c.children && j < c.children.length; ++j)
                    if (c.children[j].objectName === "aiStripAction")
                        acts.push(c.children[j])
            }
            const stopBtn = acts.find(a => a.text === "Dừng")
            verify(stopBtn !== null)
            stopBtn.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(stopBtn, "activeFocus", true, 500)
            chat.liveChat = ""
            chat.phase = "ready"
            waitForPolish(page)
            compare(topStrip.visible, false)
            compare(searchInp.activeFocus, true, "focus must move to searchInput when topStrip hides")
        }

        // A broker that lists what it is given and answers actions when told to.
        function heldBroker(chat, rows) {
            const broker = { held: [], rows: rows, rev: 1, view: 1 }
            const answer = (resolve, reject, value, error) => {
                const r = replyObj.createObject(scene, { isError: error !== "", value: value, error: ({ name: error }) })
                Qt.callLater(() => error !== "" ? reject(r) : resolve(r))
            }
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0)
                        answer(resolve, reject, historyListJson(broker.rows, { rev: broker.rev, total: broker.rows.length }), "")
                    else if (/^(chat-archive:|chat-pin:|chat-rename:|chat-delete:)/.test(req))
                        broker.held.push({ req: req, resolve: resolve, reject: reject })
                    else
                        answer(resolve, reject, pollViewReply("ready", broker.view, broker.view === 1 ? hexId(1) : hexId(9),
                                                              "0:0", null, { Rev: broker.rev }), "")
                }
            }
            broker.done = () => {
                const h = broker.held.shift()
                broker.rev += 1
                answer(h.resolve, h.reject, viewReply("ready", broker.view, broker.view === 1 ? hexId(1) : hexId(9),
                                                      { Rev: broker.rev }), "")
            }
            broker.fail = name => {
                const h = broker.held.shift()
                answer(h.resolve, h.reject, "", name)
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            return broker
        }

        function openedHistory(chat, count) {
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === count, 2000)
            return collectHistoryPage(chat)
        }

        readonly property string refusedText: "Chưa thực hiện được. Hãy thử lại."
        readonly property string lengthText: "Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại."

        // A page that stands at "ready", over a broker whose next view is not asked for by itself.
        function readyChat() {
            const chat = loadChat(false)
            const b = answerBroker(chat)
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.phase === "ready", 2000)
            return { chat: chat, b: b }
        }

        function test_a_refused_send_asks_again_and_blames_the_length_only_when_it_is_that_data() {
            return [{ tag: "short", text: "Câu ngắn", long: false },
                    // 4096 bytes is the most the broker takes.
                    { tag: "at-the-limit", text: "a".repeat(4096), long: false },
                    { tag: "one-over", text: "a".repeat(4097), long: true },
                    { tag: "bytes-not-letters", text: "ố".repeat(1366), long: true },
                    { tag: "four-byte-letters", text: "😀".repeat(1025), long: true }]
        }

        // The worker ended while the page stood at "ready".
        function test_a_refused_send_asks_again_and_blames_the_length_only_when_it_is_that(d) {
            const t = readyChat()
            const plain = t.b.override
            t.b.override = req => {
                if (req.indexOf("turn:") !== 0)
                    return plain(req)
                t.b.state = "failed"
                return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
            }
            const composer = findComposer(t.chat, [])
            composer.text = d.text
            t.b.sent = []
            t.chat.submit()
            tryCompare(t.chat, "phase", "failed", 2000)
            compare(t.b.of("poll:").length, 1)
            compare(t.chat.note, d.long ? lengthText : refusedText)
            compare(composer.text, d.text)
        }

        // Files may go with no words, so no words are not why it was refused.
        function test_a_refused_send_of_files_alone_does_not_blame_the_words() {
            const t = readyChat()
            t.b.override = req => {
                if (req.indexOf("turn:") === 0)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidTurn" }
                if (req.indexOf("poll:") === 0)
                    return { value: pollViewReply("ready", 1, hexId(1), "0:0", null,
                                                  { Items: [{ ID: "7", Kind: "text", Name: "a.txt", Bytes: 4, Warn: "", Thumb: "" }] }) }
                return undefined
            }
            t.chat.pollNow()
            tryVerify(() => !t.chat.pending && t.chat.stagedIds().length === 1, 2000)
            t.chat.submit()
            tryVerify(() => !t.chat.pending && t.chat.note !== "", 2000)
            compare(t.chat.note, refusedText)
        }

        function test_a_changed_file_list_is_read_before_the_next_send() {
            const t = readyChat()
            let staged = "7"
            const item = id => ({ ID: id, Kind: "text", Name: id + ".txt", Bytes: 4, Warn: "", Thumb: "" })
            t.b.override = req => {
                if (req.indexOf("turn:") === 0)
                    return JSON.parse(req.slice(5)).Items.join() === staged ? undefined : { error: "com.macosglass.IslandAI1.Error.ItemsChanged" }
                if (req.indexOf("poll:") === 0)
                    return { value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Items: [item(staged)] }) }
                return undefined
            }
            t.chat.pollNow()
            tryVerify(() => !t.chat.pending && t.chat.stagedIds().join() === "7", 2000)
            findComposer(t.chat, []).text = "Kèm tệp"
            // Changed from another view.
            staged = "8"
            t.b.sent = []
            t.chat.submit()
            tryVerify(() => !t.chat.pending && t.chat.stagedIds().join() === "8", 2000, "the new list is not shown")
            compare(t.b.of("poll:").length, 1)
            verify(findTextInItem(findByName(t.chat, "aiDockNotice", [], false), "Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi.") !== null)
            t.b.override = req => req.indexOf("poll:") === 0
                ? { value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Items: [item(staged)] }) } : undefined
            t.b.sent = []
            t.chat.submit()
            tryVerify(() => t.b.of("turn:").length === 1, 2000)
            compare(t.b.body("turn:", 0).Items, ["8"])
        }

        function test_a_refused_request_is_followed_by_one_poll() {
            const t = readyChat()
            const plain = t.b.override
            t.b.override = req => req === "folders" ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : plain(req)
            t.b.sent = []
            t.chat.enqueue("folders")
            tryVerify(() => t.b.of("poll:").length === 1 && !t.chat.pending, 2000)
            wait(150)
            compare(t.b.of("poll:").length, 1)
        }

        // Asked again at once it would be refused again, for ever.
        function test_a_refused_poll_is_not_repeated_at_once() {
            const t = readyChat()
            t.b.override = req => req.indexOf("poll:") === 0 ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            t.b.sent = []
            t.chat.pollNow()
            tryCompare(t.chat, "pending", false, 2000)
            wait(150)
            compare(t.b.of("poll:").length, 1)
        }

        // Two views of one broker whose AI tab stays loaded, as in Islands on two screens.
        // Only one is shown at a time here; the second is hidden at first.
        function twoViews() {
            const one = loadChat(false)
            const b = answerBroker(one)
            const two = Qt.createComponent("TrialChat.qml").createObject(popupLayout,
                { transportEnabled: false, sessionBus: one.sessionBus, visible: false })
            verify(two !== null)
            two.availableHeight = 350
            b.chat = ""
            // A page that is up to date gets no rows again, and each chat has its own.
            const plain = b.override
            b.override = req => {
                const at = /^poll:edit:(\d+):(\d+):/.exec(req)
                if (at && Number(at[1]) === b.view && Number(at[2]) > 0)
                    return { value: pollViewReply(b.state, b.view, b.chat, at[2] + ":0") }
                return plain(req)
            }
            one.transportEnabled = true
            one.pollNow()
            tryVerify(() => !one.pending && one.hasHydrated, 2000)
            two.transportEnabled = true
            tryVerify(() => !two.pending, 2000)
            return { one: one, two: two, b: b }
        }

        function show(t, view) {
            const other = view === t.one ? t.two : t.one
            other.visible = false
            view.visible = true
            tryVerify(() => !view.pending && view.hasHydrated && !other.pending, 2000)
            wait(100)
        }

        function test_a_view_shown_again_does_not_send_what_the_other_sent() {
            const t = twoViews()
            findComposer(t.one, []).text = "Câu đã gửi"
            show(t, t.two)
            compare(findComposer(t.two, []).text, "Câu đã gửi")
            t.two.submit()
            tryVerify(() => !t.two.pending && t.b.of("turn:").length === 1, 2000)
            t.b.state = "ready"
            show(t, t.one)
            compare(findComposer(t.one, []).text, "")
            t.one.submit()
            wait(100)
            compare(t.b.of("turn:").length, 1, "sent a second time")
            t.two.destroy()
        }

        function test_a_view_shown_again_has_the_draft_the_other_wrote() {
            const t = twoViews()
            show(t, t.two)
            findComposer(t.two, []).text = "Một đoạn nháp dài"
            show(t, t.one)
            const composer = findComposer(t.one, [])
            compare(composer.text, "Một đoạn nháp dài")
            composer.insert(composer.length, "!")
            compare(AiDraft.get("new").text, "Một đoạn nháp dài!")
            t.two.destroy()
        }

        // The draft belongs to the conversation on screen, not to the one the view left.
        function test_a_view_shown_again_follows_the_conversation_the_other_opened() {
            const t = twoViews()
            show(t, t.two)
            findComposer(t.two, []).text = "Cho cuộc mới"
            show(t, t.one)
            t.b.rows = [12]
            verify(t.one.openChat(hexId(5)))
            tryVerify(() => !t.one.pending && t.one.viewedChat === hexId(5), 2000)
            AiDraft.set(hexId(5), "Nháp của cuộc năm", 3)
            t.b.sent = []
            show(t, t.two)
            const composer = findComposer(t.two, [])
            compare(composer.text, "Nháp của cuộc năm")
            compare(composer.cursorPosition, 3)
            tryCompare(findAgentPanel(t.two, []), "width", t.two.width)
            compare(findAgentPanel(t.two, []).countText("Đáp 12"), 1, "the page is of the old conversation")
            t.two.submit()
            tryVerify(() => t.b.of("turn:").length === 1, 2000)
            compare(t.b.body("turn:", 0).Text, "Nháp của cuộc năm")
            compare(t.b.body("turn:", 0).Chat, hexId(5))
            compare(AiDraft.get("new").text, "Cho cuộc mới")
            t.two.destroy()
        }

        function deleteRow(page, n) {
            page.beginDelete(hexId(n), true)
            compare(page.confirmRowId, hexId(n))
            page.confirmDelete(true)
        }

        function deletionRequest(ids, run) {
            return ids ? "chat-delete:" + JSON.stringify({ IDs: ids.map(n => hexId(n)), Run: run })
                       : "chat-delete-all:" + JSON.stringify({ Run: run })
        }

        // What the broker got of what changes or ends the history, in its order.
        function changesSent(b) {
            return b.sent.filter(r => /^(chat-pin:|chat-delete|logout)/.test(r))
        }

        function test_a_deletion_carries_the_run_of_the_list_data() {
            return [{ tag: "row" }, { tag: "several" }, { tag: "all" }]
        }

        function test_a_deletion_carries_the_run_of_the_list(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.sent = []
            if (d.tag === "row") {
                deleteRow(page, 2)
            } else if (d.tag === "several") {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                page.toggleSelected(hexId(3))
                page.beginDeleteMany(true)
                page.confirmDeleteMany(true)
            } else {
                page.beginDeleteAll(true)
                page.confirmDeleteAll(true)
            }
            tryVerify(() => !chat.pending && changesSent(b).length === 1, 2000)
            compare(changesSent(b)[0], deletionRequest(d.tag === "row" ? [2] : d.tag === "several" ? [2, 3] : null, b.run))
        }

        function test_a_reply_with_a_broken_run_is_no_reply_data() {
            return [{ tag: "short", run: "abc" }, { tag: "number", run: 7 }, { tag: "capitals", run: "A".repeat(32) }]
        }

        function test_a_reply_with_a_broken_run_is_no_reply(d) {
            const chat = loadChat(false)
            const list = { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 1, Run: d.run }
            compare(chat.parseReply(JSON.stringify(list), false, true), null)
            compare(chat.parseReply(viewReply("ready", 1, hexId(1), { Run: d.run }), false), null)
            list.Run = "0f".repeat(16)
            verify(chat.parseReply(JSON.stringify(list), false, true) !== null)
            verify(chat.parseReply(viewReply("ready", 1, hexId(1), { Run: list.Run }), false) !== null)
        }

        function test_a_refused_history_action_asks_for_the_view() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.refuse = "com.macosglass.IslandAI1.Error.ChatBusy"
            b.sent = []
            page.requestArchive(hexId(2), true)
            tryVerify(() => !chat.pending && b.of("poll:").length === 1, 2000)
        }

        // A change in flight, so that what is confirmed after it waits its turn.
        function behindAPin() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.hold = req => req.indexOf("chat-pin:") === 0
            b.sent = []
            page.requestPin(hexId(1), true)
            deleteRow(page, 2)
            deleteRow(page, 3)
            compare(changesSent(b).length, 1, "both wait behind the pin")
            return { chat: chat, b: b, page: page }
        }

        function test_confirmed_deletions_go_out_before_a_sign_out() {
            const t = behindAPin()
            t.b.hold = req => req.indexOf("chat-pin:") === 0 || req.indexOf("chat-delete:") === 0 || req === "logout"
            verify(t.chat.enqueue("logout"))
            compare(changesSent(t.b).slice(1), [deletionRequest([2], t.b.run), deletionRequest([3], t.b.run), "logout"])
        }

        // Behind a request that the sign-out has to wait for, too.
        function test_confirmed_deletions_do_not_wait_with_the_sign_out() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.hold = req => req.indexOf("turn:") === 0
            b.sent = []
            chat.enqueue("turn:" + JSON.stringify({ Text: "Hỏi", Items: [], Confirm: false, Token: "t1", Chat: hexId(1) }))
            deleteRow(page, 2)
            verify(chat.enqueue("logout"))
            compare(changesSent(b), [deletionRequest([2], b.run)])
            b.release("turn:")
            tryVerify(() => changesSent(b).length === 2 && !chat.pending, 2000)
            compare(changesSent(b)[1], "logout")
        }

        function test_a_waiting_deletion_is_not_lost_with_the_queue_data() {
            return [{ tag: "broker-gone", how: "gone", error: "org.freedesktop.DBus.Error.ServiceUnknown", told: true },
                    { tag: "broker-asked-anew", how: "anew", error: "com.macosglass.IslandAI1.Error.OtherRun", told: true },
                    // Signed out from another view: the same broker still takes it.
                    { tag: "signed-out-elsewhere", how: "closed", error: "", told: false }]
        }

        function test_a_waiting_deletion_is_not_lost_with_the_queue(d) {
            const t = behindAPin()
            const run = t.b.run
            t.b.hold = req => req.indexOf("chat-pin:") === 0 || req.indexOf("chat-delete:") === 0
            if (d.how === "gone") {
                t.chat.disconnected()
            } else if (d.how === "anew") {
                t.chat.reconnect()
            } else {
                t.b.override = req => req.indexOf("chat-pin:") === 0 ? { value: viewReply("closed", 9, "") } : undefined
                t.b.release("chat-pin:")
                tryCompare(t.chat, "phase", "closed", 2000)
            }
            compare(t.b.of("chat-delete:"), [deletionRequest([2], run), deletionRequest([3], run)])
            t.b.refuse = d.error
            t.b.release("chat-delete:")
            t.b.release("chat-delete:")
            compare(t.chat.dockNoticeLines, d.told ? [refusedText] : [])
        }

        function test_confirmed_deletions_go_out_when_the_tab_is_left_data() {
            return [{ tag: "unloaded", unload: true }, { tag: "transport-off", unload: false }]
        }

        function test_confirmed_deletions_go_out_when_the_tab_is_left(d) {
            failOnWarning(/TypeError|ReferenceError/)
            const t = behindAPin()
            const run = t.b.run
            t.b.hold = req => true
            if (d.unload)
                loader.setSource("")
            else
                t.chat.transportEnabled = false
            compare(changesSent(t.b).slice(1), [deletionRequest([2], run), deletionRequest([3], run)])
            // Their answers may come when the tab is gone.
            wait(50)
            t.b.refuse = "com.macosglass.IslandAI1.Error.OtherRun"
            t.b.release("chat-delete:")
            t.b.release("chat-delete:")
            wait(50)
        }

        function test_a_deletion_sent_past_the_queue_takes_its_drafts_along_data() {
            const rows = []
            for (const of of ["one", "several", "all"])
                for (const refused of [false, true])
                    rows.push({ tag: of + (refused ? "-refused" : "-done"), of: of, refused: refused,
                                gone: refused ? [] : of === "one" ? [2] : of === "several" ? [2, 3] : [2, 3, 4] })
            return rows
        }

        function test_a_deletion_sent_past_the_queue_takes_its_drafts_along(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            // The deletion waits behind a request on its way.
            b.hold = req => req.indexOf("turn:") === 0
            chat.enqueue("turn:" + JSON.stringify({ Text: "Hỏi", Items: [], Confirm: false, Token: "t1", Chat: hexId(1) }))
            if (d.of === "one") {
                deleteRow(page, 2)
            } else if (d.of === "several") {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                page.toggleSelected(hexId(3))
                page.beginDeleteMany(true)
                page.confirmDeleteMany(true)
            } else {
                page.beginDeleteAll(true)
                page.confirmDeleteAll(true)
            }
            for (const n of [2, 3, 4])
                AiDraft.set(hexId(n), "Nháp " + n, 1)
            AiDraft.set("new", "Nháp mới", 1)
            b.sent = []
            b.hold = req => true
            loader.setSource("")
            compare(changesSent(b).length, 1, "sent as the tab was left")
            compare(AiDraft.get(hexId(2)).text, "Nháp 2", "not before the broker has done it")
            if (d.refused)
                b.refuse = "com.macosglass.IslandAI1.Error.OtherRun"
            b.release("chat-delete")
            for (const n of [2, 3, 4])
                compare(AiDraft.get(hexId(n)).text, d.gone.indexOf(n) === -1 ? "Nháp " + n : "", "draft " + n)
            compare(AiDraft.get("new").text, "Nháp mới")
        }

        function deletionInFlight() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.hold = req => req.indexOf("chat-delete:") === 0
            b.sent = []
            deleteRow(page, 2)
            compare(b.waiting("chat-delete:"), 1)
            return { chat: chat, b: b, page: page }
        }

        function test_a_deletion_refused_after_the_broker_is_gone_is_told() {
            const t = deletionInFlight()
            t.chat.disconnected()
            t.b.refuse = "org.freedesktop.DBus.Error.NoReply"
            t.b.release("chat-delete:")
            compare(t.chat.dockNoticeLines, [refusedText])
            // The page of the next broker clears the old notices.
            t.b.view += 5
            t.chat.reconnect()
            tryVerify(() => !t.chat.pending && t.chat.hasHydrated, 2000)
            compare(t.chat.dockNoticeLines, [refusedText])
        }

        function test_a_deletion_refused_while_the_broker_is_asked_anew_is_told() {
            const t = deletionInFlight()
            t.b.view += 5
            t.b.hold = req => req.indexOf("chat-delete:") === 0 || req.indexOf("poll:") === 0
            t.chat.reconnect()
            t.b.refuse = "com.macosglass.IslandAI1.Error.OtherRun"
            t.b.release("chat-delete:")
            t.b.refuse = ""
            t.b.release("poll:")
            tryCompare(t.chat, "pending", false, 2000)
            compare(t.chat.dockNoticeLines, [refusedText])
        }

        function test_a_deletion_done_after_it_was_overtaken_says_nothing() {
            const t = deletionInFlight()
            t.chat.disconnected()
            t.b.release("chat-delete:")
            compare(t.chat.dockNoticeLines, [])
            compare(t.chat.phase, "offline")
        }

        function test_a_deletion_refused_around_a_sign_out_is_told_data() {
            const out = []
            for (const waiting of [false, true])
                for (const first of ["delete", "logout"])
                    out.push({ tag: (waiting ? "waiting-" : "in-flight-") + first + "-first", waiting: waiting, first: first })
            return out
        }

        function test_a_deletion_refused_around_a_sign_out_is_told(d) {
            let t = null
            if (d.waiting) {
                t = behindAPin()
                t.b.hold = req => req.indexOf("chat-delete:") === 0 || req === "logout"
            } else {
                t = deletionInFlight()
                t.b.hold = req => req.indexOf("chat-delete:") === 0 || req === "logout"
            }
            verify(t.chat.enqueue("logout"))
            const refuse = () => {
                t.b.refuse = "com.macosglass.IslandAI1.Error.OtherRun"
                while (t.b.waiting("chat-delete:") > 0)
                    t.b.release("chat-delete:")
                t.b.refuse = ""
            }
            if (d.first === "delete")
                refuse()
            t.b.release("logout")
            tryCompare(t.chat, "phase", "closed", 2000)
            if (d.first === "logout")
                refuse()
            compare(t.chat.dockNoticeLines, [refusedText])
        }

        function test_a_message_the_worker_never_got_stands_again_data() {
            return [{ tag: "conversation", chat: hexId(1) }, { tag: "new-conversation", chat: "" }]
        }

        // While the message is on its way the broker says nothing new but that it connects.
        function test_a_message_the_worker_never_got_stands_again(d) {
            const chat = loadChat(false)
            const b = answerBroker(chat)
            const files = [{ ID: "7", Kind: "text", Name: "a.txt", Bytes: 4, Warn: "", Thumb: "" }]
            b.chat = d.chat
            let turn = null, asked = 0
            b.override = req => {
                if (req.indexOf("turn:") === 0) {
                    turn = { Token: JSON.parse(req.slice(5)).Token, State: "opening" }
                    return { value: viewReply("connecting", 1, d.chat, { Turn: turn, Items: files }) }
                }
                if (req.indexOf("poll:") !== 0)
                    return undefined
                if (turn && ++asked > 2)
                    turn = { Token: turn.Token, State: "refused", Reason: "worker" }
                const state = turn && turn.State === "opening" ? "connecting" : "ready"
                return { value: pollViewReply(state, 1, d.chat, "0:0", null, Object.assign({ Items: files }, turn ? { Turn: turn } : {})) }
            }
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedIds().length === 1, 2000)
            const composer = findComposer(chat, [])
            composer.text = "Gửi kèm tệp"
            chat.submit()
            tryCompare(chat, "phase", "connecting", 2000)
            compare(composer.text, "Gửi kèm tệp")
            compare(chat.stagedIds(), ["7"])
            tryVerify(() => chat.phase === "ready" && !chat.pending, 4000)
            verify(asked >= 3)
            compare(composer.text, "Gửi kèm tệp")
            compare(chat.stagedIds(), ["7"])
            compare(chat.refusedReason, "worker")
            compare(AiDraft.get(d.chat || "new").text, "Gửi kèm tệp")
        }

        // session/resume failed for a message with a file: the drawing keeps the draft in the locked field.
        function test_a_message_that_could_not_resume_stays_and_goes_along() {
            const chat = loadChat(false)
            const b = answerBroker(chat)
            const files = [{ ID: "7", Kind: "text", Name: "a.txt", Bytes: 4, Warn: "", Thumb: "" }]
            const words = "Viết giúp mình một lời mời ngắn nhé."
            let turn = null
            b.override = req => {
                if (req.indexOf("turn:") === 0) {
                    turn = { Token: JSON.parse(req.slice(5)).Token, State: "opening" }
                    return { value: viewReply("connecting", 1, hexId(1), { Turn: turn, Items: files }) }
                }
                if (req === "chat-carry")
                    return { value: viewReply("ready", 2, "", { Carried: true, Items: files }) }
                if (req.indexOf("poll:") !== 0)
                    return undefined
                if (b.of("chat-carry").length)
                    return { value: pollViewReply("ready", 2, "", "0:0", null, { Items: files }) }
                if (!turn)
                    return { value: pollViewReply("ready", 1, hexId(1), "0:0", null, { Items: files }) }
                return { value: pollViewReply("ready", 1, hexId(1), "0:0", null,
                    { Access: "failed", Items: files, Turn: { Token: turn.Token, State: "refused", Reason: "open" } }) }
            }
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.stagedIds().length === 1, 2000)
            const composer = findComposer(chat, [])
            composer.text = words
            chat.submit()
            tryCompare(chat, "chatAccess", "failed", 4000)
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)

            compare(composer.text, words)
            compare(composer.readOnly, true)
            verify(composer.visible && composer.width > 0 && composer.height > 0)
            verify(composer.contentHeight > 0)
            mouseDrag(composer, 2, 8, composer.width - 8, 0)
            verify(composer.selectedText.length > 0 && words.indexOf(composer.selectedText) !== -1,
                   "cannot select: " + composer.selectedText)
            compare(chat.stagedIds(), ["7"])

            const strip = findByName(chat, "aiStatusStrip", [], false)
            verify(strip !== null)
            const startNew = findByName(strip, "aiStripAction", [], false)
            compare(startNew.text, "Bắt đầu cuộc mới")
            wait(50)
            mouseClick(startNew)
            tryVerify(() => !chat.pending && chat.viewedChat === "", 2000)
            compare(composer.text, words)
            compare(composer.readOnly, false)
            compare(chat.stagedIds(), ["7"])
            compare(b.of("turn:").length, 1, "nothing is sent on the way")
            // The pointer stays for the next test: not over a row of its page.
            mouseMove(scene, 1, 1)
        }

        // .back svg is drawn at 20 px; the button keeps its size.
        function test_the_back_arrow_is_drawn_at_its_size() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", question())
            const history = findByName(chat, "aiHeaderHistory", [], false)
            mouseClick(history)
            tryVerify(() => collectHistoryPage(chat) !== null, 2000)
            waitForPolish(popupLayout)
            const back = findByName(chat, "aiHeaderBack", [], false)
            const arrows = []
            const walk = node => {
                if (node.name === "back")
                    arrows.push([node.width, node.height])
                const kids = node.children || []
                for (let i = 0; i < kids.length; ++i)
                    walk(kids[i])
            }
            walk(back)
            compare(arrows, [[20, 20]])
            compare([back.width, back.height], [chat.theme.control, chat.theme.control])
            mouseMove(scene, 1, 1)
        }

        function test_a_reply_belongs_to_the_action_with_its_number_data() {
            return [{ tag: "done" }, { tag: "refused" }, { tag: "lost" }]
        }

        // Every pair of two actions on one conversation: the first is still on its way
        // when the page is closed, opened again and the second is asked for.
        function test_a_reply_belongs_to_the_action_with_its_number(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            const target = hexId(2)
            const broker = heldBroker(chat, [historyRowObj(1, "Cuộc A", "today", { time: "14:00" }),
                                             historyRowObj(2, "Cuộc B", "today", { time: "14:01" })])
            const acts = {
                rename: page => {
                    page.beginRename(target)
                    findByName(page, "aiHistoryRenameInput", [], false).text = "Tên mới"
                    page.commitRename()
                },
                pin: page => page.requestPin(target, true),
                archive: page => page.requestArchive(target, true),
                delete: page => {
                    page.beginDelete(target)
                    page.confirmDelete()
                },
                undo: page => {
                    page.showUndo(target, "Cuộc B")
                    page.triggerUndo()
                }
            }
            const names = Object.keys(acts)
            const found = []
            let pair = 0
            for (const first of names) {
                for (const second of names) {
                    if (first === second)
                        continue
                    const refuse = (pair++ + (d.tag === "refused" ? 1 : 0)) % 2 === 1
                    const what = first + " then " + second + (refuse ? " (refused)" : "") + ": "
                    const expect = (got, want, field) => {
                        if (got !== want)
                            found.push(what + field + " is " + got + ", not " + want)
                    }
                    let page = openedHistory(chat, 2)
                    // Behind a poll the action waits its turn.
                    tryCompare(chat, "pending", false, 2000)
                    acts[first](page)
                    compare(broker.held.length, 1)
                    chat.closeHistory(true)
                    tryCompare(chat, "historyOpen", false, 1000)
                    page = openedHistory(chat, 2)
                    acts[second](page)

                    if (d.tag === "done")
                        broker.done()
                    else
                        broker.fail(d.tag === "refused" ? "com.macosglass.IslandAI1.Error.ChatBusy" : "org.freedesktop.DBus.Error.NoReply")
                    tryVerify(() => broker.held.length === 1, 2000, what + "the second request was not sent")
                    verify(broker.held[0].req.indexOf('"No"') === -1, "the broker got " + broker.held[0].req)
                    tryVerify(() => !page.busy, 2000)
                    expect(page.hasOpenAction(target), true, "the second action still open")
                    expect(page.actionErrorText, "", "error text")
                    expect(page.undoItem ? page.undoItem.id : "", second === "undo" ? target : "", "undo strip")
                    expect(page.editingRowId, second === "rename" ? target : "", "rename")
                    expect(page.confirmRowId, second === "delete" ? target : "", "confirmation")

                    if (refuse)
                        broker.fail("com.macosglass.IslandAI1.Error.ChatBusy")
                    else
                        broker.done()
                    tryVerify(() => !chat.pending && !page.busy, 2000)
                    expect(page.hasOpenAction(target), false, "the second action open after its reply")
                    expect(page.actionErrorText, refuse ? "Dừng câu trả lời trước." : "", "error text after its reply")
                    expect(page.confirmRowId, "", "confirmation after its reply")
                    expect(page.editingRowId, second === "rename" && refuse ? target : "", "rename after its reply")
                    const strip = second === "archive" && !refuse || second === "undo" && refuse ? target : ""
                    expect(page.undoItem ? page.undoItem.id : "", strip, "undo strip after its reply")
                    chat.closeHistory(true)
                    tryCompare(chat, "historyOpen", false, 1000)
                }
            }
            verify(found.length === 0, found.join("\n"))
        }

        function test_a_late_delete_of_the_shown_conversation_moves_nothing_data() {
            return [{ tag: "rowMenu" }, { tag: "headerMenu" }, { tag: "row" }, { tag: "search" }, { tag: "rename" }]
        }

        function test_a_late_delete_of_the_shown_conversation_moves_nothing(d) {
            const chat = loadChat(false)
            chat.transportEnabled = true
            // The shown conversation is the lower row, so nothing above it moves when it goes.
            const rows = [historyRowObj(2, "Cuộc B", "today", { time: "14:01" }),
                          historyRowObj(1, "Cuộc A", "today", { time: "14:00" })]
            const broker = heldBroker(chat, rows)
            compare(chat.viewedChat, hexId(1))
            const page = openedHistory(chat, 2)
            page.beginDelete(hexId(1))
            page.confirmDelete()
            compare(broker.held.length, 1)

            const list = findByName(page, "aiHistoryList", [], false)
            const row = list.itemAtIndex(0).rowItem
            if (d.tag === "rowMenu") {
                mouseClick(row, 40, row.height / 2, Qt.RightButton)
                tryCompare(page, "rowMenuOpen", true)
            } else if (d.tag === "headerMenu") {
                mouseClick(findByName(chat, "aiHeaderMore", [], false))
                tryCompare(page, "historyMenuOpen", true)
            } else if (d.tag === "row") {
                row.forceActiveFocus(Qt.TabFocusReason)
            } else if (d.tag === "search") {
                findByName(page, "aiHistorySearchInput", [], false).forceActiveFocus(Qt.TabFocusReason)
            } else {
                page.beginRename(hexId(2))
            }
            wait(20)
            const had = chat.Window.window.activeFocusItem
            verify(had !== null)

            broker.view = 2
            broker.rows = [rows[0]]
            broker.done()
            tryVerify(() => chat.viewedChat === hexId(9) && page.rowCount === 1 && !chat.pending, 2000)
            wait(20)
            compare(page.rowMenuOpen, d.tag === "rowMenu")
            compare(page.historyMenuOpen, d.tag === "headerMenu")
            compare(page.editingRowId, d.tag === "rename" ? hexId(2) : "")
            verify(chat.Window.window.activeFocusItem === had, "focus moved to "
                   + chat.Window.window.activeFocusItem)
        }

        function test_rename_and_confirm_stay_alive_on_scroll_and_reload() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            let brokerRev = 1
            let brokerRows = []
            for (let i = 1; i <= 30; ++i)
                brokerRows.push(historyRowObj(i, "Cuộc " + i, "today", { time: "14:00" }))
            const baseBus = chat.sessionBus
            chat.sessionBus = {
                asyncCall: function(msg, resolve) {
                    const req = String(msg.arguments[0])
                    if (req.indexOf("history:") === 0) {
                        const r = replyObj.createObject(scene, {
                            isError: false,
                            value: historyListJson(brokerRows, { rev: brokerRev, total: brokerRows.length }),
                            error: ({ name: "" })
                        })
                        Qt.callLater(() => resolve(r))
                        return
                    }
                    const r = replyObj.createObject(scene, {
                        isError: false,
                        value: pollViewReply("ready", 1, hexId(99), "0:0", null, { Rev: brokerRev }),
                        error: ({ name: "" })
                    })
                    Qt.callLater(() => resolve(r))
                }
            }
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            mouseClick(findByName(chat, "aiHeaderHistory", [], false))
            tryVerify(() => collectHistoryPage(chat) !== null && collectHistoryPage(chat).rowCount === 30, 2000)
            const page = collectHistoryPage(chat)
            const lv = findByName(page, "aiHistoryList", [], false)
            const searchInp = findByName(page, "aiHistorySearchInput", [], false)

            // 1. Rename row 2 (index 2, NOT row 0): keep focus, text, cursor, selection and composing across scroll AND reload.
            const oldSlot2 = lv.itemAtIndex(2)
            const oldRow2 = oldSlot2.rowItem
            let destroyed2 = false
            oldSlot2.Component.onDestruction.connect(() => { destroyed2 = true })
            page.beginRename(hexId(3))
            waitForPolish(page)
            compare(lv.currentIndex, 2, "renaming row 2 must be ListView.currentIndex")
            let inp = findByName(oldRow2, "aiHistoryRenameInput", [], false)
            inp.text = "Đang soạn dở"
            inp.select(10, 5) // backward selection: cursor at 5
            compare(inp.selectionStart, 5, "initial selectionStart")
            compare(inp.selectionEnd, 10, "initial selectionEnd")
            oldRow2.renameIme = delayedInput.createObject(oldRow2, { preeditText: "nay" })
            let focusDrops = 0
            inp.activeFocusChanged.connect(() => { if (!inp.activeFocus) focusDrops += 1 })
            tryCompare(inp, "activeFocus", true, 500)

            // Scroll to bottom past cacheBuffer.
            lv.contentY = lv.originY + lv.contentHeight - lv.height
            lv.forceLayout()
            waitForPolish(page)
            wait(50)
            compare(destroyed2, false, "renaming row 2 delegate must stay alive while scrolled away")
            compare(inp.activeFocus, true, "renameInput must keep activeFocus while scrolled away")
            compare(inp.selectionEnd, 10, "selectionEnd after scroll down")
            compare(oldRow2.composing, true, "rename composing state must stay alive while scrolled away")

            // Reload inserting a new row at index 0 (row 2 shifts to index 3).
            brokerRows = [historyRowObj(99, "Mới trên cùng", "today", { time: "15:00" })].concat(brokerRows)
            brokerRev += 1
            chat.chatRev = brokerRev
            tryVerify(() => !page.busy && page.rowCount === 31, 2000)
            compare(destroyed2, false, "renaming row delegate must stay alive across reload")
            compare(focusDrops, 0, "renameInput must never drop focus during scroll or reload")
            compare(inp.selectionEnd, 10, "selectionEnd after reload")
            compare(lv.currentIndex, 3, "currentIndex must follow shifted row to index 3")

            // Scroll back up to index 3.
            lv.positionViewAtIndex(3, ListView.Beginning)
            lv.forceLayout()
            waitForPolish(page)
            compare(lv.itemAtIndex(3).rowItem, oldRow2, "same rowItem must be reused")
            compare(inp.text, "Đang soạn dở")
            compare(inp.selectionStart, 5)
            compare(inp.selectionEnd, 10)
            compare(inp.cursorPosition, 5)
            compare(inp.activeFocus, true, "renameInput must keep activeFocus after scroll + reload")
            compare(oldRow2.composing, true)
            oldRow2.renameIme.preeditText = ""
            page.cancelRename()
            compare(lv.currentIndex, -1, "currentIndex resets when rename ends")

            // 2. Confirm row 2 stays alive on scroll while it has the focus; the search field ends it.
            lv.positionViewAtIndex(2, ListView.Contain)
            lv.forceLayout()
            const confSlot = lv.itemAtIndex(2)
            verify(confSlot !== null)
            let confDestroyed = false
            confSlot.Component.onDestruction.connect(() => { confDestroyed = true })
            page.beginDelete(brokerRows[2].ID)
            waitForPolish(page)
            compare(lv.currentIndex, 2, "confirming row must be ListView.currentIndex")
            lv.contentY = lv.originY + lv.contentHeight - lv.height
            lv.forceLayout()
            waitForPolish(page)
            wait(50)
            compare(confDestroyed, false, "confirming row delegate must stay alive while scrolled away")
            lv.positionViewAtIndex(2, ListView.Beginning)
            lv.forceLayout()
            waitForPolish(page)
            compare(page.confirmRowId, brokerRows[2].ID)
            searchInp.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(searchInp, "activeFocus", true, 500)
            compare(page.confirmRowId, "", "the search field ends a confirmation")
            compare(lv.currentIndex, -1, "currentIndex resets when confirm ends")
            chat.sessionBus = baseBus
        }

        // ---- Copy and rating under an answer ----

        function setClipboard(text) {
            const board = boardComponent.createObject(scene)
            board.content = text
            board.destroy()
        }

        function clipboard() {
            const board = boardComponent.createObject(scene)
            const text = String(board.content)
            board.destroy()
            return text
        }

        // Exact comparison that names the first difference, also an invisible one.
        function sameText(actual, expected, what) {
            compare(Array.from(actual, c => c.codePointAt(0)).join(" "),
                    Array.from(expected, c => c.codePointAt(0)).join(" "), what)
        }

        // Stands in for the broker: stored answers by conversation, any request can be held.
        function answerBroker(chat) {
            const b = {
                view: 1, chat: hexId(1), state: "ready", pollState: "",
                parts: {}, sent: [], held: [], rows: [],
                hold: req => false,
                override: req => undefined,
                blocks: function() {
                    const out = []
                    const ids = b.rows.length ? b.rows : [2]
                    for (const id of ids) {
                        out.push({ ID: id - 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + id })
                        out.push({ ID: id, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp " + id,
                                   Message: id, Ended: Date.now(), Millis: 2000, Status: "done", Rating: "" })
                    }
                    return out
                },
                // The reply to one answer: request, cut as b.parts says.
                part: function(q) {
                    const list = b.parts[q.Chat + ":" + q.Message] || ["Chữ của " + q.Message]
                    let offset = 0
                    for (let i = 0; i < list.length; ++i) {
                        if (offset === q.Offset)
                            return { Text: list[i], Offset: offset + utf8Length(list[i]), More: i + 1 < list.length }
                        offset += utf8Length(list[i])
                    }
                    return null
                },
                answer: function(req) {
                    const special = b.override(req)
                    if (special !== undefined)
                        return special
                    if (req.indexOf("poll:") === 0) {
                        const rows = b.blocks()
                        return { value: pollViewReply(b.pollState || b.state, b.view, b.chat, rows.length + ":0", rows) }
                    }
                    if (req.indexOf("chat-open:") === 0) {
                        b.view += 1
                        b.chat = req.slice(10)
                        return { value: viewReply(b.state, b.view, b.chat) }
                    }
                    if (req.indexOf("answer:") === 0)
                        return { value: JSON.stringify(b.part(JSON.parse(req.slice(7)))) }
                    if (req.indexOf("turn:") === 0) {
                        b.state = "streaming"
                        return { value: viewReply(b.state, b.view, b.chat,
                            { Live: b.chat, Turn: { Token: JSON.parse(req.slice(5)).Token, State: "sent" } }) }
                    }
                    if (req === "logout")
                        return { value: viewReply("closed", b.view + 1, "") }
                    if (req.indexOf("history:") === 0)
                        return { value: historyListJson([], { rev: 1 }) }
                    return { value: viewReply(b.state, b.view, b.chat) }
                },
                of: verb => b.sent.filter(r => r.indexOf(verb) === 0),
                body: (verb, i) => JSON.parse(b.of(verb)[i].slice(verb.length)),
                waiting: verb => b.held.filter(h => h.req.indexOf(verb) === 0).length,
                release: function(verb) {
                    const i = b.held.findIndex(h => h.req.indexOf(verb) === 0)
                    verify(i !== -1, "no held " + verb)
                    b.held.splice(i, 1)[0].deliver()
                },
                releaseNewest: function(verb) {
                    let i = b.held.length - 1
                    while (i >= 0 && b.held[i].req.indexOf(verb) !== 0)
                        --i
                    verify(i !== -1, "no held " + verb)
                    b.held.splice(i, 1)[0].deliver()
                }
            }
            chat.sessionBus = {
                asyncCall: function(msg, resolve, reject) {
                    const req = String(msg.arguments[0])
                    b.sent.push(req)
                    const deliver = function() {
                        const next = b.answer(req)
                        const reply = replyObj.createObject(scene, {
                            isError: Boolean(next.error),
                            value: next.value !== undefined ? next.value : "",
                            error: { name: next.error || "" }
                        })
                        if (reply.isError)
                            reject(reply)
                        else
                            resolve(reply)
                    }
                    if (b.hold(req))
                        b.held.push({ req: req, deliver: deliver })
                    else
                        Qt.callLater(deliver)
                }
            }
            return b
        }

        function utf8Length(text) {
            let n = 0
            for (const c of text) {
                const p = c.codePointAt(0)
                n += p < 0x80 ? 1 : p < 0x800 ? 2 : p < 0x10000 ? 3 : 4
            }
            return n
        }

        function answerChat(rows) {
            const chat = loadChat(false)
            const broker = answerBroker(chat)
            if (rows)
                broker.rows = rows
            chat.transportEnabled = true
            chat.availableHeight = 450
            chat.pollNow()
            tryCompare(chat, "viewedChat", broker.chat, 2000)
            const last = broker.rows.length ? broker.rows.length - 1 : 0
            tryVerify(() => answerButton(chat, "answerCopy", last) !== null, 2000)
            waitForPolish(popupLayout)
            wait(20)
            setClipboard("untouched")
            broker.sent = []
            return { chat: chat, broker: broker }
        }

        // The buttons under the answers, in reading order.
        function answerButton(chat, name, index) {
            const found = []
            const seen = []
            const walk = node => {
                if (!node || seen.indexOf(node) !== -1 || node.visible === false)
                    return
                seen.push(node)
                if (node.objectName === name)
                    found.push(node)
                if (node.contentItem)
                    walk(node.contentItem)
                for (let i = 0; node.children && i < node.children.length; ++i)
                    walk(node.children[i])
            }
            walk(findAgentPanel(chat, []))
            found.sort((a, b) => a.mapToItem(chat, 0, 0).y - b.mapToItem(chat, 0, 0).y)
            return found[index || 0] || null
        }

        function press(chat, name, index) {
            const btn = answerButton(chat, name, index)
            verify(btn !== null, name + " " + (index || 0))
            btn.clicked()
        }

        function marked(chat, index) {
            const btn = answerButton(chat, "answerCopy", index)
            return btn !== null && btn.Accessible.name === "Đã sao chép câu trả lời"
        }

        function thumb(chat, name, index) {
            const btn = answerButton(chat, name, index)
            return btn !== null && btn.Accessible.checked
        }

        // Lets every reply that was not held arrive.
        function settle(chat) {
            tryVerify(() => !chat.pending && chat.queuedCount === 0, 2000)
            wait(30)
        }

        function test_answer_copy_button_copies_the_original_text() {
            const t = answerChat()
            const text = "  Tiếng Việt: ạ ề ữ 😀👨‍👩‍👧 10\u00a0km\r\nhàng hai\t<b>&amp;</b>\u2028hết\r\n\n  "
            t.broker.parts[t.broker.chat + ":2"] = [text]
            mouseClick(answerButton(t.chat, "answerCopy"))
            tryVerify(() => marked(t.chat), 2000, "no check mark")
            sameText(clipboard(), text, "clipboard")
            compare(t.broker.of("answer:").length, 1)
            compare(t.broker.body("answer:", 0), { Chat: hexId(1), Message: 2, Offset: 0 })
        }

        function test_answer_copy_joins_three_parts_and_writes_once() {
            const t = answerChat()
            const parts = ["Xin\u00a0chào\r\n", "😀 Tiếng Việt\r\n", "`code` <b>\u2028 hết "]
            t.broker.parts[t.broker.chat + ":2"] = parts
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy")
            for (let i = 0; i < 3; ++i) {
                compare(t.broker.of("answer:").length, i + 1, "one part at a time")
                compare(clipboard(), "untouched", "nothing before the last part")
                compare(marked(t.chat), false)
                t.broker.release("answer:")
            }
            tryVerify(() => marked(t.chat), 2000)
            sameText(clipboard(), parts.join(""), "clipboard")
            compare(t.broker.of("answer:").map(r => JSON.parse(r.slice(7)).Offset), [0, 12, 33])
        }

        function test_answer_copy_new_press_replaces_the_one_in_progress() {
            const t = answerChat([2, 4])
            t.broker.parts[t.broker.chat + ":2"] = ["cũ một ", "cũ hai"]
            t.broker.parts[t.broker.chat + ":4"] = ["mới một ", "mới hai"]
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy", 0)
            press(t.chat, "answerCopy", 1)
            compare(t.broker.of("answer:").length, 2, "the second copy does not wait for the first")
            t.broker.release("answer:")
            compare(t.broker.of("answer:").length, 2, "a replaced copy asks for nothing more")
            t.broker.release("answer:")
            compare(t.broker.of("answer:").length, 3)
            t.broker.release("answer:")
            tryVerify(() => marked(t.chat, 1), 2000)
            compare(marked(t.chat, 0), false)
            compare(clipboard(), "mới một mới hai")

            // The same button twice: only the last one counts.
            setClipboard("untouched")
            t.broker.sent = []
            press(t.chat, "answerCopy", 0)
            press(t.chat, "answerCopy", 0)
            compare(t.broker.of("answer:").length, 2)
            t.broker.release("answer:")
            compare(t.broker.of("answer:").length, 2)
            t.broker.release("answer:")
            t.broker.release("answer:")
            tryVerify(() => marked(t.chat, 0), 2000)
            compare(clipboard(), "cũ một cũ hai")
            compare(t.broker.waiting("answer:"), 0)
        }

        function test_answer_copy_broken_refused_and_lost_replies_data() {
            const good = { Text: "chữ", Offset: 5, More: false }
            const raw = v => ({ value: v })
            const bad = o => raw(JSON.stringify(Object.assign({}, good, o)))
            return [
                { tag: "not-json", reply: raw("{") },
                { tag: "null", reply: raw("null") },
                { tag: "array", reply: raw("[]") },
                { tag: "no-text", reply: bad({ Text: undefined }) },
                { tag: "text-number", reply: bad({ Text: 5 }) },
                { tag: "no-offset", reply: bad({ Offset: undefined }) },
                { tag: "offset-string", reply: bad({ Offset: "5" }) },
                { tag: "no-more", reply: bad({ More: undefined }) },
                { tag: "more-string", reply: bad({ More: "false" }) },
                { tag: "offset-counts-characters", reply: bad({ Offset: 3 }) },
                { tag: "offset-too-far", reply: bad({ Offset: 6 }) },
                { tag: "more-without-progress", reply: bad({ Text: "", Offset: 0, More: true }) },
                { tag: "half-a-surrogate", reply: raw('{"Text":"\\ud800","Offset":3,"More":false}') },
                { tag: "empty-answer", reply: bad({ Text: "", Offset: 0 }) },
                { tag: "refused", reply: { error: "com.macosglass.IslandAI1.Error.InvalidAction" } },
                { tag: "history-error", reply: { error: "com.macosglass.IslandAI1.Error.HistoryError" } },
                { tag: "lost", reply: { error: "org.freedesktop.DBus.Error.NoReply" } },
                { tag: "second-part-refused", first: true, reply: { error: "com.macosglass.IslandAI1.Error.InvalidAction" } },
                { tag: "second-part-repeats-first", first: true, reply: raw(JSON.stringify({ Text: "đầu", Offset: 6, More: false })) }
            ]
        }

        function test_answer_copy_broken_refused_and_lost_replies(d) {
            const t = answerChat()
            let calls = 0
            t.broker.override = req => {
                if (req.indexOf("answer:") !== 0)
                    return undefined
                calls += 1
                if (d.first && calls === 1)
                    return { value: JSON.stringify({ Text: "đầu", Offset: 6, More: true }) }
                return d.reply
            }
            const destroyed = scene.destroyedReplies
            press(t.chat, "answerCopy")
            tryCompare(scene, "destroyedReplies", destroyed + (d.first ? 2 : 1), 2000)
            wait(30)
            compare(t.broker.of("answer:").length, d.first ? 2 : 1, "nothing is asked again")
            compare(clipboard(), "untouched")
            compare(marked(t.chat), false)
            compare(t.chat.phase, "ready")
            compare(t.chat.note, "", "a failed copy says nothing")

            t.broker.override = req => undefined
            press(t.chat, "answerCopy")
            tryVerify(() => marked(t.chat), 2000, "the next copy works")
            compare(clipboard(), "Chữ của 2")
        }

        function test_answer_copy_stops_past_the_longest_stored_text() {
            const t = answerChat()
            const piece = "a".repeat(16384)
            const key = t.broker.chat + ":2"
            // 512 KiB is the longest answer the store keeps.
            const whole = Array(32).fill(piece)
            t.broker.parts[key] = whole
            press(t.chat, "answerCopy")
            tryVerify(() => marked(t.chat), 10000)
            compare(clipboard().length, 524288)

            setClipboard("untouched")
            t.broker.parts[key] = whole.concat(["a", "a"])
            t.broker.sent = []
            const destroyed = scene.destroyedReplies
            press(t.chat, "answerCopy")
            tryCompare(scene, "destroyedReplies", destroyed + 33, 10000)
            wait(30)
            compare(t.broker.of("answer:").length, 33)
            compare(clipboard(), "untouched")
        }

        // ---- An answer that became too long ----

        readonly property string cutSentence: "Câu trả lời quá dài nên đã dừng."

        // Two answers that were cut, the older one first.
        function cutChat() {
            const t = answerChat([2, 4])
            const plain = t.broker.blocks
            t.broker.cut = [2, 4]
            t.broker.extra = {}
            t.broker.more = []
            t.broker.blocks = () => plain().map(r => t.broker.cut.indexOf(r.Message) !== -1
                                                      ? Object.assign({}, r, { Status: "limit" }) : r)
                                           .concat(t.broker.more)
            t.broker.override = req => req.indexOf("poll:") !== 0 ? undefined
                : { value: pollViewReply(t.broker.pollState || t.broker.state, t.broker.view, t.broker.chat,
                                         t.broker.blocks().length + ":0", t.broker.blocks(), t.broker.extra) }
            repage(t)
            return t
        }

        // The same conversation read anew.
        function repage(t) {
            t.broker.view += 1
            t.chat.pollNow()
            tryVerify(() => t.chat.viewNo === t.broker.view && !t.chat.pending && t.chat.queuedCount === 0, 2000)
            waitForPolish(popupLayout)
            wait(40)
        }

        function continueButtons(chat) {
            const found = []
            for (let i = 0; i < 4; ++i) {
                const b = answerButton(chat, "answerContinue", i)
                if (b !== null)
                    found.push(b)
            }
            return found
        }

        function cutNotes(chat) {
            const found = []
            for (let i = 0; i < 4; ++i) {
                const b = answerButton(chat, "answerCut", i)
                if (b !== null)
                    found.push(b)
            }
            return found
        }

        function test_a_cut_answer_says_so_and_only_the_last_offers_to_go_on() {
            const t = cutChat()
            compare(cutNotes(t.chat).map(n => n.text), [cutSentence, cutSentence])
            const buttons = continueButtons(t.chat)
            compare(buttons.length, 1)
            compare(buttons[0].text, "Tiếp tục")
            compare(buttons[0].Accessible.name, "Tiếp tục")
            compare(buttons[0].enabled, true)
            const panel = findAgentPanel(t.chat, [])
            const last = cutNotes(t.chat)[1]
            verify(buttons[0].mapToItem(panel, 0, 0).y >= last.mapToItem(panel, 0, 0).y - buttons[0].height,
                   "under the last answer")
            verify(buttons[0].mapToItem(panel, 0, 0).x >= last.mapToItem(panel, 0, 0).x + last.paintedWidth,
                   "beside the words, not over them")
            // The answer keeps its other buttons.
            verify(answerButton(t.chat, "answerCopy", 1) !== null)
            // One that is not the last never offers it, whatever its status.
            t.broker.cut = [2]
            repage(t)
            compare(cutNotes(t.chat).length, 1)
            compare(continueButtons(t.chat).length, 0)
        }

        function test_continue_refused_offers_button_again() {
            const t = cutChat()
            const reply = t.broker.override
            t.broker.override = req => {
                if (!req.startsWith("turn:"))
                    return reply(req)
                const tok = JSON.parse(req.slice(5)).Token
                return { value: viewReply("idle", t.broker.view, t.broker.chat,
                    { Turn: { Token: tok, State: "refused", Reason: "start" } }) }
            }
            mouseClick(continueButtons(t.chat)[0])
            tryVerify(() => t.broker.of("turn:").length === 1 && !t.chat.pending)
            compare(findComposer(t.chat, []).text, "")
            tryVerify(() => continueButtons(t.chat).length === 1 && continueButtons(t.chat)[0].enabled)
        }

        function test_continue_sends_the_words_once() {
            const t = cutChat()
            t.broker.hold = req => req.indexOf("turn:") === 0
            const button = continueButtons(t.chat)[0]
            mouseClick(button)
            compare(button.enabled, false, "not again before the answer to the press")
            compare(findComposer(t.chat, []).activeFocus, true, "the keyboard goes to the composer")
            mouseClick(button)
            button.clicked()
            tryVerify(() => t.broker.waiting("turn:") === 1, 2000)
            compare(t.broker.of("turn:").length, 1)
            const sent = t.broker.body("turn:", 0)
            compare(sent.Text, "Tiếp tục")
            compare(sent.Items, [])
            compare(sent.Confirm, false)
            compare(sent.Chat, t.broker.chat)
            compare(findComposer(t.chat, []).text, "")
            t.broker.release("turn:")
            t.broker.hold = req => false
            tryCompare(t.chat, "phase", "streaming", 2000)
            compare(continueButtons(t.chat).length, 0)
            // The next page holds the words that were sent, and then no button is left.
            t.broker.more = [{ ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Tiếp tục" }]
            t.broker.state = "ready"
            t.chat.pollNow()
            tryCompare(t.chat, "phase", "ready", 2000)
            wait(40)
            compare(continueButtons(t.chat).length, 0)
            // The thinking header can evict offscreen row 1 from the 64px cache; bring each cut answer into view.
            const list = findByName(t.chat, "transcript", [], false)
            verify(list !== null)
            verify(list.atYEnd, "stays at the end after Tiếp tục arrives")
            const seenCut = []
            for (const row of [{ idx: 1, msg: 2, body: "Đáp 2" }, { idx: 3, msg: 4, body: "Đáp 4" }]) {
                list.positionViewAtIndex(row.idx, ListView.Beginning)
                list.forceLayout()
                list.positionViewAtIndex(row.idx, ListView.Beginning)
                list.forceLayout()
                waitForPolish(popupLayout)
                const item = list.itemAtIndex(row.idx)
                verify(item !== null, "cut answer row " + row.idx)
                const body = findByName(item, "blockText", [], false)
                verify(body !== null)
                compare(body.text, row.body)
                verify(item.answerActionsItem !== null)
                compare(item.answerActionsItem.message, row.msg)
                const note = findByName(item, "answerCut", [], false)
                verify(note !== null, "cut note for " + row.body)
                compare(note.text, cutSentence)
                verify(cutNotes(t.chat).indexOf(note) !== -1, "cut note listed for " + row.body)
                const y = note.mapToItem(list, 0, 0).y
                verify(y >= 0 && y + note.height <= list.height, "cut note visible for " + row.body)
                compare(findByName(item, "answerContinue", [], false), null)
                compare(continueButtons(t.chat).length, 0)
                if (seenCut.indexOf(item.answerActionsItem.message) === -1)
                    seenCut.push(item.answerActionsItem.message)
            }
            compare(seenCut, [2, 4])
            compare(findComposer(t.chat, []).text, "")
        }

        function test_no_continue_while_it_could_not_be_sent_data() {
            return [
                { tag: "a draft", draft: "đang viết dở" },
                { tag: "a staged file", extra: { Items: [{ ID: "i1", Kind: "text", Name: "a.txt", Bytes: 4, Warn: "", Thumb: "" }] } },
                { tag: "answering", state: "streaming" },
                { tag: "no turns left", state: "limit" },
                { tag: "interrupted", state: "interrupted" },
                { tag: "ended", extra: { Access: "ended" } },
                { tag: "damaged", extra: { Access: "damaged" } }
            ]
        }

        function test_no_continue_while_it_could_not_be_sent(d) {
            const t = cutChat()
            const composer = findComposer(t.chat, [])
            if (d.draft) {
                composer.text = d.draft
                wait(30)
            } else {
                t.broker.extra = d.extra || {}
                t.broker.pollState = d.state || ""
                if (d.state === "streaming") {
                    t.chat.pollNow()
                    tryCompare(t.chat, "phase", "streaming", 2000)
                    wait(30)
                } else {
                    repage(t)
                }
            }
            compare(continueButtons(t.chat).length, 0, d.tag)
            // A strip may take so much room that the older answer is not drawn.
            verify(cutNotes(t.chat).length >= 1, "the words stay")
            compare(t.broker.of("turn:").length, 0)
            if (d.draft) {
                compare(composer.text, d.draft, "the draft is as it was")
                composer.text = ""
                wait(30)
                compare(continueButtons(t.chat).length, 1, "back with an empty composer")
            }
        }

        function test_continue_by_keyboard() {
            const t = cutChat()
            t.broker.sent = []
            const panel = findAgentPanel(t.chat, [])
            const button = continueButtons(t.chat)[0]
            const rating = answerButton(t.chat, "answerNotUseful", 1)
            rating.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab)
            compare(button.activeFocus, true, "Tab goes from the last button of the row to it")
            compare(button.visualFocus, true)
            compare(button.background.border.width > 0, true, "with a ring")
            keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
            compare(rating.activeFocus, true)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
            tryVerify(() => t.broker.of("turn:").length === 1, 2000)
            compare(t.broker.body("turn:", 0).Text, "Tiếp tục")
        }

        function interrupt(t, how) {
            if (how === "other-conversation") {
                verify(t.chat.openChat(hexId(2)))
                tryCompare(t.chat, "viewedChat", hexId(2), 2000)
                tryCompare(t.chat, "hasHydrated", true, 2000)
                tryVerify(() => answerButton(t.chat, "answerCopy") !== null, 2000)
            } else if (how === "tab-hidden") {
                host.visible = false
                host.visible = true
                settle(t.chat)
            } else if (how === "history-page") {
                t.chat.openHistory()
                compare(t.chat.historyOpen, true)
                t.chat.closeHistory(false)
                settle(t.chat)
            } else if (how === "sign-out") {
                verify(t.chat.enqueue("logout"))
                tryCompare(t.chat, "phase", "closed", 2000)
            } else if (how === "offline") {
                t.chat.disconnected()
            } else if (how === "tab-closed") {
                loader.setSource("")
                wait(30)
            }
        }

        function test_answer_copy_late_replies_data() {
            const rows = []
            for (const how of ["other-conversation", "tab-hidden", "history-page", "sign-out", "offline", "tab-closed"])
                for (const after of [0, 1])
                    rows.push({ tag: how + "-after-" + after + "-parts", how: how, after: after })
            return rows
        }

        function test_answer_copy_late_replies(d) {
            const t = answerChat()
            t.broker.parts[hexId(1) + ":2"] = ["một ", "hai"]
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy")
            for (let i = 0; i < d.after; ++i)
                t.broker.release("answer:")
            interrupt(t, d.how)
            // Earlier replies are released first, so only the late one is counted below.
            wait(30)
            const destroyed = scene.destroyedReplies
            t.broker.release("answer:")
            tryCompare(scene, "destroyedReplies", destroyed + 1, 2000, "the late reply is released")
            wait(30)
            compare(t.broker.of("answer:").length, d.after + 1, "nothing more is asked")
            compare(clipboard(), "untouched")
            if (d.how === "other-conversation" || d.how === "tab-hidden" || d.how === "history-page")
                compare(marked(t.chat), false)
        }

        function test_answer_requests_stay_at_home_when_broker_may_not_be_asked_data() {
            return [
                { tag: "signed-out", set: c => c.phase = "login" },
                { tag: "closed", set: c => c.phase = "closed" },
                { tag: "offline", set: c => c.phase = "offline" },
                { tag: "broker-gone", set: c => c.brokerConnected = false },
                { tag: "protocol-error", set: c => c.note = c.protocolErrorNote },
                { tag: "sign-out-under-way", set: c => c.inFlightRequest = "logout" }
            ]
        }

        function test_answer_requests_stay_at_home_when_broker_may_not_be_asked(d) {
            const t = answerChat()
            const before = { phase: t.chat.phase, brokerConnected: t.chat.brokerConnected, note: t.chat.note }
            d.set(t.chat)
            const panel = findAgentPanel(t.chat, [])
            panel.copyRequested(2)
            press(t.chat, "answerUseful")
            wait(30)
            compare(t.broker.of("answer:").length, 0)
            compare(t.broker.of("rate:").length, 0)
            compare(clipboard(), "untouched")

            // The thumbs must not be left waiting.
            t.chat.inFlightRequest = ""
            t.chat.phase = before.phase
            t.chat.brokerConnected = before.brokerConnected
            t.chat.note = before.note
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000)
            compare(t.broker.of("rate:").length, 1)
        }

        function test_answer_copy_does_not_delay_a_question() {
            const t = answerChat()
            t.broker.parts[hexId(1) + ":2"] = ["dài ", "lắm"]
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy")
            compare(t.chat.pending, false, "a copy takes no call of the tab")
            compare(t.chat.sendBlockedByPending, false)
            findComposer(t.chat, []).text = "Câu hỏi mới"
            t.chat.submit()
            compare(t.broker.of("turn:").length, 1, "the question goes at once")
            compare(t.broker.waiting("answer:"), 1)
            tryCompare(t.chat, "phase", "streaming", 2000)
            t.broker.release("answer:")
            t.broker.release("answer:")
            tryCompare(t.chat, "pending", false, 2000)
            compare(clipboard(), "dài lắm")
        }

        function test_answer_copy_hundred_times_leaves_no_objects() {
            const t = answerChat()
            const maker = findByName(t.chat, "aiClipboard", [], true)
            verify(maker !== null)
            compare(maker.item, null, "no clipboard before the first copy")
            press(t.chat, "answerCopy")
            tryVerify(() => marked(t.chat), 2000)
            wait(30)
            const objects = t.chat.data.length
            const destroyed = scene.destroyedReplies
            for (let i = 0; i < 100; ++i) {
                setClipboard("untouched")
                press(t.chat, "answerCopy")
                tryCompare(scene, "destroyedReplies", destroyed + i + 1, 2000)
                compare(clipboard(), "Chữ của 2")
                compare(maker.item, null, "the clipboard object goes with the write")
                compare(maker.active, false)
            }
            wait(50)
            compare(t.chat.data.length, objects)
            compare(t.broker.of("answer:").length, 101)
        }

        function test_answer_rating_shows_after_the_broker_has_it() {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("rate:") === 0
            const steps = [
                { press: "answerUseful", value: "up", up: true, down: false },
                { press: "answerNotUseful", value: "down", up: false, down: true },
                { press: "answerNotUseful", value: "", up: false, down: false }
            ]
            let was = { up: false, down: false }
            for (const s of steps) {
                t.broker.sent = []
                mouseClick(answerButton(t.chat, s.press))
                compare(t.broker.of("rate:").length, 1)
                compare(t.broker.body("rate:", 0), { Chat: hexId(1), Message: 2, Value: s.value })
                compare(thumb(t.chat, "answerUseful"), was.up, "not before the reply")
                compare(thumb(t.chat, "answerNotUseful"), was.down)
                press(t.chat, "answerUseful")
                compare(t.broker.of("rate:").length, 1, "the thumbs wait")
                t.broker.release("rate:")
                settle(t.chat)
                compare(thumb(t.chat, "answerUseful"), s.up)
                compare(thumb(t.chat, "answerNotUseful"), s.down)
                was = s
            }
        }

        function test_answer_rating_refused_and_lost_data() {
            return [
                { tag: "refused", reply: { error: "com.macosglass.IslandAI1.Error.InvalidAction" } },
                { tag: "history-error", reply: { error: "com.macosglass.IslandAI1.Error.HistoryError" } },
                { tag: "no-room", reply: { error: "com.macosglass.IslandAI1.Error.NoRoom" } },
                { tag: "lost", reply: { error: "org.freedesktop.DBus.Error.NoReply" } },
                { tag: "older-view", reply: { value: viewReply("ready", 0, hexId(1)) } },
                { tag: "broken", broken: true, reply: { value: "{" } },
                { tag: "wrong-shape", broken: true, reply: { value: '{"State":"ready"}' } }
            ]
        }

        function test_answer_rating_refused_and_lost(d) {
            const t = answerChat()
            t.broker.override = req => req.indexOf("rate:") === 0 ? d.reply : undefined
            press(t.chat, "answerUseful")
            settle(t.chat)
            compare(thumb(t.chat, "answerUseful"), false)
            compare(t.broker.of("rate:").length, 1, "never sent again by itself")
            if (d.broken) {
                compare(t.chat.note, t.chat.protocolErrorNote)
                t.chat.brokerConnected = true
                t.chat.note = ""
            } else {
                compare(t.chat.phase, "ready", "a lost rating does not take the tab offline")
            }
            t.broker.override = req => undefined
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000, "the thumbs work again")
        }

        function test_answer_rating_other_conversation_with_the_same_number_data() {
            return [ { tag: "accepted", refuse: false }, { tag: "refused", refuse: true } ]
        }

        function test_answer_rating_other_conversation_with_the_same_number(d) {
            const t = answerChat()
            // The reply that shows the other conversation brings its page along.
            t.broker.override = req => {
                if (req.indexOf("chat-open:") !== 0)
                    return undefined
                t.broker.view += 1
                t.broker.chat = hexId(2)
                const rows = t.broker.blocks()
                return { value: pollViewReply("ready", t.broker.view, hexId(2), rows.length + ":0", rows) }
            }
            t.broker.hold = req => req.indexOf("chat-open:") === 0 || req.indexOf("rate:") === 0
            verify(t.chat.openChat(hexId(2)))
            press(t.chat, "answerUseful")
            compare(t.broker.of("rate:").length, 0, "queued behind the opening")
            t.broker.release("chat-open:")
            tryCompare(t.chat, "viewedChat", hexId(2), 2000)
            tryVerify(() => t.broker.waiting("rate:") === 1, 2000)
            tryVerify(() => answerButton(t.chat, "answerNotUseful") !== null, 2000)
            compare(t.broker.body("rate:", 0).Chat, hexId(1), "the conversation shown at the press")

            press(t.chat, "answerNotUseful")
            if (d.refuse)
                t.broker.override = req => req.indexOf("rate:") === 0 && JSON.parse(req.slice(5)).Chat === hexId(1)
                    ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined
            t.broker.release("rate:")
            tryVerify(() => t.broker.waiting("rate:") === 1, 2000)
            compare(thumb(t.chat, "answerUseful"), false, "the other conversation keeps its rating")
            compare(t.broker.body("rate:", 1), { Chat: hexId(2), Message: 2, Value: "down" })
            // Still waiting for its own reply.
            press(t.chat, "answerUseful")
            compare(t.chat.queuedCount, 0)
            t.broker.release("rate:")
            tryVerify(() => thumb(t.chat, "answerNotUseful"), 2000)
            compare(thumb(t.chat, "answerUseful"), false)
        }

        function test_answer_rating_while_an_answer_runs() {
            const t = answerChat()
            findComposer(t.chat, []).text = "Câu hỏi mới"
            t.chat.submit()
            tryCompare(t.chat, "phase", "streaming", 2000)
            tryVerify(() => t.broker.of("poll:").length > 2, 2000)
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000)
            compare(t.broker.of("rate:").length, 1)
            const polls = t.broker.of("poll:").length
            tryVerify(() => t.broker.of("poll:").length > polls, 2000, "polling goes on")

            // Stop does not wait for a rating.
            t.broker.hold = req => req.indexOf("rate:") === 0
            press(t.chat, "answerNotUseful")
            tryVerify(() => t.broker.waiting("rate:") === 1, 2000)
            t.chat.requestStop()
            compare(t.broker.of("cancel").length, 1)
            t.broker.release("rate:")
            tryVerify(() => thumb(t.chat, "answerNotUseful"), 2000)
        }

        function test_answer_rating_kept_while_failed_and_over_a_hidden_tab() {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("poll:") === 0 || req.indexOf("rate:") === 0
            t.chat.pollNow()
            // Ahead of it in the queue: a rating alone would not wait for the poll.
            verify(t.chat.enqueue("folders"))
            press(t.chat, "answerUseful")
            compare(t.chat.queuedCount, 2)
            t.broker.state = "failed"
            t.broker.release("poll:")
            tryVerify(() => t.broker.waiting("rate:") === 1, 2000, "kept in the queue while failed")
            host.visible = false
            t.broker.release("rate:")
            host.visible = true
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000)

            // Queued when the tab is hidden: it still goes. Showing the tab has asked for a poll.
            t.broker.state = "ready"
            tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            verify(t.chat.enqueue("folders"))
            press(t.chat, "answerNotUseful")
            compare(t.chat.queuedCount, 2)
            host.visible = false
            t.broker.release("poll:")
            tryVerify(() => t.broker.waiting("rate:") === 1, 2000)
            t.broker.release("rate:")
            host.visible = true
            tryVerify(() => thumb(t.chat, "answerNotUseful"), 2000)
        }

        function test_answer_rating_dropped_from_the_queue_releases_the_thumbs_data() {
            return [
                { tag: "protocol-error", drop: t => t.chat.protocolError() },
                { tag: "reconnect", drop: t => t.chat.clearQueue() },
                { tag: "transport-off", drop: t => { t.chat.transportEnabled = false; t.chat.transportEnabled = true } }
            ]
        }

        function test_answer_rating_dropped_from_the_queue_releases_the_thumbs(d) {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("poll:") === 0
            t.chat.pollNow()
            // Ahead of it in the queue: a rating alone would not wait for the poll.
            verify(t.chat.enqueue("folders"))
            press(t.chat, "answerUseful")
            compare(t.chat.queuedCount, 2)
            d.drop(t)
            compare(t.chat.queuedCount, 0)
            // At once: a later reply may reload the page, which frees the thumbs anyway.
            compare(findAgentPanel(t.chat, []).isRatingPending(2), false)
            t.broker.hold = req => false
            t.broker.release("poll:")
            settle(t.chat)
            compare(t.broker.of("rate:").length, 0)
            t.chat.brokerConnected = true
            t.chat.note = ""
            t.chat.phase = "ready"
            compare(thumb(t.chat, "answerUseful"), false)
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000, "the thumbs work again")
        }

        function test_answer_rating_reply_while_transport_is_off_releases_the_thumbs() {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("rate:") === 0
            press(t.chat, "answerUseful")
            t.chat.transportEnabled = false
            t.broker.release("rate:")
            wait(30)
            t.chat.transportEnabled = true
            t.broker.hold = req => false
            compare(thumb(t.chat, "answerUseful"), false)
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000, "the thumbs work again")
        }

        function test_answer_rating_full_queue_releases_the_thumbs() {
            const t = answerChat()
            t.chat.setQueue(["a", "b", "c", "d", "e", "f", "g", "h"])
            press(t.chat, "answerUseful")
            compare(t.broker.of("rate:").length, 0)
            t.chat.clearQueue()
            press(t.chat, "answerUseful")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000)
        }

        function test_answer_rating_ends_with_a_sign_out_or_a_closed_tab_data() {
            return [ { tag: "sign-out", how: "sign-out" }, { tag: "tab-closed", how: "tab-closed" },
                     { tag: "offline", how: "offline" } ]
        }

        function test_answer_rating_ends_with_a_sign_out_or_a_closed_tab(d) {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("rate:") === 0
            press(t.chat, "answerUseful")
            interrupt(t, d.how)
            if (d.how === "sign-out")
                compare(t.broker.of("logout").length, 1, "sign-out does not wait for a rating")
            wait(30)
            const destroyed = scene.destroyedReplies
            t.broker.release("rate:")
            tryCompare(scene, "destroyedReplies", destroyed + 1, 2000)
            wait(30)
            compare(t.broker.of("rate:").length, 1)
            if (d.how === "sign-out")
                compare(t.chat.phase, "closed")
        }

        function test_answer_copy_older_reply_arrives_last() {
            const t = answerChat([2, 4])
            t.broker.parts[hexId(1) + ":2"] = ["cũ một ", "cũ hai"]
            t.broker.parts[hexId(1) + ":4"] = ["mới một ", "mới hai"]
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy", 0)
            press(t.chat, "answerCopy", 1)
            t.broker.releaseNewest("answer:")
            t.broker.releaseNewest("answer:")
            tryVerify(() => marked(t.chat, 1), 2000)
            compare(clipboard(), "mới một mới hai")
            const destroyed = scene.destroyedReplies
            t.broker.release("answer:")
            tryVerify(() => scene.destroyedReplies > destroyed, 2000)
            wait(30)
            compare(t.broker.of("answer:").length, 3, "the replaced copy asks for nothing more")
            compare(clipboard(), "mới một mới hai")
            compare(marked(t.chat, 0), false)
        }

        function test_answer_copy_dropped_leaves_nothing_asked_data() {
            return [ { tag: "replaced" }, { tag: "tab-hidden" }, { tag: "history-page" } ]
        }

        function test_answer_copy_dropped_leaves_nothing_asked(d) {
            const t = answerChat([2, 4])
            t.broker.hold = req => req.indexOf("answer:") === 0
            press(t.chat, "answerCopy", 0)
            if (d.tag === "replaced") {
                press(t.chat, "answerCopy", 1)
                t.broker.release("answer:")
                t.broker.release("answer:")
                tryVerify(() => marked(t.chat, 1), 2000)
            } else {
                interrupt(t, d.tag)
                tryVerify(() => answerButton(t.chat, "answerCopy") !== null, 2000)
            }
            // An answer nobody waits for must stay without effect.
            findAgentPanel(t.chat, []).copyDone(2, true)
            compare(marked(t.chat, 0), false)
        }

        function historyVerb(t, verb, body) {
            verify(t.chat.enqueueHistoryAction(verb + (body ? JSON.stringify(Object.assign(body, { No: 1 })) : "")))
        }

        // The poll reply for a conversation of one page per answer, from where the request stands.
        function pagedReply(broker, state, req) {
            const parts = req.split(":")
            const at = Number(parts[parts.length - 2])
            const blocks = broker.blocks()
            return { value: pollViewReply(state, broker.view, broker.chat, (at + 2) + ":0", blocks.slice(at, at + 2),
                                          { More: at + 2 < blocks.length }) }
        }

        // Every request that changes the stored history.
        function storeWrites() {
            return [
                { tag: "rate", verb: "rate:", send: t => press(t.chat, "answerUseful") },
                { tag: "rename", verb: "chat-rename:", send: t => historyVerb(t, "chat-rename:", { ID: hexId(3), Title: "Tên" }) },
                { tag: "pin", verb: "chat-pin:", send: t => historyVerb(t, "chat-pin:", { ID: hexId(3), On: true }) },
                { tag: "archive", verb: "chat-archive:", send: t => historyVerb(t, "chat-archive:", { IDs: [hexId(3)], On: true }) },
                { tag: "delete", verb: "chat-delete:", send: t => historyVerb(t, "chat-delete:", { IDs: [hexId(3)] }) },
                { tag: "delete-all", verb: "chat-delete-all", send: t => historyVerb(t, "chat-delete-all") }
            ]
        }

        function test_answer_page_is_read_after_a_write_behind_an_opening_data() {
            const rows = []
            const outcomes = {
                "ok": undefined,
                "refused": { error: "com.macosglass.IslandAI1.Error.InvalidAction" },
                "history-error": { error: "com.macosglass.IslandAI1.Error.HistoryError" },
                "lost": { error: "org.freedesktop.DBus.Error.NoReply" },
                "broken": { value: "{" }
            }
            const add = (w, state, outcome) =>
                rows.push({ tag: w.tag + "-" + state + "-" + outcome, write: w.tag, state: state, reply: outcomes[outcome] })
            // Three pages: the write is sent between two of them, or overtakes one in flight.
            const paged = (w, state, outcome, refusedPage) => {
                for (const when of ["between-pages", "page-in-flight"]) {
                    if (refusedPage && when === "between-pages")
                        continue
                    rows.push({ tag: w.tag + "-" + state + "-" + outcome + "-" + when + (refusedPage ? "-refused" : ""),
                                write: w.tag, state: state, reply: outcomes[outcome], when: when,
                                refusedPage: refusedPage === true })
                }
            }
            for (const w of storeWrites()) {
                paged(w, "failed", "ok")
                if (w.tag !== "rate" && w.tag !== "pin")
                    continue
                paged(w, "failed", "refused")
                paged(w, "failed", "ok", true)
                for (const state of ["limit", "interrupted", "choose"])
                    paged(w, state, "ok")
            }
            for (const w of storeWrites()) {
                const rating = w.tag === "rate"
                for (const state of ["ready", "failed"])
                    for (const outcome of rating ? Object.keys(outcomes) : ["ok", "refused"])
                        add(w, state, outcome)
                // These states differ from ready only in what may be pressed afterwards.
                for (const state of ["limit", "interrupted", "choose"])
                    for (const outcome of rating ? ["refused", "lost"] : ["refused"])
                        add(w, state, outcome)
            }
            return rows
        }

        function test_answer_page_is_read_after_a_write_behind_an_opening(d) {
            const t = answerChat()
            const w = storeWrites().find(x => x.tag === d.write)
            const pages = d.when ? 3 : 1
            const inFlight = d.when === "page-in-flight"
            // Only a write that something else holds back lets the page in flight be refused.
            const waits = d.refusedPage === true
            let refusePage = waits
            if (d.when)
                t.broker.rows = [2, 4, 6]
            t.broker.state = d.state
            t.broker.override = req => {
                if (req.indexOf(w.verb) === 0)
                    return d.reply
                if (!d.when || req.indexOf("poll:") !== 0)
                    return undefined
                if (refusePage && req.endsWith(":2:0") && req.split(":").length === 5) {
                    refusePage = false
                    return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
                }
                return pagedReply(t.broker, d.state, req)
            }
            if (!d.when) {
                t.broker.hold = req => req.indexOf("chat-open:") === 0
                verify(t.chat.openChat(hexId(2)))
                w.send(t)
                compare(t.chat.queuedCount, 1)
                // As the broker does, the opening names the conversation and brings no page.
                t.broker.release("chat-open:")
            } else {
                t.broker.hold = req => req.indexOf("poll:") === 0
                verify(t.chat.openChat(hexId(2)))
                tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
                // The first page arrives, and says there is more.
                t.broker.release("poll:")
                compare(t.chat.morePending, true)
                if (inFlight)
                    tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
                t.broker.hold = req => !inFlight && req.indexOf(w.verb) === 0
                if (waits)
                    t.chat.enqueue("folders")
                // The thumbs of this page may not be built yet, and the poll timer is running.
                if (w.tag === "rate")
                    t.chat.rateAnswer(2, "up")
                else
                    w.send(t)
                compare(t.chat.queuedCount, waits ? 2 : 0)
                if (inFlight) {
                    compare(t.broker.of(w.verb).length, waits ? 0 : 1)
                    t.broker.release("poll:")
                } else {
                    // A write takes longer than the poll timer, which finds it pending.
                    wait(60)
                    compare(t.broker.of("poll:").length, 1)
                    t.broker.release(w.verb)
                }
            }
            tryVerify(() => t.chat.viewedChat === hexId(2) && t.chat.hasHydrated, 2000, "the page is never read")
            tryVerify(() => findAgentPanel(t.chat, []).committedCount === 2 * pages && !t.chat.morePending, 2000,
                      "the conversation stays cut")
            tryVerify(() => answerButton(t.chat, "answerCopy") !== null, 2000)
            compare(t.broker.of(w.verb).length, 1)
            // Longer than the poll timer, which must not run again.
            wait(60)
            compare(t.broker.of("poll:").length, pages + (inFlight ? 1 : 0), "each page taken in once")
            compare(t.chat.note, "")
        }

        // A conversation left cut on purpose is not read on: its error stays, or nobody is signed in.
        function test_answer_cut_page_is_not_polled_again_data() {
            return [
                { tag: "broken-write-between-pages", when: "between", broken: "rate:" },
                { tag: "broken-write-behind-a-page", when: "in-flight", broken: "rate:" },
                { tag: "broken-page", when: "in-flight", broken: "poll:", thenRate: true },
                { tag: "sign-out-between-pages", when: "between", signOut: true },
                { tag: "sign-out-while-a-page-is-in-flight", when: "in-flight", signOut: true }
            ]
        }

        function test_answer_cut_page_is_not_polled_again(d) {
            const t = answerChat()
            t.broker.rows = [2, 4, 6]
            t.broker.state = "failed"
            let breakPage = false
            t.broker.override = req => {
                if (req.indexOf("poll:") === 0)
                    return breakPage ? { value: "{" } : pagedReply(t.broker, "failed", req)
                return d.broken && req.indexOf(d.broken) === 0 ? { value: "{" } : undefined
            }
            t.broker.hold = req => req.indexOf("poll:") === 0
            verify(t.chat.openChat(hexId(2)))
            tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            t.broker.release("poll:")
            compare(t.chat.morePending, true)
            if (d.when === "in-flight")
                tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            t.broker.hold = req => d.when === "between" && (req === "logout" || req.indexOf("rate:") === 0)
            if (d.signOut)
                verify(t.chat.enqueue("logout"))
            else if (d.broken === "rate:")
                t.chat.rateAnswer(2, "up")
            breakPage = d.broken === "poll:"
            // Sign-out does not wait behind a poll; its reply is dropped.
            if (d.when === "in-flight") {
                t.broker.release("poll:")
            } else {
                wait(60)
                t.broker.release(d.signOut ? "logout" : "rate:")
            }
            if (d.signOut)
                tryCompare(t.chat, "phase", "closed", 2000)
            else
                tryCompare(t.chat, "note", t.chat.protocolErrorNote, 2000)
            const polls = t.broker.of("poll:").length
            wait(100)
            compare(t.broker.of("poll:").length, polls)
            if (!d.signOut)
                compare(t.chat.note, t.chat.protocolErrorNote)
        }

        // A sign-out that the broker could not finish: the call it overtook answers last.
        function test_answer_late_reply_does_not_poll_after_a_failed_sign_out() {
            const t = answerChat()
            t.broker.hold = req => req.indexOf("chat-open:") === 0 || req.indexOf("chat-pin:") === 0
            t.broker.override = req => req === "logout" ? { value: viewReply("failed", 2, "") }
                : (req.indexOf("poll:") === 0 ? { error: "com.macosglass.IslandAI1.Error.InvalidAction" } : undefined)
            // Sign out while the opened conversation is still unread.
            verify(t.chat.openChat(hexId(2)))
            t.broker.release("chat-open:")
            historyVerb(t, "chat-pin:", { ID: hexId(3), On: true })
            verify(t.chat.enqueue("logout"))
            tryVerify(() => t.broker.of("poll:").length === 1, 2000)
            wait(60)
            compare(t.broker.of("poll:").length, 1)
            const destroyed = scene.destroyedReplies
            t.broker.release("chat-pin:")
            tryVerify(() => scene.destroyedReplies > destroyed, 2000)
            wait(100)
            compare(t.broker.of("poll:").length, 1, "an overtaken reply starts no poll")
        }

        function test_answer_failed_poll_after_a_write_is_not_repeated_data() {
            return [
                { tag: "refused", reply: { error: "com.macosglass.IslandAI1.Error.InvalidAction" } },
                { tag: "broken", reply: { value: "{" } }
            ]
        }

        function test_answer_failed_poll_after_a_write_is_not_repeated(d) {
            const t = answerChat()
            t.broker.override = req => req.indexOf("poll:") === 0 ? d.reply
                : (req.indexOf("rate:") === 0 ? { value: "{" } : undefined)
            t.broker.hold = req => req.indexOf("chat-open:") === 0
            verify(t.chat.openChat(hexId(2)))
            press(t.chat, "answerUseful")
            t.broker.release("chat-open:")
            tryVerify(() => t.broker.of("poll:").length === 1, 2000)
            wait(200)
            compare(t.broker.of("poll:").length, 1)
        }

        // The broker reads the store again when a rating fails, and says so only in a later reply.
        function test_answer_rating_that_fails_is_followed_by_a_poll() {
            const t = answerChat()
            t.broker.override = req => {
                if (req.indexOf("rate:") !== 0)
                    return undefined
                t.broker.view += 1
                t.broker.chat = ""
                return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
            }
            press(t.chat, "answerUseful")
            tryCompare(t.chat, "viewedChat", "", 2000, "the conversation that is gone stays on the page")
        }

        function test_answer_stop_does_not_wait_for_a_queued_write_data() {
            return storeWrites().map(w => ({ tag: w.tag, write: w.tag }))
        }

        function test_answer_stop_does_not_wait_for_a_queued_write(d) {
            const t = answerChat()
            const w = storeWrites().find(x => x.tag === d.write)
            findComposer(t.chat, []).text = "Câu hỏi mới"
            t.chat.submit()
            tryCompare(t.chat, "phase", "streaming", 2000)
            t.broker.hold = req => req.indexOf("poll:") === 0
            tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            // Ahead of it in the queue: a write alone would not wait for the poll.
            verify(t.chat.enqueue("folders"))
            w.send(t)
            compare(t.chat.queuedCount, 2)
            t.chat.requestStop()
            compare(t.broker.of("cancel").length, 1, "Stop goes at once")
            compare(t.broker.of(w.verb).length, 0, "the write still waits")
            t.chat.requestStop()
            compare(t.chat.enqueue("cancel"), false)
            compare(t.broker.of("cancel").length, 1, "a second Stop has no effect")
            compare(t.chat.queuedCount, 2)
            t.broker.hold = req => false
            t.broker.release("poll:")
            tryVerify(() => t.broker.of(w.verb).length === 1, 2000)
            wait(100)
            compare(t.broker.of("cancel").length, 1)
        }

        // ---- A confirmed change overtakes a poll ----

        function signOutWrite() {
            return { tag: "sign-out", verb: "logout", send: t => verify(t.chat.enqueue("logout")) }
        }

        function writeNamed(tag) {
            return storeWrites().concat([signOutWrite()]).find(w => w.tag === tag)
        }

        function holdPoll(t, verbs) {
            const held = ["poll:"].concat(verbs || [])
            t.broker.hold = req => held.some(v => req.indexOf(v) === 0)
            t.chat.pollNow()
            compare(t.broker.waiting("poll:"), 1)
        }

        // Delivers a held call with what the broker had when it was asked.
        function answerHeld(broker, entry, value) {
            const saved = broker.override
            broker.override = () => ({ value: value })
            entry.deliver()
            broker.override = saved
        }

        function notPolls(broker) {
            return broker.sent.filter(r => r.indexOf("poll:") !== 0)
        }

        function cursorOf(req) {
            const parts = req.split(":")
            return Number(parts[parts.length - 2])
        }

        function test_overtaking_change_is_sent_at_once_and_once_data() {
            return storeWrites().concat([signOutWrite()]).map(w => ({ tag: w.tag, write: w.tag }))
        }

        function test_overtaking_change_is_sent_at_once_and_once(d) {
            const t = answerChat()
            const w = writeNamed(d.write)
            holdPoll(t, [w.verb])
            w.send(t)
            compare(t.broker.of(w.verb).length, 1, "sent at once")
            compare(t.chat.queuedCount, 0)
            host.visible = false
            compare(t.broker.of(w.verb).length, 1, "not again with the tab hidden")
            loader.setSource("")
            wait(30)
            compare(t.broker.of(w.verb).length, 1, "not again with the tab unloaded")
            const destroyed = scene.destroyedReplies
            t.broker.release(w.verb)
            t.broker.release("poll:")
            tryVerify(() => scene.destroyedReplies === destroyed + 2, 2000)
            compare(notPolls(t.broker).length, 1)
        }

        function test_overtaking_delete_then_sign_out_leave_in_that_order() {
            const t = answerChat()
            holdPoll(t, ["chat-delete:", "logout"])
            writeNamed("delete").send(t)
            signOutWrite().send(t)
            const sent = notPolls(t.broker)
            compare(sent.length, 2)
            compare(sent[0].indexOf("chat-delete:"), 0)
            compare(sent[1], "logout")
            loader.setSource("")
            wait(30)
            compare(notPolls(t.broker).length, 2)
            const destroyed = scene.destroyedReplies
            t.broker.release("chat-delete:")
            t.broker.release("logout")
            t.broker.release("poll:")
            tryVerify(() => scene.destroyedReplies === destroyed + 3, 2000)
        }

        function test_overtaking_change_keeps_what_the_late_poll_had_out_data() {
            const rows = []
            for (const write of ["delete", "rename", "sign-out"])
                for (const order of ["after", "before"])
                    rows.push({ tag: write + "-" + order + "-the-answer", write: write, order: order })
            return rows
        }

        function test_overtaking_change_keeps_what_the_late_poll_had_out(d) {
            const t = answerChat()
            const w = writeNamed(d.write)
            const panel = findAgentPanel(t.chat, [])
            const rowsBefore = panel.committedCount
            const old = pollViewReply("ready", 1, hexId(1), (rowsBefore + 1) + ":0",
                [{ ID: 9, Conversation: 1, Role: "user", Kind: "text", Text: "Cũ" }], { Title: "Cũ", Rev: 1 })
            const renamed = { Title: "Mới", Rev: 2 }
            t.broker.override = req => {
                if (req.indexOf("poll:") === 0) {
                    return { value: d.write === "rename"
                        ? pollViewReply("ready", 1, hexId(1), rowsBefore + ":0", null, renamed)
                        : pollViewReply("ready", 2, "", "0:0", null) }
                }
                if (req.indexOf("chat-delete:") === 0)
                    return { value: viewReply("ready", 2, "") }
                if (req.indexOf("chat-rename:") === 0)
                    return { value: viewReply("ready", 1, hexId(1), renamed) }
                return undefined
            }
            holdPoll(t, [w.verb])
            w.send(t)
            compare(t.broker.of(w.verb).length, 1, "sent at once")
            const late = t.broker.held.shift()
            compare(late.req.indexOf("poll:"), 0)
            const asked = t.broker.sent.length
            t.broker.hold = req => req.indexOf(w.verb) === 0
            if (d.order === "before") {
                answerHeld(t.broker, late, old)
                compare(panel.committedCount, rowsBefore)
                compare(t.chat.chatTitle, "")
                compare(t.chat.inFlightRequest.indexOf(w.verb), 0, "the change is still out")
                compare(t.broker.sent.length, asked, "and nothing went with the late answer")
            }
            t.broker.release(w.verb)
            const settled = () => {
                if (d.write === "rename") {
                    compare(t.chat.chatTitle, "Mới")
                    compare(t.chat.chatRev, 2)
                    compare(panel.committedCount, rowsBefore)
                } else {
                    compare(t.chat.viewedChat, "")
                    compare(t.chat.chatTitle, "")
                    compare(panel.committedCount, 0)
                }
            }
            if (d.write === "sign-out") {
                tryCompare(t.chat, "phase", "closed", 2000)
            } else {
                // The page is read after the answer, as always.
                tryVerify(() => t.broker.sent.length > asked && !t.chat.pending && t.chat.hasHydrated, 2000)
            }
            settled()
            if (d.order === "after") {
                const destroyed = scene.destroyedReplies
                answerHeld(t.broker, late, old)
                tryVerify(() => scene.destroyedReplies > destroyed, 2000)
                wait(30)
                settled()
                if (d.write === "sign-out")
                    compare(t.chat.phase, "closed")
            }
        }

        // The poll that was overtaken may have been the one to bring rows.
        function test_overtaking_refused_change_is_followed_by_a_poll_data() {
            return storeWrites().map(w => ({ tag: w.tag, write: w.tag }))
        }

        function test_overtaking_refused_change_is_followed_by_a_poll(d) {
            const t = answerChat()
            const w = writeNamed(d.write)
            const panel = findAgentPanel(t.chat, [])
            t.broker.override = req => {
                if (req.indexOf(w.verb) === 0)
                    return { error: "com.macosglass.IslandAI1.Error.ChatBusy" }
                if (req.indexOf("poll:") !== 0)
                    return undefined
                const all = t.broker.blocks()
                return { value: pollViewReply("ready", 1, hexId(1), all.length + ":0", all.slice(cursorOf(req))) }
            }
            holdPoll(t, [w.verb])
            t.broker.rows = [2, 4]
            w.send(t)
            compare(t.broker.of(w.verb).length, 1, "sent at once")
            t.broker.held.shift()
            t.broker.hold = req => false
            t.broker.release(w.verb)
            tryVerify(() => panel.committedCount === 4, 2000, "what the poll was reading is never read")
            settle(t.chat)
            compare(t.broker.of(w.verb).length, 1)
        }

        // The poll that is owed is owed once.
        function test_overtaking_owes_no_poll_after_its_page_was_read() {
            const t = answerChat()
            holdPoll(t)
            writeNamed("pin").send(t)
            compare(t.broker.of("chat-pin:").length, 1, "sent at once")
            t.broker.held.shift()
            t.broker.hold = req => false
            tryVerify(() => t.broker.of("poll:").length === 2, 2000)
            settle(t.chat)
            t.broker.override = req => req.indexOf("chat-pin:") === 0 ? { error: "com.macosglass.IslandAI1.Error.ChatBusy" } : undefined
            writeNamed("pin").send(t)
            settle(t.chat)
            wait(100)
            compare(t.broker.of("poll:").length, 3, "a refusal asks for the view once")
        }

        function test_overtaking_broken_reply_keeps_its_error_and_reads_nothing() {
            const t = answerChat()
            t.broker.override = req => req.indexOf("chat-pin:") === 0 ? { value: "{" } : undefined
            holdPoll(t)
            writeNamed("pin").send(t)
            compare(t.broker.of("chat-pin:").length, 1, "sent at once")
            tryCompare(t.chat, "note", t.chat.protocolErrorNote, 2000)
            wait(100)
            compare(t.broker.of("poll:").length, 1)
            compare(t.chat.note, t.chat.protocolErrorNote)
        }

        // The broker sends a changed model list with one poll only.
        function oneModel(value) {
            return { Models: [{ Value: value, Name: value, Current: true }],
                     Efforts: [{ Value: "high", Name: "High", Current: true }] }
        }

        function test_overtaking_change_takes_the_model_list_of_the_late_poll_data() {
            return [ { tag: "before-the-answer", order: "before" }, { tag: "after-the-answer", order: "after" } ]
        }

        function test_overtaking_change_takes_the_model_list_of_the_late_poll(d) {
            const t = answerChat()
            holdPoll(t, ["chat-pin:"])
            writeNamed("pin").send(t)
            compare(t.broker.of("chat-pin:").length, 1, "sent at once")
            const late = t.broker.held.shift()
            t.broker.hold = req => req.indexOf("chat-pin:") === 0
            const value = pollViewReply("ready", 1, hexId(1), "2:0", null, oneModel("gemini-4-helium"))
            if (d.order === "before")
                answerHeld(t.broker, late, value)
            t.broker.release("chat-pin:")
            settle(t.chat)
            if (d.order === "after")
                answerHeld(t.broker, late, value)
            tryVerify(() => t.chat.modelList.length === 1, 2000, "the list is lost")
            compare(t.chat.modelList[0].Value, "gemini-4-helium")
            compare(t.chat.effortList.length, 1)
            compare(t.chat.effortList[0].Value, "high")
        }

        function test_overtaking_late_model_list_is_not_taken_when_old_data() {
            return [
                { tag: "a-newer-list", how: "newer" },
                { tag: "signing-out", how: "sign-out" },
                { tag: "signed-out", how: "signed-out" },
                { tag: "signed-out-elsewhere", how: "elsewhere" },
                { tag: "broker-gone", how: "offline" },
                { tag: "asked-anew", how: "reconnect" }
            ]
        }

        function test_overtaking_late_model_list_is_not_taken_when_old(d) {
            const t = answerChat()
            const signing = d.how === "sign-out" || d.how === "signed-out"
            holdPoll(t, ["chat-pin:", "logout"])
            if (signing)
                signOutWrite().send(t)
            else
                writeNamed("pin").send(t)
            compare(t.broker.of(signing ? "logout" : "chat-pin:").length, 1, "sent at once")
            const late = t.broker.held.shift()
            t.broker.hold = req => d.how === "sign-out" && req === "logout"
            let expected = []
            if (d.how === "newer") {
                t.broker.override = req => req.indexOf("model:") === 0
                    ? { value: viewReply("ready", 1, hexId(1), oneModel("gemini-4-neon")) } : undefined
                t.broker.release("chat-pin:")
                settle(t.chat)
                verify(t.chat.enqueue("model:gemini-4-neon"))
                settle(t.chat)
                expected = ["gemini-4-neon"]
            } else if (d.how === "signed-out") {
                t.broker.release("logout")
                tryCompare(t.chat, "phase", "closed", 2000)
            } else if (d.how === "elsewhere") {
                t.broker.override = req => req.indexOf("chat-pin:") === 0
                    ? { value: viewReply("closed", 2, "") } : undefined
                t.broker.release("chat-pin:")
                tryCompare(t.chat, "phase", "closed", 2000)
            } else if (d.how === "offline") {
                t.chat.disconnected()
            } else if (d.how === "reconnect") {
                t.chat.reconnect()
                settle(t.chat)
            }
            const destroyed = scene.destroyedReplies
            answerHeld(t.broker, late, pollViewReply("ready", 1, hexId(1), "2:0", null, oneModel("gemini-4-helium")))
            tryVerify(() => scene.destroyedReplies > destroyed, 2000)
            compare(t.chat.modelList.map(m => m.Value), expected)
        }

        // A poll is the only one to say that a recording ended by itself; the broker
        // forgets the clip it would take back with "rec-cancel".
        function test_overtaking_change_waits_while_a_recording_is_on_data() {
            return storeWrites().map(w => ({ tag: w.tag, write: w.tag }))
        }

        function test_overtaking_change_waits_while_a_recording_is_on(d) {
            const t = answerChat()
            const w = writeNamed(d.write)
            t.broker.override = req => req.indexOf("poll:") === 0
                ? { value: pollViewReply("ready", 1, hexId(1), "2:0", null,
                                         { Audio: true, CanRecord: true, Recording: { Seconds: 1, Level: 0.5 } }) }
                : undefined
            t.chat.pollNow()
            tryCompare(t.chat, "recording", true, 2000)
            t.broker.hold = req => req.indexOf("poll:") === 0
            tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            w.send(t)
            compare(t.broker.of(w.verb).length, 0, "waits for the poll")
            compare(t.chat.queuedCount, 1)
            t.broker.release("poll:")
            tryVerify(() => t.broker.of(w.verb).length === 1, 2000)
        }

        function test_overtaking_sign_out_does_not_wait_for_a_recording_poll() {
            const t = answerChat()
            t.broker.override = req => req.indexOf("poll:") === 0
                ? { value: pollViewReply("ready", 1, hexId(1), "2:0", null,
                                         { Audio: true, CanRecord: true, Recording: { Seconds: 1, Level: 0.5 } }) }
                : undefined
            t.chat.pollNow()
            tryCompare(t.chat, "recording", true, 2000)
            t.broker.hold = req => req.indexOf("poll:") === 0
            tryVerify(() => t.broker.waiting("poll:") === 1, 2000)
            signOutWrite().send(t)
            compare(t.broker.of("logout").length, 1)
            tryCompare(t.chat, "phase", "closed", 2000)
        }

        function test_overtaking_second_change_waits_for_the_first_data() {
            return [
                { tag: "pin-then-rename", first: "pin", second: "rename" },
                { tag: "delete-then-delete-all", first: "delete", second: "delete-all" },
                { tag: "rating-then-delete", first: "rate", second: "delete" }
            ]
        }

        function test_overtaking_second_change_waits_for_the_first(d) {
            const t = answerChat()
            const first = writeNamed(d.first), second = writeNamed(d.second)
            const count = w => t.broker.sent.filter(r => r.indexOf(w.tag === "delete" ? "chat-delete:" : w.verb) === 0).length
            holdPoll(t, [first.verb, second.verb])
            first.send(t)
            compare(count(first), 1, "sent at once")
            second.send(t)
            compare(count(second), 0, "never two out together")
            compare(t.chat.queuedCount, 1)
            const late = t.broker.held.shift()
            answerHeld(t.broker, late, pollViewReply("ready", 1, hexId(1), "2:0", null))
            compare(count(second), 0, "the late answer lets nothing go")
            compare(t.chat.queuedCount, 1)
            t.broker.release(first.verb)
            tryVerify(() => count(second) === 1, 2000)
            t.broker.release(second.verb)
            settle(t.chat)
            compare(count(first), 1)
            compare(count(second), 1)
        }

        function test_overtaking_is_not_for_turns_or_what_is_behind_one_data() {
            return [
                { tag: "turn", first: "turn:", send: t => t.chat.submit() },
                { tag: "share-accept", first: "share-accept", send: t => verify(t.chat.enqueue("share-accept")) },
                { tag: "delete-behind-a-turn", first: "turn:",
                  send: t => { t.chat.submit(); writeNamed("delete").send(t) } }
            ]
        }

        function test_overtaking_is_not_for_turns_or_what_is_behind_one(d) {
            const t = answerChat()
            findComposer(t.chat, []).text = "Câu hỏi mới"
            holdPoll(t)
            d.send(t)
            compare(notPolls(t.broker).length, 0, "waits for the poll")
            verify(t.chat.queuedCount > 0)
            t.broker.hold = req => false
            t.broker.release("poll:")
            tryVerify(() => notPolls(t.broker).length > 0, 2000)
            compare(notPolls(t.broker)[0].indexOf(d.first), 0)
        }

        function test_answer_rating_and_question_keep_their_order_data() {
            return [ { tag: "rating-first", rating: true }, { tag: "question-first", rating: false } ]
        }

        function test_answer_rating_and_question_keep_their_order(d) {
            const t = answerChat()
            const composer = findComposer(t.chat, [])
            t.broker.hold = req => req.indexOf("poll:") === 0
            t.chat.pollNow()
            // Ahead of both in the queue: a rating alone would not wait for the poll.
            verify(t.chat.enqueue("folders"))
            composer.text = "Câu hỏi mới"
            if (d.rating)
                press(t.chat, "answerUseful")
            t.chat.submit()
            if (!d.rating)
                press(t.chat, "answerUseful")
            compare(t.chat.queuedCount, 3)
            t.broker.hold = req => false
            t.broker.release("poll:")
            tryVerify(() => t.broker.of("rate:").length === 1 && t.broker.of("turn:").length === 1, 2000)
            const at = verb => t.broker.sent.findIndex(r => r.indexOf(verb) === 0)
            compare(at("rate:") < at("turn:"), d.rating, "sent in the order pressed")
            tryVerify(() => thumb(t.chat, "answerUseful"), 2000)
            tryCompare(t.chat, "phase", "streaming", 2000)
            compare(composer.text, "", "the question was taken")
        }

        // An empty conversation that was read keeps the error: polling it would wipe the message at once.
        function test_answer_broken_reply_on_a_read_empty_page_keeps_its_error() {
            const chat = loadChat(false)
            const broker = answerBroker(chat)
            broker.override = req => req.indexOf("poll:") === 0 ? { value: pollViewReply("ready", 1, hexId(1), "0:0", null) }
                : (req.indexOf("turn:") === 0 ? { value: "{" } : undefined)
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated, 2000)
            findComposer(chat, []).text = "Câu hỏi mới"
            broker.sent = []
            chat.submit()
            tryCompare(chat, "note", chat.protocolErrorNote, 2000)
            wait(100)
            compare(broker.of("poll:").length, 0)
            compare(chat.note, chat.protocolErrorNote)
        }

        // ---- Downloads, several at once and all ----

        function exportOf(state, done, total, name, folder) {
            return { State: state, Done: done, Total: total, Name: name, Folder: folder === undefined ? "/home/u" : folder }
        }

        function fiveRows() {
            return [historyRowObj(1, "Cuộc A", "pinned", { pinned: true }), historyRowObj(2, "Cuộc B", "today"),
                    historyRowObj(3, "Cuộc C", "today"), historyRowObj(4, "Cuộc D", "yesterday"),
                    historyRowObj(5, "Cuộc E", "week")]
        }

        // A broker that answers like history.go: the export is in polls, lists and
        // the replies of the three export requests.
        function downloadBroker(chat, rows) {
            const b = answerBroker(chat)
            b.list = rows || fiveRows()
            b.exported = null
            b.more = false
            b.refuse = ""
            b.rev = 1
            b.run = "a".repeat(32)
            b.withExport = json => {
                const o = JSON.parse(json)
                o.Run = b.run
                if (b.exported)
                    o.Export = b.exported
                return JSON.stringify(o)
            }
            b.override = req => {
                if (req.indexOf("poll:") === 0)
                    return { value: b.withExport(pollViewReply(b.state, b.view, b.chat, "0:0", null,
                                                               { Rev: b.rev, More: b.more })) }
                if (req.indexOf("history:") === 0)
                    return { value: b.withExport(historyListJson(b.list, { rev: b.rev, total: b.list.length, archived: 2 })) }
                if (req.indexOf("export") === 0) {
                    if (b.refuse !== "")
                        return { error: b.refuse }
                    if (req.indexOf("export:") === 0) {
                        const q = JSON.parse(req.slice(7))
                        const at = q.Path.lastIndexOf("/")
                        b.exported = exportOf("running", 0, q.IDs ? q.IDs.length : 7, q.Path.slice(at + 1), q.Path.slice(0, at))
                    } else if (req === "export-cancel" || b.exported && b.exported.State !== "running") {
                        b.exported = null
                    }
                    return { value: b.withExport(viewReply(b.state, b.view, b.chat, { Rev: b.rev })) }
                }
                if (/^(chat-archive:|chat-delete:|chat-delete-all)/.test(req))
                    return b.refuse !== "" ? { error: b.refuse } : { value: viewReply(b.state, b.view, b.chat, { Rev: ++b.rev }) }
                return undefined
            }
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated, 2000)
            return b
        }

        function exportRequests(b) {
            return b.sent.filter(r => r.indexOf("export") === 0)
        }

        function saveLoader(chat) {
            return findByName(chat, "aiSaveDialogLoader", [], true)
        }

        function saveDialog(chat) {
            tryVerify(() => saveLoader(chat) !== null && saveLoader(chat).item !== null && saveLoader(chat).item.visible,
                      1000, "the save dialog must open")
            return saveLoader(chat).item
        }

        function noSaveDialog(chat) {
            tryVerify(() => saveLoader(chat) === null || saveLoader(chat).item === null, 1000, "the save dialog must be gone")
        }

        // The fallback dialog of the test overwrites selectedFile on accept(), so
        // another place than the suggested one is given by the signal alone.
        function choosePlace(chat, url) {
            const dialog = saveDialog(chat)
            if (url === undefined) {
                dialog.accept()
            } else {
                dialog.selectedFile = url
                dialog.accepted()
            }
            noSaveDialog(chat)
        }

        function exportStripOf(page) {
            return findByName(page, "aiExportStrip", [], true)
        }

        function pollTimerOf(chat) {
            return findByName(chat, "aiPollTimer", [], true)
        }

        // Which answer the export request of the test got.
        function requestOf(b, i) {
            return JSON.parse(exportRequests(b)[i || 0].slice(7))
        }

        function test_history_bulk_actions_are_on_and_go_through_the_queue() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            compare(page.selectManyEnabled, true)
            compare(page.downloadEnabled, true)
            compare(page.deleteAllEnabled, true)

            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.toggleSelected(hexId(3))
            b.sent = []
            page.requestArchiveMany()
            tryVerify(() => !page.bulkPending && !page.selecting && !chat.pending, 2000)
            compare(b.of("chat-archive:").length, 1)
            compare(b.of("chat-archive:")[0], "chat-archive:" + JSON.stringify({ IDs: [hexId(2), hexId(3)], On: true }))

            AiDraft.set(hexId(2), "nháp 2", 0)
            AiDraft.set(hexId(3), "nháp 3", 0)
            AiDraft.set(hexId(4), "nháp 4", 0)
            tryVerify(() => !page.busy, 2000)
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.toggleSelected(hexId(3))
            page.beginDeleteMany()
            page.confirmDeleteMany()
            tryVerify(() => !page.bulkPending && !page.selecting && !chat.pending, 2000)
            compare(b.of("chat-delete:")[0], "chat-delete:" + JSON.stringify({ IDs: [hexId(2), hexId(3)], Run: b.run }))
            compare(AiDraft.get(hexId(2)).text, "")
            compare(AiDraft.get(hexId(3)).text, "")
            compare(AiDraft.get(hexId(4)).text, "nháp 4")
        }

        // What a place is being asked for must not go before the place is given.
        function test_no_bulk_deletion_while_the_save_dialog_is_open_data() {
            return [{ tag: "all-rejected", all: true, save: false }, { tag: "all-saved", all: true, save: true },
                    { tag: "several-rejected", all: false, save: false }, { tag: "several-saved", all: false, save: true }]
        }
        function test_no_bulk_deletion_while_the_save_dialog_is_open(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            if (d.all) {
                page.beginDeleteAll()
                compare(page.confirmingAll, true)
                page.requestDownload(hexId(2))
            } else {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                page.toggleSelected(hexId(3))
                page.beginDeleteMany()
                compare(page.confirmingMany, true)
                page.requestDownloadMany()
            }
            saveDialog(chat)
            const gone = () => {
                compare(page.canDeleteAll, false)
                if (d.all) {
                    compare(page.confirmingAll, false, "the open question is taken back")
                    page.beginDeleteAll()
                    page.confirmDeleteAll()
                    compare(page.confirmingAll, false)
                } else {
                    compare(page.confirmingMany, false, "the open question is taken back")
                    compare(findByName(page, "aiHistoryBarDelete", [], false).enabled, false)
                    page.beginDeleteMany()
                    page.confirmDeleteMany()
                    compare(page.confirmingMany, false)
                }
                compare(b.of("chat-delete").length, 0)
            }
            const usableFocus = () => {
                const at = chat.Window.window.activeFocusItem
                return at !== null && at.visible && at.enabled
            }
            gone()
            tryVerify(usableFocus, 1000, "the focus is lost under the dialog")
            if (d.save) {
                choosePlace(chat, "file:///home/u/a." + (d.all ? "md" : "zip"))
                tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
                compare(page.canDeleteAll, false, "the file is being written")
                compare(b.of("chat-delete").length, 0)
                b.exported = exportOf("done", 2, 2, "a.zip")
                chat.pollNow()
                tryCompare(page, "canDeleteAll", true, 2000)
            } else {
                saveDialog(chat).reject()
                noSaveDialog(chat)
                tryCompare(page, "canDeleteAll", true, 1000)
                if (!d.all) {
                    compare(page.selectedCount, 2, "the choice stays")
                    compare(findByName(page, "aiHistoryBarDelete", [], false).enabled, true)
                }
            }
            // The dialog was a window of its own.
            chat.Window.window.requestActivate()
            tryVerify(usableFocus, 1000, "the focus is lost")
        }

        function test_history_delete_all_names_only_the_run_and_the_page_stays_data() {
            return [{ tag: "ready", state: "ready" }, { tag: "failed", state: "failed" }, { tag: "limit", state: "limit" }]
        }

        function test_history_delete_all_names_only_the_run_and_the_page_stays(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.state = d.state
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            const page = openedHistory(chat, 5)
            AiDraft.set(hexId(4), "nháp 4", 0)
            AiDraft.set("new", "cuộc mới", 0)
            b.sent = []
            page.beginDeleteAll(true)
            compare(page.confirmingAll, true)
            // The shown conversation goes too, so the broker moves to another view.
            const plain = b.override
            b.override = req => {
                if (req.indexOf("chat-delete-all:") !== 0)
                    return plain(req)
                b.view += 1
                b.chat = ""
                b.list = []
                return { value: viewReply(b.state, b.view, "", { Rev: ++b.rev }) }
            }
            page.confirmDeleteAll(true)
            tryVerify(() => !page.deletingAll && !chat.pending, 2000)
            compare(b.of("chat-delete-all").length, 1)
            compare(b.of("chat-delete-all")[0], "chat-delete-all:" + JSON.stringify({ Run: b.run }))
            compare(chat.historyOpen, true)
            compare(page.confirmingAll, false)
            tryCompare(page, "rowCount", 0, 2000)
            compare(AiDraft.get(hexId(4)).text, "")
            compare(AiDraft.get("new").text, "cuộc mới")
        }

        function test_history_delete_all_refused_shows_why() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            AiDraft.set(hexId(4), "nháp 4", 0)
            b.refuse = "com.macosglass.IslandAI1.Error.ChatBusy"
            page.beginDeleteAll(true)
            page.confirmDeleteAll(true)
            tryCompare(page, "actionErrorText", "Dừng câu trả lời trước.", 2000)
            compare(page.deletingAll, false)
            compare(AiDraft.get(hexId(4)).text, "nháp 4")
        }

        function test_save_dialog_keeps_the_island_usable() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            compare(saveLoader(chat) === null || saveLoader(chat).item === null, true, "no dialog before it is asked for")
            page.requestDownload(hexId(2))
            const dialog = saveDialog(chat)
            compare(dialog.modality, Qt.NonModal)
            compare(dialog.fileMode, Dialogs.FileDialog.SaveFile)
            compare(chat.fileDialogOpen, true)
            compare(chat.historyOpen, true)
            compare(exportRequests(b).length, 0)

            // Search, and a pin, still work beside it.
            Window.window.requestActivate()
            page.focusSearch()
            const search = findByName(page, "aiHistorySearchInput", [], false)
            tryCompare(search, "activeFocus", true, 1000)
            keyClick(Qt.Key_C)
            compare(search.text, "c")
            page.requestPin(hexId(3), true)
            tryVerify(() => !page.busy && !chat.pending, 2000)
            compare(b.of("chat-pin:").length, 1)
            compare(saveDialog(chat).visible, true)

            // One dialog at a time, either way.
            chat.closeHistory(false)
            tryCompare(chat, "historyOpen", false, 1000)
            chat.openFileDialog()
            noSaveDialog(chat)
            const files = findByName(chat, "aiFileDialogLoader", [], true)
            tryVerify(() => files.item !== null, 1000)
            const again = openedHistory(chat, 5)
            again.requestDownloadAll()
            saveDialog(chat)
            compare(files.item, null)
            chat.closeHistory(false)
            tryCompare(chat, "historyOpen", false, 1000)
            chat.openFolderDialog(false)
            noSaveDialog(chat)
            const folders = findByName(chat, "aiFolderDialogLoader", [], true)
            tryVerify(() => folders.item !== null, 1000)
        }

        function test_save_dialog_suggests_a_clean_name_data() {
            const longTitle = "ố".repeat(80)
            return [
                { tag: "plain", title: "Đà Lạt tháng 12", name: "Đà Lạt tháng 12.md" },
                { tag: "forbidden", title: 'a/b\\c:d*e?f"g<h>i|j', name: "a b c d e f g h i j.md" },
                { tag: "percent", title: "#1 100% %20", name: "#1 100% %20.md" },
                { tag: "control", title: "a\u0001b\n\tc\u009f\u202ed\u2028e", name: "ab cd e.md" },
                { tag: "dots", title: " . .ẩn. . ", name: "ẩn.md" },
                { tag: "empty", title: "", name: "Cuộc trò chuyện.md" },
                { tag: "only-forbidden", title: "..///", name: "Cuộc trò chuyện.md" },
                // 3 bytes each: 39 are 117 bytes.
                { tag: "long", title: longTitle, name: "ố".repeat(39) + ".md" },
                { tag: "long-emoji", title: "x" + "😀".repeat(40), name: "x" + "😀".repeat(29) + ".md" },
                { tag: "cut-at-a-space", title: "a".repeat(116) + " b", name: "a".repeat(116) + ".md" }
            ]
        }

        function test_save_dialog_suggests_a_clean_name(d) {
            const chat = loadChat(false)
            downloadBroker(chat, [historyRowObj(1, d.title, "today")])
            const page = openedHistory(chat, 1)
            page.requestDownload(hexId(1))
            const dialog = saveDialog(chat)
            const shown = decodeURIComponent(String(dialog.selectedFile))
            compare(shown.slice(shown.lastIndexOf("/") + 1), d.name)
            compare(dialog.defaultSuffix, "")
            dialog.reject()
        }

        function test_save_dialog_names_the_zip_by_the_day_and_starts_where_the_last_ended() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const day = () => {
                const now = new Date(), two = n => (n < 10 ? "0" : "") + n
                return now.getFullYear() + "-" + two(now.getMonth() + 1) + "-" + two(now.getDate())
            }
            const before = day()
            page.requestDownloadAll()
            let dialog = saveDialog(chat)
            const shown = decodeURIComponent(String(dialog.selectedFile))
            verify(shown.endsWith("/Downloads/island-ai-" + before + ".zip") || shown.endsWith("/Downloads/island-ai-" + day() + ".zip"), shown)
            compare(String(dialog.currentFolder), String(StandardPaths.writableLocation(StandardPaths.DownloadLocation)))
            compare(dialog.defaultSuffix, "")
            choosePlace(chat, "file:///srv/Th%C6%B0%20m%E1%BB%A5c%20%231/a.zip")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            b.exported = null
            chat.pollNow()
            tryVerify(() => page.exportState === null, 2000)
            page.requestDownload(hexId(2))
            dialog = saveDialog(chat)
            compare(decodeURIComponent(String(dialog.currentFolder)), "file:///srv/Thư mục #1")
            compare(decodeURIComponent(String(dialog.selectedFile)), "file:///srv/Thư mục #1/Cuộc B.md")
            dialog.reject()
        }

        function test_no_request_when_the_dialog_is_cancelled_data() {
            return [{ tag: "row" }, { tag: "selection" }, { tag: "all" }]
        }

        function test_no_request_when_the_dialog_is_cancelled(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            Window.window.requestActivate()
            let focused = null
            if (d.tag === "selection") {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                page.toggleSelected(hexId(3))
                waitForPolish(popupLayout)
                const button = findByName(page, "aiHistoryBarDownload", [], false)
                mouseClick(button)
                focused = () => button.activeFocus
            } else if (d.tag === "row") {
                waitForPolish(popupLayout)
                const rows = visibleHistoryRows(page, chat)
                rows[0].forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Menu)
                tryCompare(page, "rowMenuOpen", true, 1000)
                const entry = findMenuRowItems(page.rowMenuItem).find(i => i.text === "Tải xuống…")
                mouseClick(entry)
                focused = () => rows[0].moreButton.activeFocus || rows[0].activeFocus
            } else {
                mouseClick(findByName(chat, "aiHeaderMore", [], false))
                tryCompare(page, "historyMenuOpen", true, 1000)
                const entry = findByName(page.historyMenuItem, "aiHistoryMenuDownloadAll", [], false)
                        || findByName(page.historyMenuItem.contentItem, "aiHistoryMenuDownloadAll", [], false)
                mouseClick(entry)
                focused = () => findByName(chat, "aiHeaderMore", [], false).activeFocus
            }
            b.sent = []
            saveDialog(chat).reject()
            noSaveDialog(chat)
            Window.window.requestActivate()
            tryVerify(focused, 1000, "the focus goes back where the page had it")
            compare(exportRequests(b).length, 0)
            compare(page.exportState, null)
            compare(page.selecting, d.tag === "selection")
            compare(page.selectedCount, d.tag === "selection" ? 2 : 0)
        }

        function test_download_all_includes_pinned_and_archived() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            compare(page.archivedCount, 2)
            page.requestDownloadAll()
            choosePlace(chat, "file:///home/u/all.zip")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            // Not a list of what is on screen: the broker takes every conversation.
            compare(exportRequests(b)[0], "export:" + JSON.stringify({ All: true, Format: "zip", Path: "/home/u/all.zip" }))
        }

        function test_download_sends_the_chosen_place_data() {
            const odd = "file:///home/u/a%20b/%23%3F%25/%C4%90%C3%A0%20L%E1%BA%A1t"
            return [
                { tag: "one-row", of: "row", url: "file:///home/u/x.md", path: "/home/u/x.md", format: "md" },
                { tag: "odd-letters", of: "row", url: odd + "/t%23%3F%2520.md", path: "/home/u/a b/#?%/Đà Lạt/t#?%20.md", format: "md" },
                { tag: "ending-in-capitals", of: "row", url: "file:///home/u/X.MD", path: "/home/u/X.MD", format: "md" },
                { tag: "one-as-zip", of: "one-chosen", url: "file:///home/u/mot.zip", path: "/home/u/mot.zip", format: "zip" },
                { tag: "selection", of: "chosen", url: "file:///home/u/hai.zip", path: "/home/u/hai.zip", format: "zip" }
            ]
        }

        function test_download_sends_the_chosen_place(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            let want = null
            if (d.of === "row") {
                page.requestDownload(hexId(2))
                want = { IDs: [hexId(2)], Format: d.format, Path: d.path }
            } else if (d.of === "all") {
                page.requestDownloadAll()
                want = { All: true, Format: d.format, Path: d.path }
            } else {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                if (d.of === "chosen")
                    page.toggleSelected(hexId(4))
                page.requestDownloadMany()
                want = { IDs: d.of === "chosen" ? [hexId(2), hexId(4)] : [hexId(2)], Format: d.format, Path: d.path }
                compare(page.selecting, true, "the mode stays until the place is chosen")
            }
            b.sent = []
            choosePlace(chat, d.url)
            compare(page.selecting, false)
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            compare(exportRequests(b)[0], "export:" + JSON.stringify(want))
            if (d.format === "zip") {
                tryVerify(() => exportStripOf(page).visible, 1000)
                compare(exportStripOf(page).running, true)
            } else {
                compare(exportStripOf(page).visible, false, "a running .md shows nothing")
            }
            compare(page.exportFormat, d.format)
        }

        // The dialog asked about overwriting the name as typed, not the one with the ending.
        function runningExport(chat, b) {
            b.exported = exportOf("running", 1, 4, "a.zip")
            chat.pollNow()
            const page = openedHistory(chat, 5)
            tryVerify(() => exportStripOf(page) !== null && exportStripOf(page).visible && !chat.pending, 2000)
            return page
        }

        function test_a_cancel_that_fails_gives_the_button_back_data() {
            return [{ tag: "refused", error: "com.macosglass.IslandAI1.Error.InvalidAction" },
                    { tag: "lost", error: "org.freedesktop.DBus.Error.NoReply" }, { tag: "never-queued", error: "" }]
        }

        function test_a_cancel_that_fails_gives_the_button_back(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = runningExport(chat, b)
            const action = findByName(exportStripOf(page), "aiExportStripAction", [], false)
            const exporter = findByName(chat, "aiExporter", [], true)
            const send = exporter.send
            if (d.error === "")
                exporter.send = req => false
            else
                b.refuse = d.error
            b.sent = []
            mouseClick(action)
            tryVerify(() => !chat.pending && action.enabled, 2000, "Hủy stays off")
            compare(exportStripOf(page).running, true)
            exporter.send = send
            b.refuse = ""
            b.sent = []
            mouseClick(action)
            tryVerify(() => b.of("export-cancel").length === 1 && page.exportState === null, 2000)
        }

        function test_a_cancel_still_owed_goes_out_when_the_tab_is_left_data() {
            return [{ tag: "unloaded", unload: true }, { tag: "transport-off", unload: false }]
        }

        function test_a_cancel_still_owed_goes_out_when_the_tab_is_left(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = runningExport(chat, b)
            b.hold = req => req.indexOf("poll:") === 0
            chat.pollNow()
            compare(b.waiting("poll:"), 1)
            b.sent = []
            mouseClick(findByName(exportStripOf(page), "aiExportStripAction", [], false))
            compare(b.of("export-cancel").length, 0, "it waits behind the poll")
            if (d.unload)
                loader.setSource("")
            else
                chat.transportEnabled = false
            compare(b.of("export-cancel").length, 1)
            wait(50)
            compare(b.of("export-cancel").length, 1)
        }

        function test_a_refused_export_poll_starts_over_once_then_stops_data() {
            return [{ tag: "recovers", refusals: 1 }, { tag: "refused-again", refusals: 100 }]
        }

        function test_a_refused_export_poll_starts_over_once_then_stops(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("running", 1, 4, "a.zip")
            const plain = b.override
            let left = 0
            b.override = req => {
                if (req.indexOf("poll:") !== 0)
                    return plain(req)
                if (left-- > 0)
                    return { error: "com.macosglass.IslandAI1.Error.InvalidAction" }
                // A transcript, so that the cursor moves.
                const blocks = req.endsWith(":0:0") ? b.blocks() : null
                return { value: b.withExport(pollViewReply(b.state, b.view, b.chat, "2:0", blocks, { Rev: b.rev })) }
            }
            chat.pollNow()
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && timer.running, 2000)
            timer.stop()
            b.sent = []
            left = d.refusals
            chat.pollNow()
            tryVerify(() => b.of("poll:").length >= 2 && !chat.pending, 2000)
            verify(b.of("poll:")[0].endsWith(":2:0"), b.of("poll:")[0])
            verify(b.of("poll:")[1].endsWith(":0:0"), b.of("poll:")[1])
            if (d.refusals === 1) {
                compare(chat.note, "")
                compare(chat.phase, "ready")
                tryVerify(() => b.of("poll:").length >= 3, 2000, "the export is followed again")
                return
            }
            compare(chat.note, chat.protocolErrorNote)
            wait(600)
            compare(b.of("poll:").length, 2)
            compare(timer.running, false)
        }

        function test_a_list_asked_before_a_newer_poll_says_nothing() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = runningExport(chat, b)
            b.hold = req => req.indexOf("history:") === 0
            page.refresh()
            tryVerify(() => b.waiting("history:") === 1, 1000)
            b.exported = exportOf("done", 4, 4, "a.zip")
            chat.pollNow()
            tryVerify(() => page.exportState.State === "done" && !chat.pending, 2000)
            // What the broker had when the list was asked.
            b.exported = exportOf("running", 1, 4, "a.zip")
            b.release("history:")
            compare(page.exportState.State, "done")
        }

        function test_an_export_reply_asks_for_no_quick_poll() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const timer = pollTimerOf(chat)
            page.requestDownloadAll()
            choosePlace(chat, "file:///home/u/a.zip")
            tryVerify(() => b.of("export:").length === 1 && !chat.pending, 2000)
            compare(timer.running, true)
            compare(timer.interval, 250, "the first poll of a running export")
            b.exported = exportOf("done", 7, 7, "a.zip")
            tryVerify(() => page.exportState.State === "done" && !chat.pending, 2000)
            b.sent = []
            page.exportCloseRequested()
            tryVerify(() => b.of("export-close").length === 1 && !chat.pending, 2000)
            compare(timer.running, false, "nothing is owed after export-close")
            wait(100)
            compare(b.of("poll:").length, 0)
        }

        function test_an_answer_that_ends_a_live_turn_is_followed_by_a_poll_data() {
            return [{ tag: "streaming", state: "streaming" }, { tag: "connecting", state: "connecting" }]
        }

        function test_an_answer_that_ends_a_live_turn_is_followed_by_a_poll(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("done", 1, 1, "a.zip")
            b.state = d.state
            chat.pollNow()
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && chat.phase === d.state, 2000)
            timer.stop()
            // The turn ends, and the reply that says so leaves no page to read.
            b.state = "ready"
            b.sent = []
            findByName(chat, "aiExporter", [], true).close()
            tryVerify(() => b.of("export-close").length === 1 && !chat.pending && chat.phase === "ready", 2000)
            tryVerify(() => b.of("poll:").length === 1 && !chat.pending, 1000, "the end of the answer is never read")
            wait(100)
            compare(b.of("poll:").length, 1)
        }

        function test_the_end_of_a_turn_outlasts_what_comes_first_data() {
            return [{ tag: "failed", state: "failed", queued: false },
                    { tag: "ready-behind-another", state: "ready", queued: true },
                    { tag: "failed-behind-another", state: "failed", queued: true }]
        }

        function test_the_end_of_a_turn_outlasts_what_comes_first(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("done", 1, 1, "a.zip")
            b.state = "streaming"
            chat.pollNow()
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && chat.phase === "streaming", 2000)
            timer.stop()
            b.state = d.state
            b.sent = []
            b.hold = req => d.queued && req === "export-close"
            findByName(chat, "aiExporter", [], true).close()
            if (d.queued) {
                chat.enqueue("export-cancel")
                b.release("export-close")
            }
            tryVerify(() => b.of("poll:").length === 1 && !chat.pending, 1000, "the end of the answer is never read")
            compare(chat.phase, d.state)
            compare(exportRequests(b), d.queued ? ["export-close", "export-cancel"] : ["export-close"])
            compare(b.sent.length, exportRequests(b).length + 1, "the poll goes last")
            compare(b.sent[b.sent.length - 1].indexOf("poll:"), 0)
            wait(150)
            compare(b.of("poll:").length, 1)
            compare(timer.running, false)
        }

        function test_the_first_dialog_leaves_a_newer_selection_alone() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.requestDownloadMany()
            saveDialog(chat)
            page.endSelecting()
            page.startSelecting()
            page.toggleSelected(hexId(4))
            choosePlace(chat, "file:///home/u/a.zip")
            tryVerify(() => b.of("export:").length === 1, 2000)
            compare(requestOf(b).IDs, [hexId(2)])
            compare(page.selecting, true)
            compare(page.selectedIds, [hexId(4)])
        }

        function test_the_zip_holds_what_is_ticked_when_it_is_saved_data() {
            return [{ tag: "one-more", toggle: [4], sent: [2, 3, 4] }, { tag: "one-less", toggle: [3], sent: [2] },
                    { tag: "other-rows", toggle: [2, 3, 5], sent: [5] },
                    // With nothing left there is nothing to write but what the dialog was asked for.
                    { tag: "none-left", toggle: [2, 3], sent: [2, 3] }]
        }

        // The dialog is not modal and the ticks still work under it.
        function test_the_zip_holds_what_is_ticked_when_it_is_saved(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.toggleSelected(hexId(3))
            page.requestDownloadMany()
            saveDialog(chat)
            for (const n of d.toggle)
                page.toggleSelected(hexId(n))
            b.sent = []
            choosePlace(chat, "file:///home/u/a.zip")
            tryVerify(() => b.of("export:").length === 1 && !chat.pending, 2000)
            compare(requestOf(b).IDs, d.sent.map(n => hexId(n)))
            compare(page.selecting, false)
        }

        function test_a_reply_of_the_former_broker_means_nothing_data() {
            return [{ tag: "restarted", gone: false }, { tag: "lost-then-back", gone: true }]
        }

        function test_a_reply_of_the_former_broker_means_nothing(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const exporter = findByName(chat, "aiExporter", [], true)
            b.hold = req => req.indexOf("poll:") === 0
            chat.pollNow()
            b.sent = []
            if (d.gone) {
                chat.disconnected()
                compare(chat.pending, false)
            }
            chat.reconnect()
            compare(b.of("poll:").length, 1, "the new broker is asked at once")
            b.releaseNewest("poll:")
            tryVerify(() => !chat.pending && chat.hasHydrated, 2000)
            const phase = chat.phase
            // What the former broker still says.
            b.exported = exportOf("running", 1, 4, "cu.zip")
            b.state = "streaming"
            b.release("poll:")
            compare(chat.phase, phase)
            compare(exporter.shown, null)
        }

        // The broker takes the request and writes; its reply is what goes missing.
        function answerExport(b, state, error) {
            const plain = b.override
            b.override = req => {
                if (req.indexOf("export:") !== 0)
                    return plain(req)
                const path = JSON.parse(req.slice(7)).Path, at = path.lastIndexOf("/")
                b.exported = exportOf(state, 0, 1, path.slice(at + 1), path.slice(0, at))
                b.override = plain
                return { error: error }
            }
        }

        function test_a_lost_reply_gives_way_to_what_the_broker_reports_data() {
            return [{ tag: "lost-done", error: "org.freedesktop.DBus.Error.NoReply", shown: "done" },
                    // Refused: what the broker holds under that name is an older one.
                    { tag: "refused", error: "com.macosglass.IslandAI1.Error.ChatBusy", shown: "failed" }]
        }

        function test_a_lost_reply_gives_way_to_what_the_broker_reports(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            answerExport(b, "done", d.error)
            page.requestDownload(hexId(2))
            b.sent = []
            choosePlace(chat, "file:///home/u/b.md")
            tryVerify(() => !chat.pending && b.of("poll:").length >= 1, 2000)
            compare(page.exportState.State, d.shown)
        }

        function test_try_again_takes_what_that_request_was_for_data() {
            return [{ tag: "another-place", place: "/home/u/all.zip" }, { tag: "the-same-place", place: "/home/u/b.zip" }]
        }

        function test_try_again_takes_what_that_request_was_for(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            // The first one runs, but nothing says so yet.
            answerExport(b, "running", "org.freedesktop.DBus.Error.NoReply")
            b.hold = req => req.indexOf("poll:") === 0
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.requestDownloadMany()
            choosePlace(chat, "file:///home/u/b.zip")
            tryVerify(() => b.waiting("poll:") === 1, 2000)
            const running = b.exported
            // So a second one is taken, and refused.
            b.hold = req => false
            page.requestDownloadAll()
            choosePlace(chat, "file://" + d.place)
            b.refuse = "com.macosglass.IslandAI1.Error.ChatBusy"
            b.release("poll:")
            tryVerify(() => exportRequests(b).length === 2 && !chat.pending, 2000)
            b.refuse = ""
            b.exported = running
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(page.exportState.Name, "b.zip")
            // The first one fails: trying again means the first one.
            b.exported = exportOf("failed", 0, 1, "b.zip")
            chat.pollNow()
            tryVerify(() => exportStripOf(page).visible && exportStripOf(page).failed, 2000)
            mouseClick(findByName(exportStripOf(page), "aiExportStripAction", [], false))
            saveDialog(chat)
            b.sent = []
            choosePlace(chat, "file:///home/u/c.zip")
            tryVerify(() => b.of("export:").length === 1 && !chat.pending, 2000)
            compare(requestOf(b).IDs, [hexId(2)])
        }

        function test_no_second_download_while_one_is_starting_data() {
            return [{ tag: "waiting-its-turn", held: "poll:" }, { tag: "not-yet-answered", held: "export:" }]
        }

        function test_no_second_download_while_one_is_starting(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("failed", 0, 1, "a.zip")
            const page = openedHistory(chat, 5)
            const exporter = findByName(chat, "aiExporter", [], true)
            page.requestDownloadAll()
            b.hold = req => req.indexOf(d.held) === 0
            if (d.held === "poll:") {
                tryCompare(chat, "pending", false, 2000)
                chat.pollNow()
                compare(b.waiting("poll:"), 1)
            }
            compare(page.canDownload, true)
            choosePlace(chat, "file:///home/u/a.zip")
            compare(page.canDownload, false)
            page.requestDownload(hexId(2))
            noSaveDialog(chat)
            // Nor by the strip of an older one.
            exporter.retry()
            wait(20)
            noSaveDialog(chat)
            // It may still be waiting behind a poll of the running export.
            tryVerify(() => b.waiting(d.held) === 1, 2000)
            b.hold = req => false
            b.release(d.held)
            tryVerify(() => b.of("export:").length === 1 && !chat.pending && chat.queuedCount === 0, 2000)
            compare(page.canDownload, false, "it runs")
            b.exported = null
            chat.pollNow()
            tryVerify(() => page.canDownload, 2000)
        }

        function test_what_was_remembered_goes_with_the_tab_and_the_account_data() {
            return [{ tag: "kept" }, { tag: "tab-reloaded" }, { tag: "broker-gone" }, { tag: "signed-out-elsewhere" }]
        }

        function test_what_was_remembered_goes_with_the_tab_and_the_account(d) {
            let chat = loadChat(false)
            let b = downloadBroker(chat)
            let page = openedHistory(chat, 5)
            page.requestDownload(hexId(3))
            choosePlace(chat, "file:///srv/rieng/c.md")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)

            if (d.tag === "tab-reloaded") {
                chat = loadChat(false)
                b = downloadBroker(chat)
            } else if (d.tag === "broker-gone") {
                chat.disconnected()
                chat.reconnect()
            } else if (d.tag === "signed-out-elsewhere") {
                b.state = "login"
                chat.pollNow()
                tryCompare(chat, "phase", "login", 2000)
                b.state = "ready"
                chat.pollNow()
            }
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            b.exported = exportOf("failed", 0, 1, "c.md", "/srv/rieng")
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            if (!chat.historyOpen)
                page = openedHistory(chat, 5)
            tryVerify(() => exportStripOf(page).visible, 1000)
            const kept = d.tag === "kept"
            b.sent = []
            mouseClick(findByName(exportStripOf(page), "aiExportStripAction", [], false))
            if (kept) {
                compare(decodeURIComponent(String(saveDialog(chat).selectedFile)), "file:///srv/rieng/Cuộc C.md")
                saveDialog(chat).reject()
                noSaveDialog(chat)
            } else {
                tryVerify(() => b.of("export-close").length === 1, 2000, "nothing is known to try again")
                noSaveDialog(chat)
            }
            tryCompare(chat, "pending", false, 2000)
            page.requestDownloadAll()
            compare(String(saveDialog(chat).currentFolder),
                    kept ? "file:///srv/rieng" : String(StandardPaths.writableLocation(StandardPaths.DownloadLocation)))
        }

        function test_the_save_dialog_needs_no_answer_of_the_bus() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.hold = req => true
            page.requestDownloadAll()
            verify(saveLoader(chat).item !== null && saveLoader(chat).item.visible, "no dialog")
        }

        function test_a_late_try_again_never_replaces_a_newer_choice() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            page.requestDownloadAll()
            choosePlace(chat, "file:///home/u/a.zip")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            b.exported = exportOf("failed", 0, 7, "a.zip")
            chat.pollNow()
            tryVerify(() => exportStripOf(page).visible && exportStripOf(page).failed && !chat.pending, 2000)
            mouseClick(findByName(exportStripOf(page), "aiExportStripAction", [], false))
            saveDialog(chat)
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.requestDownloadMany()
            tryVerify(() => saveLoader(chat).item !== null && saveLoader(chat).item.visible, 1000)
            b.sent = []
            choosePlace(chat, "file:///home/u/b.zip")
            tryVerify(() => b.of("export:").length === 1 && !chat.pending, 2000)
            compare(requestOf(b).IDs, [hexId(2)])
        }

        function test_a_name_without_the_ending_is_asked_again_data() {
            return [
                { tag: "md-dotted", of: "row", url: "file:///home/u/%C4%90%C3%A0%20%231/b%E1%BA%A3n%201.2",
                  folder: "/home/u/Đà #1", path: "/home/u/Đà #1/bản 1.2.md", format: "md", take: true },
                { tag: "zip-all", of: "all", url: "file:///home/u/tat.ca", folder: "/home/u", path: "/home/u/tat.ca.zip",
                  format: "zip", take: true },
                { tag: "zip-selection", of: "chosen", url: "file:///srv/hai.v2", folder: "/srv", path: "/srv/hai.v2.zip",
                  format: "zip", take: true },
                { tag: "md-bare", of: "row", url: "file:///home/u/ghi-chep", folder: "/home/u",
                  path: "/home/u/ghi-chep.md", format: "md", take: true },
                { tag: "zip-bare", of: "all", url: "file:///home/u/tat-ca", folder: "/home/u", path: "/home/u/tat-ca.zip",
                  format: "zip", take: true },
                { tag: "rejected", of: "chosen", url: "file:///srv/hai.v2", folder: "/srv", path: "/srv/hai.v2.zip",
                  format: "zip", take: false }
            ]
        }

        function test_a_name_without_the_ending_is_asked_again(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            if (d.of === "row") {
                page.requestDownload(hexId(2))
            } else if (d.of === "all") {
                page.requestDownloadAll()
            } else {
                page.startSelecting()
                page.toggleSelected(hexId(2))
                page.requestDownloadMany()
            }
            const first = saveDialog(chat)
            b.sent = []
            first.selectedFile = d.url
            first.accepted()
            tryVerify(() => saveLoader(chat).item !== null && saveLoader(chat).item !== first
                      && saveLoader(chat).item.visible, 1000, "the dialog must ask again")
            const again = saveLoader(chat).item
            compare(decodeURIComponent(String(again.selectedFile)), "file://" + d.path)
            compare(decodeURIComponent(String(again.currentFolder)), "file://" + d.folder)
            compare(exportRequests(b).length, 0, "nothing is written before the user takes the name")
            compare(page.selecting, d.of === "chosen")
            if (d.take)
                again.accepted()
            else
                again.reject()
            noSaveDialog(chat)
            if (!d.take) {
                compare(exportRequests(b).length, 0)
                compare(page.selecting, true)
                compare(page.selectedCount, 1)
                return
            }
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            compare(requestOf(b).Path, d.path)
            compare(page.selecting, false)
        }

        function test_download_to_a_place_that_is_not_local_shows_failure() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            page.requestDownload(hexId(2))
            b.sent = []
            choosePlace(chat, "smb://host/share/x.md")
            tryVerify(() => exportStripOf(page).visible && exportStripOf(page).failed, 1000)
            compare(exportRequests(b).length, 0)
            const action = findByName(exportStripOf(page), "aiExportStripAction", [], false)
            compare(action.text, "Thử lại")
            mouseClick(action)
            let dialog = saveDialog(chat)
            verify(decodeURIComponent(String(dialog.selectedFile)).endsWith("/Cuộc B.md"), String(dialog.selectedFile))
            // Not a local file again: the strip stays.
            choosePlace(chat, "ftp://host/x.md")
            tryVerify(() => exportStripOf(page).visible && exportStripOf(page).failed, 1000)
            compare(exportRequests(b).length, 0)
            mouseClick(action)
            choosePlace(chat, "file:///home/u/b.md")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            compare(requestOf(b).IDs[0], hexId(2))
            tryVerify(() => !exportStripOf(page).failed, 1000)
        }

        function test_refused_export_shows_the_failure_strip_data() {
            return [{ tag: "busy", name: "com.macosglass.IslandAI1.Error.ChatBusy" }, { tag: "invalid", name: "com.macosglass.IslandAI1.Error.InvalidAction" },
                    { tag: "history", name: "com.macosglass.IslandAI1.Error.HistoryError" }, { tag: "lost", name: "org.freedesktop.DBus.Error.NoReply" },
                    { tag: "broken-state", name: "" }]
        }

        function test_refused_export_shows_the_failure_strip(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            b.refuse = d.name
            page.requestDownloadAll()
            b.sent = []
            if (d.tag === "broken-state") {
                // Refused here: the queue takes nothing while nobody may ask.
                chat.requestQueue = ["mention:1", "mention:2", "mention:3", "mention:4", "mention:5", "mention:6", "mention:7", "mention:8"]
                chat.pending = true
            }
            choosePlace(chat)
            tryVerify(() => exportStripOf(page).visible && exportStripOf(page).failed, 1000)
            if (d.tag === "broken-state") {
                chat.requestQueue = []
                chat.pending = false
                return
            }
            tryVerify(() => !chat.pending && b.of("poll:").length >= 1, 2000, "the broker is asked what it has")
            compare(chat.note, "")
            compare(chat.brokerConnected, true)
            compare(exportStripOf(page).failed, true)
            compare(exportRequests(b).length, 1)
        }

        function test_export_cancel_retry_close_and_open_folder() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const opened = []
            const exporter = findByName(chat, "aiExporter", [], true)
            exporter.openUrl = url => opened.push(url)
            page.startSelecting()
            page.toggleSelected(hexId(2))
            page.toggleSelected(hexId(3))
            page.requestDownloadMany()
            choosePlace(chat, "file:///home/u/a.zip")
            const strip = exportStripOf(page)
            tryVerify(() => strip.visible && strip.running && !chat.pending, 2000)
            const action = findByName(strip, "aiExportStripAction", [], false)
            compare(action.text, "Hủy")
            b.sent = []
            mouseClick(action)
            tryVerify(() => b.of("export-cancel").length === 1 && page.exportState === null, 2000)
            compare(b.of("export-cancel")[0], "export-cancel")
            compare(strip.visible, false)

            // A failed one is tried again with the same conversations and kind.
            page.requestDownload(hexId(4))
            choosePlace(chat, "file:///home/u/d.md")
            tryVerify(() => exportRequests(b).length === 2 && !chat.pending, 2000)
            const first = exportRequests(b)[1]
            b.exported = exportOf("failed", 0, 1, "d.md")
            tryVerify(() => strip.visible && strip.failed, 2000)
            mouseClick(action)
            const dialog = saveDialog(chat)
            compare(decodeURIComponent(String(dialog.selectedFile)), "file:///home/u/Cuộc D.md")
            compare(dialog.defaultSuffix, "")
            choosePlace(chat, "file:///home/u/d.md")
            tryVerify(() => exportRequests(b).length === 3 && !chat.pending, 2000)
            compare(exportRequests(b)[2], first)

            // Done: open the folder, and the broker forgets it.
            b.exported = exportOf("done", 1, 1, "d.md", "/home/u/Đà Lạt #1 100%?")
            tryVerify(() => strip.visible && strip.done, 2000)
            compare(action.text, "Mở thư mục")
            b.sent = []
            mouseClick(action)
            compare(opened.length, 1)
            compare(String(opened[0]), "file:///home/u/%C4%90%C3%A0%20L%E1%BA%A1t%20%231%20100%25%3F")
            compare(decodeURIComponent(String(Qt.url(opened[0]))), "file:///home/u/Đà Lạt #1 100%?")
            tryVerify(() => b.of("export-close").length === 1 && page.exportState === null, 2000)
            compare(b.of("export-close")[0], "export-close")
        }

        function test_export_close_is_sent_after_the_page_is_hidden() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("done", 1, 1, "a.zip")
            const page = openedHistory(chat, 5)
            tryVerify(() => exportStripOf(page).visible, 1000)
            b.sent = []
            host.visible = false
            tryCompare(chat, "isShown", false, 1000)
            tryVerify(() => b.of("export-close").length === 1, 2000)
            host.visible = true
        }

        function test_export_state_follows_the_replies() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const exporter = findByName(chat, "aiExporter", [], true)
            const poll = () => {
                tryCompare(chat, "pending", false, 2000)
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
            }
            const zip = exportOf("running", 1, 4, "a.zip")
            b.exported = zip
            poll()
            compare(page.exportState.Done, 1)
            // A page that is cut may leave it out.
            b.exported = null
            b.more = true
            const plain = b.override
            poll()
            verify(page.exportState !== null, "a page with More says nothing")
            b.more = false
            tryVerify(() => page.exportState === null, 2000, "a whole page without it: gone")

            b.exported = zip
            poll()
            verify(page.exportState !== null)
            b.exported = null
            page.refresh()
            tryVerify(() => page.exportState === null, 1000, "a list without it: gone")

            // A list asked before an export reply says nothing about it.
            b.hold = req => req.indexOf("history:") === 0
            page.refresh()
            tryVerify(() => b.waiting("history:") === 1, 1000)
            page.requestDownloadAll()
            choosePlace(chat, "file:///home/u/b.zip")
            tryVerify(() => page.exportState !== null && !chat.pending, 2000)
            const running = b.exported
            b.exported = null
            b.release("history:")
            b.hold = req => false
            b.exported = running
            compare(page.exportState.Name, "b.zip")

            // The reply of an export request is always whole.
            b.sent = []
            b.override = req => req === "export-cancel" ? { value: viewReply("ready", b.view, b.chat, { Rev: b.rev }) } : plain(req)
            b.hold = req => req.indexOf("poll:") === 0
            exporter.cancel()
            tryVerify(() => page.exportState === null, 2000)
            b.hold = req => false
            b.override = plain
        }

        function test_export_shape_is_checked_data() {
            return [
                { tag: "state", value: { State: "paused", Done: 0, Total: 1, Name: "a", Folder: "/" } },
                { tag: "count", value: { State: "running", Done: -1, Total: 1, Name: "a", Folder: "/" } },
                { tag: "name", value: { State: "running", Done: 0, Total: 1, Name: 5, Folder: "/" } },
                { tag: "array", value: [] }
            ]
        }

        function test_export_shape_is_checked(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = d.value
            chat.pollNow()
            tryCompare(chat, "note", chat.protocolErrorNote, 2000)
        }

        function test_export_is_polled_while_it_runs_data() {
            return [{ tag: "ready", state: "ready", page: true }, { tag: "ready-page-closed", state: "ready", page: false },
                    { tag: "failed", state: "failed", page: true }, { tag: "failed-page-closed", state: "failed", page: false },
                    { tag: "limit", state: "limit", page: false }, { tag: "interrupted", state: "interrupted", page: false },
                    { tag: "connecting", state: "connecting", page: true }]
        }

        function test_export_is_polled_while_it_runs(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.state = d.state
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            const page = openedHistory(chat, 5)
            page.requestDownloadAll()
            b.sent = []
            choosePlace(chat, "file:///home/u/a.zip")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            if (!d.page) {
                chat.closeHistory(true)
                tryCompare(chat, "historyOpen", false, 1000)
            }
            const timer = pollTimerOf(chat)
            // From the reply on: every 250 ms.
            tryVerify(() => b.of("poll:").length >= 3, 3000, "polls: " + b.of("poll:").length)
            tryVerify(() => !chat.pending && timer.running, 2000)
            compare(timer.interval, 250)
            const rows = b.of("history:").length
            const seen = b.of("poll:").length
            b.exported = exportOf("done", 7, 7, "a.zip")
            tryVerify(() => b.of("poll:").length > seen && !chat.pending, 2000)
            const after = b.of("poll:").length
            if (d.state !== "connecting") {
                tryVerify(() => !timer.running, 1000, "no poll is left behind")
                compare(b.of("poll:").length, after)
            } else {
                tryCompare(timer, "interval", 900, 1000)
            }
            compare(b.of("history:").length, rows, "the list is not read for the export")
        }

        function test_export_adds_no_faster_poll_to_a_running_answer() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.state = "streaming"
            b.exported = exportOf("running", 0, 2, "a.zip")
            chat.pollNow()
            tryCompare(chat, "phase", "streaming", 2000)
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && timer.running, 2000)
            compare(timer.interval, 40)
        }

        function test_export_polling_stops_when_hidden_and_one_poll_on_return() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("running", 1, 4, "a.zip")
            chat.pollNow()
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && timer.running && timer.interval === 250, 2000)
            host.visible = false
            tryCompare(chat, "isShown", false, 1000)
            compare(timer.running, false)
            tryCompare(chat, "pending", false, 1000)
            b.sent = []
            b.exported = exportOf("done", 4, 4, "a.zip")
            host.visible = true
            tryVerify(() => b.of("poll:").length === 1 && !chat.pending, 2000)
            compare(timer.running, false)
            compare(b.of("poll:").length, 1)
            const page = openedHistory(chat, 5)
            compare(page.exportState.State, "done")
        }

        function test_export_strip_returns_after_island_is_reopened_data() {
            return [{ tag: "running", state: "running" }, { tag: "failed", state: "failed" }]
        }

        function test_export_strip_returns_after_island_is_reopened(d) {
            let chat = loadChat(false)
            let b = downloadBroker(chat)
            let page = openedHistory(chat, 5)
            page.requestDownload(hexId(3))
            choosePlace(chat, "file:///home/u/c.md")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)

            chat = loadChat(false)
            b = downloadBroker(chat)
            b.exported = exportOf(d.state, 0, 1, d.state === "running" ? "x.zip" : "c.md")
            chat.pollNow()
            const timer = pollTimerOf(chat)
            if (d.state === "running") {
                tryVerify(() => !chat.pending && timer.running && timer.interval === 250, 2000)
            } else {
                tryCompare(chat, "pending", false, 2000)
            }
            page = openedHistory(chat, 5)
            tryVerify(() => exportStripOf(page).visible, 1000)
            compare(page.exportState.State, d.state)
            if (d.state === "failed") {
                // What it was of went with the former tab.
                b.sent = []
                mouseClick(findByName(exportStripOf(page), "aiExportStripAction", [], false))
                tryVerify(() => b.of("export-close").length === 1 && page.exportState === null, 2000)
                noSaveDialog(chat)
            }
        }

        function test_a_saved_strip_tells_the_broker_to_forget_it_once() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            exportStripOf(page).savedDurationMs = 300
            b.exported = exportOf("done", 1, 1, "d.md")
            b.sent = []
            chat.pollNow()
            tryVerify(() => exportStripOf(page).visible, 1000)
            tryVerify(() => b.of("export-close").length === 1 && page.exportState === null && !chat.pending, 3000)
            chat.pollNow()
            wait(500)
            compare(b.of("export-close").length, 1)
            compare(exportStripOf(page).visible, false)
        }

        // The number comes with the poll; the words go by the kind of the newest export.
        function test_the_damaged_of_an_export_reach_the_strip() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const strip = exportStripOf(page)
            const said = []
            strip.announce = text => said.push(text)
            const done = (name, count) => {
                const state = exportOf("done", 1, 1, name)
                state.Damaged = count
                b.exported = state
                chat.pollNow()
                tryVerify(() => page.exportState !== null && page.exportState.Name === name && !chat.pending, 2000)
            }
            done("d.md", 1)
            done("a.zip", 1)
            tryVerify(() => strip.visible, 1000)
            compare(said, ["Đã lưu d.md. Không gồm tệp đính kèm. Cuộc này bị hỏng một phần, có thể thiếu tin nhắn.",
                           "Đã lưu a.zip. Không gồm tệp đính kèm. 1 cuộc bị hỏng một phần, có thể thiếu tin nhắn."])
            compare(findByName(strip, "aiExportStripDamaged", [], false).text,
                    "1 cuộc bị hỏng một phần, có thể thiếu tin nhắn.")
        }

        function test_what_an_export_left_out_reaches_the_strip() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const strip = exportStripOf(page)
            strip.savedDurationMs = 200
            const said = []
            strip.announce = text => said.push(text)
            const done = (name, left, leftName, damaged) => {
                const state = exportOf("done", 3, 3, name)
                state.Left = left
                state.LeftName = leftName
                state.Damaged = damaged
                b.exported = state
                chat.pollNow()
                tryVerify(() => page.exportState !== null && page.exportState.Name === name && !chat.pending, 2000)
            }
            done("a.zip", 1, "Cuộc rất dài", 0)
            tryVerify(() => strip.visible, 1000)
            const harm = () => findByName(strip, "aiExportStripDamaged", [], false).text
            compare(harm(), "Chưa tải được “Cuộc rất dài” vì quá lớn.")
            done("b.zip", 3, "Một\ncuộc", 1)
            compare(harm(), "1 cuộc bị hỏng một phần, có thể thiếu tin nhắn. Chưa tải được “Một cuộc” và 2 cuộc khác vì quá lớn.")
            compare(said[1], "Đã lưu b.zip. Không gồm tệp đính kèm. " + harm())
            // It waits to be read, unlike a plain success.
            wait(500)
            compare(strip.visible, true)
        }

        // A list reply alone must start the polling.
        function test_export_seen_in_a_list_is_polled() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("running", 1, 4, "a.zip")
            const page = openedHistory(chat, 5)
            const timer = pollTimerOf(chat)
            tryVerify(() => page.exportState !== null && timer.running && timer.interval === 250, 1000)
        }

        function test_sign_out_and_a_lost_broker_clear_the_export_data() {
            return [{ tag: "sign-out", how: "logout" }, { tag: "signed-out-elsewhere", how: "login" },
                    { tag: "broker-gone", how: "gone" }, { tag: "broker-restarted", how: "reconnect" },
                    { tag: "broken-reply", how: "broken" }]
        }

        function test_sign_out_and_a_lost_broker_clear_the_export(d) {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            page.requestDownload(hexId(3))
            choosePlace(chat, "file:///home/u/c.md")
            tryVerify(() => exportRequests(b).length === 1 && !chat.pending, 2000)
            b.exported = null
            chat.pollNow()
            tryVerify(() => page.exportState === null && !chat.pending, 2000)
            page.requestDownload(hexId(2))
            saveDialog(chat)
            b.exported = exportOf("running", 0, 1, "a.zip")
            chat.pollNow()
            tryVerify(() => !chat.pending && page.exportState !== null, 2000)
            const exporter = findByName(chat, "aiExporter", [], true)
            b.sent = []
            if (d.how === "logout") {
                chat.enqueue("logout")
            } else if (d.how === "login") {
                b.exported = null
                b.state = "login"
                chat.pollNow()
            } else if (d.how === "gone") {
                chat.disconnected()
            } else if (d.how === "reconnect") {
                b.exported = null
                b.hold = req => req.indexOf("poll:") === 0
                chat.reconnect()
            } else {
                const plain = b.override
                b.override = req => req.indexOf("poll:") === 0 ? { value: "{" } : plain(req)
                chat.pollNow()
            }
            tryVerify(() => exporter.shown === null, 2000)
            noSaveDialog(chat)
            compare(exporter.running, false)
            if (d.how === "logout" || d.how === "login" || d.how === "gone") {
                tryCompare(chat, "pending", false, 2000)
                verify(!pollTimerOf(chat).running || pollTimerOf(chat).interval !== 250)
                // Nothing is left of what the account asked for.
                exporter.retry()
                noSaveDialog(chat)
            }
            b.hold = req => false
        }

        function test_export_requests_keep_their_place_in_the_queue() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            const page = openedHistory(chat, 5)
            const exporter = findByName(chat, "aiExporter", [], true)

            // Behind a poll that finds the worker failed: still sent.
            b.hold = req => req.indexOf("poll:") === 0
            chat.pollNow()
            page.requestDownloadAll()
            b.sent = []
            choosePlace(chat, "file:///home/u/a.zip")
            compare(chat.queuedCount, 1)
            b.state = "failed"
            b.release("poll:")
            tryVerify(() => exportRequests(b).length === 1, 2000, "a failed worker drops the download")
            b.hold = req => false
            tryVerify(() => !chat.pending, 2000)

            // Stop does not wait behind it.
            b.exported = null
            b.state = "streaming"
            chat.pollNow()
            tryVerify(() => chat.phase === "streaming" && page.exportState === null, 2000)
            page.requestDownloadAll()
            b.hold = req => req.indexOf("export:") === 0
            choosePlace(chat, "file:///home/u/b.zip")
            tryVerify(() => b.waiting("export:") === 1, 2000)
            b.sent = []
            chat.requestStop()
            compare(b.sent.indexOf(chat.stopCommand), 0, "Stop waits behind the export")
            b.hold = req => false
            b.release("export:")
            tryVerify(() => !chat.pending && chat.queuedCount === 0, 2000)

            // The end of an export is never dropped, and asked once.
            b.exported = exportOf("done", 1, 1, "a.zip")
            chat.pollNow()
            tryVerify(() => !chat.pending && exporter.broker !== null && exporter.broker.State === "done", 2000)
            chat.pending = true
            chat.requestQueue = [1, 2, 3, 4, 5, 6, 7, 8].map(n => "mention:" + n)
            exporter.close()
            exporter.close()
            compare(chat.requestQueue.filter(r => r === "export-close").length, 1)
            chat.requestQueue = []
            chat.pending = false
        }

        // A reply that ends the export must not take away a poll that is due sooner.
        function test_export_end_in_a_list_keeps_an_earlier_poll() {
            const chat = loadChat(false)
            const b = downloadBroker(chat)
            b.exported = exportOf("running", 0, 2, "a.zip")
            const page = openedHistory(chat, 5)
            const timer = pollTimerOf(chat)
            tryVerify(() => !chat.pending && timer.running, 2000)
            timer.stop()
            chat.schedulePoll(true)
            compare(timer.interval, 40)
            const exporter = findByName(chat, "aiExporter", [], true)
            exporter.apply(null)
            compare(timer.running, true)
            exporter.apply(exportOf("running", 0, 2, "a.zip"))
            timer.stop()
            chat.schedulePoll()
            compare(timer.interval, 250)
            exporter.apply(null)
            compare(timer.running, false, "no poll is left for an export that is gone")
        }

        // ---- A broker that starts the CLI when it is needed ----

        function lazyFieldsWith(extra) {
            const fields = { Lazy: true, Unlimited: true, Used: 0 }
            return Object.assign(fields, extra || {})
        }

        function answered() {
            return question([{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Câu trả lời",
                               Message: 2, Status: "done" }])
        }

        function lazyChat(state, blocks, extra) {
            scene.pollReply = null
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, state || "idle", 1, "chat-a", blocks || answered(), lazyFieldsWith(extra))
            scene.sentRequests = []
            return chat
        }

        function test_an_idle_broker_looks_ready() {
            const chat = lazyChat()
            compare(chat.phase, "ready")
            compare(chat.statusEntry.text, "Sẵn sàng", "messages are not counted")
            const composer = findComposer(chat, [])
            composer.text = "xin chào"
            verify(chat.maySend())
            compare(findByName(chat, "aiStatusStrip", [], false), null)
        }

        function test_typing_asks_for_the_cli_once_in_a_while() {
            const chat = lazyChat()
            const composer = findComposer(chat, [])
            const warms = () => scene.sentRequests.filter(r => r === "warm").length
            composer.text = "   "
            compare(warms(), 0, "nothing is written yet")
            composer.text = "x"
            compare(warms(), 1)
            composer.text = "xin"
            compare(warms(), 1, "not on every key")
            chat.warmedAt -= 5000
            composer.text = "xin chào"
            compare(warms(), 2)
            verify(!chat.pending, "Send does not wait for it")
        }

        function test_a_broker_with_one_worker_is_not_asked_to_start_it() {
            scene.pollReply = null
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", answered())
            scene.sentRequests = []
            findComposer(chat, []).text = "xin chào"
            wait(20)
            verify(scene.sentRequests.indexOf("warm") === -1)
            compare(chat.statusEntry.text, "1/5  ·  Sẵn sàng")
        }

        function test_a_cli_on_its_way_is_watched() {
            const chat = lazyChat()
            scene.queuedReplies = [{ value: viewReply("idle", 1, "chat-a", lazyFieldsWith({ Starting: true })) }]
            findComposer(chat, []).text = "x"
            const timer = findByName(chat, "aiPollTimer", [], true)
            tryVerify(() => timer.running, 1000)
            compare(timer.interval, 900)
        }

        function test_a_stopped_broker_offers_to_try_again() {
            const chat = lazyChat()
            const composer = findComposer(chat, [])
            composer.text = "giữ lại"
            showPage(chat, "stopped", 1, "chat-a", answered(), lazyFieldsWith())
            const strip = findByName(chat, "aiStatusStrip", [], false)
            compare(strip.text, "Gemini đã dừng nhiều lần liên tiếp.")
            compare(composer.text, "giữ lại")
            verify(!chat.maySend())
            scene.sentRequests = []
            const actions = visibleActions(chat)
            compare(actions.map(b => b.text), ["Thử lại"])
            actions[0].clicked()
            tryVerify(() => scene.sentRequests.indexOf("retry") !== -1, 1000)
        }

        function test_a_message_that_no_cli_took_stays() {
            const chat = lazyChat()
            const composer = findComposer(chat, [])
            composer.text = "giữ lại"
            let token = ""
            const refused = req => ({ value: viewReply("idle", 1, "chat-a",
                lazyFieldsWith({ Turn: { Token: token, State: "refused", Reason: "start" } })) })
            scene.queuedReplies = [{ fn: req => {
                token = req === "warm" ? token : JSON.parse(req.slice(5)).Token
                return refused(req)
            } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            compare(findByName(chat, "aiStatusStrip", [], false).text,
                    "Chưa mở được Gemini. Tin nhắn chưa được gửi và vẫn còn ở dưới.")
            compare(composer.text, "giữ lại")
            compare(chat.phase, "ready")
        }

        function test_the_model_chip_asks_an_idle_broker_for_the_list() {
            const chat = lazyChat("idle", answered(), { Models: undefined, Efforts: undefined })
            const chip = findByName(chat, "aiModelChip", [], false)
            verify(chip.enabled)
            chip.clicked()
            tryVerify(() => scene.sentRequests.indexOf("models") !== -1, 1000)
        }

        function test_helper_gone_keeps_page() {
            const chat = lazyChat()
            const composer = findComposer(chat, [])
            composer.text = "đang viết dở"
            const panel = findAgentPanel(chat, [])
            const rows = panel.committedCount
            scene.sentRequests = []
            chat.serviceChanged(false)
            waitForPolish(popupLayout)
            wait(60)
            compare(panel.committedCount, rows)
            compare(chat.phase, "ready")
            compare(composer.text, "đang viết dở")
            compare(chat.viewedChat, "chat-a")
            // Nothing asks by itself: a call would start the helper.
            chat.pollNow()
            chat.schedulePoll(true)
            wait(60)
            compare(scene.sentRequests, [])
            compare(findByName(chat, "aiPollTimer", [], true).running, false)
        }

        // The new helper starts with an empty new conversation.
        function helperThatComesBack(seen, blocks) {
            const page = blocks || answered()
            let opened = false
            return { fn: req => {
                seen.push(req)
                const chatId = opened ? "chat-a" : ""
                if (req === "chat-open:chat-a") {
                    opened = true
                    return { value: viewReply("idle", 2, "chat-a", lazyFieldsWith()) }
                }
                if (req.indexOf("poll:") === 0)
                    return { value: pollViewReply("idle", opened ? 2 : 1, opened ? "chat-a" : "",
                        (opened ? page.length : 0) + ":0", opened ? page : [], lazyFieldsWith()) }
                return { value: viewReply("connecting", opened ? 2 : 1, opened ? "chat-a" : "", lazyFieldsWith()) }
            } }
        }

        function test_reopens_same_conversation() {
            const chat = lazyChat()
            const panel = findAgentPanel(chat, [])
            const rows = panel.committedCount
            findComposer(chat, []).text = "tiếp"
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply, scene.pollReply, scene.pollReply]
            chat.submit()
            tryVerify(() => seen.some(r => r.indexOf("turn:") === 0), 2000)
            // The service appears while the calls are on their way.
            chat.serviceChanged(true)
            compare(seen.filter(r => r !== "warm")[0], "chat-open:chat-a", "the conversation first")
            compare(seen.filter(r => r === "chat-open:chat-a").length, 1)
            const turn = seen.find(r => r.indexOf("turn:") === 0)
            compare(JSON.parse(turn.slice(5)).Chat, "chat-a")
            tryCompare(panel, "committedCount", rows, 2000)
            compare(chat.viewedChat, "chat-a")
        }

        function test_a_helper_that_comes_back_by_itself_gets_the_conversation_back() {
            const chat = lazyChat()
            const panel = findAgentPanel(chat, [])
            const rows = panel.committedCount
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply]
            chat.serviceChanged(true)
            tryVerify(() => seen.length >= 2, 2000)
            compare(seen[0], "chat-open:chat-a")
            tryCompare(panel, "committedCount", rows, 2000)
        }

        // The broker goes before it has answered the call that carries a message.
        function test_a_message_on_its_way_when_the_helper_goes_is_not_sent_again() {
            const chat = lazyChat()
            const composer = findComposer(chat, [])
            composer.text = "đang gửi"
            scene.holdReplies = true
            chat.submit()
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("turn:") === 0), 2000)
            chat.serviceChanged(false)
            compare(composer.text, "đang gửi", "still there to send")
            scene.holdReplies = false
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply]
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.sendLocked, 2000)
            wait(60)
            compare(seen.filter(r => r.indexOf("turn:") === 0).length, 0, "the tab sends nothing by itself")
            compare(composer.text, "đang gửi")
            verify(chat.maySend())
        }

        // The helper goes while a message is on its way: the one that had it may
        // have stored it.
        function crashedWhileSending(text) {
            const chat = lazyChat()
            findComposer(chat, []).text = text
            scene.holdReplies = true
            chat.submit()
            tryVerify(() => turnCalls() === 1, 2000)
            chat.serviceChanged(false)
            scene.holdReplies = false
            return chat
        }

        function turnCalls() {
            return scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length
        }

        function storedAs(text) {
            return answered().concat([{ ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: text, Message: 3 }])
        }

        // A press on Send then only asks for the page, which decides.
        function pressAfterCrash(chat, page) {
            const seen = []
            scene.pollReply = helperThatComesBack(seen, page)
            scene.queuedReplies = [scene.pollReply]
            verify(findByName(chat, "aiSend", [], false).enabled, "Send can be pressed")
            chat.submit()
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 2000)
            wait(60)
            compare(seen.filter(r => r !== "warm")[0], "chat-open:chat-a")
        }

        function test_a_message_the_helper_had_stored_is_not_sent_twice() {
            const chat = crashedWhileSending("đang gửi")
            pressAfterCrash(chat, storedAs("đang gửi"))
            compare(turnCalls(), 1, "the one the old helper had")
            compare(findAgentPanel(chat, []).committedCount, 3, "it stands in the page")
            compare(findComposer(chat, []).text, "", "and the draft is cleared")
        }

        function test_a_message_the_helper_had_not_stored_can_be_sent() {
            const chat = crashedWhileSending("đang gửi")
            pressAfterCrash(chat, answered())
            compare(turnCalls(), 1, "the press sent nothing")
            compare(findComposer(chat, []).text, "đang gửi")
            verify(chat.maySend())
            chat.submit()
            tryVerify(() => turnCalls() === 2 && !chat.pending, 2000)
            wait(60)
            compare(turnCalls(), 2, "one for the helper that had lost it, one for the new one")
        }

        // The same words said earlier are not the lost message, and its files are
        // named under it.
        function test_a_lost_message_is_known_by_its_place_in_the_page() {
            const chat = crashedWhileSending("Câu hỏi còn đọc được")
            pressAfterCrash(chat, answered())
            compare(findComposer(chat, []).text, "Câu hỏi còn đọc được")
            const other = crashedWhileSending("xem tệp")
            pressAfterCrash(other, storedAs("xem tệp\n📎 a.txt"))
            compare(findComposer(other, []).text, "")
        }

        // A service that cannot start says nothing of a message an earlier one had.
        function test_a_lost_message_waits_for_a_page_that_can_be_read() {
            const chat = crashedWhileSending("đang gửi")
            scene.queuedReplies = [cannotStart]
            chat.submit()
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length > 0, 2000)
            compare(chat.dockNoticeLines[0], "Island AI đang tắt.")
            compare(findComposer(chat, []).text, "đang gửi")
            pressAfterCrash(chat, storedAs("đang gửi"))
            compare(turnCalls(), 1)
            compare(findComposer(chat, []).text, "")
        }

        function test_a_lost_message_does_not_lock_another_conversation() {
            const chat = crashedWhileSending("đang gửi")
            const fields = lazyFieldsWith()
            scene.pollReply = { fn: req => ({ value: pollViewReply("idle", 3, "", "0:0", [], fields) }) }
            scene.queuedReplies = [{ value: viewReply("idle", 2, "chat-a", fields) },
                                   { value: viewReply("idle", 3, "", fields) }]
            verify(chat.enqueue("chat-new"))
            tryVerify(() => chat.viewedChat === "" && chat.hasHydrated && !chat.pending, 2000)
            findComposer(chat, []).text = "chuyện khác"
            verify(chat.maySend())
            chat.submit()
            tryVerify(() => turnCalls() === 2, 2000)
        }

        // A conversation that already has the words which are then lost.
        function saidBefore(words) {
            return [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: words, Message: 1 },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đây", Message: 2,
                      Status: "done" }]
        }

        // The reply to a turn that is never delivered: the helper goes first.
        function dieOnTurn(chatId, view) {
            return { fn: req => {
                scene.holdReplies = true
                return { value: viewReply("connecting", view, chatId, lazyFieldsWith()) }
            } }
        }

        function test_a_press_that_revives_the_helper_does_not_count_earlier_words() {
            const chat = lazyChat("idle", saidBefore("tiếp"))
            chat.warmedAt = Date.now() // typing asks for nothing here
            findComposer(chat, []).text = "tiếp"
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen, saidBefore("tiếp"))
            scene.queuedReplies = [scene.pollReply, dieOnTurn("chat-a", 2)]
            chat.submit()
            tryVerify(() => turnCalls() === 1, 2000)
            chat.serviceChanged(false)
            scene.holdReplies = false
            pressAfterCrash(chat, saidBefore("tiếp"))
            compare(findComposer(chat, []).text, "tiếp", "the message was never stored")
            compare(turnCalls(), 1)
        }

        function test_a_send_before_the_first_page_does_not_count_earlier_words() {
            const chat = lazyChat()
            const fields = lazyFieldsWith()
            const page = pollViewReply("idle", 2, "chat-b", "2:0", saidBefore("tiếp"), fields)
            scene.pollReply = { value: page }
            scene.queuedReplies = [{ value: viewReply("idle", 2, "chat-b", fields) },
                                   dieOnTurn("chat-b", 2)]
            const timer = findByName(chat, "aiPollTimer", [], true)
            verify(chat.enqueue("chat-open:chat-b"))
            // Before the page of that conversation is asked for.
            tryVerify(() => chat.viewedChat === "chat-b" && !chat.pending, 2000)
            timer.stop()
            compare(findAgentPanel(chat, []).committedCount, 0)
            chat.warmedAt = Date.now()
            findComposer(chat, []).text = "tiếp"
            chat.submit()
            tryVerify(() => turnCalls() === 1, 2000)
            chat.serviceChanged(false)
            scene.holdReplies = false
            scene.queuedReplies = [{ value: viewReply("idle", 2, "chat-b", fields) }]
            chat.submit()
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 2000)
            compare(findComposer(chat, []).text, "tiếp", "the message was never stored")
            compare(turnCalls(), 1)
        }

        // The page of the tab went "offline" before it saw the helper go.
        function test_a_message_lost_while_the_page_was_offline_is_not_sent_twice() {
            const chat = lazyChat()
            findComposer(chat, []).text = "đang gửi"
            chat.serviceOwned = true
            scene.queuedReplies = [{ isError: true, value: "",
                                     error: { name: "org.freedesktop.DBus.Error.NoReply" } }]
            chat.submit()
            tryVerify(() => turnCalls() === 1 && !chat.pending, 2000)
            compare(chat.phase, "offline")
            scene.pollReply = { value: pollViewReply("idle", 1, "chat-a", "3:0", storedAs("đang gửi"),
                                                     lazyFieldsWith()) }
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 2000)
            compare(findComposer(chat, []).text, "")
            compare(turnCalls(), 1)
        }

        // The helper lives and still holds the message: nothing is decided yet.
        function test_a_slow_helper_that_still_has_the_message_keeps_it() {
            const chat = lazyChat()
            findComposer(chat, []).text = "đang gửi"
            chat.serviceOwned = true
            scene.queuedReplies = [{ isError: true, value: "",
                                     error: { name: "org.freedesktop.DBus.Error.NoReply" } }]
            chat.submit()
            tryVerify(() => turnCalls() === 1 && !chat.pending, 2000)
            const turn = JSON.parse(scene.sentRequests.find(r => r.indexOf("turn:") === 0).slice(5))
            const holds = lazyFieldsWith({ Turn: { Token: turn.Token, State: "opening" } })
            scene.pollReply = { value: pollViewReply("connecting", 1, "chat-a", "2:0", answered(), holds) }
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated, 2000)
            wait(60)
            verify(chat.turnUnsettled, "the helper still has it")
            verify(!chat.maySend())
            compare(findComposer(chat, []).text, "đang gửi")
        }

        // The tab is loaded anew, and the helper that had the message is gone too.
        function test_a_message_lost_with_a_tab_loaded_anew_is_not_sent_twice() {
            const first = lazyChat()
            findComposer(first, []).text = "đang gửi"
            scene.holdReplies = true
            first.submit()
            tryVerify(() => turnCalls() === 1, 2000)
            scene.holdReplies = false
            scene.sentRequests = []
            scene.pollReply = { value: pollViewReply("idle", 1, "chat-a", "3:0", storedAs("đang gửi"),
                                                     lazyFieldsWith()) }
            const chat = loadChat(true)
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 2000)
            compare(findComposer(chat, []).text, "")
            compare(turnCalls(), 0)
        }

        // The tab is loaded anew while the helper lives on without the message.
        function test_a_tab_loaded_anew_gives_back_a_message_no_helper_took() {
            const first = lazyChat()
            findComposer(first, []).text = "chưa đến"
            scene.holdReplies = true
            first.submit()
            tryVerify(() => turnCalls() === 1, 2000)
            scene.holdReplies = false
            scene.pollReply = { value: pollViewReply("idle", 1, "chat-a", "2:0", answered(), lazyFieldsWith()) }
            const chat = loadChat(true)
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled, 2000)
            compare(findComposer(chat, []).text, "chưa đến")
            verify(chat.maySend())
        }

        // A helper with these pages, by conversation. One that "takes" keeps a
        // turn waiting and names it in every reply; a new one knows nothing of it.
        function helperOf(pages, chatId, takes) {
            let view = 1
            let token = ""
            return { fn: req => {
                if (takes && req.indexOf("turn:") === 0)
                    token = JSON.parse(req.slice(5)).Token
                if (req.indexOf("chat-open:") === 0 || req === "chat-new") {
                    chatId = req === "chat-new" ? "" : req.slice(10)
                    ++view
                }
                const fields = lazyFieldsWith(token ? { Turn: { Token: token, State: "opening" } } : {})
                const state = token ? "connecting" : "idle"
                const page = pages[chatId] || []
                return { value: req.indexOf("poll:") === 0
                    ? pollViewReply(state, view, chatId, page.length + ":0", page, fields)
                    : viewReply(state, view, chatId, fields) }
            } }
        }

        function serve(helper) {
            scene.pollReply = helper
            scene.queuedReplies = Array(8).fill(helper)
        }

        function goTo(chat, chatId) {
            verify(chat.enqueue(chatId ? "chat-open:" + chatId : "chat-new"))
            tryVerify(() => chat.viewedChat === chatId && chat.hasHydrated && !chat.pending, 3000)
            wait(60)
        }

        // "words" wait in the conversation "from" while chat-b is read, the helper
        // goes, and the next one has these pages.
        function lostBehindAnotherPage(from, words, pages) {
            const first = helperOf({ "": [], "chat-a": answered(), "chat-b": pages["chat-b"] }, from, true)
            scene.pollReply = null
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "idle", 1, from, from ? answered() : [], lazyFieldsWith())
            serve(first)
            chat.warmedAt = Date.now()
            findComposer(chat, []).text = words
            chat.submit()
            tryVerify(() => chat.turnState === "opening", 3000)
            goTo(chat, "chat-b")
            chat.serviceChanged(false)
            serve(helperOf(pages, "", false))
            chat.serviceChanged(true)
            tryVerify(() => chat.viewedChat === "chat-b" && chat.hasHydrated && !chat.pending, 3000)
            wait(60)
            return chat
        }

        function test_another_page_does_not_decide_a_lost_first_message() {
            const chat = lostBehindAnotherPage("", "xin chào", { "chat-b": saidBefore("xin chào") })
            goTo(chat, "")
            compare(findComposer(chat, []).text, "xin chào", "the message was never stored")
        }

        function test_another_page_does_not_decide_a_lost_message() {
            const other = [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "tiếp", Message: 3 }]
            const chat = lostBehindAnotherPage("chat-a", "tiếp", { "chat-a": answered(), "chat-b": other })
            goTo(chat, "chat-a")
            compare(findComposer(chat, []).text, "tiếp", "the message was never stored")
        }

        function test_another_page_does_not_keep_a_stored_message_as_a_draft() {
            const chat = lostBehindAnotherPage("chat-a", "tiếp",
                                               { "chat-a": storedAs("tiếp"), "chat-b": saidBefore("khác") })
            goTo(chat, "chat-a")
            compare(findComposer(chat, []).text, "", "it stands in the page")
        }

        function test_reopening_keeps_the_place_read() {
            const chat = lazyChat("idle", longTalk())
            const list = findByName(chat, "transcript", [], false)
            list.contentY -= 150
            waitForPolish(popupLayout)
            wait(60)
            const panel = findAgentPanel(chat, [])
            verify(!panel.atTail, "the reader is up in the page")
            const row = list.indexAt(1, list.contentY + 1)
            const offset = () => list.itemAtIndex(row).mapToItem(list, 0, 0).y
            const before = offset()
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen, longTalk())
            scene.queuedReplies = [scene.pollReply]
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.pending && panel.committedCount === longTalk().length, 2000)
            waitForPolish(popupLayout)
            wait(100)
            fuzzyCompare(offset(), before, 1)
            verify(!panel.atTail)
        }

        function test_typing_after_the_helper_went_brings_the_conversation_back() {
            const chat = lazyChat()
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply]
            findComposer(chat, []).text = "x"
            tryVerify(() => seen.length >= 2, 2000)
            compare(seen[0], "chat-open:chat-a")
            tryCompare(findComposer(chat, []), "text", "x")
        }

        function test_opening_the_tab_again_brings_the_conversation_back() {
            const chat = lazyChat()
            chat.serviceChanged(false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply]
            chat.visible = false
            wait(20)
            compare(seen, [])
            chat.visible = true
            tryVerify(() => seen.length >= 2, 2000)
            compare(seen[0], "chat-open:chat-a")
        }

        // Opening the history asks the service for its list, which starts it again.
        function test_the_history_stays_open_while_the_conversation_comes_back() {
            const chat = lazyChat()
            chat.serviceChanged(false)
            chat.openHistory()
            verify(chat.historyOpen)
            const seen = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply]
            chat.serviceChanged(true)
            tryVerify(() => seen.indexOf("chat-open:chat-a") !== -1 && !chat.pending, 2000)
            wait(40)
            verify(chat.historyOpen, "the page the user opened is still there")
        }

        function test_files_that_went_with_the_helper_are_said_to_be_lost() {
            const chat = lazyChat("idle", answered(), { Items: [{ ID: "i1", Kind: "text", Name: "a.txt", Bytes: 3, Warn: "", Thumb: "" }] })
            tryCompare(chat, "stagedCount", 1)
            chat.serviceChanged(false)
            compare(chat.stagedCount, 0)
            compare(chat.dockNoticeLines[0], "Dịch vụ đã tắt nên tệp đính kèm đã mất. Hãy đính kèm lại.")
        }

        readonly property var cannotStart: ({ isError: true, value: "",
                                              error: { name: "org.freedesktop.systemd1.UnitMasked" } })

        // What a stopping helper says last: the answer is cut, the conversation open.
        function test_after_a_helper_stopped_during_an_answer_typing_brings_it_back() {
            const cut = question([{ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Câu trả lời dở",
                                    Message: 2, Status: "interrupted" }])
            const chat = lazyChat("idle", cut)
            chat.serviceChanged(false)
            const composer = findComposer(chat, [])
            compare(composer.readOnly, false)
            const seen = []
            scene.pollReply = helperThatComesBack(seen, cut)
            scene.queuedReplies = [scene.pollReply]
            composer.text = "tiếp"
            tryVerify(() => seen.length >= 1, 2000)
            compare(seen[0], "chat-open:chat-a")
        }

        function test_a_service_that_cannot_start_keeps_the_page() {
            const chat = lazyChat()
            const panel = findAgentPanel(chat, [])
            const rows = panel.committedCount
            const composer = findComposer(chat, [])
            composer.text = "xin chào"
            scene.queuedReplies = [cannotStart]
            chat.submit()
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length > 0, 2000)
            compare(chat.dockNoticeLines[0], "Island AI đang tắt.")
            compare(chat.phase, "ready")
            compare(panel.committedCount, rows)
            compare(composer.text, "xin chào")
            verify(chat.maySend(), "Send can be pressed again")
            // And it is taken once the service starts.
            const seen = []
            scene.sentRequests = []
            scene.pollReply = helperThatComesBack(seen)
            scene.queuedReplies = [scene.pollReply, scene.pollReply]
            chat.submit()
            tryVerify(() => seen.some(r => r.indexOf("turn:") === 0), 2000)
            compare(seen[0], "chat-open:chat-a")
            compare(chat.dockNoticeLines.indexOf("Island AI đang tắt."), -1)
        }

        // A reply that does not come from a helper that lives is no sign of one
        // that cannot start.
        function test_a_slow_service_is_not_taken_for_one_that_cannot_start() {
            const chat = lazyChat("idle", answered(), { Items: [{ ID: "i1", Kind: "text", Name: "a.txt", Bytes: 3, Warn: "", Thumb: "" }] })
            tryCompare(chat, "stagedCount", 1)
            chat.serviceOwned = true
            chat.warmedAt = Date.now() // typing asks for nothing here
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.NoReply" } }]
            findComposer(chat, []).text = "lâu"
            chat.submit()
            tryVerify(() => scene.sentRequests.some(r => r.indexOf("turn:") === 0) && !chat.pending, 2000)
            wait(40)
            compare(chat.dockNoticeLines.indexOf("Island AI đang tắt."), -1)
            compare(chat.dockNoticeLines.filter(l => l.indexOf("đã mất") !== -1).length, 0)
            compare(chat.phase, "offline", "as a lost broker was always shown")
        }

        // Typing asks for the service again, not once for every key.
        function test_typing_does_not_hammer_a_service_that_cannot_start() {
            const chat = lazyChat()
            chat.serviceChanged(false)
            const composer = findComposer(chat, [])
            scene.sentRequests = []
            scene.queuedReplies = [cannotStart, cannotStart, cannotStart]
            composer.text = "x"
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length > 0, 2000)
            compare(chat.dockNoticeLines[0], "Island AI đang tắt.")
            composer.text = "xi"
            composer.text = "xin"
            wait(40)
            compare(scene.sentRequests.length, 1)
            compare(composer.text, "xin")
        }

        function test_a_clip_that_cannot_be_taken_is_said() {
            const chat = lazyChat()
            const clip = { ID: "r1", Kind: "audio", Name: "Ghi âm 1.wav", Bytes: 4, Warn: "", Thumb: "", Seconds: 1 }
            showPage(chat, "idle", 1, "chat-a", answered(), lazyFieldsWith({ Items: [clip], VoiceNotice: "audio" }))
            compare(chat.phase, "ready")
            compare(chat.dockNoticeLines[0], "Gemini này không nhận ghi âm. Bỏ đoạn ghi rồi gửi.")
            chat.warmedAt = Date.now() // typing asks for nothing here
            scene.queuedReplies = [{ fn: req => {
                const turn = { Token: JSON.parse(req.slice(5)).Token, State: "refused", Reason: "audio" }
                return { value: viewReply("ready", 1, "chat-a", lazyFieldsWith({ Items: [clip], Turn: turn })) }
            } }]
            findComposer(chat, []).text = "nghe"
            chat.submit()
            tryVerify(() => findByName(chat, "aiStatusStrip", [], false) !== null, 2000)
            const strip = findByName(chat, "aiStatusStrip", [], false)
            compare(findByName(strip, "aiStripText", [], false).text,
                    "Gemini này không nhận ghi âm. Tin nhắn chưa được gửi và vẫn còn ở dưới.")
        }

        // The recording is offered before any CLI has started.
        function test_an_idle_broker_offers_to_record() {
            scene.pollReply = null
            const chat = loadChat(false)
            chat.transportEnabled = true
            tryCompare(chat, "pending", false, 2000)
            const audio = lazyFieldsWith({ Audio: true })
            const found = lazyFieldsWith({ Audio: true, CanRecord: true })
            scene.sentRequests = []
            scene.queuedReplies = [{ value: pollViewReply("idle", 1, "chat-a", "1:0", answered(), audio) },
                                   { value: viewReply("idle", 1, "chat-a", found) }]
            chat.pollNow()
            tryVerify(() => scene.sentRequests.indexOf("rec-check") !== -1 && !chat.pending, 2000)
            const mic = findByName(chat, "aiMic", [], false)
            tryCompare(mic, "enabled", true)
        }

        function test_a_broker_with_one_worker_clears_the_page_when_it_goes() {
            scene.pollReply = null
            const chat = loadChat(false)
            chat.transportEnabled = true
            showPage(chat, "ready", 1, "chat-a", answered())
            chat.serviceChanged(false)
            compare(chat.phase, "offline")
            compare(findAgentPanel(chat, []).committedCount, 0)
        }
    }
}
