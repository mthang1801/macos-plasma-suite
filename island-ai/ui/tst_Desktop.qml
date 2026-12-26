import QtQuick
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// The tab on the owner's desktop: what it tells the helper, and what it says of
// the helper's troubles. The helper is a table of what it would reply.
Item {
    id: scene
    width: 560
    height: 560

    property var sent: []
    // What the helper is like now; every reply is made of it.
    property var world: ({})
    // Requests that change the world.
    property var turns: ({})
    // Slow-helper seam: when hold is true, asyncCall holds replies until flushHeld().
    property bool hold: false
    property var held: []
    property var errorFor: ({})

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

    Loader { id: first; width: 520; height: 500 }
    Loader { id: second; width: 520; height: 500 }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    function reply(req) {
        if (turns[req])
            world = Object.assign({}, world, turns[req])
        const state = Object.assign({ State: "idle", Used: 0, Model: "", View: 1, Rev: 0, Run: "a".repeat(32), Lazy: true,
            Unlimited: true, Desktop: true, Items: [] }, world)
        const blocks = state.Blocks || []
        delete state.Blocks
        if (req.indexOf("poll:") === 0) {
            const parts = req.replace(/^poll:(?:edit:)?/, "").split(":")
            const from = parts.length === 3 && Number(parts[0]) !== state.View ? 0 : Number(parts[parts.length - 2])
            state.Next = blocks.length + ":0"
            state.More = state.More === true
            state.Blocks = blocks.slice(state.Reset ? 0 : from)
        }
        return JSON.stringify(state)
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sent.push(req)
            const deliver = () => {
                const errName = scene.errorFor[req]
                    || (req.indexOf("turn:") === 0 ? scene.errorFor["turn:"] : "")
                    || (req.indexOf("chat-open:") === 0 ? scene.errorFor["chat-open:"] : "")
                    || (req.indexOf("poll:") === 0 ? scene.errorFor["poll:"] : "")
                if (errName) {
                    const call = replyObj.createObject(scene, { isError: true, error: { name: errName } })
                    reject(call)
                    return
                }
                const call = replyObj.createObject(scene, { value: scene.reply(req) })
                resolve(call)
            }
            if (scene.hold)
                scene.held.push(deliver)
            else
                Qt.callLater(deliver)
        }
    })

    Component {
        id: emptyPanel
        AgentPanel {
            id: page
            width: 600
            height: 500
            theme: AiTheme { panelWidth: page.width }
            notice: "Chạy trong môi trường cách ly, không dùng công cụ."
        }
    }

    TestCase {
        name: "Desktop"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.sent = []
            scene.turns = ({})
            scene.world = ({})
            scene.hold = false
            scene.held = []
            scene.errorFor = ({})
        }

        function cleanup() {
            scene.hold = false
            scene.held = []
            scene.errorFor = ({})
            first.source = ""
            second.source = ""
            first.visible = true
            second.visible = true
            wait(0)
            AiDraft.clear()
        }

        function load(loader) {
            loader.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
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

        function count(req) { return scene.sent.filter(r => r === req).length }

        function requests(req) { return scene.sent.filter(r => r === req || r.indexOf(req + ":") === 0) }

        function page(chat) {
            const title = find(chat, "aiEmptyTitle")
            const text = find(chat, "aiEmptyText")
            const action = find(chat, "aiEmptyAction")
            return { title: title ? title.text : "", text: text ? text.text : "", action: action ? action.text : "" }
        }

        function strip(chat) {
            const s = find(chat, "aiStatusStrip")
            return s ? s.text : ""
        }

        // Seen: the helper is told when the tab comes into view and leaves it,
        // and a tab that is hidden asks for nothing.
        function test_seen() {
            const chat = load(first)
            tryCompare(chat, "desktop", true)
            tryVerify(() => count("seen:1") === 1)
            first.visible = false
            tryVerify(() => count("seen:0") === 1)
            first.visible = true
            tryVerify(() => count("seen:1") === 2)
            first.source = ""
            tryVerify(() => count("seen:0") === 2)
        }

        // A second copy of the tab, hidden or shown, does not take the first one's word back.
        function test_seenWithTwoCopies() {
            load(first)
            tryVerify(() => count("seen:1") === 1)
            load(second)
            second.visible = false
            wait(50)
            compare(count("seen:0"), 0)
            second.visible = true
            first.visible = false
            wait(50)
            compare(count("seen:0"), 0)
            second.source = ""
            first.visible = true
            second.visible = true
            tryVerify(() => count("seen:0") === 1)
        }

        // A helper that was started anew has heard nothing.
        function test_seenAgainForANewHelper() {
            const chat = load(first)
            tryVerify(() => count("seen:1") === 1)
            scene.world = ({ Run: "b".repeat(32), View: 2 })
            chat.pollNow()
            tryVerify(() => count("seen:1") === 2)
        }

        // A call would start a helper that has gone, so closing the tab says nothing.
        function test_aGoneHelperIsToldNothing_data() {
            return [{ tag: "crashed", handled: true }, { tag: "no owner", handled: false }]
        }
        function test_aGoneHelperIsToldNothing(row) {
            const chat = load(first)
            tryVerify(() => count("seen:1") === 1)
            chat.serviceOwned = false
            if (row.handled)
                chat.serviceChanged(false)
            scene.sent = []
            first.visible = false
            wait(50)
            first.visible = true
            wait(50)
            first.source = ""
            wait(50)
            compare(requests("seen").join(), "")
        }

        // Clearing drafts forgets nothing of what the helper was told.
        function test_leavingIsStillToldAfterTheDraftsAreCleared() {
            load(first)
            tryVerify(() => count("seen:1") === 1)
            AiDraft.clearAll()
            first.visible = false
            tryVerify(() => count("seen:0") === 1, 500)
        }

        function disconnectAndReconnect(chat) {
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiSignOutConfirm") !== null)
            scene.turns = ({ logout: { State: "disconnected", View: 2, Chat: "", Blocks: [], Items: [] },
                connect: { State: "idle", View: 3 } })
            find(chat, "aiSignOutConfirm").forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryCompare(chat, "phase", "disconnected")
            tryVerify(() => find(chat, "aiEmptyAction") !== null)
            find(chat, "aiEmptyAction").clicked()
            tryCompare(chat, "phase", "ready")
            tryCompare(chat, "pending", false)
        }

        // What was typed and not sent is the same owner's, so it stays.
        function test_typedTextStaysOverADisconnect() {
            const chat = load(first)
            const composer = composerOf(chat)
            composer.text = "bản nháp"
            disconnectAndReconnect(chat)
            compare(composer.text, "bản nháp")
        }

        function test_theDraftOfAConversationStaysOverADisconnect() {
            scene.world = ({ State: "ready", Chat: "c1",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ" }] })
            const chat = load(first)
            const composer = composerOf(chat)
            composer.text = "viết cho cuộc này"
            disconnectAndReconnect(chat)
            compare(composer.text, "", "a new conversation has its own draft")
            scene.world = ({ State: "ready", Chat: "c1", View: 4 })
            chat.pollNow()
            tryCompare(composer, "text", "viết cho cuộc này")
        }

        readonly property var file: ({ ID: "f1", Kind: "text", Name: "ghi-chu.txt", Bytes: 10 })
        readonly property string dropsSentence: " Tệp đính kèm chưa gửi sẽ bị gỡ."
        readonly property string droppedNotice: "Tệp đính kèm chưa gửi đã bị gỡ khi ngắt kết nối. Hãy đính kèm lại."

        function asked(chat) {
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiSignOutConfirm") !== null)
            const text = find(chat, "aiShareText").text
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false)
            return text
        }

        function said(chat) { return chat.dockNoticeLines.join(" ") }

        // The files of a draft go with a disconnect: the question says so first,
        // and the draft says it afterwards.
        function test_filesGoWithADisconnect() {
            scene.world = ({ State: "ready", Items: [file] })
            const chat = load(first)
            tryCompare(chat, "stagedCount", 1)
            verify(asked(chat).endsWith(dropsSentence))
            disconnectAndReconnect(chat)
            tryVerify(() => said(chat) === droppedNotice, 1000, said(chat))
            verify(find(chat, "aiDockNotice") !== null)
        }

        // Files wait with their conversation: it is that one that says so.
        function test_filesOfAnotherConversation() {
            scene.world = ({ State: "ready", Chat: "c1", Items: [file],
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ" }] })
            const chat = load(first)
            tryCompare(chat, "stagedCount", 1)
            scene.world = ({ State: "ready", View: 2 })
            chat.pollNow()
            tryCompare(chat, "stagedCount", 0)
            verify(asked(chat).endsWith(dropsSentence), "another conversation's files go too")
            disconnectAndReconnect(chat)
            compare(said(chat), "", "not on the new page")
            scene.world = ({ State: "ready", Chat: "c1", View: 4 })
            chat.pollNow()
            tryVerify(() => said(chat) === droppedNotice, 1000, said(chat))
        }

        // Files taken off again, or gone with a helper that said so itself, are not lost here.
        function test_noFilesToLose_data() {
            return [{ tag: "none" }, { tag: "removed", removed: true }, { tag: "helper gone", gone: true }]
        }
        function test_noFilesToLose(row) {
            scene.world = ({ State: "ready", Items: row.removed || row.gone ? [file] : [] })
            const chat = load(first)
            tryCompare(chat, "stagedCount", scene.world.Items.length)
            scene.world = ({ State: "ready" })
            if (row.gone) {
                chat.helperLost()
                chat.serviceChanged(true)
            } else {
                chat.pollNow()
            }
            tryCompare(chat, "stagedCount", 0)
            tryCompare(chat, "pending", false)
            verify(asked(chat).indexOf(dropsSentence) === -1)
            disconnectAndReconnect(chat)
            verify(said(chat) !== droppedNotice, said(chat))
        }

        // The narrowest and lowest panel still shows the question's two buttons.
        function test_theQuestionOnASmallPanel() {
            scene.world = ({ State: "ready",
                Items: [1, 2, 3, 4, 5].map(i => Object.assign({}, file, { ID: "f" + i })) })
            const chat = load(first)
            first.width = 366
            first.height = 350
            tryCompare(chat, "stagedCount", 5)
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiSignOutConfirm") !== null)
            verify(find(chat, "aiShareText").text.endsWith(dropsSentence))
            waitForRendering(chat)
            for (const name of ["aiShareCancel", "aiSignOutConfirm"]) {
                const button = find(chat, name)
                const at = button.mapToItem(chat, 0, 0)
                verify(at.x >= 0 && at.y >= 0 && at.x + button.width <= chat.width + 0.5
                    && at.y + button.height <= chat.height + 0.5, name + " at " + at.x + "," + at.y)
            }
            first.width = 520
            first.height = 500
        }

        function test_theTrialIsNotToldOfSeeing() {
            scene.world = ({ State: "ready", Lazy: false, Unlimited: false, Desktop: false })
            const chat = load(first)
            first.visible = false
            first.visible = true
            wait(50)
            compare(requests("seen").length, 0)
            compare(chat.desktop, false)
        }

        // The answer that ended meanwhile is there as soon as the tab is.
        function test_reopeningShowsTheAnswer() {
            scene.world = ({ State: "streaming", Chat: "c1", Live: "c1",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "hỏi" }] })
            const chat = load(first)
            first.visible = false
            wait(120)
            const before = scene.sent.length
            wait(200)
            compare(scene.sent.length, before, "a hidden tab asks nothing")
            scene.world = ({ State: "ready", Chat: "c1", Blocks: scene.world.Blocks })
            first.visible = true
            tryCompare(chat, "phase", "ready", 500)
        }

        function test_deleteAllWords_data() {
            return [{ tag: "desktop", desktop: true,
                      words: "Gồm cả cuộc đã ghim và đã lưu trữ. Xóa cả bản sao của agy trên máy này; dữ liệu ở Google có thể vẫn còn. Không thể hoàn tác." },
                    { tag: "trial", desktop: false,
                      words: "Gồm cả cuộc đã ghim và đã lưu trữ. Chỉ xóa bản lưu trong Island; dữ liệu ở CLI và Google có thể vẫn còn. Không thể hoàn tác." }]
        }

        function test_deleteAllWords(row) {
            scene.world = ({ Desktop: row.desktop, Rev: 1 })
            const chat = load(first)
            chat.openHistory()
            tryVerify(() => !!chat.historyPage)
            chat.historyPage.askAllActive = true
            compare(find(chat, "aiDeleteAllText").text, row.words)
        }

        function test_walletRetry() {
            scene.world = ({ Trouble: "wallet", Says: "KWallet đang khóa hoặc chưa chạy." })
            const chat = load(first)
            scene.turns = ({ retry: { State: "ready", Trouble: "", Says: "" } })
            find(chat, "aiEmptyAction").forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryCompare(chat, "trouble", "")
            compare(count("retry"), 1)
            compare(count("signin"), 0)
            composerOf(chat).text = "câu hỏi"
            tryVerify(() => chat.maySend())
        }

        function test_disconnected() {
            scene.world = ({ State: "disconnected", View: 2 })
            const chat = load(first)
            compare(page(chat).title, "Đã ngắt kết nối")
            compare(page(chat).text, "Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi trong cuộc mới.")
            compare(page(chat).action, "Kết nối lại")
            compare(strip(chat), "")
            compare(chat.statusEntry.text, "Đã ngắt kết nối")
            compare(chat.sessionEntry.text, "Kết nối lại")
            verify(chat.composerLocked)
            verify(!chat.chatsAllowed)
            const action = find(chat, "aiEmptyAction")
            compare(action.Accessible.name, "Kết nối lại")
            scene.turns = ({ connect: { State: "idle", View: 3 } })
            action.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryCompare(chat, "phase", "ready")
            compare(count("connect"), 1)
        }

        function test_disconnect() {
            const chat = load(first)
            compare(chat.sessionEntry.text, "Ngắt kết nối")
            compare(chat.statusEntry.text, "Sẵn sàng")
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiSignOutConfirm") !== null)
            compare(find(chat, "aiShareTitle").text, "Ngắt kết nối?")
            compare(find(chat, "aiShareText").text, "Gemini sẽ không còn nhớ các cuộc trò chuyện trước. "
                + "Cuộc trò chuyện vẫn được giữ trong Island, đọc lại được sau khi kết nối lại. "
                + "Terminal và IDE vẫn đăng nhập.")
            const confirm = find(chat, "aiSignOutConfirm")
            compare(confirm.text, "Ngắt kết nối")
            scene.turns = ({ logout: { State: "disconnected", View: 2 } })
            confirm.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryCompare(chat, "phase", "disconnected")
            tryCompare(chat, "pending", false)
            compare(count("logout"), 1)
            tryVerify(() => page(chat).action === "Kết nối lại")
            compare(strip(chat), "", "nothing says it did not finish")
            verify(chat.brokerConnected)
        }

        // Asking again from the gear menu goes back to the question; Escape closes it.
        function test_askingTwice() {
            const chat = load(first)
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiShareCancel") !== null)
            const composer = find(chat, "aiStatusStrip")
            chat.forceActiveFocus()
            verify(!find(chat, "aiShareCancel").activeFocus)
            chat.sessionEntry.triggered()
            tryVerify(() => find(chat, "aiShareCancel").activeFocus)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false)
            compare(count("logout"), 0)
        }

        function test_unfinished() {
            scene.world = ({ State: "disconnected", Trouble: "unfinished", View: 2 })
            const chat = load(first)
            compare(page(chat).title, "Chưa ngắt kết nối xong")
            compare(page(chat).text, "Chưa xóa được dữ liệu của Gemini trên máy.")
            compare(page(chat).action, "Xóa lại")
            compare(chat.sessionEntry.text, "Ngắt kết nối")
            scene.turns = ({ logout: { Trouble: "" } })
            find(chat, "aiEmptyAction").clicked()
            tryVerify(() => page(chat).action === "Kết nối lại")
        }

        function troubles_data() {
            return [
                { tag: "sign-in", world: { Trouble: "sign-in", Says: "agy chưa đăng nhập." },
                  title: "Chưa đăng nhập agy", text: "Đăng nhập một lần, dùng chung với terminal và IDE.",
                  action: "Đăng nhập với Google", request: "signin",
                  // The owner may have signed in by now, in a terminal or in the window.
                  also: "Thử lại", strip: "agy chưa đăng nhập.", button: "Đăng nhập" },
                { tag: "no window", world: { Trouble: "sign-in",
                      Says: "Không mở được cửa sổ đăng nhập. Hãy chạy lệnh agy login trong terminal." },
                  title: "Chưa đăng nhập agy", text: "Không mở được cửa sổ đăng nhập. Hãy chạy lệnh agy login trong terminal.",
                  // The window would not open a second time either: the owner signs in by hand.
                  action: "Thử lại", request: "retry",
                  strip: "Không mở được cửa sổ đăng nhập. Hãy chạy lệnh agy login trong terminal.", button: "Thử lại" },
                { tag: "signing in", world: { Trouble: "signing-in" },
                  title: "Đang đăng nhập agy", text: "Đăng nhập trong cửa sổ vừa mở, xong thì đóng cửa sổ đó.",
                  action: "Thử lại", request: "retry", strip: "Đang chờ đăng nhập trong cửa sổ vừa mở.", button: "Thử lại" },
                { tag: "wallet, opening", world: { State: "connecting", Trouble: "wallet", Starting: true },
                  title: "Đang chờ mở khóa KWallet", text: "Nhập mật khẩu KWallet ở cửa sổ vừa hiện.",
                  action: "", request: "", strip: "Đang chờ mở khóa KWallet.", button: "" },
                // Typing, "Thử lại" and a sign-in start the CLI from "idle".
                { tag: "wallet, starting", world: { Trouble: "wallet", Starting: true },
                  title: "Đang chờ mở khóa KWallet", text: "Nhập mật khẩu KWallet ở cửa sổ vừa hiện.",
                  action: "", request: "", strip: "Đang chờ mở khóa KWallet.", button: "" },
                { tag: "wallet, locked", world: { Trouble: "wallet" },
                  title: "KWallet đang khóa hoặc chưa chạy",
                  text: "Gemini lấy phiên đăng nhập từ KWallet. Mở KWallet rồi thử lại.",
                  action: "Thử lại", request: "retry", strip: "KWallet đang khóa hoặc chưa chạy.", button: "Thử lại" },
                // No store is running and the CLI says it is signed out: there may
                // be no store on this computer at all, so signing in stays open.
                { tag: "wallet, none running",
                  world: { Trouble: "wallet", Says: "KWallet đang khóa hoặc chưa chạy." },
                  title: "KWallet đang khóa hoặc chưa chạy",
                  text: "Gemini lấy phiên đăng nhập từ KWallet. Mở KWallet rồi thử lại.",
                  action: "Thử lại", request: "retry", strip: "KWallet đang khóa hoặc chưa chạy.", button: "Thử lại",
                  also: "Đăng nhập với Google", alsoRequest: "signin" },
                { tag: "check", world: { State: "stopped", Lock: "check", Trouble: "check", Version: "9.9.9",
                      Says: "agy 9.9.9 chưa dùng được với Island." },
                  title: "agy 9.9.9 chưa dùng được với Island", text: "Chưa hỏi được Gemini. Bạn vẫn đọc được lịch sử.",
                  action: "Thử lại", request: "retry", strip: "agy 9.9.9 chưa dùng được với Island.", button: "Thử lại" },
                { tag: "check, no version", world: { State: "stopped", Lock: "check", Trouble: "check" },
                  title: "agy chưa dùng được với Island", text: "Chưa hỏi được Gemini. Bạn vẫn đọc được lịch sử.",
                  action: "Thử lại", request: "retry", strip: "agy chưa dùng được với Island", button: "Thử lại" },
                { tag: "agy missing", world: { State: "stopped", Lock: "agy-missing", Trouble: "agy-missing" },
                  title: "Chưa tìm thấy agy", text: "Cài agy rồi chạy lại scripts/setup-island-ai.sh.",
                  action: "Thử lại", request: "retry", strip: "Chưa tìm thấy agy", button: "Thử lại" },
                // The way out is to disconnect, so the button asks that.
                { tag: "home", world: { State: "stopped", Lock: "home", Trouble: "home",
                      Says: "Thư mục riêng của Gemini không an toàn." },
                  title: "Thư mục của Gemini không an toàn",
                  text: "Ngắt kết nối sẽ xóa thư mục này. Cuộc trò chuyện vẫn được giữ.",
                  action: "Ngắt kết nối", request: "", asks: true,
                  strip: "Thư mục riêng của Gemini không an toàn.", button: "Ngắt kết nối" },
                { tag: "ca", world: { State: "stopped", Lock: "ca", Trouble: "ca" },
                  title: "Thiếu chứng chỉ hệ thống",
                  text: "Không tìm thấy chứng chỉ của hệ thống nên chưa kết nối được với Google.",
                  action: "Thử lại", request: "retry", strip: "Thiếu chứng chỉ hệ thống", button: "Thử lại" },
                { tag: "timeout", world: { Trouble: "timeout" },
                  title: "Máy đang bận", text: "Chưa kiểm tra xong agy. Thử lại sau.",
                  action: "Thử lại", request: "retry", strip: "Máy đang bận", button: "Thử lại", locks: false },
                { tag: "memory", world: { Trouble: "memory" },
                  title: "Thiếu bộ nhớ", text: "Máy đang thiếu bộ nhớ, chưa mở được Gemini.",
                  action: "Thử lại", request: "retry", strip: "Thiếu bộ nhớ", button: "Thử lại", locks: false }
            ]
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

        // A busy or short machine locks nothing: the next message checks again.
        function sending(chat, row) {
            const composer = composerOf(chat)
            verify(composer !== null)
            composer.text = "câu hỏi"
            const open = row.locks === false
            compare(chat.maySend(), open)
            compare(find(chat, "aiSend").enabled, open, "the send button")
        }

        function test_nothingWrongSends() {
            const chat = load(first)
            const composer = composerOf(chat)
            composer.text = "câu hỏi"
            tryVerify(() => find(chat, "aiSend").enabled)
            verify(chat.maySend())
        }

        // An empty conversation shows the trouble as a page.
        function test_troublePage_data() { return troubles_data() }
        function test_troublePage(row) {
            scene.world = row.world
            const chat = load(first)
            tryCompare(chat, "trouble", row.world.Trouble)
            tryVerify(() => page(chat).title === row.title, 1000, page(chat).title)
            compare(page(chat).text, row.text)
            compare(page(chat).action, row.action)
            compare(strip(chat), "", "said once")
            sending(chat, row)
            if (!row.action)
                return
            const action = find(chat, "aiEmptyAction")
            compare(action.Accessible.name, row.action)
            verify(action.activeFocusOnTab)
            const other = find(chat, "aiEmptyOther")
            compare(other ? other.text : "", row.also || "")
            action.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            if (row.asks)
                asksAndComesBack(chat, "aiEmptyAction")
            else
                tryVerify(() => count(row.request) === 1)
            if (!row.also)
                return
            tryCompare(chat, "pending", false)
            action.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab)
            verify(other.activeFocus, "second action")
            compare(other.Accessible.name, row.also)
            verify(other.ink !== action.ink, "the quieter one")
            keyClick(Qt.Key_Space)
            tryVerify(() => count(row.alsoRequest || "retry") === 1)
        }

        // The question of the gear menu, and the keys back where they were.
        function asksAndComesBack(chat, button) {
            tryVerify(() => find(chat, "aiSignOutConfirm") !== null)
            compare(find(chat, "aiShareTitle").text, "Ngắt kết nối?")
            compare(strip(chat), "")
            compare(count("logout"), 0, "nothing before the answer")
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false)
            tryVerify(() => find(chat, button) !== null && find(chat, button).activeFocus, 500, "the focus")
        }

        // A conversation on screen stays, and the trouble is a strip under it.
        function test_troubleStrip_data() { return troubles_data() }
        function test_troubleStrip(row) {
            scene.world = Object.assign({ Chat: "c1",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ" }] }, row.world)
            const chat = load(first)
            tryVerify(() => strip(chat) === row.strip, 1000, strip(chat))
            sending(chat, row)
            compare(page(chat).title, "")
            const button = find(find(chat, "aiStatusStrip"), "aiStripAction")
            compare(button ? button.text : "", row.button)
            if (!row.button)
                return
            // The question hides the strip, so it is taken before any press.
            const bar = find(chat, "aiStatusStrip")
            const other = bar.actionAt(1)
            compare(other ? other.text : "", row.also || "")
            button.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            if (row.asks)
                asksAndComesBack(chat, "aiStripAction")
            else
                tryVerify(() => count(row.request) === 1)
            if (!row.also)
                return
            verify(!other.primary, "the quieter one")
            tryCompare(chat, "pending", false)
            bar.actionAt(0).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab)
            verify(other.activeFocus, "second action")
            keyClick(Qt.Key_Return)
            tryVerify(() => count(row.alsoRequest || "retry") === 1)
        }

        function test_emptyNotice_data() {
            const rows = []
            for (const dark of [false, true])
                for (const letters of [1, 1.25])
                    for (const two of [false, true])
                        rows.push({ tag: (dark ? "dark" : "light") + "-" + letters + "-" + (two ? "two" : "one"),
                                    dark, letters, two })
            return rows
        }

        function test_emptyNotice(d) {
            failOnWarning(/Binding loop/)
            const panel = createTemporaryObject(emptyPanel, scene)
            panel.theme.dark = d.dark
            const row = troubles_data().find(r => r.world.Trouble === "wallet" && !r.world.Starting && !!r.also === d.two)
            panel.placeholderTitle = row.title
            panel.placeholderText = row.text
            panel.placeholderAction = { text: row.action, enabled: true, other: d.two ? { text: row.also } : null }
            const title = findChild(panel, "aiEmptyTitle")
            const body = findChild(panel, "aiEmptyText")
            const action = findChild(panel, "aiEmptyAction")
            const other = findChild(panel, "aiEmptyOther")
            const header = findChild(panel, "transcript").headerItem
            for (const t of [title, body, action.contentItem, other.contentItem, findChild(header, "aiTopNoticeText")])
                t.font.pixelSize = Math.round(t.font.pixelSize * d.letters)
            waitForPolish(panel)
            const changes = []
            panel.showTopNoticeChanged.connect(() => changes.push(panel.showTopNotice))
            for (let h = 150; h <= 300; h += 10) {
                panel.height = h
                const ascending = []
                for (const step of [1, -1]) {
                    for (let w = step > 0 ? 260 : 600; w >= 260 && w <= 600; w += step) {
                        changes.length = 0
                        panel.width = w
                        const initial = panel.showTopNotice
                        action.parent.forceLayout()
                        if (changes.length > 1 || initial !== panel.showTopNotice)
                            fail("notice flickers at " + w + "x" + h + ": " + changes)
                        if (step > 0)
                            ascending[w] = panel.showTopNotice
                        else if (panel.showTopNotice !== ascending[w])
                            fail("width direction matters at " + w + "x" + h)
                    }
                }
            }
            panel.height = 500
            for (let w = 260; w <= 600; ++w) {
                panel.width = w
                action.parent.forceLayout()
                const need = title.implicitHeight + body.implicitHeight + action.parent.implicitHeight + 2 * panel.theme.gap
                const threshold = need + header.naturalHeight
                // Each height has the same decision in either direction, with one transition at most.
                for (const step of [-1, 1]) {
                    changes.length = 0
                    for (let h = step < 0 ? 500 : 150; h >= 150 && h <= 500; h += step) {
                        panel.height = h
                        if (panel.showTopNotice !== (h >= threshold) || header.visible !== panel.showTopNotice
                                || body.visible !== (h >= need) || !action.visible || other.visible !== d.two)
                            fail(w + "x" + h + " step " + step + " need " + need + " threshold " + threshold
                                 + " notice " + panel.showTopNotice + " text " + body.visible)
                    }
                    if (changes.length > 1)
                        fail("notice flickers at width " + w + ": " + changes)
                }
            }
        }

        // Every word of the wallet's page and strip is whole at the narrowest
        // the tab gets and at its drawn width, light and dark, also with letters
        // a quarter larger in the same room.
        function test_walletWordsFit_data() {
            const rows = []
            for (const row of troubles_data().filter(r => r.world.Trouble === "wallet" && !r.world.Starting))
                for (const size of [[260, 350], [366, 350], [520, 350], [600, 472]])
                    for (const look of ["light", "dark"])
                        for (const letters of [1, 1.25])
                            rows.push({ tag: row.tag + ", " + size[0] + ", " + look + ", x" + letters, row: row,
                                        w: size[0], h: size[1], dark: look === "dark", letters: letters })
            return rows
        }

        function texts(node, into, seen = new Set()) {
            if (!node || seen.has(node) || node.visible === false)
                return into
            seen.add(node)
            if (node instanceof Text && node.text.length > 0)
                into.push(node)
            for (const list of [node.children, node.contentItem ? [node.contentItem] : null]) {
                for (let i = 0; list && i < list.length; ++i)
                    texts(list[i], into, seen)
            }
            return into
        }

        function whole(chat, item, words, letters) {
            for (const t of texts(item, []).filter(t => words.indexOf(t.text) !== -1))
                t.font.pixelSize = Math.round(t.font.pixelSize * letters)
            wait(50)
            const shown = texts(item, []).filter(t => words.indexOf(t.text) !== -1)
            compare(shown.map(t => t.text).sort(), words.sort(), "on screen")
            for (const t of shown) {
                verify(!t.truncated, "elided: " + t.text)
                verify(t.paintedWidth <= t.width + 1, "wider than its room: " + t.text)
                for (let p = t.parent; p && p !== chat; p = p.parent) {
                    if (!p.clip)
                        continue
                    const pt = t.mapToItem(p, 0, 0)
                    verify(pt.x >= -0.5 && pt.x + t.width <= p.width + 0.5
                           && pt.y >= -0.5 && pt.y + t.height <= p.height + 0.5, "clipped: " + t.text)
                }
                const inside = t.mapToItem(item, 0, 0)
                verify(inside.x >= -0.5 && inside.x + t.width <= item.width + 0.5, "past its box: " + t.text)
                verify(inside.y >= -0.5 && inside.y + t.height <= item.height + 0.5, "past its height: " + t.text)
                const at = t.mapToItem(chat, 0, 0)
                verify(at.x >= -0.5 && at.x + t.width <= chat.width + 0.5, "past the side: " + t.text)
                verify(at.y >= -0.5 && at.y + t.height <= chat.height + 0.5, "past the edge: " + t.text)
            }
        }

        function test_walletWordsFit(data) {
            const row = data.row
            for (const blocks of [[], [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ" }]]) {
                scene.world = Object.assign({ Chat: blocks.length ? "c1" : "", Blocks: blocks }, row.world)
                first.width = data.w
                first.height = data.h
                const chat = load(first)
                chat.palette.window = data.dark ? "#161a22" : "#f5f7fa"
                tryCompare(chat, "trouble", "wallet")
                if (!blocks.length) {
                    tryVerify(() => page(chat).title === row.title, 1000, page(chat).title)
                    wait(50)
                    whole(chat, chat, [row.title, row.text, row.action].concat(row.also ? [row.also] : []), data.letters)
                } else {
                    tryVerify(() => strip(chat) === row.strip, 1000, strip(chat))
                    wait(50)
                    const bar = find(chat, "aiStatusStrip")
                    const also = row.also
                    whole(chat, bar, [row.strip, row.button].concat(also ? [also] : []), data.letters)
                }
                first.source = ""
                AiDraft.clear()
                wait(0)
            }
            first.width = 520
            first.height = 500
        }

        // While the window is open the tab looks again by itself, and only then.
        function test_pollsWhileSigningIn() {
            scene.world = ({ Trouble: "signing-in" })
            const chat = load(first)
            const polls = () => requests("poll").length
            const before = polls()
            tryVerify(() => polls() >= before + 2, 3000)
            scene.world = ({ State: "ready" })
            tryCompare(chat, "trouble", "", 2000)
            wait(100)
            const after = polls()
            wait(1200)
            compare(polls(), after, "idle again")
        }

        function test_gearMenuOfTheTrialKeepsItsCount() {
            scene.world = ({ State: "ready", Lazy: false, Unlimited: false, Desktop: false, Used: 1 })
            const chat = load(first)
            compare(chat.statusEntry.text, "1/5  ·  Sẵn sàng")
            compare(chat.sessionEntry.text, "Đăng xuất")
        }

        function test_offline() {
            const chat = load(first)
            chat.phase = "offline"
            compare(chat.statusEntry.text, "Đang tắt")
            tryVerify(() => page(chat).text === "Island AI đang tắt. Nhấn Thử lại.")
            compare(page(chat).action, "Thử lại")
        }

        // How to sign in comes from whoever runs the sign-in.
        function test_loginHint() {
            scene.world = ({ State: "login", Lazy: false, Unlimited: false, Desktop: false, Hint: "lời của máy thử" })
            const chat = load(first)
            tryVerify(() => page(chat).text === "lời của máy thử")
        }

        function findAll(node, name, out = [], seen = new Set()) {
            if (!node || seen.has(node) || node.visible === false)
                return out
            seen.add(node)
            if (node.objectName === name)
                out.push(node)
            for (const list of [node.children, node.data, node.contentItem ? [node.contentItem] : null]) {
                for (let i = 0; list && i < list.length; ++i)
                    findAll(list[i], name, out, seen)
            }
            return out
        }

        function test_slow_helper_immediate_bubble_in_every_state_data() {
            return [
                { tag: "cli-ready", world: { State: "ready", Model: "gemini-4-hydrogen" }, gone: false },
                { tag: "cli-loading", world: { State: "idle", Starting: true }, gone: false },
                { tag: "cli-released", world: { State: "idle", Starting: false }, gone: false },
                { tag: "helper-not-running", world: { State: "idle", Chat: "c1",
                    Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "câu cũ", Message: 1 }] },
                  gone: true }
            ]
        }

        function test_slow_helper_immediate_bubble_in_every_state(row) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.world = row.world
            const chat = load(first)
            const composer = composerOf(chat)
            const sendBtn = find(chat, "aiSend")
            verify(composer !== null && sendBtn !== null)
            chat.warmedAt = Date.now()
            if (row.gone) {
                chat.serviceOwned = false
                chat.serviceChanged(false)
            }

            const msg = "Xin chào từ màn hình"
            composer.text = msg
            composer.cursorPosition = msg.length
            composer.forceActiveFocus()
            scene.sent = []
            scene.hold = true

            // Press Enter: within one frame composer is empty and bubble stands in conversation marked as sending.
            keyClick(Qt.Key_Return)
            waitForRendering(chat)
            compare(composer.text, "", row.tag + ": composer must empty within one frame of Enter")
            const pendingBubble = find(chat, "pendingUserBubble")
            verify(pendingBubble !== null, row.tag + ": message bubble must appear within one frame")
            const pendingText = find(pendingBubble, "pendingUserText")
            verify(pendingText !== null && pendingText.text === msg, row.tag + ": bubble must show exact text")
            const sendingMark = find(chat, "sendingStatus")
            verify(sendingMark !== null && sendingMark.text === "Đang gửi…", row.tag + ": quiet sending mark must show")
            compare(sendBtn.enabled, false, row.tag + ": one press, one turn")
            // A second Enter while unsettled does nothing.
            keyClick(Qt.Key_Return)
            compare(requests("turn").length, row.gone ? 0 : 1, row.tag + ": must not send twice")

            // When helper is still reviving, flush chat-open/poll first so turn: is dispatched.
            if (row.gone) {
                scene.world = Object.assign({}, row.world, { View: 2 })
                scene.flushOne()
                waitForRendering(chat)
                verify(find(chat, "pendingUserBubble") !== null, "bubble must stay while reviving helper")
                compare(composer.text, "")
                compare(requests("turn").length, 0)
                verify(scene.sent[scene.sent.length - 1].startsWith("poll:"))
                verify(scene.flushOne())
                compare(requests("turn").length, 1)
            }

            // Helper answers turn: with connecting + opening (still slow to take).
            const turnReq = scene.sent.find(r => r.indexOf("turn:") === 0)
            verify(turnReq !== undefined, row.tag + ": turn request must be sent")
            const tok = JSON.parse(turnReq.slice(5)).Token
            const baseBlocks = row.world.Blocks || []
            const chatId = row.world.Chat || "c-new"
            scene.world = Object.assign({}, row.world, {
                State: "connecting",
                Starting: row.tag !== "cli-ready",
                View: row.gone ? 2 : 1,
                Turn: { Token: tok, State: "opening" }
            })
            scene.flushHeld()
            waitForRendering(chat)
            compare(composer.text, "", row.tag + ": composer stays empty while opening")
            verify(find(chat, "pendingUserBubble") !== null, row.tag + ": bubble stays while opening")
            verify(find(chat, "sendingStatus") !== null, row.tag + ": sending mark stays while opening")

            // Helper finally takes the turn and returns the real user block on poll: no doubling.
            scene.hold = false
            scene.world = {
                State: "streaming",
                Model: "gemini-4-hydrogen",
                View: row.gone ? 2 : 1,
                Chat: chatId,
                Live: chatId,
                Turn: { Token: tok, State: "sent" },
                Blocks: baseBlocks.concat([{ ID: baseBlocks.length + 1, Conversation: 1, Role: "user", Kind: "text", Text: msg, Message: baseBlocks.length + 1 }])
            }
            chat.pollNow()
            tryVerify(() => !chat.pending && find(chat, "pendingUserBubble") === null, 2000)
            waitForRendering(chat)
            const realBubbles = findAll(chat, "userBubble")
            compare(realBubbles.length, baseBlocks.length + 1, row.tag + ": no doubled user bubble")
            compare(composer.text, "", row.tag + ": composer stays empty after sent")
        }

        function test_slow_helper_refusal_and_follow_up_draft() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.world = { State: "ready", Model: "gemini-4-hydrogen" }
            const chat = load(first)
            const composer = composerOf(chat)
            chat.warmedAt = Date.now()

            // 1. Plain refusal brings text back and removes pending bubble.
            composer.text = "Tin bị từ chối"
            composer.cursorPosition = composer.text.length
            scene.hold = true
            chat.submit()
            waitForRendering(chat)
            compare(composer.text, "")
            verify(find(chat, "pendingUserBubble") !== null)
            const tok1 = JSON.parse(scene.sent.find(r => r.indexOf("turn:") === 0).slice(5)).Token
            scene.world = { State: "ready", Turn: { Token: tok1, State: "refused", Reason: "start" } }
            scene.hold = false
            scene.flushHeld()
            tryCompare(chat, "pending", false, 2000)
            waitForRendering(chat)
            compare(find(chat, "pendingUserBubble"), null)
            compare(composer.text, "Tin bị từ chối", "refused text must return to composer")

            // 2. Typing new text while sending + refusal merges older before newer so nothing is lost.
            scene.sent = []
            composer.text = "Câu một"
            composer.cursorPosition = 7
            scene.hold = true
            chat.submit()
            waitForRendering(chat)
            compare(composer.text, "")
            composer.text = "Câu hai"
            composer.cursorPosition = 7
            const tok2 = JSON.parse(scene.sent.find(r => r.indexOf("turn:") === 0).slice(5)).Token
            scene.world = { State: "ready", Turn: { Token: tok2, State: "refused", Reason: "start" } }
            scene.hold = false
            scene.flushHeld()
            tryCompare(chat, "pending", false, 2000)
            waitForRendering(chat)
            compare(find(chat, "pendingUserBubble"), null)
            compare(composer.text, "Câu một\n\nCâu hai", "refused turn must merge ahead of new draft")

            // 3. Helper not running and cannot start restores text and clears pending bubble.
            scene.sent = []
            composer.text = "Khi tắt"
            composer.cursorPosition = 7
            chat.serviceOwned = false
            chat.serviceChanged(false)
            scene.hold = true
            scene.errorFor = { "poll:": "org.freedesktop.systemd1.UnitMasked" }
            chat.submit()
            waitForRendering(chat)
            compare(composer.text, "")
            verify(find(chat, "pendingUserBubble") !== null)
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && chat.dockNoticeLines.length > 0, 2000)
            waitForRendering(chat)
            compare(find(chat, "pendingUserBubble"), null)
            compare(composer.text, "Khi tắt")

            // 4. Staged file before share consent keeps draft and opens consent question.
            scene.errorFor = ({})
            scene.world = { State: "ready", ShareAccepted: false, Items: [file] }
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryCompare(chat, "stagedCount", 1, 2000)
            composer.text = "Gửi kèm tệp"
            scene.hold = true
            scene.errorFor = { "turn:": "com.macosglass.IslandAI1.Error.ConsentRequired" }
            chat.submit()
            waitForRendering(chat)
            compare(find(chat, "pendingUserBubble"), null, "unconsented file turn must not show optimistic bubble before consent")
            compare(composer.text, "Gửi kèm tệp")
            scene.hold = false
            scene.flushHeld()
            tryCompare(chat, "shareNoticeMode", "consent", 2000)
            compare(composer.text, "Gửi kèm tệp")
        }

        function readyChat(fields) {
            scene.world = Object.assign({ Chat: "chat-a", Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "cũ", Message: 1 }
            ] }, fields)
            const chat = load(first)
            chat.warmedAt = Date.now()
            return chat
        }

        function startTurn(chat, state = "opening") {
            scene.hold = true
            composerOf(chat).text = "Câu một"
            chat.submit()
            const token = JSON.parse(requests("turn")[0].slice(5)).Token
            scene.world = Object.assign({}, scene.world, { State: state === "sent" ? "streaming" : "connecting",
                Turn: { Token: token, State: state } })
            scene.hold = false
            scene.flushHeld()
            compare(composerOf(chat).text, "")
            return token
        }

        function test_returnedEdit_data() {
            return ["loss", "reload", "protocol", "transport"].map(tag => ({ tag: tag }))
        }

        function test_returnedEdit(d) {
            let chat = readyChat({})
            const token = startTurn(chat)
            if (d.tag === "reload") {
                first.source = ""
                wait(0)
                chat = load(first)
            } else if (d.tag === "loss") {
                chat.serviceOwned = false
                chat.serviceChanged(false)
            } else if (d.tag === "protocol") {
                chat.protocolError()
            } else {
                chat.transportEnabled = false
                chat.transportEnabled = true
            }
            const c = composerOf(chat)
            compare(c.text, "Câu một")
            c.insert(c.text.length, " thêm")
            scene.world = Object.assign({}, scene.world, { State: "idle",
                Turn: { Token: token, State: "refused", Reason: "start" } })
            if (d.tag === "loss") {
                delete scene.world.Turn
                scene.world.Run = "c".repeat(32)
                chat.serviceOwned = true
                chat.serviceChanged(true)
            } else {
                chat.reconnect()
            }
            tryVerify(() => !chat.turnUnsettled && !chat.pending)
            compare(c.text, "Câu một thêm")
        }

        function test_equalNextText_data() {
            return [{ tag: "refused" }, { tag: "sent" }]
        }

        function test_equalNextText(d) {
            const chat = readyChat({})
            const token = startTurn(chat)
            const c = composerOf(chat)
            c.text = "Câu một"
            scene.world = Object.assign({}, scene.world, { State: "idle",
                Turn: { Token: token, State: d.tag } })
            chat.pollNow()
            tryVerify(() => !chat.turnUnsettled)
            c.insert(c.text.length, " nữa")
            compare(c.text, d.tag === "sent" ? "Câu một nữa" : "Câu một\n\nCâu một nữa")
        }

        function test_confirmWhileComposingLeavesNoStoredCopy() {
            const file = { ID: "f1", Kind: "text", Name: "ghi.txt", Bytes: 10 }
            const chat = readyChat({ ShareAccepted: false, Items: [file] })
            const c = composerOf(chat)
            scene.hold = true
            c.text = "Câu một"
            chat.submit()
            compare(c.text, "Câu một")
            chat.preedit = "gõ"
            scene.errorFor = { "turn:": "com.macosglass.IslandAI1.Error.ConsentRequired" }
            scene.hold = false
            scene.flushHeld()
            scene.errorFor = ({})
            const token = JSON.parse(requests("turn")[0].slice(5)).Token
            scene.world = Object.assign({}, scene.world, { State: "idle", ShareAccepted: true,
                Turn: { Token: token, State: "sent" } })
            chat.acceptShareNotice(false)
            tryVerify(() => requests("turn").length === 2 && !chat.pending)
            chat.preedit = ""
            wait(0)
            compare(c.text, "")
            compare(AiDraft.get("chat-a").text, "")
        }

        function test_questionWhileComposing_data() {
            const rows = []
            for (const kind of [
                { name: "consent", error: "ConsentRequired", accepted: false, warn: "" },
                { name: "secret", error: "SecretWarning", accepted: true, warn: "secret" }
            ]) {
                rows.push({ tag: kind.name + "-accept-sent", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "accept", outcome: "sent", endFirst: false, edit: "" })
                rows.push({ tag: kind.name + "-accept-end-before-refused", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "accept", outcome: "refused", endFirst: true, edit: "" })
                rows.push({ tag: kind.name + "-accept-edit-sent", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "accept", outcome: "sent", endFirst: false, edit: " thêm" })
                rows.push({ tag: kind.name + "-accept-edit-refused", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "accept", outcome: "refused", endFirst: false, edit: " thêm" })
                rows.push({ tag: kind.name + "-accept-second-sent", error: kind.error, accepted: true, warn: "",
                            second: true, action: "accept", outcome: "sent", endFirst: false, edit: " ba" })
                rows.push({ tag: kind.name + "-accept-second-refused", error: kind.error, accepted: true, warn: "",
                            second: true, action: "accept", outcome: "refused", endFirst: false, edit: " ba" })
                rows.push({ tag: kind.name + "-refuse-shown", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "refuse", outcome: "", endFirst: false, edit: "" })
                rows.push({ tag: kind.name + "-refuse-shown-edit", error: kind.error, accepted: kind.accepted, warn: kind.warn,
                            second: false, action: "refuse", outcome: "", endFirst: false, edit: " thêm" })
                rows.push({ tag: kind.name + "-refuse-second", error: kind.error, accepted: true, warn: "",
                            second: true, action: "refuse", outcome: "", endFirst: false, edit: " ba" })
            }
            return rows
        }

        function test_questionWhileComposing(d) {
            const file = { ID: "f1", Kind: "text", Name: "ghi.txt", Bytes: 10, Warn: d.warn }
            const chat = readyChat({ ShareAccepted: d.accepted, Items: [file] })
            const c = composerOf(chat)
            scene.hold = true
            c.text = "Câu một"
            chat.submit()
            compare(c.text, d.second ? "" : "Câu một")
            if (d.second)
                c.insert(0, "hai")
            chat.preedit = d.edit || "gõ"
            scene.errorFor = { "turn:": "com.macosglass.IslandAI1.Error." + d.error }
            scene.hold = false
            scene.flushHeld()
            scene.errorFor = ({})
            tryVerify(() => chat.shareNoticeOpen)
            const token = JSON.parse(requests("turn")[0].slice(5)).Token

            if (d.action === "refuse") {
                chat.closeShareNotice(true)
                compare(c.text, d.second ? "hai" : "Câu một")
                if (d.edit)
                    c.insert(c.text.length, d.edit)
                chat.preedit = ""
                wait(0)
                const want = d.second ? "Câu một\n\nhai" + d.edit : "Câu một" + d.edit
                compare(c.text, want)
                compare(AiDraft.get("chat-a").text, want)
                compare(AiDraft.sent, null)
                compare(AiDraft.drafts["chat-a"].returned, undefined)
                return
            }

            scene.world = Object.assign({}, scene.world, {
                State: d.endFirst ? "connecting" : "idle",
                ShareAccepted: true,
                Turn: { Token: token, State: d.endFirst ? "opening" : d.outcome }
            })
            chat.acceptShareNotice(false)
            tryVerify(() => requests("turn").length === 2 && !chat.pending)
            compare(JSON.parse(requests("turn")[1].slice(5)).Text, "Câu một")
            compare(c.text, d.second ? "hai" : "Câu một")
            if (d.edit)
                c.insert(c.text.length, d.edit)
            chat.preedit = ""
            wait(0)
            if (d.endFirst) {
                compare(c.text, "")
                compare(AiDraft.get("chat-a").text, "")
                scene.world = Object.assign({}, scene.world, { State: "idle",
                    Turn: { Token: token, State: d.outcome, Reason: "start" } })
                chat.pollNow()
                tryVerify(() => !chat.turnUnsettled && !chat.pending)
                compare(c.text, "Câu một")
                compare(AiDraft.get("chat-a").text, "Câu một")
                return
            }
            const want = d.second
                ? (d.outcome === "refused" ? "Câu một\n\nhai" + d.edit : "hai" + d.edit)
                : (d.edit ? "Câu một" + d.edit : (d.outcome === "refused" ? "Câu một" : ""))
            compare(c.text, want)
            compare(AiDraft.get("chat-a").text, want)
            compare(AiDraft.sent, null)
        }

        function test_returnedUntouchedClearedAndEditedKept_data() {
            return [
                { tag: "stored-here", away: false, edit: false },
                { tag: "stored-away", away: true, edit: false },
                { tag: "edited-reload-sent", away: false, edit: true }
            ]
        }

        function test_returnedUntouchedClearedAndEditedKept(d) {
            let chat = readyChat({})
            const token = startTurn(chat)
            if (d.edit) {
                first.source = ""
                wait(0)
                chat = load(first)
                const c = composerOf(chat)
                compare(c.text, "Câu một")
                c.insert(c.text.length, " thêm")
                scene.world = Object.assign({}, scene.world, { State: "streaming",
                    Turn: { Token: token, State: "sent" },
                    Blocks: scene.world.Blocks.concat([{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu một", Message: 2 }]) })
                chat.pollNow()
                tryVerify(() => !chat.turnUnsettled && !chat.pending)
                compare(c.text, "Câu một thêm")
                return
            }
            if (d.away) {
                scene.world = Object.assign({}, scene.world, { View: 2, Chat: "chat-b", Blocks: [] })
                chat.openChat("chat-b")
                tryVerify(() => chat.viewedChat === "chat-b" && !chat.pending)
            }
            chat.serviceOwned = false
            chat.serviceChanged(false)
            scene.world = { State: "idle", View: 5, Run: "c".repeat(32), Chat: "", Blocks: [] }
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.pending)
            scene.world = { State: "idle", View: 6, Run: "c".repeat(32), Chat: "chat-a", Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "cũ", Message: 1 },
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu một", Message: 2 }
            ] }
            chat.openChat("chat-a")
            tryVerify(() => chat.viewedChat === "chat-a" && chat.hasHydrated && !chat.turnUnsettled && !chat.pending)
            compare(composerOf(chat).text, "")
            compare(AiDraft.get("chat-a").text, "")
        }

        function test_queuedSendWaitsForPage_data() {
            return [
                { tag: "visible-and-once" },
                { tag: "poll-refused" },
                { tag: "poll-refused-more" },
                { tag: "poll-stalled" },
                { tag: "poll-no-reply" }
            ]
        }

        function test_queuedSendWaitsForPage(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = readyChat({})
            const list = find(chat, "transcript")
            let panel = list.parent
            while (panel.said === undefined)
                panel = panel.parent
            scene.hold = true
            const b1 = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "cũ 1", Message: 1 }
            const b2 = { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "cũ 2", Message: 2 }
            scene.world = Object.assign({}, scene.world, { Chat: "chat-b", View: 2, Blocks: [b1], More: d.tag === "visible-and-once" || d.tag === "poll-refused-more" })
            chat.openChat("chat-b")
            scene.flushOne()
            compare(chat.viewedChat, "chat-b")
            verify(!chat.hasHydrated)
            const c = composerOf(chat)
            const sendBtn = find(chat, "aiSend")
            scene.sent = []
            panel.said = ""
            c.text = "Câu mới"
            c.cursorPosition = c.text.length
            chat.submit()
            waitForRendering(chat)

            // Wait is immediately visible to the owner and Send is locked.
            compare(c.text, "")
            verify(find(chat, "pendingUserBubble") !== null)
            compare(find(chat, "pendingUserText").text, "Câu mới")
            compare(find(chat, "sendingStatus").text, "Đang gửi…")
            compare(panel.said, "Đang gửi…")
            compare(sendBtn.enabled, false)
            chat.submit()
            compare(requests("turn").length, 0)
            compare(requests("poll").length, 1)

            if (d.tag === "visible-and-once") {
                // Page 1 arrives with More: true: bubble stays, turn still waits.
                scene.flushOne()
                waitForRendering(chat)
                verify(find(chat, "pendingUserBubble") !== null)
                compare(find(chat, "sendingStatus").text, "Đang gửi…")
                compare(requests("turn").length, 0)
                compare(requests("poll").length, 2)
                // Page 2 finishes the conversation: turn dispatches once with askedBefore = 2.
                scene.world = Object.assign({}, scene.world, { Blocks: [b1, b2], More: false })
                scene.flushOne()
                compare(requests("turn").length, 1)
                compare(chat.askedBefore, 2)
                const tok = JSON.parse(requests("turn")[0].slice(5)).Token
                scene.world = Object.assign({}, scene.world, { State: "streaming", Turn: { Token: tok, State: "sent" },
                    Blocks: [b1, b2, { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Câu mới", Message: 3 }] })
                scene.hold = false
                scene.flushHeld()
                chat.pollNow()
                tryVerify(() => !chat.turnUnsettled && !chat.pending && find(chat, "pendingUserBubble") === null)
                compare(requests("turn").length, 1)
                return
            }

            if (d.tag === "poll-refused") {
                scene.errorFor = { "poll:": "com.macosglass.IslandAI1.Error.InvalidAction" }
                scene.hold = false
                scene.flushHeld()
                tryVerify(() => !chat.pending && !chat.turnUnsettled, 1000)
                wait(100)
                compare(requests("poll").length, 1)
                compare(requests("turn").length, 0)
                compare(find(chat, "pendingUserBubble"), null)
                compare(c.text, "Câu mới")
                return
            }

            if (d.tag === "poll-refused-more") {
                scene.flushOne()
                scene.errorFor = { "poll:": "com.macosglass.IslandAI1.Error.InvalidAction" }
                scene.hold = false
                scene.flushHeld()
                tryVerify(() => !chat.pending && !chat.turnUnsettled, 1000)
                wait(100)
                compare(requests("turn").length, 0)
                compare(find(chat, "pendingUserBubble"), null)
                compare(c.text, "Câu mới")
                compare(chat.phase, "failed")
                return
            }

            if (d.tag === "poll-stalled") {
                scene.world = Object.assign({}, scene.world, { Blocks: [], More: true })
                scene.hold = false
                scene.flushHeld()
                tryVerify(() => !chat.pending && !chat.turnUnsettled, 1000)
                wait(100)
                compare(requests("turn").length, 0)
                compare(find(chat, "pendingUserBubble"), null)
                compare(c.text, "Câu mới")
                compare(chat.phase, "failed")
                return
            }

            scene.errorFor = { "poll:": "org.freedesktop.DBus.Error.NoReply" }
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending && !chat.turnUnsettled, 1000)
            compare(requests("turn").length, 0)
            compare(find(chat, "pendingUserBubble"), null)
            compare(c.text, "Câu mới")
            compare(chat.phase, "offline")
        }

        function test_retryKeepsNextDraft_data() {
            return [{ tag: "consent", error: "ConsentRequired" }, { tag: "secret", error: "SecretWarning" },
                    { tag: "refused", error: "ConsentRequired" }]
        }

        function test_retryKeepsNextDraft(d) {
            const file = { ID: "f1", Kind: "text", Name: "ghi.txt", Bytes: 10 }
            const chat = readyChat({ ShareAccepted: true, Items: [file] })
            const c = composerOf(chat)
            scene.hold = true
            c.text = "Câu một"
            chat.submit()
            c.insert(c.text.length, "hai")
            scene.errorFor = { "turn:": "com.macosglass.IslandAI1.Error." + d.error }
            scene.hold = false
            scene.flushHeld()
            scene.errorFor = ({})
            const token = JSON.parse(requests("turn")[0].slice(5)).Token
            scene.world = Object.assign({}, scene.world, { State: "connecting", Turn: { Token: token, State: "opening" } })
            chat.acceptShareNotice(false)
            tryVerify(() => requests("turn").length === 2 && !chat.pending)
            compare(JSON.parse(requests("turn")[1].slice(5)).Text, "Câu một")
            compare(c.text, "hai")
            c.insert(c.text.length, " ba")
            const refused = d.tag === "refused"
            scene.world = Object.assign({}, scene.world, { State: "idle",
                Turn: { Token: token, State: refused ? "refused" : "sent" } })
            chat.pollNow()
            tryVerify(() => !chat.turnUnsettled)
            compare(c.text, refused ? "Câu một\n\nhai ba" : "hai ba")
        }

        function test_sendBeforePageNoReply_data() {
            return [{ tag: "stored", stored: true }, { tag: "older", stored: false },
                    { tag: "unowned", stored: true }]
        }

        function test_sendBeforePageNoReply(d) {
            const chat = readyChat({})
            scene.hold = true
            scene.world = Object.assign({}, scene.world, { Chat: "chat-b", View: 2 })
            chat.openChat("chat-b")
            scene.flushOne()
            compare(chat.viewedChat, "chat-b")
            verify(!chat.hasHydrated)
            const c = composerOf(chat)
            c.text = "cũ"
            chat.submit()
            while (!requests("turn").length && scene.held.length)
                scene.flushOne()
            compare(requests("turn").length, 1)
            c.text = "mới"
            if (d.tag === "unowned")
                chat.serviceOwned = false
            scene.errorFor = { "turn:": "org.freedesktop.DBus.Error.NoReply" }
            scene.flushHeld()
            chat.serviceOwned = false
            chat.serviceChanged(false)
            if (d.stored)
                scene.world.Blocks.push({ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "cũ", Message: 2 })
            scene.world = Object.assign({}, scene.world, { View: 5, Run: "c".repeat(32) })
            scene.hold = false
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => chat.hasHydrated && !chat.turnUnsettled && !chat.pending)
            compare(c.text, d.stored ? "mới" : "cũ\n\nmới")
            compare(chat.askedBefore, 1)
        }

        function test_refusalKeepsBothTexts_data() {
            return ["first", "second", "reload", "transport", "assigned"].map(tag => ({ tag: tag }))
        }

        function test_refusalKeepsBothTexts(d) {
            let chat = readyChat(d.tag === "assigned" ? { Chat: "", Blocks: [] } : {})
            const token = startTurn(chat)
            const ime = d.tag === "first" || d.tag === "second"
            composerOf(chat).text = ime ? (d.tag === "first" ? "" : "xin ") : "xin chào"
            if (ime) {
                chat.preedit = "chào"
                compare(chat.composing, true)
            }
            scene.world = Object.assign({}, scene.world, { State: "idle",
                Chat: d.tag === "assigned" ? "chat-n" : "chat-a",
                Turn: { Token: token, State: "refused", Reason: "start" } })
            if (d.tag === "reload") {
                first.source = ""
                wait(0)
                chat = load(first)
            } else if (d.tag === "transport") {
                chat.transportEnabled = false
                chat.transportEnabled = true
                chat.reconnect()
            } else {
                chat.pollNow()
            }
            tryVerify(() => chat.sendingTurn === null && !chat.pending)
            if (ime) {
                compare(composerOf(chat).text, d.tag === "first" ? "" : "xin ")
                composerOf(chat).text += "chào"
                chat.preedit = ""
                wait(0)
            }
            const want = "Câu một\n\n" + (d.tag === "first" ? "chào" : "xin chào")
            compare(composerOf(chat).text, want)
            compare(Object.keys(AiDraft.drafts), [scene.world.Chat])
            compare(AiDraft.get(scene.world.Chat).text, want)
        }

        function test_droppedTurn_data() {
            return [{ tag: "disconnect" }, { tag: "queue" }, { tag: "transport" }]
        }

        function test_droppedTurn(d) {
            const chat = readyChat({ Chat: "", Blocks: [] })
            scene.hold = true
            chat.pollNow()
            const c = composerOf(chat)
            c.text = "Câu một"
            chat.submit()
            compare(c.text, "")
            verify(chat.turnQueued)
            if (d.tag !== "disconnect") {
                c.text = "Câu hai"
                if (d.tag === "queue")
                    chat.setQueue([])
                else
                    chat.transportEnabled = false
            } else {
                scene.turns = { logout: { State: "disconnected" } }
                chat.enqueue("logout")
            }
            scene.hold = false
            scene.flushHeld()
            tryVerify(() => !chat.pending)
            compare(c.text, d.tag !== "disconnect" ? "Câu một\n\nCâu hai" : "Câu một")
            compare(requests("turn").length, 0)
            compare(chat.sendingTurn, null)
        }

        function test_storedTurnStaysOutOfDraft_data() {
            return [{ tag: "opening" }, { tag: "sent" }, { tag: "transport" }]
        }

        function test_storedTurnStaysOutOfDraft(d) {
            const chat = readyChat({})
            startTurn(chat, d.tag === "transport" ? "opening" : d.tag)
            composerOf(chat).text = "Câu hai"
            if (d.tag === "transport")
                chat.transportEnabled = false
            else {
                chat.serviceOwned = false
                chat.serviceChanged(false)
            }
            compare(composerOf(chat).text, "Câu hai")
            scene.world = { View: 5, Chat: "chat-a", Run: "c".repeat(32), Blocks: scene.world.Blocks.concat([
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu một", Message: 2 }
            ]) }
            if (d.tag === "transport") {
                chat.transportEnabled = true
                chat.reconnect()
            } else {
                chat.serviceOwned = true
                chat.serviceChanged(true)
            }
            tryVerify(() => chat.hasHydrated && !chat.pending && !chat.turnUnsettled)
            compare(composerOf(chat).text, "Câu hai")
            chat.submit()
            compare(JSON.parse(requests("turn")[1].slice(5)).Text, "Câu hai")
        }

        function test_sendFromAbove() {
            const blocks = []
            for (let i = 1; i < 40; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: "user", Kind: "text", Text: "câu " + i, Message: i })
            const chat = readyChat({ Blocks: blocks })
            const list = find(chat, "transcript")
            waitForRendering(chat)
            list.contentY = list.originY
            let panel = list.parent
            while (panel.said === undefined)
                panel = panel.parent
            tryCompare(panel, "atTail", false)
            const token = startTurn(chat)
            waitForRendering(chat)
            const b = find(chat, "pendingUserBubble")
            const y = b.mapToItem(list, 0, 0).y
            verify(y >= 0 && y + b.height <= list.height, "bubble y=" + y + " h=" + b.height + " view=" + list.height + " gap=" + panel.endGap() + " atTail=" + panel.atTail + " foot=" + list.footerItem.height)
            compare(panel.said, "Đang gửi…")
            panel.said = ""
            list.contentY = list.originY
            scene.world = Object.assign({}, scene.world, { State: "streaming", Turn: { Token: token, State: "sent" } })
            chat.pollNow()
            tryCompare(chat, "phase", "streaming")
            waitForRendering(chat)
            compare(panel.atTail, false)
            compare(panel.said, "")
        }

        function test_pollStartsOver_data() {
            return [{ tag: "reset" }, { tag: "refused" }]
        }

        function test_pollStartsOver(d) {
            const chat = readyChat({ State: "streaming" })
            compare(chat.cursor, "1:0")
            scene.sent = []
            if (d.tag === "reset") {
                scene.world = { Reset: true, Chat: "chat-a", Blocks: [
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "mới", Message: 2 }
                ] }
                chat.cursor = "9:0"
                chat.pollNow()
                tryCompare(chat, "phase", "ready")
                tryVerify(() => findAll(chat, "blockText").some(b => b.text === "mới"))
                compare(findAll(chat, "userBubble").length, 1)
                compare(chat.cursor, "1:0")
            } else {
                scene.errorFor = { "poll:": "com.macosglass.IslandAI1.Error.InvalidAction" }
                chat.pollNow()
                tryCompare(chat, "phase", "failed", 1000)
                wait(150)
                compare(requests("poll"), ["poll:edit:1:1:0", "poll:edit:1:0:0"])
            }
        }

        function test_send_button_hover_and_pressed_look_data() {
            return [
                { tag: "light", dark: false },
                { tag: "dark", dark: true }
            ]
        }

        function test_send_button_hover_and_pressed_look(row) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            scene.world = { State: "ready", Model: "gemini-4-hydrogen" }
            const chat = load(first)
            chat.palette.window = row.dark ? "#161a22" : "#f5f7fa"
            const composer = composerOf(chat)
            const sendBtn = find(chat, "aiSend")
            verify(composer !== null && sendBtn !== null)

            // Disabled: no accent fill and unchanged on hover.
            composer.text = ""
            waitForRendering(chat)
            const disabledColor = sendBtn.background.color.toString()
            verify(Qt.colorEqual(disabledColor, chat.theme.panel))

            // Enabled idle: accent fill.
            composer.text = "Xin chào"
            waitForRendering(chat)
            mouseMove(chat, 2, 2)
            wait(20)
            const idleColor = sendBtn.background.color.toString()
            verify(Qt.colorEqual(idleColor, chat.theme.accent), row.tag + ": idle must equal accent, got " + idleColor)

            // Hovered: visible change from idle.
            mouseMove(sendBtn, sendBtn.width / 2, sendBtn.height / 2)
            tryCompare(sendBtn, "hovered", true, 1000)
            waitForRendering(chat)
            const hoverColor = sendBtn.background.color.toString()
            verify(!Qt.colorEqual(hoverColor, idleColor), row.tag + ": hovered send button must differ from idle " + idleColor)

            // Pressed: visible change from both idle and hovered.
            scene.hold = true
            mousePress(sendBtn, sendBtn.width / 2, sendBtn.height / 2)
            tryCompare(sendBtn, "down", true, 1000)
            waitForRendering(chat)
            const downColor = sendBtn.background.color.toString()
            verify(!Qt.colorEqual(downColor, idleColor), row.tag + ": pressed send button must differ from idle")
            verify(!Qt.colorEqual(downColor, hoverColor), row.tag + ": pressed send button must differ from hover")
            mouseMove(chat, 2, 2)
            mouseRelease(chat, 2, 2)
            scene.hold = false
            scene.flushHeld()
        }
    }
}
