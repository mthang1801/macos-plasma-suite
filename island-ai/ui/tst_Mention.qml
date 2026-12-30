import QtQuick
import QtQuick.Controls as C
import QtQuick.Dialogs as Dialogs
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
    property int destroyedChats: 0
    property int destroyedOverlays: 0
    property bool autoAnswerPolls: false
    property int foldersRequestedCount: 0

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
            Component.onDestruction: scene.destroyedReplies += 1
        }
    }

    Component {
        id: chatSentinel
        QtObject {
            Component.onDestruction: scene.destroyedChats += 1
        }
    }

    Component {
        id: overlaySentinel
        QtObject {
            Component.onDestruction: scene.destroyedOverlays += 1
        }
    }

    function flushHeldReplies() {
        const list = scene.heldCallbacks.slice()
        scene.heldCallbacks = []
        for (let i = 0; i < list.length; ++i)
            list[i]()
    }

    function flushOneReply() {
        if (scene.heldCallbacks.length === 0)
            return false
        const fn = scene.heldCallbacks.shift()
        fn()
        return true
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
            if (scene.autoAnswerPolls && req.indexOf("poll:") === 0) {
                const pReply = replyObj.createObject(scene, {
                    isError: false,
                    value: JSON.stringify({
                        State: "ready",
                        Model: "gemini-4-hydrogen-medium",
                        Used: 0,
                        Next: "0:0",
                        More: false,
                        Blocks: null,
                        Delta: ""
                    }),
                    error: ({ name: "" })
                })
                Qt.callLater(function() { resolve(pReply) })
                return
            }
            scene.sentRequests.push(req)
            const next = scene.queuedReplies.shift() || scene.unchanged(req)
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
        width: 368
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

    TestCase {
        name: "Mention"
        when: windowShown

        // Views make their delegates, and layouts place them, in polishes that no
        // fixed wait promises.
        function waitUntilLaidOut() {
            let top = popupLayout
            while (top.parent)
                top = top.parent
            const owes = item => isPolishScheduled(item) || Array.prototype.some.call(item.children, owes)
            tryVerify(() => !owes(top), 1000)
        }

        function init() {
            AiDraft.clear()
            scene.holdReplies = false
            scene.autoAnswerPolls = true
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.lastState = null
            scene.destroyedReplies = 0
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            scene.foldersRequestedCount = 0
            host.visible = true
            host.width = 368
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            if (Window.window)
                Window.window.requestActivate()
        }

        function cleanup() {
            scene.holdReplies = false
            scene.autoAnswerPolls = false
            scene.heldCallbacks = []
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            AiDraft.clear()
            scene.sentRequests = []
            scene.queuedReplies = []
            if (Window.window)
                Window.window.requestActivate()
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

        function loadChat(availH, transportOn) {
            loader.Layout.preferredHeight = availH > 350 ? availH : -1
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: Boolean(transportOn),
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            const chat = loader.item
            chat.availableHeight = availH
            chat.foldersRequested.connect(function() { scene.foldersRequestedCount += 1 })
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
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

        function findAll(node, pred, out, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                findAll(node.contentItem, pred, out, seen, includeHidden)
            if (node.footerItem)
                findAll(node.footerItem, pred, out, seen, includeHidden)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findAll(node.data[i], pred, out, seen, includeHidden)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen, includeHidden)
            return out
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

        function allTexts(node) {
            return findAll(node, n => n instanceof Text && n.visible && String(n.text).length > 0, [], [], false)
                .map(n => String(n.text))
        }

        function colorHex(c) {
            function h2(v) {
                const n = Math.max(0, Math.min(255, Math.round(v * 255)))
                return (n < 16 ? "0" : "") + n.toString(16)
            }
            return "#" + h2(c.r) + h2(c.g) + h2(c.b)
        }

        function baseView(state, used, items) {
            return {
                State: state || "ready",
                Model: "gemini-4-hydrogen-medium",
                Used: used || 0,
                Items: items !== undefined ? items : []
            }
        }

        function findReply(folders, matches, partial) {
            const obj = baseView("ready", 0)
            obj.Folders = folders
            obj.Matches = matches
            obj.Partial = Boolean(partial)
            return JSON.stringify(obj)
        }

        function foldersReply(folders) {
            const obj = baseView("ready", 0)
            obj.Folders = folders
            return JSON.stringify(obj)
        }

        function sampleFolders7() {
            return [
                { ID: "f1", Name: "Báo cáo", Parent: "Kế toán" },
                { ID: "f2", Name: "Báo cáo", Parent: "Dự án" },
                { ID: "f3", Name: "Tài liệu", Parent: "" },
                { ID: "f4", Name: "Ảnh hội thảo", Parent: "" },
                { ID: "f5", Name: "Biên bản", Parent: "" },
                { ID: "f6", Name: "Mã nguồn", Parent: "" },
                { ID: "f7", Name: "Bản vẽ", Parent: "" }
            ]
        }

        function sampleMatches3() {
            return [
                { Folder: "f1", Rel: "2026/Báo cáo tháng 12.pdf", Name: "Báo cáo tháng 12.pdf" },
                { Folder: "f2", Rel: "Báo cáo tuần.txt", Name: "Báo cáo tuần.txt" },
                { Folder: "f3", Rel: "Mẫu báo cáo.pdf", Name: "Mẫu báo cáo.pdf" }
            ]
        }

        function threeCards() {
            return [
                { ID: "i1", Kind: "pdf", Name: "t1.pdf", Bytes: 4096, Warn: "", Thumb: "" },
                { ID: "i2", Kind: "text", Name: "t2.env", Bytes: 4096, Warn: "secret", Thumb: "" },
                { ID: "i3", Kind: "image", Name: "t3.png", Bytes: 4096, Warn: "", Thumb: "" }
            ]
        }

        function inside(chat, node, label) {
            const item = node.background ? node.background : node
            const top = item.mapToItem(chat, 0, 0).y
            verify(top >= 0 && top + item.height <= chat.height + 0.5,
                label + " leaves the panel: " + top + " + " + item.height + " > " + chat.height)
        }

        function setDraft(composer, text, cursor) {
            composer.text = text
            composer.cursorPosition = cursor !== undefined ? cursor : text.length
        }

        function test_trigger_rules_and_esc_suppression() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            verify(composer !== null)
            const mention = findByName(chat, "aiMention", [], true)
            verify(mention !== null, "aiMention popup must exist")
            compare(mention.opened, false)

            composer.forceActiveFocus()
            // a@b.com never opens.
            setDraft(composer, "a@b.com", 7)
            wait(20)
            compare(mention.opened, false, "a@b.com must not open @ popup")
            compare(composer.activeFocus, true)

            // @ at start opens and keeps focus + caret.
            setDraft(composer, "@", 1)
            tryCompare(mention, "opened", true, 500)
            compare(composer.activeFocus, true)
            compare(composer.cursorPosition, 1)

            // Spaces are allowed inside query.
            setDraft(composer, "@bao cao", 8)
            wait(20)
            compare(mention.opened, true)
            compare(composer.cursorPosition, 8)

            // 64 chars stays open; 65 chars closes.
            const q64 = "@" + "a".repeat(64)
            setDraft(composer, q64, q64.length)
            wait(20)
            compare(mention.opened, true, "64-char query must stay open")
            setDraft(composer, q64 + "b", q64.length + 1)
            wait(20)
            compare(mention.opened, false, "65-char query must close")

            // After space opens; line break closes; newline before @ opens.
            setDraft(composer, "Tóm tắt @bao", 12)
            tryCompare(mention, "opened", true, 500)
            setDraft(composer, "Tóm tắt @bao\ncao", 16)
            wait(20)
            compare(mention.opened, false, "line break inside query must close")
            setDraft(composer, "Dòng 1\n@bao", 11)
            tryCompare(mention, "opened", true, 500)

            // Cursor leaving @ closes it.
            composer.cursorPosition = 6
            wait(20)
            compare(mention.opened, false, "cursor before @ must close")
            composer.cursorPosition = 11
            tryCompare(mention, "opened", true, 500)

            // Esc closes the same @ and keeps it closed until deleted and retyped.
            keyClick(Qt.Key_Escape)
            tryCompare(mention, "opened", false, 500)
            compare(composer.activeFocus, true, "Esc must keep focus in composer")
            compare(composer.cursorPosition, 11, "Esc must keep caret")

            setDraft(composer, "Dòng 1\n@bao cao", 15)
            wait(20)
            compare(mention.opened, false, "same @ stays closed after Esc even when typing more")

            // Inserting text before suppressed @ shifts its position and still keeps it closed.
            setDraft(composer, "AB Dòng 1\n@bao cao", 18)
            wait(20)
            compare(mention.opened, false, "shifted same @ must stay closed after Esc")

            // Moving cursor away and back keeps same @ closed.
            composer.cursorPosition = 0
            wait(10)
            composer.cursorPosition = 18
            wait(20)
            compare(mention.opened, false, "re-entering same @ after Esc must stay closed")

            // Deleting the @ and typing it again opens it.
            setDraft(composer, "AB Dòng 1\nbao cao", 10)
            wait(10)
            setDraft(composer, "AB Dòng 1\n@bao cao", 11)
            tryCompare(mention, "opened", true, 500)

            // Deleting @ closes it and stops timer with zero requests sent.
            setDraft(composer, "AB Dòng 1\nbao cao", 10)
            wait(150)
            compare(mention.opened, false)
            compare(scene.sentRequests.length, 0, "closing before 120 ms must send no find:")
        }

        function test_debounce_ime_and_stale_reply_drop() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            verify(composer && mention)
            composer.forceActiveFocus()

            // Rapid typing sends ONE find: 120 ms after last change.
            setDraft(composer, "@", 1)
            wait(40)
            setDraft(composer, "@b", 2)
            wait(40)
            setDraft(composer, "@ba", 3)
            wait(40)
            compare(scene.sentRequests.length, 0, "must not dispatch before 120 ms debounce")
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["find:ba"])

            // Stale reply for find:b arriving after query changed to "bao" and find:bao replied must be dropped.
            const folders = [{ ID: "f1", Name: "Dự án", Parent: "" }]
            const chat2 = loadChat(350, false)
            chat2.transportEnabled = true
            chat2.phase = "ready"
            const comp2 = findComposer(chat2, [])
            const ment2 = findByName(chat2, "aiMention", [], true)
            comp2.forceActiveFocus()
            scene.sentRequests = []
            scene.heldCallbacks = []
            scene.queuedReplies = [
                { isError: false, value: findReply(folders, [{ Folder: "f1", Rel: "stale.pdf", Name: "stale.pdf" }], false) },
                { isError: false, value: findReply(folders, [{ Folder: "f1", Rel: "fresh.pdf", Name: "fresh.pdf" }], false) }
            ]

            setDraft(comp2, "@b", 2)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests[0], "find:b")

            // Change query to "bao" and wait >120 ms so find:bao queues behind in-flight find:b.
            setDraft(comp2, "@bao", 4)
            wait(160)
            // Now deliver stale reply for find:b!
            scene.flushOneReply()
            wait(20)
            verify(allTexts(ment2).indexOf("stale.pdf") === -1, "late reply for older query must be dropped")
            // find:bao was drained right after find:b completed.
            tryVerify(() => scene.sentRequests.length === 2, 500)
            compare(scene.sentRequests[1], "find:bao")
            scene.flushOneReply()
            wait(20)
            verify(allTexts(ment2).indexOf("fresh.pdf") !== -1, "reply matching current query must show")

            // IME composition does not close popup and does not send find:.
            verify(typeof chat2.updateMention === "function", "TrialChat must expose updateMention()")
            scene.sentRequests = []
            comp2.text = "@baon"
            comp2.cursorPosition = 5
            chat2.preedit = "gõ"
            compare(ment2.composing, true)
            wait(160)
            compare(ment2.opened, true, "composition must keep @ popup open")
            compare(scene.sentRequests.length, 0, "composition must not dispatch find:")
            // Exiting composition schedules find: after debounce.
            chat2.preedit = ""
            compare(ment2.composing, false)
            compare(scene.sentRequests.length, 0)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests[0], "find:baon")
        }

        function test_keyboard_pick_and_no_send() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            verify(composer && mention)

            // Untrusted file & folder names must render as Text.PlainText.
            const xssFile = "<b>x</b>.pdf"
            const xssFolder = "<i>dir</i>"
            const folders = [
                { ID: "f1", Name: "Báo cáo", Parent: "Kế toán" },
                { ID: "f2", Name: "Báo cáo", Parent: "Dự án" },
                { ID: "f3", Name: xssFolder, Parent: "" }
            ]
            const matches = [
                { Folder: "f1", Rel: "sub/r1.pdf", Name: "Báo cáo tháng 12.pdf" },
                { Folder: "f2", Rel: "r2.txt", Name: "Báo cáo tuần.txt" },
                { Folder: "f3", Rel: "r3.pdf", Name: xssFile }
            ]

            composer.forceActiveFocus()
            // Before find: reply arrives, Enter must NOT send.
            setDraft(composer, "@bao", 4)
            tryCompare(mention, "opened", true, 500)
            keyClick(Qt.Key_Return)
            compare(scene.sentRequests.length, 0, "Enter while loading must not send")

            // Open again with results in the middle of a sentence.
            scene.queuedReplies = [{ isError: false, value: findReply(folders, matches, false) }]
            setDraft(composer, "Tóm tắt @bao cao nhé", 16)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests[0], "find:bao cao")
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(mention.opened, true)
            compare(composer.activeFocus, true)
            compare(composer.cursorPosition, 16)

            // Check untrusted PlainText.
            const xssNodes = findAll(mention, n => n instanceof Text && (n.text === xssFile || n.text === xssFolder), [], [], false)
            compare(xssNodes.length, 2, "untrusted file and folder names must render verbatim")
            for (const n of xssNodes)
                compare(n.textFormat, Text.PlainText)

            // IME composition ignores popup keys.
            verify(typeof composer.handleMentionKey === "function", "composer must expose handleMentionKey(event)")
            chat.preedit = "gõ"
            for (const k of [Qt.Key_Up, Qt.Key_Down, Qt.Key_Return, Qt.Key_Enter, Qt.Key_Tab, Qt.Key_Escape]) {
                const ev = { key: k, modifiers: 0, accepted: true }
                composer.handleMentionKey(ev)
                compare(ev.accepted, false, "IME composition must not route key " + k + " to popup")
            }

            chat.preedit = ""
            // Down moves to index 1, then Tab picks and removes exact "@bao cao" in middle of sentence.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: foldersReply(folders) }]
            keyClick(Qt.Key_Down)
            wait(10)
            compare(composer.activeFocus, true)
            compare(composer.cursorPosition, 16)
            keyClick(Qt.Key_Tab)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ['mention:{"Folder":"f2","Rel":"r2.txt"}'])
            compare(composer.text, "Tóm tắt  nhé", "pick must remove exact '@query' in middle of sentence")
            compare(composer.cursorPosition, 8)
            compare(composer.activeFocus, true)
            compare(mention.opened, false)
            scene.flushOneReply()

            // Verify keypad Enter picks item 2 (wrapping Up from 0) and never sends a turn.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: findReply(folders, matches, false) },
                { isError: false, value: foldersReply(folders) }
            ]
            setDraft(composer, "@bao", 4)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            wait(20)
            keyClick(Qt.Key_Up)
            wait(10)
            keyClick(Qt.Key_Enter)
            tryVerify(() => scene.sentRequests.length === 2, 500)
            compare(scene.sentRequests[1], 'mention:{"Folder":"f3","Rel":"r3.pdf"}')
            compare(composer.text, "")
            scene.flushOneReply()

            // Undo restores "@bao" in one step when supported.
            if (composer.canUndo) {
                composer.undo()
                compare(composer.text, "@bao", "pick removal must be one undo step")
            }

            // Empty result: Enter closes popup and never sends.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: findReply(folders, [], false) }]
            setDraft(composer, "@phu luc 9", 10)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            wait(20)
            keyClick(Qt.Key_Return)
            wait(20)
            compare(mention.opened, false)
            compare(scene.sentRequests.length, 1, "Enter on empty mention must never send")
            compare(composer.text, "@phu luc 9")
        }

        function test_refused_first_folder_says_why() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            composer.forceActiveFocus()
            scene.holdReplies = true
            setDraft(composer, "@", 1)
            chat.mentionAwaitsFolder = true
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.FolderRejected" } }]
            chat.enqueue("folder-add:file:///")
            scene.flushOneReply()
            tryCompare(mention, "opened", true, 1000)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            const notice = findByName(chat, "aiDockNotice", [], false)
            compare(notice.visible, true)
            const top = mention.contentItem.mapToItem(chat, 0, 0).y - mention.topPadding
            verify(top >= 0, "the popup must stay inside the panel")
            verify(top + mention.height <= notice.mapToItem(chat, 0, 0).y, "the popup must not cover the reason")
        }

        function test_only_matches_of_the_shown_query_are_picked() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            scene.holdReplies = true
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            const folders = [{ ID: "f1", Name: "Dự án", Parent: "" }]
            composer.forceActiveFocus()
            scene.queuedReplies = [
                { isError: false, value: findReply(folders, [{ Folder: "f1", Rel: "old.pdf", Name: "old.pdf" }], false) },
                { isError: false, value: findReply(folders, [{ Folder: "f1", Rel: "new.pdf", Name: "new.pdf" }], false) }
            ]
            setDraft(composer, "@o", 2)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            composer.insert(2, "n")
            compare(mention.matches.length, 1, "the previous answer stays until the next one")
            for (const key of [Qt.Key_Return, Qt.Key_Tab])
                keyClick(key)
            mention.pickRequested(0)
            compare(composer.text, "@on", "a match of the previous query must not be picked")
            compare(mention.opened, true)
            tryVerify(() => scene.sentRequests.length === 2, 500)
            compare(scene.sentRequests[1], "find:on")
            scene.flushOneReply()
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 3, 500)
            compare(scene.sentRequests[2], 'mention:{"Folder":"f1","Rel":"new.pdf"}')
        }

        function test_results_have_names_and_the_marked_one_is_said() {
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            const folders = [{ ID: "f1", Name: "Kế toán", Parent: "" }]
            const matches = [{ Folder: "f1", Rel: "a.pdf", Name: "a.pdf" }, { Folder: "f1", Rel: "b.txt", Name: "b.txt" }]
            composer.forceActiveFocus()
            scene.queuedReplies = [{ isError: false, value: findReply(folders, matches, false) }]
            setDraft(composer, "@a", 2)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            const rows = findAll(mention, n => n.objectName === "aiMentionRow", [], [], false)
                .sort((a, b) => a.index - b.index)
            compare(rows.length, 2)
            const where = rows[0].locText
            verify(where.length > 0)
            compare(rows[0].Accessible.role, Accessible.ListItem)
            compare(rows[0].Accessible.name, "a.pdf, " + where)
            compare(rows[0].Accessible.selected, true)
            compare(rows[1].Accessible.selected, false)
            compare(mention.said, "a.pdf, " + where + ", 1/2")
            keyClick(Qt.Key_Down)
            compare(mention.said, "b.txt, " + where + ", 2/2")
            compare(rows[1].Accessible.selected, true)
        }

        function test_same_names_show_where_they_are() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            composer.forceActiveFocus()
            scene.queuedReplies = [{ isError: false, value: findReply([{ ID: "f1", Name: "Dự án", Parent: "" }], [
                { Folder: "f1", Rel: "README.md", Name: "README.md" },
                { Folder: "f1", Rel: "web/README.md", Name: "README.md" },
                { Folder: "f1", Rel: "api/v2/README.md", Name: "README.md" },
                { Folder: "f1", Rel: "api/khác.md", Name: "khác.md" }
            ], false) }]
            setDraft(composer, "@m", 2)
            tryVerify(() => mention.matches.length === 4, 1000)
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            const shown = allTexts(mention).filter(t => t.indexOf("Dự án") === 0)
            compare(shown.sort(), ["Dự án", "Dự án", "Dự án/api/v2", "Dự án/web"])

            // A shortened location ends where the others end.
            const deep = "một thư mục có tên rất dài/bên trong nó"
            chat.mentionMatches = [{ Folder: "f1", Rel: deep + "/a.md", Name: "a.md" }, { Folder: "f1", Rel: "a.md", Name: "a.md" }]
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            const cut = findAll(mention, n => n instanceof Text && n.text === "Dự án/" + deep, [], [], false)[0]
            verify(cut && cut.truncated)
            compare(cut.horizontalAlignment, Text.AlignRight)
        }

        function test_mention_states_and_geometry_data() {
            return [
                { tag: "348", w: 348, h: 350, popupW: 324 },
                { tag: "368", w: 368, h: 350, popupW: 342 },
                { tag: "600", w: 600, h: 472, popupW: 384 }
            ]
        }

        function test_mention_states_and_geometry(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = data.w
            const chat = loadChat(data.h, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            verify(composer && mention)
            composer.forceActiveFocus()

            // 1. Results (3 items) -> height 148, padding 8 on all 4 sides.
            const folders = sampleFolders7()
            const matches = sampleMatches3()
            scene.queuedReplies = [{ isError: false, value: findReply(folders, matches, false) }]
            setDraft(composer, "@bao", 4)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(mention.width, data.popupW, "mention width at " + data.w)
            compare(mention.height, 148, "mention height with 3 results")
            const firstRow = findByName(mention, "aiMentionRow", [], false)
            verify(firstRow !== null, "first mention row must exist")
            const at = firstRow.mapToItem(mention.background, 0, 0)
            compare(at.x, 8, "left padding")
            compare(at.y, 8 + 24, "top padding (8) + header (24)")
            const drawn = Drawing.tokens[chat.theme.dark ? "dark" : "light"]
            compare(colorHex(firstRow.color), drawn.bubble, "the active row is filled")
            compare(firstRow.border.width, 0, "active row has no focus border")
            const firstTexts = findAll(firstRow, n => n instanceof Text && n.visible, [], [], false)
            compare(colorHex(firstTexts[0].color), drawn.accent, "active name uses accent")
            compare(colorHex(firstTexts[1].color), drawn.secondary, "the folder stays in the secondary ink")
            compare(firstTexts[1].text, "Báo cáo · Kế toán")
            compare(firstTexts[0].elide, Text.ElideRight)
            // Bottom and right padding are 8 too.
            const botRight = firstRow.mapToItem(mention.background, firstRow.width, firstRow.height)
            compare(mention.background.width - botRight.x, 8, "right padding 8")
            compare(mention.background.height - (at.y + 3 * 36), 8, "bottom padding 8")

            // 2. Partial (3 items) -> height 183, warn glyph & copy.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: findReply(folders, matches, true) }]
            setDraft(composer, "@bao c", 6)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(mention.height, 183, "mention height with 3 results + partial footer")
            verify(allTexts(mention).indexOf("Mới tìm trong một phần thư mục") !== -1)

            // 3. Empty -> height 70, find glyph & copy.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: findReply(folders, [], false) }]
            setDraft(composer, "@phu luc", 8)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(mention.height, 70, "mention height when empty")
            verify(allTexts(mention).indexOf("Không tìm thấy tệp.") !== -1)
            const glyphs = findAll(mention, n => n.objectName === "aiGlyph", [], [], false).map(g => g.name)
            verify(glyphs.indexOf("find") !== -1, "empty state must use find glyph")

            // 4. No folder -> height 106, copy, Enter opens the folder chooser.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: findReply([], [], false) }]
            setDraft(composer, "@", 1)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(mention.height, 106, "mention height with no folder")
            verify(allTexts(mention).indexOf("Bạn chưa thêm thư mục.") !== -1)
            verify(allTexts(mention).indexOf("Chọn thư mục…") !== -1)
            keyClick(Qt.Key_Return)
            wait(20)
            compare(findByName(chat, "aiFolderDialogLoader", [], true).active, true, "Chọn thư mục… opens the folder chooser")
            compare(scene.foldersRequestedCount, 0)
            compare(mention.opened, false)
        }

        // The composer stays usable while a dialog is open, so it can be asked for again.
        function test_dialogs_can_be_asked_for_again() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const folderLoader = findByName(chat, "aiFolderDialogLoader", [], true)
            const fileLoader = findByName(chat, "aiFileDialogLoader", [], true)
            chat.chooseFirstFolder()
            tryVerify(() => folderLoader.item !== null, 500)
            const first = folderLoader.item
            compare(chat.mentionAwaitsFolder, true)
            chat.chooseFirstFolder()
            tryVerify(() => folderLoader.item !== null && folderLoader.item !== first, 500, "the dialog comes back to the front")
            compare(chat.mentionAwaitsFolder, true)
            chat.openFileDialog()
            tryVerify(() => fileLoader.item !== null, 500)
            compare(folderLoader.active, false, "one dialog at a time")
            compare(chat.mentionAwaitsFolder, false)
            chat.openFolderDialog(false)
            tryVerify(() => folderLoader.item !== null, 500)
            compare(fileLoader.active, false, "one dialog at a time")
            folderLoader.item.reject()
            tryCompare(folderLoader, "active", false, 500)
        }

        // Typing behind the open dialog searched before the folder was added.
        function test_new_folder_is_searched_after_typing_behind_dialog() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            scene.queuedReplies = [{ isError: false, value: findReply([], [], false) }]
            setDraft(composer, "@max", 4)
            tryVerify(() => chat.mentionOpen && chat.mentionHasReply, 1000)
            chat.chooseFirstFolder()
            const loader = findByName(chat, "aiFolderDialogLoader", [], true)
            tryVerify(() => loader.item !== null, 500)
            scene.queuedReplies = [{ isError: false, value: findReply([], [], false) }]
            setDraft(composer, "@ma", 3)
            tryVerify(() => chat.mentionOpen && chat.mentionHasReply, 1000)
            const folder = { ID: "f1", Name: "Mau", Parent: "" }
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: foldersReply([folder]) },
                { isError: false, value: findReply([folder], [{ Folder: "f1", Rel: "sample.pdf", Name: "sample.pdf", Kind: "pdf", Size: 700 }], false) }
            ]
            loader.item.selectedFolder = "file:///home/user/Mau"
            loader.item.accept()
            tryVerify(() => scene.sentRequests.indexOf("find:ma") > 0, 1000, "the new folder must be searched")
            tryVerify(() => chat.mentionMatches.length === 1, 1000)
        }

        function test_folder_popup_crud_focus_and_refused_data() {
            return [
                { tag: "348", w: 348, h: 350, popupW: 324, listH: 128, refusedListH: 64, popupH: 207, refusedH: 143 },
                { tag: "368", w: 368, h: 350, popupW: 342, listH: 128, refusedListH: 64, popupH: 207, refusedH: 143 },
                { tag: "600", w: 600, h: 472, popupW: 384, listH: 192, refusedListH: 160, popupH: 275, refusedH: 243 }
            ]
        }

        function test_folder_popup_crud_focus_and_refused(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = data.w
            const chat = loadChat(data.h, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const folderPopup = findByName(chat, "aiFolderPopup", [], true)
            verify(folderPopup !== null, "aiFolderPopup must exist")
            compare(folderPopup.opened, false)
            const fdLoader = findByName(chat, "aiFolderDialogLoader", [], true)
            verify(fdLoader !== null, "aiFolderDialogLoader must exist")
            compare(fdLoader.active, false)

            // Same name + parent must get a number.
            const folders = [
                { ID: "f1", Name: "Báo cáo", Parent: "Kế toán" },
                { ID: "f2", Name: "Báo cáo", Parent: "Kế toán" },
                { ID: "f3", Name: "Tài liệu", Parent: "" },
                { ID: "f4", Name: "Ảnh hội thảo", Parent: "" },
                { ID: "f5", Name: "Biên bản", Parent: "" },
                { ID: "f6", Name: "Mã nguồn", Parent: "" },
                { ID: "f7", Name: "Bản vẽ", Parent: "" }
            ]
            scene.queuedReplies = [{ isError: false, value: foldersReply(folders) }]
            chat.foldersRequested()
            tryCompare(folderPopup, "opened", true, 500)
            compare(scene.sentRequests, ["folders"])
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()

            compare(folderPopup.width, data.popupW, "folder popup width at " + data.w)
            compare(folderPopup.height, data.popupH, "folder popup height at " + data.w)
            const folderList = findByName(folderPopup, "aiFolderList", [], false)
            verify(folderList !== null)
            compare(folderList.height, data.listH)
            const firstRow = findByName(folderPopup, "aiFolderRow", [], false)
            const at = firstRow.mapToItem(folderPopup.background, 0, 0)
            compare(at.x, 8, "folder popup left padding 8")
            compare(at.y, 8 + 24, "folder popup top padding 8 + header 24")
            const fAdd = findByName(folderPopup, "aiFolderAdd", [], false)
            const fAddBotRight = fAdd.mapToItem(folderPopup.background, fAdd.width, fAdd.height)
            compare(folderPopup.background.width - fAddBotRight.x, 8, "folder popup right padding 8")
            compare(folderPopup.background.height - fAddBotRight.y, 8, "folder popup bottom padding 8")
            verify(allTexts(folderPopup).indexOf("7 / 8") !== -1)
            verify(allTexts(folderPopup).indexOf("· Kế toán (1)") !== -1, "duplicate name+parent must get number 1")
            verify(allTexts(folderPopup).indexOf("· Kế toán (2)") !== -1, "duplicate name+parent must get number 2")

            // Remove row 0 -> sends folder-remove:f1 and focuses next remove button (f2).
            const afterRemove = folders.slice(1)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: foldersReply(afterRemove) }]
            const remove0 = findByName(firstRow, "aiFolderRemove", [], false)
            remove0.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["folder-remove:f1"])
            scene.flushOneReply()
            wait(20)
            const remAfter = findAll(folderList, n => n.objectName === "aiFolderRemove", [], [], false)
            verify(remAfter.length >= 1 && remAfter[0].activeFocus, "focus must move to next remove button")

            // FolderDialog loads only on click, counts for fileDialogOpen, sends one folder-add.
            const addBtn = findByName(folderPopup, "aiFolderAdd", [], false)
            verify(addBtn !== null && addBtn.enabled)
            mouseClick(addBtn)
            tryCompare(fdLoader, "active", true, 500)
            tryVerify(() => fdLoader.item !== null, 500)
            tryCompare(chat, "fileDialogOpen", true, 500)
            compare(fdLoader.item instanceof Dialogs.FolderDialog, true)
            // A modal KDE dialog leaves the caret blinking but takes every key and click.
            compare(fdLoader.item.modality, Qt.NonModal)
            // KDE lists no files here, so the dialog has to say what it is for.
            compare(fdLoader.item.title, "Chọn thư mục để tìm bằng @")
            compare(fdLoader.item.acceptLabel, "Chọn thư mục này")

            // Reject dialog keeps popup open, clears fileDialogOpen, and restores focus to Thêm thư mục….
            fdLoader.item.reject()
            tryCompare(chat, "fileDialogOpen", false, 500)
            tryCompare(fdLoader, "active", false, 500)
            if (Window.window)
                Window.window.requestActivate()
            tryCompare(addBtn, "activeFocus", true, 500)
            compare(folderPopup.opened, true)

            // Tab from last remove button reaches Thêm thư mục….
            const folderItemsCount = folderList.count
            compare(folderPopup.focusRemoveAt(folderItemsCount - 1), true, "focus must move to last remove button")
            wait(10)
            keyClick(Qt.Key_Tab)
            tryCompare(addBtn, "activeFocus", true, 500)

            // Accept dialog dispatches one folder-add:file://… and unloads FolderDialog.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.FolderRejected" } }]
            mouseClick(addBtn)
            tryCompare(fdLoader, "active", true, 500)
            tryVerify(() => fdLoader.item !== null, 500)
            fdLoader.item.selectedFolder = "file:///home/user"
            fdLoader.item.accept()
            tryCompare(chat, "fileDialogOpen", false, 500)
            tryCompare(fdLoader, "active", false, 500)
            if (Window.window)
                Window.window.requestActivate()
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["folder-add:file:///home/user"])
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(folderPopup.opened, true, "FolderRejected must keep folder popup open")
            compare(folderList.height, data.refusedListH, "FolderRejected must shrink list height")
            compare(folderPopup.height, data.refusedH, "FolderRejected popup height")
            tryCompare(addBtn, "activeFocus", true, 500)
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null)
            verify(allTexts(notice).indexOf("Không thể thêm thư mục này. Hãy chọn một thư mục nhỏ hơn bên trong.") !== -1)

            // 8 folders disables the add row.
            const full8 = folders.concat([{ ID: "f8", Name: "Khác", Parent: "" }])
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: foldersReply(full8) }]
            chat.enqueue("folder-add:file:///tmp/extra")
            scene.flushOneReply()
            wait(20)
            compare(addBtn.enabled, false, "add row must be disabled at 8 folders")
            verify(allTexts(folderPopup).indexOf("8 / 8") !== -1)

            // Up/Down/Tab cycle remove buttons when add row is disabled.
            const firstRem = findByName(folderList, "aiFolderRemove", [], false)
            firstRem.forceActiveFocus()
            keyClick(Qt.Key_Down)
            wait(20)
            const remsAfterDown = findAll(folderList, n => n.objectName === "aiFolderRemove", [], [], false)
            verify(remsAfterDown.length >= 2 && remsAfterDown[1].activeFocus, "Down must move focus to next remove button")

            // Esc closes popup and returns focus to ＋.
            keyClick(Qt.Key_Escape)
            tryCompare(folderPopup, "opened", false, 500)
            tryCompare(findByName(chat, "aiAttach", [], false), "activeFocus", true, 500)
        }

        function test_folder_rows_stay_aligned_and_inside_the_list() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = 368
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            chat.openFolderPopup()
            const longName = "thu-muc-co-ten-rat-dai-khong-vua-mot-hang-nao-ca"
            chat.applyFolders([
                { ID: "1", Name: "a", Parent: "" }, { ID: "2", Name: longName, Parent: "" },
                { ID: "3", Name: longName, Parent: longName }, { ID: "4", Name: "b", Parent: longName },
                { ID: "5", Name: "c", Parent: "" }
            ])
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            const popup = findByName(chat, "aiFolderPopup", [], true)
            const list = findByName(popup, "aiFolderList", [], true)
            const rows = findAll(popup, n => n.objectName === "aiFolderRow", [], [], true).sort((x, y) => x.index - y.index)
            verify(rows.length >= 4)
            for (const row of rows) {
                const remove = findByName(row, "aiFolderRemove", [], true)
                compare(remove.mapToItem(row, 0, 0).x + remove.width, row.width - 6, "Remove button of row " + row.index)
                // The software renderer ignores an empty clip, so a row just past the edge was drawn.
                compare(row.opacity, row.y < list.contentY + list.height ? 1 : 0, "Row " + row.index)
            }
        }

        function test_first_folder_is_chosen_from_the_mention_popup() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = 368
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            composer.forceActiveFocus()
            const mention = findByName(chat, "aiMention", [], true)
            const dialogs = findByName(chat, "aiFolderDialogLoader", [], true)
            scene.queuedReplies = [{ isError: false, value: findReply([], [], false) }]
            setDraft(composer, "Xem @ke", 7)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            tryCompare(mention, "noFolder", true, 500)
            keyClick(Qt.Key_Return)
            compare(dialogs.active, true, "Enter opens the folder chooser at once")
            compare(findByName(chat, "aiFolderPopup", [], true).opened, false)
            compare(composer.text, "Xem @ke")

            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: foldersReply([{ ID: "f1", Name: "Tài liệu", Parent: "" }]) }]
            dialogs.item.selectedFolder = "file:///home/a"
            dialogs.item.accepted()
            tryVerify(() => scene.sentRequests.length === 1, 500)
            verify(scene.sentRequests[0].indexOf("folder-add:file://") === 0, scene.sentRequests[0])
            scene.flushOneReply()
            tryCompare(mention, "opened", true, 500)
            // The desktop activates the panel again after the dialog. There is no window manager here.
            Window.window.requestActivate()
            tryCompare(composer, "activeFocus", true, 500)
            tryVerify(() => scene.sentRequests.indexOf("find:ke") !== -1, 1000)
        }

        function test_popups_inside_panel_with_three_cards_data() {
            return [
                { tag: "348", w: 348 },
                { tag: "368", w: 368 }
            ]
        }

        function test_popups_inside_panel_with_three_cards(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = data.w
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            chat.acceptPage(baseView("ready", 0, threeCards()), false)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()

            // 1. Mention popup with 20 results + partial footer.
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            const manyMatches = []
            for (let i = 0; i < 20; ++i)
                manyMatches.push({ Folder: "f1", Rel: "dir/file-" + i + ".txt", Name: "Tệp dài số " + i + " - biên bản họp nhóm.txt" })
            const folders = [{ ID: "f1", Name: "Dự án", Parent: "" }]
            scene.queuedReplies = [{ isError: false, value: findReply(folders, manyMatches, true) }]
            composer.forceActiveFocus()
            setDraft(composer, "@t", 2)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            inside(chat, mention, "mention popup with 3 cards at " + data.w)
            const mList = findByName(mention, "aiMentionList", [], false)
            verify(mList !== null && mList.contentHeight > mList.height, "mention list must scroll with 20 results")

            // 2. Folder popup with 8 folders (normal and refused).
            const folderPopup = findByName(chat, "aiFolderPopup", [], true)
            const full8 = sampleFolders7().concat([{ ID: "f8", Name: "Khác", Parent: "" }])
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: foldersReply(full8) },
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.FolderRejected" } }
            ]
            chat.foldersRequested()
            tryCompare(folderPopup, "opened", true, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            inside(chat, folderPopup, "folder popup with 3 cards at " + data.w)
            const fList = findByName(folderPopup, "aiFolderList", [], false)
            verify(fList !== null && fList.contentHeight > fList.height, "folder list must scroll with 8 folders")

            chat.enqueue("folder-add:file:///home/user")
            tryVerify(() => scene.sentRequests.length === 2, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            inside(chat, folderPopup, "refused folder popup with 3 cards at " + data.w)
            verify(fList.contentHeight > fList.height, "refused folder list must scroll")
        }

        function test_glyphs_idle_timers_and_destroy_open_ui() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            let chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"

            // Check AiGlyph has "find" and "plus" with absolute commands and no circle.
            const glyphs = findAll(chat, n => n.objectName === "aiGlyph", [], [], true)
            verify(glyphs.length >= 1, "expected AiGlyph instance")
            verify(typeof glyphs[0].paths.find === "string" && glyphs[0].paths.find.length > 0, "AiGlyph must define find path")
            verify(typeof glyphs[0].paths.plus === "string" && glyphs[0].paths.plus.length > 0, "AiGlyph must define plus path")
            for (const gName of ["find", "plus"]) {
                const p = glyphs[0].paths[gName]
                verify(!/[mlhvcsqtaz]/.test(p), "AiGlyph " + gName + " must use absolute commands only: " + p)
                verify(p.indexOf("circle") === -1, "AiGlyph " + gName + " must not use circle")
            }

            // No idle timers running initially.
            let timers = findTimers(chat, [], [])
            for (const t of timers)
                verify(!t.running, "no idle timer may run initially: " + t.objectName)

            // Destroy with open mention popup.
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            chatSentinel.createObject(chat)
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            composer.forceActiveFocus()
            setDraft(composer, "@", 1)
            tryCompare(mention, "opened", true, 500)
            overlaySentinel.createObject(mention)
            const overlay = T.Overlay.overlay
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            tryCompare(scene, "destroyedOverlays", 1, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "no overlay leak on destroy (mention)")

            // Destroy with open folder popup and open FolderDialog.
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            chatSentinel.createObject(chat)
            const folderPopup = findByName(chat, "aiFolderPopup", [], true)
            scene.queuedReplies = [{ isError: false, value: foldersReply(sampleFolders7()) }]
            chat.foldersRequested()
            tryCompare(folderPopup, "opened", true, 500)
            scene.flushOneReply()
            overlaySentinel.createObject(folderPopup)
            const fdLoader = findByName(chat, "aiFolderDialogLoader", [], true)
            fdLoader.active = true
            tryVerify(() => fdLoader.item !== null, 500)
            overlaySentinel.createObject(fdLoader.item)

            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            tryCompare(scene, "destroyedOverlays", 2, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "no overlay leak on destroy (folder)")
        }

        function typeKeys(text) {
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
        }

        function test_arrow_undo_redo_does_not_interfere_with_mention() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            const mention = findByName(chat, "aiMention", [], true)
            verify(composer && mention)
            if (Window.window)
                Window.window.requestActivate()
            composer.forceActiveFocus()
            tryCompare(composer, "activeFocus", true, 500)

            // Real typing creates native Qt undo history and opens the @ popup.
            typeKeys("@bao")
            compare(composer.text, "@bao")
            verify(composer.canUndo, "typing @bao must create a Qt undo unit")
            tryCompare(mention, "opened", true, 500)

            // While @ popup is open and loading, Up/Down must not undo composer text.
            keyClick(Qt.Key_Up)
            compare(composer.text, "@bao", "Up while @ popup is loading must not undo")
            compare(mention.opened, true)

            // Create both canUndo and canRedo on "@bao", then re-open @ with results.
            composer.cursorPosition = 0
            typeKeys("x ")
            compare(composer.text, "x @bao")
            composer.undo()
            compare(composer.text, "@bao")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            scene.sentRequests = []
            scene.heldCallbacks = []
            scene.queuedReplies = [{ isError: false, value: findReply(sampleFolders7(), sampleMatches3(), false) }]
            composer.cursorPosition = composer.length
            tryCompare(mention, "opened", true, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            scene.flushOneReply()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()

            compare(mention.opened, true)
            compare(mention.currentIndex, 0)
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            // Down navigates the @ list instead of redoing.
            keyClick(Qt.Key_Down)
            compare(mention.currentIndex, 1, "Down must navigate @ popup, not redo")
            compare(composer.text, "@bao")
            compare(composer.canRedo, true)
            compare(mention.opened, true)

            // Up navigates the @ list instead of undoing, including wrap-around.
            keyClick(Qt.Key_Up)
            compare(mention.currentIndex, 0, "Up must navigate @ popup, not undo")
            compare(composer.text, "@bao")
            compare(composer.canUndo, true)
            keyClick(Qt.Key_Up)
            compare(mention.currentIndex, 2, "Up from top of @ popup must wrap, not undo")
            compare(composer.text, "@bao")
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0), [])

            // Once @ is dismissed, plain Up undoes and plain Down redoes again.
            keyClick(Qt.Key_Escape)
            tryCompare(mention, "opened", false, 500)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after closing @ popup must undo")
            keyClick(Qt.Key_Down)
            compare(composer.text, "@bao", "Down after closing @ popup must redo")
        }
    }
}
