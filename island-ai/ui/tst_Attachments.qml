import QtQuick
import QtQuick.Controls as C
import QtQuick.Dialogs as Dialogs
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft

Item {
    id: scene
    width: 620
    height: 520

    // What FileDialog.selectedFiles is: a sequence, not a JavaScript array.
    property list<url> pickedFiles
    property var sentRequests: []
    property var queuedReplies: []
    property bool holdReplies: false
    property var heldCallbacks: []
    property int destroyedReplies: 0
    property int destroyedChats: 0
    property int destroyedOverlays: 0
    property int postDestroySignals: 0
    property int foldersRequestedCount: 0
    property bool unloaded: false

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
            let queued = scene.queuedReplies.shift()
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
        name: "Attachments"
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
            scene.unloaded = false
            scene.holdReplies = false
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.lastState = null
            scene.destroyedReplies = 0
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            scene.postDestroySignals = 0
            scene.foldersRequestedCount = 0
            host.visible = true
            host.width = 368
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            if (Window.window)
                Window.window.requestActivate()
        }

        function cleanup() {
            scene.unloaded = true
            scene.holdReplies = false
            scene.heldCallbacks = []
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            AiDraft.clear()
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.unloaded = false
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
            loader.Layout.preferredHeight = -1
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

        function pollReply(state, used, items) {
            const obj = {
                State: state,
                Model: "gemini-4-hydrogen-medium",
                Used: used,
                Next: "0:0",
                More: false,
                Blocks: null,
                Delta: ""
            }
            if (items !== undefined)
                obj.Items = items
            return JSON.stringify(obj)
        }

        function stageItems(chat, items) {
            chat.acceptPage(JSON.parse(pollReply(chat.phase || "ready", chat.used, items)), false)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
        }

        function colorHex(c) {
            function h2(v) {
                const n = Math.max(0, Math.min(255, Math.round(v * 255)))
                return (n < 16 ? "0" : "") + n.toString(16)
            }
            return "#" + h2(c.r) + h2(c.g) + h2(c.b)
        }

        function item(id, kind, name, warn) {
            return { ID: id, Kind: kind, Name: name, Bytes: 4096, Warn: warn || "", Thumb: "" }
        }

        // Geometry and colours that the desktop style overrides unless every value is set.
        function test_look_follows_drawing_data() {
            return [{ tag: "368", w: 368 }, { tag: "348", w: 348 }]
        }

        function test_look_follows_drawing(data) {
            host.width = data.w
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const send = findByName(chat, "aiSend", [], false)
            compare(send.enabled, false)
            compare(colorHex(send.background.color), "#161a22", "A disabled send button has no accent fill")
            compare(send.background.border.width, 0)
            const arrow = findByName(send, "aiGlyph", [], false)
            compare(arrow.name, "arrow")
            compare(colorHex(arrow.color), "#8493a9")

            const hints = findAll(chat, n => n instanceof Text && n.text === "Nhập câu hỏi…", [], [], false)
            verify(hints.length >= 1, "The placeholder must be drawn")
            for (const h of hints)
                compare(colorHex(h.color), "#b2bed0", "Drawn placeholder colour")

            mouseClick(findByName(chat, "aiAttach", [], false))
            const menu = findByName(chat, "aiAttachMenu", [], true)
            tryCompare(menu, "opened", true, 1000)
            compare(menu.height, 72)
            const first = findByName(menu, "aiAttachFilesItem", [], true)
            compare(first.width, 192)
            const at = first.mapToItem(menu.background, 0, 0)
            compare(at.x, 8)
            compare(at.y, 8)
            menu.close()

            stageItems(chat, [item("a", "pdf", "a.pdf"), item("b", "text", "b.env", "secret")])
            const cards = findAll(chat, n => n.objectName === "aiAttachmentCard", [], [], false)
            const strip = findByName(chat, "aiStripList", [], false)
            compare(cards.length, 2)
            compare(cards[0].mapToItem(strip, 0, 0).y, 0, "Cards wrap, one under the other")
            compare(cards[1].mapToItem(strip, 0, 0).y, 64)
            const glyphs = findAll(chat, n => n.objectName === "aiGlyph" || n.objectName === "aiItemIcon", [], [], false)
                .map(g => g.name)
            for (const want of ["pdf", "warning", "close"])
                verify(glyphs.indexOf(want) !== -1, "Missing glyph " + want)
        }

        function test_warning_text_is_never_cut_data() {
            return [{ tag: "348", w: 348 }, { tag: "368", w: 368 }, { tag: "600", w: 600 }]
        }

        function test_warning_text_is_never_cut(data) {
            failOnWarning(/Binding loop/)
            host.width = data.w
            const chat = loadChat(350, false)
            chat.phase = "ready"
            const flagged = item("b", "text", "b.env", "secret")
            for (const items of [[flagged], [item("a", "pdf", "a.pdf"), flagged]]) {
                stageItems(chat, items)
                const warning = findAll(chat, n => n instanceof Text && n.text === "Có thể có mật khẩu", [], [], false)
                compare(warning.length, 1)
                compare(warning[0].truncated, false, items.length + " cards")
            }
        }

        function inside(chat, node, label) {
            const top = node.mapToItem(chat, 0, 0).y
            verify(top >= 0 && top + node.height <= chat.height + 0.5,
                label + " leaves the panel: " + top + " + " + node.height + " > " + chat.height)
        }

        // The question tells to remove a file: that file and its button are in view.
        function test_the_question_about_a_secret_shows_the_file_data() {
            return [{ tag: "second", count: 2, at: 1, from: 0 }, { tag: "fifth", count: 6, at: 4, from: 0 },
                    { tag: "scrolled-past", count: 6, at: 1, from: 5 }, { tag: "consent", count: 6, at: 4, from: 0, mode: "consent" }]
        }
        function test_the_question_about_a_secret_shows_the_file(d) {
            host.width = 368
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const items = []
            for (let i = 0; i < d.count; ++i)
                items.push(item("f" + i, "text", i + ".env", i === d.at ? "secret" : ""))
            stageItems(chat, items)
            const strip = findByName(chat, "aiStrip", [], false)
            const list = findByName(chat, "aiStripList", [], false)
            const card = i => findAll(chat, n => n.objectName === "aiAttachmentCard" && n.index === i, [], [], false)[0]
            const inView = i => {
                const c = card(i)
                if (!c)
                    return false
                const y = c.mapToItem(strip, 0, 0).y
                return y >= -0.5 && y + c.height <= strip.height + 0.5
            }
            waitForPolish(popupLayout)
            tryCompare(strip, "height", 120)
            list.positionViewAtIndex(d.from, GridView.Contain)
            const before = list.contentY

            chat.openShareNotice(d.mode || "secret", { Text: "a", Items: items.map(it => it.ID) })
            tryCompare(strip, "height", 56)
            waitForPolish(popupLayout)
            wait(40)
            compare(inView(d.at), d.mode !== "consent")

            chat.closeShareNotice(true)
            tryCompare(strip, "height", 120)
            waitForPolish(popupLayout)
            wait(40)
            compare(list.contentY, before, "the view is back where it was")
        }

        function test_long_notices_keep_composer_and_buttons_data() { return test_look_follows_drawing_data() }

        function test_long_notices_keep_composer_and_buttons(data) {
            host.width = data.w
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const longName = "bao-cao-tai-chinh-hop-nhat-".repeat(9) + ".env"
            stageItems(chat, [item("a", "text", "1" + longName, "secret"), item("b", "text", "2" + longName, "secret"), item("c", "text", "3" + longName, "secret")])
            const composer = findComposer(chat, [])
            const rejected = []
            for (let i = 0; i < 6; ++i)
                rejected.push({ Name: i + longName, Reason: "total" })
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(Object.assign(JSON.parse(pollReply("ready", 0)), { Rejected: rejected })) }]
            chat.enqueue("paste")
            tryVerify(() => findByName(chat, "aiDockNotice", [], false) !== null, 1000)
            // An empty reply to the next poll would end the session and close the questions.
            scene.holdReplies = true
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            let view = composer
            while (view && !(view instanceof C.ScrollView))
                view = view.parent
            verify(view !== null && view.height >= 21, "One text line must stay visible, got " + (view ? view.height : "no view"))
            inside(chat, findByName(chat, "aiSend", [], false), "Send")
            const lines = allTexts(findByName(chat, "aiDockNotice", [], false)).filter(t => t.length > 0)
            verify(lines[0].indexOf("Nếu thêm 0bao-cao") === 0, "The first reason must stay: " + lines[0])
            compare(lines[lines.length - 1], "và " + (6 - (lines.length - 1)) + " tệp khác")

            for (const mode of ["secret", "consent"]) {
                chat.openShareNotice(mode, { Text: "a", Items: ["a", "b", "c"] })
                waitForPolish(popupLayout)
                wait(20)
                waitUntilLaidOut()
                inside(chat, findByName(chat, "aiShareConfirm", [], false), mode + " confirm")
                inside(chat, findByName(chat, "aiShareNotice", [], false), mode + " notice")
                chat.closeShareNotice(true)
            }
            compare(chat.secretItemNames().split(", ").length, 2)
            verify(chat.secretItemNames().endsWith(" và 1 tệp khác"), chat.secretItemNames())
        }

        function test_plus_menu_and_file_dialog() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const attach = findByName(chat, "aiAttach", [], false)
            verify(attach !== null, "aiAttach must exist")
            verify("fileDialogOpen" in chat, "TrialChat must expose fileDialogOpen")
            compare(chat.fileDialogOpen, false)

            // Disabled in non-compose states; enabled in ready and streaming.
            const disabledStates = ["offline", "login", "connecting", "choose", "interrupted", "failed", "limit", "closed"]
            for (let i = 0; i < disabledStates.length; ++i) {
                chat.phase = disabledStates[i]
                compare(attach.enabled, false, "aiAttach must be disabled in " + disabledStates[i])
                compare(attach.Accessible.name, "Thêm tệp")
            }
            const enabledStates = ["ready", "streaming"]
            for (let i = 0; i < enabledStates.length; ++i) {
                chat.phase = enabledStates[i]
                compare(attach.enabled, true, "aiAttach must be enabled in " + enabledStates[i])
                compare(attach.Accessible.name, "Thêm tệp")
            }

            // No FileDialog exists before clicking "Thêm tệp…".
            const fdLoader = findByName(chat, "aiFileDialogLoader", [], true)
            verify(fdLoader !== null, "aiFileDialogLoader must exist")
            compare(fdLoader.active, false, "FileDialog loader must stay inactive initially")
            compare(fdLoader.item, null, "FileDialog must not exist before click")

            // Open menu in ready state, check two entries and popup settings (org.kde.desktop).
            chat.phase = "ready"
            mouseClick(attach)
            const menu = findByName(chat, "aiAttachMenu", [], true)
            verify(menu !== null, "aiAttachMenu must exist")
            tryCompare(menu, "opened", true, 1000)
            compare(menu.enter, null, "attach menu enter must be null")
            verify(menu.exit !== null, "attach menu exit must be an empty Transition, not null")
            compare(menu.width, 208, "aiAttachMenu width must be 208")
            const filesItem = findByName(menu, "aiAttachFilesItem", [], true)
            const foldersItem = findByName(menu, "aiAttachFoldersItem", [], true)
            verify(filesItem !== null && foldersItem !== null, "Both menu entries must exist")
            compare(filesItem.text, "Thêm tệp…")
            compare(foldersItem.text, "Thư mục cho @…")
            compare(filesItem.topInset, 0)
            compare(filesItem.bottomInset, 0)
            compare(filesItem.leftInset, 0)
            compare(filesItem.rightInset, 0)
            compare(foldersItem.topInset, 0)
            compare(foldersItem.bottomInset, 0)
            compare(foldersItem.leftInset, 0)
            compare(foldersItem.rightInset, 0)

            // Esc closes menu and returns focus to ＋.
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "opened", false, 1000)
            tryCompare(attach, "activeFocus", true, 500)

            // Open menu while streaming and trigger second entry -> emits foldersRequested().
            chat.phase = "streaming"
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 500)
            }
            attach.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 1000)
            foldersItem.triggered()
            tryCompare(menu, "opened", false, 1000)
            compare(scene.foldersRequestedCount, 1, "Second entry must emit foldersRequested()")
            compare(fdLoader.active, false, "Second entry must not load FileDialog")

            // The folder list hangs from ＋ too, so the first click only closes it.
            chat.phase = "ready"
            const folders = findByName(chat, "aiFolderPopup", [], true)
            tryCompare(folders, "opened", true, 1000)
            mouseClick(attach)
            tryCompare(folders, "visible", false, 1000)
            compare(menu.visible, false, "the second click opens nothing")

            // Clicking first entry creates FileDialog, exposes fileDialogOpen, and unloads afterwards.
            mouseClick(attach)
            tryCompare(menu, "opened", true, 1000)
            filesItem.triggered()
            tryCompare(fdLoader, "active", true, 1000)
            tryVerify(() => fdLoader.item !== null, 1000, "FileDialog must be created on click")
            tryCompare(chat, "fileDialogOpen", true, 1000)
            compare(fdLoader.item.fileMode, Dialogs.FileDialog.OpenFiles, "FileDialog must use OpenFiles")
            compare(fdLoader.item.modality, Qt.NonModal, "the composer must stay usable")
            fdLoader.item.reject()
            tryCompare(chat, "fileDialogOpen", false, 1000)
            tryCompare(fdLoader, "active", false, 1000)
            compare(fdLoader.item, null, "FileDialog must unload after closing")
            if (Window.window)
                Window.window.requestActivate()
        }

        function test_strip_cards_elide_size_scroll_and_focus() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const panel = findAgentPanel(chat, [])
            verify(panel !== null)
            const longName = "Biên bản họp nhóm thiết kế giao diện tháng 12 năm 2026 – bản đã chỉnh sửa.txt"
            const untrusted = "<b>hack</b> & <img src=x>.pdf"

            stageItems(chat, [
                { ID: "a1", Kind: "image", Name: "Đồi chè.jpg", Bytes: 1887437, Warn: "", Thumb: "" },
                { ID: "a2", Kind: "text", Name: longName, Bytes: 24576, Warn: "", Thumb: "" },
                { ID: "a3", Kind: "pdf", Name: untrusted, Bytes: 2516582, Warn: "", Thumb: "" },
                { ID: "a4", Kind: "audio", Name: "Ghi âm 1.wav", Bytes: 589824, Warn: "", Thumb: "" },
                { ID: "a5", Kind: "image", Name: "Bản đồ.png", Bytes: 634880, Warn: "", Thumb: "" }
            ])

            const strip = findByName(chat, "aiStrip", [], false)
            verify(strip !== null, "aiStrip must be visible when items exist")
            compare(strip.height, 56 * 2 + 8, "5 cards: two rows are in view")
            verify(panel.height >= 74, "Transcript must keep at least 74 px with strip shown, got " + panel.height)

            const list = findByName(strip, "aiStripList", [], false)
            verify(list !== null, "aiStripList must exist")
            verify(list.contentHeight > list.height + 8, "5 cards must scroll at 368 px")

            // Untrusted HTML filename rendered as PlainText, middle-elided, sizes formatted with comma.
            const txts = findAll(list, n => n instanceof Text, [], [], false)
            const longLabel = txts.find(n => String(n.text) === longName)
            verify(longLabel !== undefined, "Long filename must exist in strip")
            compare(longLabel.elide, Text.ElideMiddle, "Filename must elide in the middle")
            compare(longLabel.textFormat, Text.PlainText, "Filename must use Text.PlainText")
            const untrustedLabel = txts.find(n => String(n.text) === untrusted)
            verify(untrustedLabel !== undefined, "Untrusted filename must render verbatim")
            compare(untrustedLabel.textFormat, Text.PlainText)

            verify(txts.some(n => String(n.text) === "JPEG · 1,8 MB"), "Image size must format as 'JPEG · 1,8 MB'")
            verify(txts.some(n => String(n.text) === "Văn bản · 24 KB"), "Text size must format as 'Văn bản · 24 KB'")
            // Scroll to middle and end to instantiate offscreen delegates and check PDF and PNG cards.
            list.positionViewAtIndex(2, GridView.Center)
            wait(20)
            const midTxts = findAll(list, n => n instanceof Text, [], [], false)
            verify(midTxts.some(n => String(n.text) === "PDF · 2,4 MB"), "PDF size must format as 'PDF · 2,4 MB'")
            list.positionViewAtEnd()
            wait(20)
            const endTxts = findAll(list, n => n instanceof Text, [], [], false)
            verify(endTxts.some(n => String(n.text) === "PNG · 620 KB"), "PNG size must format as 'PNG · 620 KB'")
            list.positionViewAtBeginning()
            wait(20)

            // Focus on card 2's ✕ survives an in-place poll update, and scrolling survives too.
            const removeBtns = findAll(list, n => n.objectName === "aiItemRemove", [], [], false)
            verify(removeBtns.length >= 2, "Expected remove buttons in strip")
            const secondRemove = removeBtns[1]
            list.contentY = 64
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 500)
            }
            secondRemove.forceActiveFocus()
            compare(secondRemove.activeFocus, true)
            const savedY = list.contentY

            // Poll reply WITH same Items updates in place: focus and scroll survive.
            chat.acceptPage(JSON.parse(pollReply("ready", 0, [
                { ID: "a1", Kind: "image", Name: "Đồi chè.jpg", Bytes: 1887437, Warn: "", Thumb: "" },
                { ID: "a2", Kind: "text", Name: longName, Bytes: 24576, Warn: "", Thumb: "" },
                { ID: "a3", Kind: "pdf", Name: untrusted, Bytes: 2516582, Warn: "", Thumb: "" },
                { ID: "a4", Kind: "audio", Name: "Ghi âm 1.wav", Bytes: 589824, Warn: "", Thumb: "" },
                { ID: "a5", Kind: "image", Name: "Bản đồ.png", Bytes: 634880, Warn: "", Thumb: "" }
            ])), false)
            wait(20)
            compare(secondRemove.activeFocus, true, "Focus must survive in-place poll update")
            compare(list.contentY, savedY, "Scroll must survive in-place poll update")

            // Poll reply WITHOUT Items field changes nothing.
            chat.acceptPage(JSON.parse(pollReply("ready", 0, undefined)), false)
            wait(20)
            compare(list.count, 5, "Reply without Items must not change staged items")
            compare(secondRemove.activeFocus, true)

            // Clicking ✕ dispatches detach:<id>.
            scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, [
                { ID: "a1", Kind: "image", Name: "Đồi chè.jpg", Bytes: 1887437, Warn: "", Thumb: "" },
                { ID: "a3", Kind: "pdf", Name: untrusted, Bytes: 2516582, Warn: "", Thumb: "" },
                { ID: "a4", Kind: "audio", Name: "Ghi âm 1.wav", Bytes: 589824, Warn: "", Thumb: "" },
                { ID: "a5", Kind: "image", Name: "Bản đồ.png", Bytes: 634880, Warn: "", Thumb: "" }
            ]) }]
            secondRemove.clicked()
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests, ["detach:a2"])
            compare(list.count, 4)

            // Single secret-warning card renders full-width warning row cleanly.
            stageItems(chat, [{ ID: "s1", Kind: "text", Name: "Cấu hình.txt", Bytes: 4096, Warn: "secret", Thumb: "" }])
            compare(strip.height, 56)
            verify(allTexts(strip).indexOf("Có thể có mật khẩu") !== -1)
        }

        function test_a_shortened_file_name_is_shown_whole() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const longName = "Biên bản họp nhóm thiết kế giao diện tháng 12 năm 2026 – bản đã chỉnh sửa.txt"
            stageItems(chat, [item("a1", "text", longName), item("a2", "text", "ngắn.txt")])
            const cards = findAll(chat, n => n.objectName === "aiAttachmentCard", [], [], false)
                .sort((a, b) => a.index - b.index)
            compare(cards.length, 2)
            const name = findByName(cards[0], "aiItemName", [], false)
            compare(name.truncated, true)
            mouseMove(name, 10, name.height / 2)
            wait(250)
            compare(cards[0].tip.visible, false)
            tryCompare(cards[0].tip, "visible", true, 600)
            compare(cards[0].tip.text, longName)
            const strip = findByName(chat, "aiStrip", [], false)
            wait(30)
            const left = cards[0].tip.background.mapToItem(strip, 0, 0).x
            verify(left >= -0.5, "left of the card: " + left)
            verify(left + cards[0].tip.width <= strip.width + 0.5, "right of the card")
            const whole = findByName(cards[1], "aiItemName", [], false)
            mouseMove(whole, 5, whole.height / 2)
            tryCompare(cards[0].tip, "visible", false, 500)
            wait(600)
            compare(cards[1].tip.visible, false, "a whole name needs no tip")
            findByName(cards[0], "aiItemRemove", [], false).forceActiveFocus(Qt.TabFocusReason)
            tryCompare(cards[0].tip, "visible", true, 100, "the keys reach it through the card's button")
        }

        // A name of many lines: the card has no room for it below, the window still has.
        function test_a_very_long_file_name_tip_stays_above_the_bottom_of_the_card() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            stageItems(chat, [item("a1", "text", "W".repeat(240) + ".txt")])
            const card = findByName(chat, "aiAttachmentCard", [], false)
            findByName(card, "aiItemRemove", [], false).forceActiveFocus(Qt.TabFocusReason)
            tryCompare(card.tip, "visible", true, 100)
            wait(30)
            const top = card.tip.background.mapToItem(chat, 0, 0).y
            verify(card.tip.height > chat.height - card.mapToItem(chat, 0, card.height).y, "too tall to go below")
            verify(top + card.tip.height <= chat.height, "inside the bottom: " + (top + card.tip.height) + " of " + chat.height)
            verify(top >= 0, "and inside the top: " + top)
        }

        // Two rows put the first name higher: neither side of it has room.
        function test_a_very_long_name_in_the_upper_row_has_its_tip_inside_the_card() {
            const at = host.y
            // The window has room above the card, as under the island's tabs.
            host.y = 120
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            stageItems(chat, [item("a1", "text", "W".repeat(240) + ".txt"), item("a2", "text", "hai.txt"),
                              item("a3", "text", "ba.txt")])
            const cards = findAll(chat, n => n.objectName === "aiAttachmentCard", [], [], false)
                .sort((a, b) => a.index - b.index)
            const first = cards[0]
            verify(cards[2].mapToItem(chat, 0, 0).y > first.mapToItem(chat, 0, 0).y, "two rows")
            findByName(first, "aiItemRemove", [], false).forceActiveFocus(Qt.TabFocusReason)
            tryCompare(first.tip, "visible", true, 100)
            wait(30)
            const top = first.tip.background.mapToItem(chat, 0, 0).y
            const height = first.tip.height
            verify(height > first.mapToItem(chat, 0, 0).y, "no room above")
            verify(height > chat.height - first.mapToItem(chat, 0, first.height).y, "nor below")
            verify(top >= 3.5, "inside the top: " + top)
            verify(top + height <= chat.height, "inside the bottom: " + (top + height) + " of " + chat.height)
            host.y = at
        }

        function test_removing_a_card_keeps_the_ring_for_the_keys_data() {
            return [{ tag: "keys", keys: true }, { tag: "mouse", keys: false },
                    { tag: "mouse on the ringed button", keys: false, ringed: true }]
        }
        function test_removing_a_card_keeps_the_ring_for_the_keys(d) {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(472, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const items = [{ ID: "a", Kind: "text", Name: "một.txt", Bytes: 2048 },
                           { ID: "b", Kind: "text", Name: "hai.txt", Bytes: 2048 },
                           { ID: "c", Kind: "text", Name: "ba.txt", Bytes: 2048 }]
            stageItems(chat, items)
            const strip = findByName(chat, "aiStrip", [], false)
            const buttons = () => findAll(strip, n => n.objectName === "aiItemRemove", [], [], false)
                .sort((a, b) => a.mapToItem(strip, 0, 0).y - b.mapToItem(strip, 0, 0).y)
            Window.window.requestActivate()
            tryVerify(() => Window.window.active, 500)
            scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, items.slice(1)) }]
            if (d.keys) {
                buttons()[0].forceActiveFocus(Qt.TabFocusReason)
                compare(buttons()[0].visualFocus, true)
                keyClick(Qt.Key_Return)
            } else {
                if (d.ringed)
                    buttons()[0].forceActiveFocus(Qt.TabFocusReason)
                mouseClick(buttons()[0])
            }
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests, ["detach:a"])
            wait(30)
            const next = buttons()[0]
            compare(next.activeFocus, true, "the next card's ✕ has the keys")
            compare(next.visualFocus, d.keys, "a ring is drawn only for the keys")
            compare(next.background.border.width, d.keys ? 2 : 0)
        }

        function test_drop_and_ctrl_v_paste() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            verify(composer !== null)

            const dropArea = findByName(chat, "aiDropArea", [], true)
            const dropLoader = findByName(chat, "aiDropOverlayLoader", [], true)
            verify(dropArea !== null && dropLoader !== null)
            compare(dropLoader.active, false, "Dashed drop border must not exist when idle")

            // Non-file-URL drag is ignored and does not load overlay.
            const badDrag = { hasUrls: true, urls: ["https://example.com/a.png"], accepted: true, accept: function() { this.accepted = true } }
            dropArea.handleDragEnter(badDrag)
            compare(badDrag.accepted, false, "Non-file URL drag must be ignored")
            compare(dropLoader.active, false, "Non-file URL drag must not show drop border")

            // Text-only drag is ignored.
            const txtDrag = { hasUrls: false, urls: [], accepted: true, accept: function() { this.accepted = true } }
            dropArea.handleDragEnter(txtDrag)
            compare(txtDrag.accepted, false)
            compare(dropLoader.active, false)

            // Valid file URL drag activates Shape dashed overlay only while dragging.
            const urls25 = []
            for (let i = 0; i < 25; ++i)
                urls25.push("file:///tmp/f" + i + ".png")
            const goodDrag = { hasUrls: true, urls: urls25, accepted: false, accept: function() { this.accepted = true } }
            dropArea.handleDragEnter(goodDrag)
            compare(goodDrag.accepted, true)
            tryCompare(dropLoader, "active", true, 500)
            verify(dropLoader.item !== null, "Dashed drop overlay must exist while dragging")
            verify(allTexts(dropLoader.item).indexOf("Thả tệp để đính kèm") !== -1)

            // Exiting removes overlay cleanly.
            dropArea.exited()
            tryCompare(dropLoader, "active", false, 500)
            compare(dropLoader.item, null)

            // Dropping 25 file URLs sends ONE attach: capped at 20, never sends a turn.
            scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, []) }]
            const goodDrop = { hasUrls: true, urls: urls25.concat(["https://ignored.example/x"]), accepted: false, accept: function() { this.accepted = true } }
            dropArea.handleDrop(goodDrop)
            compare(goodDrop.accepted, true)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1, "Drop must dispatch one attach: for the group")
            verify(scene.sentRequests[0].indexOf("attach:") === 0)
            const sentUrls = JSON.parse(scene.sentRequests[0].slice(7))
            compare(sentUrls.length, 20, "Drop must cap at 20 file URLs")
            verify(sentUrls.every(u => u.indexOf("file://") === 0))

            // Ctrl+V when clipboard has no text (!composer.canPaste) enqueues paste once and never sends a turn.
            scene.sentRequests = []
            composer.forceActiveFocus()
            if (!composer.canPaste) {
                scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, []) }]
                keyClick(Qt.Key_V, Qt.ControlModifier)
                tryCompare(chat, "pending", false, 2000)
                compare(scene.sentRequests, ["paste"])
            }
            // Directly verify helper logic for both canPaste=true and canPaste=false.
            scene.sentRequests = []
            const evText = { key: Qt.Key_V, modifiers: Qt.ControlModifier, matches: function(k) { return k === StandardKey.Paste }, accepted: true }
            composer.handlePasteKey(evText, true)
            compare(evText.accepted, false, "Ctrl+V with text on clipboard must allow normal paste")
            compare(scene.sentRequests.length, 0, "Ctrl+V with text must not dispatch paste")

            scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, []) }]
            const evImg = { key: Qt.Key_V, modifiers: Qt.ControlModifier, matches: function(k) { return k === StandardKey.Paste }, accepted: false }
            composer.handlePasteKey(evImg, false)
            compare(evImg.accepted, true, "Ctrl+V without text must handle paste")
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests, ["paste"])
        }

        function test_rejected_and_error_notices() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            verify(composer !== null)

            const cases = [
                { rej: [{ Name: "Phim.mp4", Reason: "type" }], want: "Không hỗ trợ Phim.mp4." },
                { rej: [{ Name: "Ghi chú.txt", Reason: "text-size" }], want: "Ghi chú.txt vượt quá giới hạn 256 KB." },
                { rej: [{ Name: "Ảnh.png", Reason: "image-size" }], want: "Ảnh.png quá lớn để xử lý." },
                { rej: [{ Name: "Sơ đồ.pdf", Reason: "pdf-size" }], want: "Sơ đồ.pdf vượt quá giới hạn 10 MB." },
                { rej: [{ Name: "Bản đồ.png", Reason: "total" }], want: "Nếu thêm Bản đồ.png, tổng dung lượng của lượt này sẽ vượt quá 20 MB." },
                { rej: [{ Name: "Ảnh.png", Reason: "count" }], want: "Không thể thêm Ảnh.png vì mỗi lượt chỉ được đính kèm tối đa 5 mục." },
                { rej: [{ Name: "Ghi chú.txt", Reason: "unreadable" }], want: "Không đọc được Ghi chú.txt." },
                { rej: [{ Name: "clipboard", Reason: "unreadable" }], want: "Không có ảnh trong bộ nhớ tạm." }
            ]
            for (let i = 0; i < cases.length; ++i) {
                const reply = JSON.parse(pollReply("ready", 0, []))
                reply.Rejected = cases[i].rej
                scene.queuedReplies = [{ isError: false, value: JSON.stringify(reply) }]
                chat.enqueue("paste")
                tryCompare(chat, "pending", false, 2000)
                const notice = findByName(chat, "aiDockNotice", [], false)
                verify(notice !== null, "aiDockNotice must show for " + cases[i].rej[0].Reason)
                verify(allTexts(notice).indexOf(cases[i].want) !== -1,
                    "Expected '" + cases[i].want + "', got: " + JSON.stringify(allTexts(notice)))
            }

            // More than 3 rejected: first 3 lines + "và 2 tệp khác".
            const many = JSON.parse(pollReply("ready", 0, []))
            many.Rejected = [
                { Name: "1.mp4", Reason: "type" },
                { Name: "2.pdf", Reason: "pdf-size" },
                { Name: "3.txt", Reason: "unreadable" },
                { Name: "4.txt", Reason: "text-size" },
                { Name: "5.png", Reason: "image-size" }
            ]
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(many) }]
            chat.enqueue('attach:["file:///tmp/1.mp4"]')
            tryCompare(chat, "pending", false, 2000)
            let lines = allTexts(findByName(chat, "aiDockNotice", [], false))
            compare(lines, [
                "Không hỗ trợ 1.mp4.",
                "2.pdf vượt quá giới hạn 10 MB.",
                "Không đọc được 3.txt.",
                "và 2 tệp khác"
            ])

            // Untrusted filename in rejection renders as PlainText.
            const xss = JSON.parse(pollReply("ready", 0, []))
            xss.Rejected = [{ Name: "<b>x</b>.mp4", Reason: "type" }]
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(xss) }]
            chat.enqueue('attach:["file:///tmp/x.mp4"]')
            tryCompare(chat, "pending", false, 2000)
            const xssNodes = findAll(findByName(chat, "aiDockNotice", [], false), n => n instanceof Text && String(n.text).indexOf("<b>x</b>") !== -1, [], [], false)
            compare(xssNodes.length, 1)
            compare(xssNodes[0].textFormat, Text.PlainText)

            // ItemsChanged, FolderRejected, InvalidAction are NOT lost connection.
            const errs = [
                { name: "com.macosglass.IslandAI1.Error.ItemsChanged", want: "Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi." },
                { name: "com.macosglass.IslandAI1.Error.FolderRejected", want: "Không thể thêm thư mục này. Hãy chọn một thư mục nhỏ hơn bên trong." },
                { name: "com.macosglass.IslandAI1.Error.InvalidAction", want: "Chưa thực hiện được. Hãy thử lại." }
            ]
            for (let i = 0; i < errs.length; ++i) {
                chat.phase = "ready"
                scene.queuedReplies = [{ isError: true, value: "", error: { name: errs[i].name } }]
                chat.enqueue("folders")
                tryCompare(chat, "pending", false, 2000)
                compare(chat.phase, "ready", errs[i].name + " must not disconnect")
                const notice = findByName(chat, "aiDockNotice", [], false)
                verify(notice !== null)
                verify(allTexts(notice).indexOf(errs[i].want) !== -1, "Expected " + errs[i].want)
            }

            // Editing composer clears dock notice.
            composer.text = "A"
            wait(10)
            compare(findByName(chat, "aiDockNotice", [], false), null)

            // InvalidTurn shows short sentence without disconnecting.
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "ready", "InvalidTurn must not disconnect")
            compare(chat.note, "Chưa thực hiện được. Hãy thử lại.")
        }

        // A new notice moves for a few frames. If it moves between press and release, the click
        // is lost. Waiting for one item is not enough: any pending layout can move the button.
        function clickWhenSettled(item) {
            let last = null
            tryVerify(() => {
                waitForPolish(Window.window)
                const p = item.mapToItem(null, 0, 0)
                const still = last !== null && p.x === last.x && p.y === last.y
                last = p
                // A new question's button does not take a click at once.
                return still && item.guarded !== true
            }, 2000)
            mouseClick(item)
        }

        // A file that may hold a key is not sent by an ordinary step.
        function test_only_the_button_that_sends_a_secret_is_red_data() {
            const rows = []
            for (const mode of ["consent", "secret"])
                for (const dark of [true, false])
                    rows.push({ tag: mode + (dark ? "-dark" : "-light"), mode: mode, dark: dark })
            return rows
        }
        function test_only_the_button_that_sends_a_secret_is_red(d) {
            if (!d.dark)
                applyPalette("#141c2b", "#f5f7fa", "#f5f7fa")
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            tryCompare(chat, "pending", false, 2000)
            chat.openShareNotice(d.mode, { Text: "x", Items: [], Confirm: false })
            waitForPolish(popupLayout)
            const notice = findByName(chat, "aiShareNotice", [], false)
            const confirm = findByName(notice, "aiShareConfirm", [], false)
            const cancel = findByName(notice, "aiShareCancel", [], false)
            const red = d.mode === "secret"
            compare(chat.theme.dark, d.dark)
            compare(confirm.destructive, red)
            compare(confirm.primary, !red)
            compare(colorHex(confirm.background.color), colorHex(red ? chat.theme.error : chat.theme.accent))
            compare(colorHex(confirm.contentItem.color), colorHex(chat.theme.accentText))
            // It starts on "Hủy", as before, and Tab goes between the two.
            tryCompare(cancel, "activeFocus", true, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(confirm, "activeFocus", true, 500)
            compare(confirm.background.border.width, 2)
            compare(colorHex(confirm.background.border.color), colorHex(chat.theme.text))
            keyClick(Qt.Key_Tab)
            tryCompare(cancel, "activeFocus", true, 500)
        }

        function test_send_with_items_consent_and_secret() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            chat.used = 0
            const composer = findComposer(chat, [])
            const send = findByName(chat, "aiSend", [], false)
            verify(composer && send)

            // Send is enabled with an item and NO text.
            stageItems(chat, [{ ID: "c1", Kind: "text", Name: "Cấu hình.txt", Bytes: 4096, Warn: "secret", Thumb: "" }])
            compare(composer.text, "")
            compare(send.enabled, true, "Send must be enabled with an item and no text")

            // Double Enter while a poll is pending sends turn: ONCE.
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: pollReply("ready", 0, [{ ID: "c1", Kind: "text", Name: "Cấu hình.txt", Bytes: 4096, Warn: "secret", Thumb: "" }]) },
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.ConsentRequired" } }
            ]
            chat.pollNow()
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Return)
            scene.flushHeldReplies()
            compare(scene.sentRequests.length, 2, "Double Enter during poll must queue turn once")
            compare(scene.sentRequests[0], "poll:edit:0:0")
            verify(scene.sentRequests[1].indexOf("turn:") === 0)
            const p1 = JSON.parse(scene.sentRequests[1].slice(5))
            compare(p1.Text, "")
            compare(p1.Items, ["c1"])
            compare(p1.Confirm, false)
            compare(p1.Chat, "")
            verify(typeof p1.Token === "string" && p1.Token.length > 0)

            // ConsentRequired opens aiShareNotice with exact copy and keeps draft and items.
            scene.flushHeldReplies()
            scene.holdReplies = false
            const consent = findByName(chat, "aiShareNotice", [], false)
            verify(consent !== null, "ConsentRequired must open aiShareNotice")
            const cTexts = allTexts(consent)
            verify(cTexts.indexOf("Gửi tệp tới Google?") !== -1)
            verify(cTexts.indexOf("Nội dung tệp, ảnh và ghi âm bạn đính kèm sẽ được gửi tới Gemini qua tài khoản Google của bạn. Google có thể lưu lại theo cài đặt tài khoản. Không thu hồi được sau khi gửi.") !== -1)
            const cancelBtn = findByName(consent, "aiShareCancel", [], false)
            const confirmBtn = findByName(consent, "aiShareConfirm", [], false)
            verify(cancelBtn && confirmBtn)
            compare(cancelBtn.text, "Hủy")
            compare(confirmBtn.text, "Đồng ý và gửi")
            compare(colorHex(confirmBtn.background.color), "#6bb4ff")
            confirmBtn.forceActiveFocus(Qt.TabFocusReason)
            compare(colorHex(confirmBtn.background.border.color), "#f2f5fa", "Focused accent button must use fg inner border")
            compare(confirmBtn.background.border.width, 2)

            // Tab cycles strictly between the two buttons.
            cancelBtn.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", confirmBtn, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", cancelBtn, 500)

            // Esc closes notice and keeps items.
            keyClick(Qt.Key_Escape)
            wait(20)
            compare(findByName(chat, "aiShareNotice", [], false), null)
            compare(findByName(chat, "aiStripList", [], false).count, 1)

            // Send again -> ConsentRequired -> "Đồng ý và gửi" enqueues share-accept, then same turn -> SecretWarning opens secret notice!
            scene.sentRequests = []
            composer.text = "Kiểm tra giúp"
            scene.queuedReplies = [
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.ConsentRequired" } },
                { isError: false, value: pollReply("ready", 0, [{ ID: "c1", Kind: "text", Name: "Cấu hình.txt", Bytes: 4096, Warn: "secret", Thumb: "" }]) },
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } }
            ]
            chat.submit()
            tryVerify(() => findByName(chat, "aiShareNotice", [], false) !== null, 2000)
            clickWhenSettled(findByName(chat, "aiShareConfirm", [], false))
            tryVerify(() => scene.sentRequests.length === 3 && !chat.pending, 2000)
            const p2 = JSON.parse(scene.sentRequests[0].slice(5))
            const p2Retry = JSON.parse(scene.sentRequests[2].slice(5))
            compare(p2.Text, "Kiểm tra giúp")
            compare(p2.Items, ["c1"])
            compare(p2.Confirm, false)
            compare(p2.Chat, "")
            verify(typeof p2.Token === "string" && p2.Token.length > 0)
            compare(scene.sentRequests[1], "share-accept")
            compare(p2Retry, p2)
            compare(composer.text, "Kiểm tra giúp", "Draft must stay until turn is accepted")

            // Secret notice asks with file name and "Vẫn gửi" sends Confirm:true for this turn only.
            const secret = findByName(chat, "aiShareNotice", [], false)
            verify(secret !== null, "SecretWarning must open after consent")
            verify(allTexts(secret).indexOf("Vẫn gửi Cấu hình.txt?") !== -1)
            compare(findByName(secret, "aiShareConfirm", [], false).text, "Vẫn gửi")
            const secretIcon = findByName(secret, "aiShareIcon", [], false)
            compare(secretIcon.name, "warning")
            compare(colorHex(secretIcon.color), "#f5b245")

            // Removing a card while confirmation is open closes it and keeps draft.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: pollReply("ready", 0, []) }]
            findByName(chat, "aiItemRemove", [], false).clicked()
            tryCompare(chat, "pending", false, 2000)
            compare(findByName(chat, "aiShareNotice", [], false), null, "Removing a card must close open confirmation")
            compare(composer.text, "Kiểm tra giúp", "Removing a card must keep draft")

            // Re-stage secret item, trigger SecretWarning, click "Vẫn gửi", verify Confirm:true and draft cleared on acceptance.
            stageItems(chat, [{ ID: "c2", Kind: "text", Name: "secret.txt", Bytes: 1024, Warn: "secret", Thumb: "" }])
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } },
                { fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: JSON.stringify({ State: "streaming", Model: "gemini-4-hydrogen-medium", Used: 1, Items: [], Turn: { Token: tok, State: "sent" } }) }
                } },
                { isError: false, value: pollReply("ready", 1, []) } // ends the 40 ms polls of streaming
            ]
            chat.submit()
            tryVerify(() => findByName(chat, "aiShareNotice", [], false) !== null, 2000)
            clickWhenSettled(findByName(chat, "aiShareConfirm", [], false))
            tryVerify(() => scene.sentRequests.length === 3 && !chat.pending, 2000)
            verify(scene.sentRequests[2].startsWith("poll:"))
            const p3 = JSON.parse(scene.sentRequests[0].slice(5))
            const p3Confirm = JSON.parse(scene.sentRequests[1].slice(5))
            compare(p3.Text, "Kiểm tra giúp")
            compare(p3.Items, ["c2"])
            compare(p3.Confirm, false)
            compare(p3.Chat, "")
            verify(typeof p3.Token === "string" && p3.Token.length > 0)
            compare(p3Confirm.Text, "Kiểm tra giúp")
            compare(p3Confirm.Items, ["c2"])
            compare(p3Confirm.Confirm, true)
            compare(p3Confirm.Token, p3.Token)
            compare(p3Confirm.Chat, "")
            compare(composer.text, "", "Accepted turn must clear draft")
            compare(findByName(chat, "aiStrip", [], false), null, "Accepted turn must clear strip")

            // Next turn resets Confirm back to false.
            stageItems(chat, [{ ID: "c3", Kind: "text", Name: "secret2.txt", Bytes: 1024, Warn: "secret", Thumb: "" }])
            chat.phase = "ready"
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.SecretWarning" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1)
            const p4 = JSON.parse(scene.sentRequests[0].slice(5))
            compare(p4.Text, "")
            compare(p4.Items, ["c3"])
            compare(p4.Confirm, false)
            compare(p4.Chat, "")
            verify(typeof p4.Token === "string" && p4.Token.length > 0)
            // Losing tab closes open notice and keeps draft and items.
            composer.text = "Giữ lại"
            host.visible = false
            wait(20)
            host.visible = true
            wait(20)
            compare(findByName(chat, "aiShareNotice", [], false), null, "Losing tab must close open notice")
            compare(composer.text, "Giữ lại")
            compare(findByName(chat, "aiStripList", [], false).count, 1)
        }

        function test_logout_goes_ahead_of_queued_actions() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: pollReply("ready", 0, []) },
                { isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 0 }) }
            ]
            chat.pollNow()
            compare(chat.enqueue("detach:x"), true)
            compare(chat.enqueue("logout"), true)
            scene.flushHeldReplies()
            compare(scene.sentRequests, ["poll:edit:0:0", "logout"], "logout must jump ahead of queued actions")
            scene.flushHeldReplies()
            compare(chat.phase, "closed")
            compare(chat.pending, false)
        }

        function test_files_from_the_dialog_are_attached() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            scene.pickedFiles = ["file:///tmp/a.png", "file:///tmp/b.txt"]
            compare(scene.pickedFiles.length, 2)
            scene.holdReplies = true
            chat.attachUrls(scene.pickedFiles)
            compare(scene.sentRequests, ['attach:["file:///tmp/a.png","file:///tmp/b.txt"]'])
            for (const bad of [null, undefined, "file:///tmp/a.png", [], ["https://example.org/a.png"]])
                chat.attachUrls(bad)
            compare(chat.requestQueue.length, 0)
        }

        // What the user agrees to send is what the notice was opened for.
        function test_items_do_not_change_under_the_share_notice() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const item = id => ({ ID: id, Kind: "text", Name: id + ".txt", Bytes: 1, Warn: "", Thumb: "" })
            stageItems(chat, [item("a")])
            chat.openShareNotice("consent", { Text: "", Items: ["a"] })
            compare(chat.canAttach, false, "nothing can be added while the notice asks")
            stageItems(chat, [item("a")])
            compare(chat.shareNoticeOpen, true)
            stageItems(chat, [item("a"), item("b")])
            compare(chat.shareNoticeOpen, false, "an item that arrives late withdraws the question")
            compare(chat.canAttach, true)
        }

        // Reading files or searching can take seconds. Stop and sign-out do not wait for it.
        function test_stop_and_logout_pass_slow_calls() {
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            chat.phase = "streaming"
            chat.used = 1
            scene.holdReplies = true
            const streaming = pollReply("streaming", 1, [])
            scene.queuedReplies = [
                { isError: false, value: streaming },
                { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1 }) },
                { isError: false, value: streaming },
                { isError: false, value: streaming },
                { isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 1 }) }
            ]
            const slow = 'attach:["file:///tmp/a.png"]'
            compare(chat.enqueue(slow), true)
            compare(chat.enqueue("detach:x"), true)
            chat.requestStop()
            chat.requestStop()
            compare(scene.sentRequests, [slow, "cancel"], "■ must not wait for a slow call, and is sent once")
            scene.heldCallbacks.splice(1, 1)[0]()
            compare(chat.pending, true, "the slow call is still on its way")
            compare(chat.stopQueued, true, "■ stays off until the answer ends")
            compare(scene.sentRequests.length, 2)
            scene.flushHeldReplies()
            compare(scene.sentRequests, [slow, "cancel", "detach:x"])
            scene.flushHeldReplies()

            chat.phase = "ready"
            compare(chat.enqueue("paste"), true)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const logout = findByName(menu, "aiLogoutMenuItem", [], true)
            compare(logout.enabled, true, "Đăng xuất must work during a slow call")
            mouseClick(logout)
            tryVerify(() => findByName(chat, "aiSignOutConfirm", [], false) !== null, 1000)
            const confirm = findByName(chat, "aiSignOutConfirm", [], false)
            tryCompare(confirm, "guarded", false, 2000)
            wait(40)
            mouseClick(confirm)
            compare(scene.sentRequests.slice(3), ["paste", "logout"])
            const late = scene.heldCallbacks.shift()
            scene.flushHeldReplies()
            compare(chat.phase, "closed")
            wait(20)
            const destroyed = scene.destroyedReplies
            late()
            tryCompare(scene, "destroyedReplies", destroyed + 1, 1000)
            compare(chat.phase, "closed", "the answer of a dropped call must change nothing")
            compare(chat.pending, false)
        }

        function test_footer_and_narrow_model_chip() {
            host.width = 368
            let chat = loadChat(350, false)
            chat.modelName = "Hydrogen"
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            const notice = findByName(chat, "aiTopNoticeText", [], false)
            verify(notice !== null)
            compare(notice.text, "Chạy trong môi trường cách ly, không dùng công cụ.")
            const chip = findByName(chat, "aiModelChip", [], false)
            verify(chip !== null)
            const chipName = findByName(chip, "aiModelName", [], false)
            const chipEffort = findByName(chip, "aiModelEffort", [], false)
            const chipCaret = findByName(chip, "aiModelCaret", [], false)
            verify(chipName && chipEffort && chipCaret)
            compare(findByName(chip, "aiModelSpark", [], false), null, "The drawn chip has no spark")
            compare(chipName.text + chipEffort.text, "Hydrogen · Medium")
            compare(chipCaret.name, "caret")

            host.width = 550
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            compare(findByName(chip, "aiModelSpark", [], false), null, "The drawn chip has no spark")
            compare(chipName.text + chipEffort.text, "Hydrogen · Medium")
            compare(chipCaret.visible, true)
        }

        function test_lifecycle_no_idle_timers_and_destroy_open_ui() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            // 1. No idle timers when strip is shown.
            let chat = loadChat(350, false)
            chat.phase = "ready"
            stageItems(chat, [
                { ID: "t1", Kind: "text", Name: "a.txt", Bytes: 100, Warn: "", Thumb: "" }
            ])
            wait(50)
            const timers = findTimers(chat, [], [])
            for (let i = 0; i < timers.length; ++i)
                verify(!timers[i].running, "No timer may run while idle: " + timers[i].objectName)

            // 2a. Destroy with open notice, drag overlay, and file dialog.
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            chat.transportEnabled = true
            chatSentinel.createObject(chat)

            // The answer that opens the notice can arrive while a file is dragged.
            let dropArea = findByName(chat, "aiDropArea", [], true)
            dropArea.handleDragEnter({ hasUrls: true, urls: ["file:///tmp/a.png"], accepted: false, accept: function() {} })
            let dropLoader = findByName(chat, "aiDropOverlayLoader", [], true)
            tryCompare(dropLoader, "active", true, 500)
            overlaySentinel.createObject(dropLoader.item)

            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.ConsentRequired" } }]
            chat.submit()
            tryVerify(() => findByName(chat, "aiShareNotice", [], false) !== null, 2000)
            overlaySentinel.createObject(findByName(chat, "aiShareNotice", [], false))

            let fdLoader = findByName(chat, "aiFileDialogLoader", [], true)
            fdLoader.active = true
            tryVerify(() => fdLoader.item !== null, 1000)
            overlaySentinel.createObject(fdLoader.item)

            const overlay = T.Overlay.overlay
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            tryCompare(scene, "destroyedOverlays", 3, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "No visible overlay child may leak on destroy (notice)")

            // 2b. Destroy with open attach menu, drag overlay, and file dialog.
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
            chat = loadChat(350, false)
            chat.phase = "ready"
            chatSentinel.createObject(chat)

            const attach = findByName(chat, "aiAttach", [], false)
            verify(attach !== null)
            mouseClick(attach)
            const menu = findByName(chat, "aiAttachMenu", [], true)
            tryCompare(menu, "opened", true, 1000)
            overlaySentinel.createObject(menu)

            dropArea = findByName(chat, "aiDropArea", [], true)
            dropArea.handleDragEnter({ hasUrls: true, urls: ["file:///tmp/b.png"], accepted: false, accept: function() {} })
            dropLoader = findByName(chat, "aiDropOverlayLoader", [], true)
            tryCompare(dropLoader, "active", true, 500)
            overlaySentinel.createObject(dropLoader.item)

            fdLoader = findByName(chat, "aiFileDialogLoader", [], true)
            fdLoader.active = true
            tryVerify(() => fdLoader.item !== null, 1000)
            overlaySentinel.createObject(fdLoader.item)

            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            tryCompare(scene, "destroyedOverlays", 3, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "No visible overlay child may leak on destroy (menu)")
        }
    }
}
