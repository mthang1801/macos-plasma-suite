import QtQuick
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

Item {
    id: scene
    width: 660
    height: 540
    Loader { id: tab; width: 366; height: 350 }
    property var sent: []
    property var turn: null
    property bool editing: false
    property bool answering: false
    property var queueRows: []
    property var blocks: null
    readonly property string chatId: "a".repeat(32)
    readonly property string original: "Câu cũ đầu"

    Component {
        id: reply
        QtObject {
            property bool isError: false
            property string value
        }
    }

    property var fakeBus: ({
        asyncCall: (msg, resolve) => {
            const req = msg.arguments[0]
            scene.sent.push(req)
            const v = {
                State: "ready", Used: 0, Model: "gemini-4-hydrogen", View: 1,
                Chat: scene.chatId, Access: "open", Rev: 1, Run: "1".repeat(32),
                Lazy: true, Unlimited: true, Desktop: true, ShareAccepted: true, Items: []
            }
            if (req.startsWith("history:")) {
                v.Rows = [{ ID: scene.chatId, Title: scene.original, Model: "Hydrogen",
                            Time: "14:32", Group: "today", Pinned: false, State: "current" }]
                v.Next = ""
                v.Total = 1
                v.Archived = 0
            } else if (req.startsWith("poll:")) {
                const pageBlocks = scene.blocks !== null ? scene.blocks : [
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: scene.original, Message: 2, Editable: true }
                ]
                v.CanEdit = true
                v.Next = pageBlocks.length + ":0"
                v.More = false
                v.Blocks = req.endsWith(":0:0") ? pageBlocks : []
            } else if (req.startsWith("edit:")) {
                scene.editing = true
            } else if (req === "edit-end") {
                scene.editing = false
            } else if (req.startsWith("queue:")) {
                const body = JSON.parse(req.slice(6))
                scene.queueRows = scene.queueRows.concat([{ Token: body.Token, Text: body.Text, Files: (body.Items || []).length }])
                v.Queue = scene.queueRows.slice()
            } else if (req.startsWith("queue-drop:")) {
                const tok = req.slice("queue-drop:".length)
                const idx = scene.queueRows.findIndex(r => r.Token === tok)
                const dropped = idx >= 0 ? scene.queueRows.splice(idx, 1)[0] : null
                v.Queue = scene.queueRows.slice()
                if (dropped)
                    v.Dropped = { Token: dropped.Token, Text: dropped.Text }
            } else if (req.startsWith("turn:")) {
                scene.turn = { Token: JSON.parse(req.slice(5)).Token, State: "sent" }
                scene.editing = false
            }
            if (scene.editing) {
                v.Editing = { Message: 2, Files: false }
                if (req.startsWith("edit:"))
                    v.Editing.Text = scene.original
            }
            if (scene.answering) {
                v.State = "streaming"
                v.CanQueue = true
                v.Live = scene.chatId
            }
            if (scene.turn)
                v.Turn = scene.turn
            Qt.callLater(() => resolve(reply.createObject(scene, { value: JSON.stringify(v) })))
        }
    })

    TestCase {
        id: trial
        name: "RealIme"
        when: windowShown

        property var chat
        property var c
        property int imeNo: 0
        property var outgoing: []
        property int commits: 0
        property string mode
        Timer {
            id: late
            interval: 20
            property string word
            onTriggered: if (trial.c) Qt.callLater(trial.post, "", word, true)
        }

        function init() {
            AiDraft.clear()
            scene.sent = []
            scene.turn = null
            scene.answering = false
            scene.editing = false
            scene.queueRows = []
            scene.blocks = null
            commits = 0
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            chat = tab.item
            chat.availableHeight = tab.height
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            Window.window.requestActivate()
            tryVerify(() => Window.window.active && chat.hasHydrated && !chat.pending, 1000)
            waitForPolish(chat)
            c = composerOf(chat)
            c.forceActiveFocus()
            chat.commitInput = () => {
                ++commits
                Qt.inputMethod.commit()
                if (mode === "sync")
                    ime("", c.preeditText, true)
                if (mode === "late") {
                    late.word = c.preeditText
                    late.restart()
                }
            }
        }

        function cleanup() {
            if (chat)
                chat.commitInput = () => {}
            late.stop()
            tab.source = ""
            tab.visible = true
            wait(0)
            AiDraft.clear()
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

        // Replies target the same box even if the pencil or hide moved focus.
        function post(pre, com, reply) {
            const x = new XMLHttpRequest()
            // Keep the request alive until Qt has written the event file.
            outgoing.push(x)
            x.open("PUT", Qt.resolvedUrl("events/") + (++imeNo), true)
            const units = text => text.split("").map(ch => ch.charCodeAt(0)).join(" ")
            x.send((reply ? "=" : "+") + units(pre) + "|" + units(com) + "\n")
        }

        function ime(pre, com = "", reply = false) {
            if (!reply)
                verify(c.activeFocus)
            post(pre, com, reply)
            for (let i = 0; i < 100 && c.preeditText !== pre; ++i)
                wait(2)
            compare(c.preeditText, pre)
            compare(c.inputMethodComposing, true)
        }

        function methods(rows) {
            const out = []
            for (const method of ["never", "late", "sync"])
                for (const row of rows)
                    out.push(Object.assign({}, row, { tag: method + "/" + row.tag, method }))
            return out
        }

        function turns() {
            return requests("turn:").map(r => {
                const t = JSON.parse(r.slice(5))
                return [t.Text, t.Edits || 0]
            })
        }

        function settled() {
            tryVerify(() => !chat.pending && !chat.turnUnsettled && !c.preeditText && !late.running,
                      mode === "late" ? 100 : 500)
            wait(5)
        }

        function edit() {
            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && find(chat, "aiEditStrip", true), 500)
            compare(c.text, scene.original)
            c.forceActiveFocus()
            c.cursorPosition = c.length
        }

        function test_history_search_limit_after_commit() {
            chat.openHistory()
            tryCompare(chat.historyPage, "rowCount", 1, 500)
            c = find(chat.historyPage, "aiHistorySearchInput")
            c.forceActiveFocus()
            c.text = "a".repeat(1021)
            c.cursorPosition = c.length
            ime("nay")
            // Trimming the field resets Qt's flag, so check it at commit time.
            let sticky = false
            c.preeditTextChanged.connect(() => {
                if (!c.preeditText && c.inputMethodComposing)
                    sticky = true
            })
            post("", "nay!")
            tryCompare(c, "preeditText", "", 300)
            verify(sticky)
            tryCompare(c, "text", "a".repeat(1021) + "nay", 300)
        }

        function test_history_data() {
            const rows = []
            for (const action of ["rename", "keypad", "cancel", "search"]) {
                rows.push({ tag: action + "/committed", action, method: "never" })
                rows.push(...methods([{ tag: action + "/underlined", action, underlined: true }]))
            }
            return rows
        }

        function test_history(d) {
            mode = d.method
            chat.openHistory()
            const page = chat.historyPage
            tryCompare(page, "rowCount", 1, 500)
            const search = d.action === "search"
            if (!search)
                page.beginRename(scene.chatId)
            c = find(page, search ? "aiHistorySearchInput" : "aiHistoryRenameInput")
            tryCompare(c, "activeFocus", true, 500)
            ime("hôm")
            ime("", "hôm ")
            ime("nay")
            if (!d.underlined)
                ime("", "nay")
            const save = d.action === "rename" || d.action === "keypad"
            keyClick(save ? (d.action === "keypad" ? Qt.Key_Enter : Qt.Key_Return) : Qt.Key_Escape)
            if (d.underlined) {
                tryCompare(c, "preeditText", "", 300)
                compare(commits, 1)
                if (!save) {
                    compare(c.text, "hôm nay")
                    compare(page.editingRowId, search ? "" : scene.chatId)
                    keyClick(Qt.Key_Escape)
                }
            }
            if (save) {
                tryCompare(page, "editingRowId", "", 400)
                wait(10)
                compare(requests("chat-rename:").map(r => JSON.parse(r.slice(12))),
                        [{ ID: scene.chatId, Title: "hôm nay" }])
            } else {
                compare(page.editingRowId, "")
                compare(chat.historyOpen, true)
                compare(requests("chat-rename:"), [])
                if (search) {
                    compare(c.text, "")
                    keyClick(Qt.Key_Escape)
                    compare(chat.historyOpen, false)
                }
            }
        }

        function test_queue_data() {
            return test_send_data().filter(d => !d.correction)
        }

        function test_queue(d) {
            mode = d.method
            scene.answering = true
            scene.turn = { Token: "A", State: "sent" }
            chat.pollNow()
            tryCompare(chat, "phase", "streaming")
            ime("Thời")
            ime("", "Thời ")
            if (d.end !== "committed")
                ime("tiết")
            if (d.end === "ime-commits-on-key")
                ime("", "tiết")
            if (d.how === "click")
                mouseClick(find(chat, "aiSend"))
            else
                keyClick(d.how === "enter" ? Qt.Key_Return : Qt.Key_Enter)
            compare(commits, d.end === "underlined" ? 1 : 0)
            if (commits && mode !== "sync") {
                compare(requests("queue:"), [])
                compare(c.preeditText, "tiết")
            } else {
                compare(requests("queue:").length, 1)
            }
            settled()
            compare(requests("queue:").length, 1)
            const q = JSON.parse(requests("queue:")[0].slice(6))
            compare(q.After, "A")
            compare(q.Text, "Thời " + (d.end === "committed" ? "" : "tiết"))
            compare(c.text + c.preeditText, "")
            compare(requests("cancel").length, 0)
            compare(turns(), [])
            compare(findAll(chat, "queuedMessage", true).length, 1)
            ime("mai")
            compare(c.text + c.preeditText, "mai")
        }

        function test_queue_recover_preserves_preedit() {
            mode = "never"
            scene.answering = true
            scene.turn = { Token: "A", State: "sent" }
            chat.pollNow()
            tryCompare(chat, "phase", "streaming")
            ime("Tin")
            ime("", "Tin ")
            ime("một")
            keyClick(Qt.Key_Return)
            settled()
            compare(findAll(chat, "queuedMessage", true).length, 1)

            // Queue a second message, then lose helper while user has an underlined IME word.
            ime("Tin")
            ime("", "Tin ")
            ime("hai")
            keyClick(Qt.Key_Return)
            settled()
            compare(findAll(chat, "queuedMessage", true).length, 2)

            ime("đang ")
            ime("", "đang ")
            ime("gõ")
            compare(c.preeditText, "gõ")
            chat.serviceChanged(false)
            // Underlined word stays intact while composing; recovered texts prepend on commit.
            compare(c.preeditText, "gõ")
            compare(c.text, "đang ")
            post("", "gõ")
            tryCompare(c, "preeditText", "", 300)
            tryCompare(c, "text", "Tin một\n\nTin hai\n\nđang gõ", 500)
            compare(findAll(chat, "queuedMessage", true).length, 0)
        }

        function test_send_data() {
            const out = []
            for (const how of ["enter", "keypad", "click"])
                for (const correction of [false, true])
                    for (const end of ["committed", "underlined", "ime-commits-on-key"])
                        out.push({ tag: how + (correction ? "/edit/" : "/new/") + end, how, correction, end })
            return methods(out)
        }

        function test_send(d) {
            mode = d.method
            if (d.correction)
                edit()
            const before = c.text
            for (const word of ["Thời", "tiết"]) {
                ime(word)
                ime("", word + " ")
            }
            if (d.end !== "committed")
                ime("nay")
            if (d.end === "ime-commits-on-key")
                ime("", "nay")
            const want = before + "Thời tiết " + (d.end === "committed" ? "" : "nay")
            if (d.how === "click")
                mouseClick(find(chat, "aiSend"))
            else
                keyClick(d.how === "enter" ? Qt.Key_Return : Qt.Key_Enter)
            compare(commits, d.end === "underlined" ? 1 : 0)
            if (commits && mode !== "sync") {
                compare(turns(), [])
                compare(c.preeditText, "nay")
            } else {
                compare(turns().length, 1)
            }
            settled()
            compare(turns(), [[want, d.correction ? 2 : 0]])
            compare(c.text + c.preeditText, "")
            ime("mai")
            compare(c.text + c.preeditText, "mai")
            compare(turns().length, 1)
        }

        function test_position_data() {
            return methods([
                { tag: "alone", text: "", at: 0, want: "nay" },
                { tag: "middle", text: "hôm  nhé", at: 4, want: "hôm nay nhé" },
                { tag: "lines", text: "mai\nhôm  nhé\nsau", at: 8, want: "mai\nhôm nay nhé\nsau" },
                { tag: "selection", text: "hôm qua nhé", at: 4, selection: 7, want: "hôm nay nhé" }
            ])
        }

        function test_position(d) {
            mode = d.method
            c.text = d.text
            c.cursorPosition = d.at
            if (d.selection)
                c.select(d.at, d.selection)
            ime("nay")
            mouseClick(find(chat, "aiSend"))
            settled()
            compare(turns(), [[d.want, 0]])
            compare(c.text, "")
        }

        function test_shift_enter_after_word_data() {
            return methods([{ tag: "committed" }, { tag: "underlined", underlined: true }])
        }

        function test_shift_enter_after_word(d) {
            mode = d.method
            edit()
            ime(" tiết")
            if (!d.underlined)
                ime("", " tiết")
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            settled()
            compare(c.text, scene.original + " tiết\n")
            compare(turns(), [])
            ime("nay")
            keyClick(Qt.Key_Return)
            settled()
            compare(turns(), [[scene.original + " tiết\nnay", 2]])
        }

        function test_leave_data() {
            return methods(["pencil", "cancel", "escape", "hide", "destroy", "twice"].map(tag => ({ tag, action: tag })))
        }

        function test_leave(d) {
            mode = d.method
            c.text = "hôm "
            c.cursorPosition = 4
            if (d.action === "cancel" || d.action === "escape")
                edit()
            ime("nay")
            if (d.action === "destroy") {
                tab.source = ""
                wait(0)
                compare(AiDraft.get(scene.chatId).text, "hôm nay")
                return
            }
            if (d.action === "hide") {
                tab.visible = false
                compare(AiDraft.get(scene.chatId).text, "hôm nay")
                wait(65)
                compare(AiDraft.get(scene.chatId).text, "hôm nay")
                tab.visible = true
                settled()
                compare(c.text, "hôm nay")
                compare(c.cursorPosition, 7)
            } else if (d.action === "twice") {
                keyClick(Qt.Key_Return)
                settled()
                compare(c.text, "")
                keyClick(Qt.Key_A)
                ime("mai")
                mouseClick(find(chat, "aiSend"))
                settled()
                compare(turns(), [["hôm nay", 0], ["amai", 0]])
                compare(c.text, "")
                return
            } else if (d.action === "pencil") {
                edit()
                compare(AiDraft.aside[scene.chatId].text, "hôm nay")
            } else {
                if (d.action === "escape") {
                    keyClick(Qt.Key_Escape)
                    settled()
                    compare(c.text, scene.original + "nay")
                    compare(requests("edit-end"), [])
                    compare(c.canUndo, true)
                    c.undo()
                    compare(c.text, scene.original)
                    keyClick(Qt.Key_Escape)
                } else {
                    mouseClick(find(find(chat, "aiEditStrip"), "aiStripAction"))
                }
                settled()
                compare(requests("edit-end").length, 1)
                compare(c.text, "hôm ")
            }
            compare(commits, 1)
            compare(c.preeditText, "")
            compare(turns(), [])
        }

        function test_arrow_undo_redo_respects_real_preedit_data() {
            return [{ tag: "up-undo" }, { tag: "down-redo" }]
        }

        function test_arrow_undo_redo_respects_real_preedit(d) {
            mode = "never"
            // Commit a real IME word so Qt undo history exists and inputMethodComposing stays sticky.
            ime("một")
            ime("", "một ")
            compare(c.text, "một ")
            compare(c.preeditText, "")
            compare(c.inputMethodComposing, true)
            verify(c.canUndo, "committed IME word must create a Qt undo unit")

            if (d.tag === "up-undo") {
                // While a real underlined preedit word is active, plain Up must not undo.
                ime("hai")
                compare(c.preeditText, "hai")
                keyClick(Qt.Key_Up)
                compare(c.text, "một ", "Up during active preedit must not undo committed text")
                compare(c.canRedo, false, "Up during active preedit must not create redo")
                compare(turns(), [])
                compare(requests("queue:"), [])
                compare(requests("edit:"), [])

                // Commit the word: preeditText is empty while inputMethodComposing stays sticky true.
                ime("", "hai")
                compare(c.text, "một hai")
                compare(c.preeditText, "")
                compare(c.inputMethodComposing, true)

                // Plain Up after commit must undo even though inputMethodComposing is still true.
                keyClick(Qt.Key_Up)
                verify(c.text !== "một hai", "Up after IME commit must undo even with sticky inputMethodComposing")
                compare(c.canRedo, true)
            } else {
                // Stage redo availability from a real IME commit.
                c.undo()
                compare(c.text, "")
                compare(c.canRedo, true)

                // While a real underlined preedit word is active with redo available, plain Down must not redo.
                ime("ba")
                compare(c.preeditText, "ba")
                keyClick(Qt.Key_Down)
                compare(c.text, "", "Down during active preedit must not redo")
                compare(turns(), [])
                compare(requests("queue:"), [])
                compare(requests("edit:"), [])

                // Cancel preedit and verify plain Down redoes once preeditText is empty.
                ime("", "")
                compare(c.preeditText, "")
                compare(c.inputMethodComposing, true)
                verify(c.canRedo, "cancelling empty preedit must preserve redo availability")
                keyClick(Qt.Key_Down)
                compare(c.text, "một ", "Down after preedit ends must redo")
            }
            compare(turns(), [])
            compare(requests("queue:"), [])
            compare(requests("edit:"), [])
        }

        function test_arrow_recall_respects_real_preedit() {
            mode = "never"
            scene.blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ đầu", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp 1", Message: 3, Status: "done" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ hai", Message: 4, Editable: true },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp 2", Message: 5, Status: "done" }
            ]
            tab.source = ""
            wait(0)
            AiDraft.clear()
            scene.sent = []
            tab.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            chat = tab.item
            chat.availableHeight = tab.height
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            tryVerify(() => Window.window.active && chat.hasHydrated && !chat.pending, 1000)
            waitForPolish(chat)
            c = composerOf(chat)
            c.forceActiveFocus()
            compare(c.text, "")

            // 1. Active real IME preedit on empty composer must block entering recall.
            ime("xin")
            compare(c.preeditText, "xin")
            compare(chat.composing, true)
            keyClick(Qt.Key_Up)
            compare(c.text, "", "Up during active real preedit must not enter recall")
            compare(c.preeditText, "xin", "real preedit must stay intact")

            // 2. Cancelling preedit leaves sticky inputMethodComposing === true, but plain Up must enter recall.
            ime("", "")
            compare(c.preeditText, "")
            compare(c.inputMethodComposing, true)
            compare(chat.composing, false)
            keyClick(Qt.Key_Up)
            compare(c.text, "Câu cũ hai", "Up after real preedit ends must recall latest confirmed message")

            // 3. Active real preedit while browsing recall must block both Up (older) and Down (exit).
            ime("gõ")
            compare(c.preeditText, "gõ")
            compare(chat.composing, true)
            keyClick(Qt.Key_Up)
            compare(c.text, "Câu cũ hai", "Up during real preedit while browsing must not step older")
            keyClick(Qt.Key_Down)
            compare(c.text, "Câu cũ hai", "Down during real preedit while browsing must not exit recall")

            // 4. Cancelling real preedit resumes recall stepping even with sticky inputMethodComposing.
            ime("", "")
            compare(c.preeditText, "")
            compare(c.inputMethodComposing, true)
            compare(AiDraft.get(scene.chatId).text, "", "cancelled real preedit during recall must not leak text into AiDraft")
            keyClick(Qt.Key_Up)
            compare(c.text, "Câu cũ đầu", "Up after preedit ends must step to older message")
            keyClick(Qt.Key_Down)
            compare(c.text, "Câu cũ hai")
            keyClick(Qt.Key_Down)
            compare(c.text, "", "Down past newest recalled message must unwind to empty")

            // 5. Committing a real IME word into recalled text exits browse without auto-send.
            keyClick(Qt.Key_Up)
            compare(c.text, "Câu cũ hai")
            ime(" mới")
            ime("", " mới")
            compare(c.preeditText, "")
            compare(c.text, "Câu cũ hai mới", "committing real IME word into recalled text must keep combined text")
            compare(chat.recallBrowsing, false, "committing real IME word must exit recall browse")
            keyClick(Qt.Key_Down)
            compare(c.text, "Câu cũ hai mới", "Down after IME commit must not resume recall browse")
            compare(turns(), [])
            compare(requests("queue:"), [])
            compare(requests("edit:"), [])
        }
    }
}
