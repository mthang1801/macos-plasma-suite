import QtQuick
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// What the tab says when the CLI still has something of a deleted conversation.
// The helper is a table of what it would reply.
Item {
    id: scene
    width: 560
    height: 560

    property var sent: []
    property var world: ({})
    property var turns: ({})

    readonly property string uncleanText: "Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ."
    readonly property var asked: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ" }]

    Loader { id: tab; width: 366; height: 350 }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    function reply(req) {
        const verb = req.indexOf(":") > 0 ? req.slice(0, req.indexOf(":")) : req
        if (turns[verb])
            world = Object.assign({}, world, turns[verb])
        const state = Object.assign({ State: "ready", Used: 0, Model: "", View: 1, Rev: 0, Run: "a".repeat(32), Lazy: true,
            Unlimited: true, Desktop: true }, world)
        const blocks = state.Blocks || []
        delete state.Blocks
        if (verb === "poll") {
            const parts = req.replace(/^poll:(?:edit:)?/, "").split(":")
            const from = parts.length === 3 && Number(parts[0]) !== state.View ? 0 : Number(parts[parts.length - 2])
            state.Next = blocks.length + ":0"
            state.More = false
            state.Blocks = blocks.slice(from)
        }
        return JSON.stringify(state)
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sent.push(req)
            const call = replyObj.createObject(scene, { value: scene.reply(req) })
            Qt.callLater(() => resolve(call))
        }
    })

    TestCase {
        name: "Unclean"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.sent = []
            scene.turns = ({})
            scene.world = ({})
        }

        function cleanup() {
            tab.source = ""
            wait(0)
            AiDraft.clear()
        }

        function load() {
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => tab.status === Loader.Ready, 2000)
            const chat = tab.item
            tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
            // No helper has the name on this bus; the fake one is taken to.
            chat.serviceOwned = true
            return chat
        }

        function find(node, name) {
            if (!node)
                return null
            if (node.objectName === name && node.visible !== false)
                return node
            const lists = [node.children, node.data, node.contentItem ? [node.contentItem] : null]
            const seen = []
            for (const list of lists) {
                for (let i = 0; list && i < list.length; ++i) {
                    if (seen.indexOf(list[i]) !== -1 || list[i] === node)
                        continue
                    seen.push(list[i])
                    const hit = find(list[i], name)
                    if (hit)
                        return hit
                }
            }
            return null
        }

        function composerOf(node, seen = new Set()) {
            if (!node || seen.has(node))
                return null
            seen.add(node)
            if (node instanceof TextEdit && !node.readOnly)
                return node
            for (const list of [node.data, node.contentItem ? [node.contentItem] : null]) {
                for (let i = 0; list && i < list.length; ++i) {
                    const hit = composerOf(list[i], seen)
                    if (hit)
                        return hit
                }
            }
            return null
        }

        function strip(chat) {
            const s = find(chat, "aiStatusStrip")
            return s ? s.text : ""
        }

        function polls() { return scene.sent.filter(r => r.indexOf("poll:") === 0).length }
        function count(req) { return scene.sent.filter(r => r === req).length }

        function test_said_data() {
            return [{ tag: "empty page", world: {} }, { tag: "conversation", world: { Chat: "c1", Blocks: scene.asked } }]
        }

        // It is said in full, fits the narrow tab and blocks nothing.
        function test_said(row) {
            scene.world = Object.assign({ Unclean: true }, row.world)
            const chat = load()
            tryVerify(() => strip(chat) === scene.uncleanText, 1000, strip(chat))
            const box = find(chat, "aiStatusStrip")
            compare(box.kind, "warning")
            const words = find(box, "aiStripText")
            verify(!words.truncated && words.width <= box.width, "cut off")
            const button = find(box, "aiStripAction")
            compare(button.text, "Đóng")
            compare(button.Accessible.name, "Đóng")
            verify(button.activeFocusOnTab)
            verify(!chat.composerLocked)
            composerOf(chat).text = "câu hỏi"
            tryVerify(() => find(chat, "aiSend").enabled)
            verify(chat.maySend())
        }

        function test_closed_data() { return [{ tag: "click", key: false }, { tag: "key", key: true }] }
        function test_closed(row) {
            scene.world = ({ Unclean: true, Chat: "c1", Blocks: scene.asked })
            const chat = load()
            tryVerify(() => strip(chat) === scene.uncleanText)
            scene.turns = ({ "clean-close": { Unclean: false } })
            const button = find(find(chat, "aiStatusStrip"), "aiStripAction")
            if (row.key) {
                button.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(button)
            }
            tryVerify(() => strip(chat) === "")
            compare(count("clean-close"), 1)
        }

        // The removal goes on behind the tab, which looks for how it ended.
        function test_looksWhileSomethingIsRemoved() {
            scene.world = ({ Cleaning: true })
            const chat = load()
            const before = polls()
            tryVerify(() => polls() > before + 1, 3000)
            compare(strip(chat), "")
            scene.world = ({ Unclean: true })
            tryVerify(() => strip(chat) === scene.uncleanText, 3000)
            wait(100)
            const after = polls()
            wait(1200)
            compare(polls(), after, "it goes on asking")
        }

        // The notice goes when a later try works.
        function test_goesWhenALaterTryWorks() {
            scene.world = ({ Unclean: true, Cleaning: true })
            const chat = load()
            tryVerify(() => strip(chat) === scene.uncleanText)
            scene.world = ({})
            tryVerify(() => strip(chat) === "", 3000)
        }

        // With nothing being removed the tab still looks, slowly: a later try may
        // have worked.
        function test_looksSlowlyWhileSomethingIsLeft() {
            scene.world = ({ Unclean: true })
            const chat = load()
            tryVerify(() => strip(chat) === scene.uncleanText)
            compare(chat.uncleanPollMs, 30000)
            wait(100)
            const before = polls()
            wait(1200)
            compare(polls(), before, "it asks too often")
            chat.uncleanPollMs = 200
            chat.pollNow()
            const asked = polls()
            tryVerify(() => polls() > asked + 1, 3000, "it does not look again")
            scene.world = ({})
            tryVerify(() => strip(chat) === "", 3000)
            wait(100)
            const after = polls()
            wait(600)
            compare(polls(), after, "it goes on asking")
        }

        // "Đóng" would start the helper only to close a notice.
        function test_goesWithTheHelper() {
            scene.world = ({ Unclean: true })
            const chat = load()
            tryVerify(() => strip(chat) === scene.uncleanText)
            chat.helperLost()
            tryVerify(() => strip(chat) !== scene.uncleanText)
            const before = scene.sent.length
            wait(600)
            compare(scene.sent.length, before)
        }

        // A deletion's reply says that the removal has begun.
        function test_afterADeletion() {
            scene.world = ({ Chat: "c1", Blocks: scene.asked })
            const chat = load()
            wait(100)
            scene.turns = ({ "chat-delete": { Cleaning: true, Chat: "", View: 2, Blocks: [] } })
            chat.enqueueHistoryAction("chat-delete:" + JSON.stringify({ IDs: ["c1"], Run: "a".repeat(32), No: 1 }))
            tryVerify(() => scene.world.Cleaning === true)
            wait(100)
            scene.turns = ({})
            scene.world = Object.assign({}, scene.world, { Cleaning: false, Unclean: true })
            tryVerify(() => strip(chat) === scene.uncleanText, 3000)
        }

        // The trial's home goes with its VM, and a disconnect removes the desktop's.
        function test_notSaid_data() {
            return [{ tag: "trial", world: { Desktop: false, Lazy: false, Unlimited: false, Unclean: true } },
                    { tag: "disconnected", world: { State: "disconnected", Unclean: true } }]
        }
        function test_notSaid(row) {
            scene.world = row.world
            const chat = load()
            wait(100)
            compare(strip(chat), "")
        }

        // What keeps Gemini from working is said first.
        function test_aTroubleComesFirst() {
            scene.world = ({ Unclean: true, Trouble: "memory", Chat: "c1", Blocks: scene.asked })
            const chat = load()
            tryVerify(() => strip(chat) === "Thiếu bộ nhớ", 1000, strip(chat))
            scene.world = ({ Unclean: true, Chat: "c1", Blocks: scene.asked })
            chat.pollNow()
            tryVerify(() => strip(chat) === scene.uncleanText)
        }
    }
}
