import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft

// Voice clips. No call is answered by itself: each test answers in order, so a
// poll can never end the session behind a test's back.
Item {
    id: scene
    width: 640
    height: 520

    property var sentRequests: []
    property var held: []
    property int destroyedChats: 0
    property int hostEscapes: 0

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    Component {
        id: chatSentinel
        QtObject {
            Component.onDestruction: scene.destroyedChats += 1
        }
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sentRequests.push(req)
            scene.held.push({ req: req, resolve: resolve, reject: reject })
        }
    })

    T.Control {
        id: host
        width: 368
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

    TestCase {
        name: "Recorder"
        when: windowShown

        readonly property var quiet: /TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/

        function init() {
            AiDraft.clear()
            if (AiDraft.voiceNotice !== undefined)
                AiDraft.voiceNotice = ""
            scene.sentRequests = []
            scene.held = []
            scene.destroyedChats = 0
            scene.hostEscapes = 0
            host.visible = true
            host.width = 368
            applyPalette(true)
            if (Window.window)
                Window.window.requestActivate()
        }

        function cleanup() {
            scene.held = []
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            AiDraft.clear()
            if (AiDraft.voiceNotice !== undefined)
                AiDraft.voiceNotice = ""
            scene.sentRequests = []
            scene.held = []
            host.visible = true
        }

        function applyPalette(dark) {
            const fg = dark ? "#f5f7fc" : "#182230"
            const bg = dark ? "#191e27" : "#f8fafc"
            host.bgColor = bg
            const groups = [host.palette, host.palette.active, host.palette.inactive]
            for (let i = 0; i < groups.length; ++i) {
                if (!groups[i]) continue
                groups[i].text = fg
                groups[i].windowText = fg
                groups[i].base = bg
                groups[i].window = bg
            }
        }

        function loadChat(availH) {
            loader.Layout.preferredHeight = availH && availH > 350 ? availH : -1
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false, sessionBus: scene.fakeBus })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            const chat = loader.item
            chat.availableHeight = availH || 350
            chat.transportEnabled = true
            waitForPolish(popupLayout)
            wait(10)
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 500)
            }
            return chat
        }

        function loadLive() {
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: true, sessionBus: scene.fakeBus })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
            chat.availableHeight = 350
            waitForPolish(popupLayout)
            waitForRequest("poll:edit:0:0")
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 500)
            }
            return chat
        }

        // A pending layout anywhere in the window can move a button under the pointer.
        function click(item) {
            if (Window.window)
                waitForPolish(Window.window)
            settle()
            mouseClick(item)
        }

        // A row that has just replaced the other ignores the pointer for a moment.
        function settle() {
            const chat = loader.item
            const guard = chat ? byName(chat, "aiSwapGuard") : null
            if (!guard || !guard.enabled)
                return
            tryCompare(guard, "enabled", false, 2000)
            // A recording polls on meanwhile. Answer it, or the next verb would wait behind it.
            if (chat.recording && scene.held.length === 1 && scene.held[0].req.indexOf("poll:") === 0) {
                const reply = page(rec(chat.recordSeconds, chat.recordLevel))
                reply.State = chat.phase
                delete reply.Items
                answer(reply)
                verify(chat.recording, "the answer keeps the recording going")
            }
        }

        // ---- protocol helpers ----

        function view(extra) {
            return Object.assign({ State: "ready", Model: "gemini-4-hydrogen-medium", Used: 0, Items: [] }, extra || {})
        }

        function page(extra) {
            return Object.assign(view(), { Next: "0:0", More: false, Blocks: null, Delta: "" }, extra || {})
        }

        function apply(chat, obj) {
            const parsed = chat.parseReply(JSON.stringify(obj), obj.Next !== undefined)
            verify(parsed !== null, "reply must parse: " + JSON.stringify(obj))
            chat.acceptPage(parsed, false)
            waitForPolish(popupLayout)
            wait(10)
        }

        function deliver(call, isError, value, errName) {
            const reply = replyObj.createObject(scene, { isError: isError, value: value, error: ({ name: errName }) })
            if (isError)
                call.reject(reply)
            else
                call.resolve(reply)
            waitForPolish(popupLayout)
            wait(5)
        }

        function answer(obj) {
            verify(scene.held.length > 0, "no call is waiting for an answer")
            const call = scene.held.shift()
            const full = Object.assign({}, obj)
            if (call.req.indexOf("poll:") === 0 && full.Next === undefined) {
                full.Next = "0:0"
                full.More = false
                full.Blocks = null
                full.Delta = ""
            }
            deliver(call, false, JSON.stringify(full), "")
        }

        function refuse(errName) {
            verify(scene.held.length > 0, "no call is waiting for an answer")
            deliver(scene.held.shift(), true, "", errName)
        }

        function waitForRequest(req) {
            tryVerify(() => scene.held.length > 0 && scene.held[0].req.indexOf(req) === 0, 1500,
                "expected " + req + ", got " + JSON.stringify(scene.sentRequests))
        }

        function verbs() {
            return scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
        }

        function clip(extra) {
            return Object.assign({ ID: "v1", Kind: "audio", Name: "Ghi âm 1.wav", Bytes: 589824, Seconds: 18.4 }, extra || {})
        }

        function fileItem(id, name) {
            return { ID: id, Kind: "text", Name: name, Bytes: 4096 }
        }

        function rec(seconds, level) {
            return { CanRecord: true, Recording: { Seconds: seconds, Level: level } }
        }

        // Nested layouts and list delegates are built a frame later.
        function recorderOf(chat) {
            const r = byName(chat, "aiRecorder")
            tryVerify(() => r.visible && r.width > 200, 1000, "the recorder must be laid out")
            if (Window.window)
                waitForPolish(Window.window)
            return r
        }

        function cardOf(chat, id) {
            const find = () => allByName(chat, "aiAttachmentCard").filter(c => c.itemId === id)[0]
            tryVerify(() => find() !== undefined, 1000, "card " + id + " must exist")
            return find()
        }

        // Click the microphone and let the broker confirm.
        function startRecording(chat, extra) {
            click(byName(chat, "aiMic"))
            waitForRequest("rec-start")
            answer(view(Object.assign(rec(0, 0), extra || {})))
            recorderOf(chat)
            tryCompare(byName(chat, "aiRecordDone"), "activeFocus", true, 1000)
        }

        // ---- object helpers ----

        function walk(node, pred, out, seen, includeHidden) {
            if (!node || (!includeHidden && node.visible === false) || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                walk(node.contentItem, pred, out, seen, includeHidden)
            if (node.footerItem)
                walk(node.footerItem, pred, out, seen, includeHidden)
            for (let i = 0; node.data && i < node.data.length; ++i)
                walk(node.data[i], pred, out, seen, includeHidden)
            for (let i = 0; node.children && i < node.children.length; ++i)
                walk(node.children[i], pred, out, seen, includeHidden)
            return out
        }

        function byName(node, name) {
            const hit = walk(node, n => n.objectName === name, [], [], true)
            return hit.length > 0 ? hit[0] : null
        }

        function allByName(node, name) {
            return walk(node, n => n.objectName === name, [], [], false)
        }

        function composerOf(chat) {
            return walk(chat, n => n instanceof TextEdit && !n.readOnly, [], [], true)[0]
        }

        function texts(node) {
            return walk(node, n => n instanceof Text && n.visible && String(n.text).length > 0, [], [], false)
                .map(n => String(n.text))
        }

        function textNode(node, text) {
            return walk(node, n => n instanceof Text && String(n.text) === text, [], [], false)[0]
        }

        function noticeTexts(chat) {
            const n = byName(chat, "aiDockNotice")
            return n.visible ? texts(n) : []
        }

        function pollTimer(chat) {
            return walk(chat, n => n.objectName === "aiPollTimer", [], [], true)[0]
        }

        function colorHex(c) {
            function h2(v) {
                const n = Math.max(0, Math.min(255, Math.round(v * 255)))
                return (n < 16 ? "0" : "") + n.toString(16)
            }
            return "#" + h2(c.r) + h2(c.g) + h2(c.b)
        }

        function rectIn(item, ref) {
            const p = item.mapToItem(ref, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height, r: p.x + item.width, b: p.y + item.height }
        }

        function near(a, b, label) {
            verify(Math.abs(a - b) <= 0.6, label + ": expected " + b + ", got " + a)
        }

        // ---- tests ----

        function test_parse_reply_validates_voice_fields() {
            failOnWarning(quiet)
            const chat = loadChat()
            const parse = extra => chat.parseReply(JSON.stringify(view(extra)), false)

            const plain = parse({})
            verify(plain !== null)
            const good = parse({ CanRecord: true, Recording: { Seconds: 1.5, Level: 0.25 }, Playing: "v1",
                VoiceNotice: "short", Items: [clip()] })
            verify(good !== null)
            compare(good.Recording.Level, 0.25)
            compare(parse({ Recording: { Seconds: 0, Level: 7 } }).Recording.Level, 1, "Level is clamped to 1")
            compare(parse({ Recording: { Seconds: 0, Level: -2 } }).Recording.Level, 0, "Level is clamped to 0")
            verify(parse({ VoiceNotice: "microphone" }) !== null)

            const bad = [
                { CanRecord: "yes" }, { CanRecord: 1 }, { CanRecord: null },
                { Recording: true }, { Recording: null }, { Recording: [] },
                { Recording: { Level: 0 } }, { Recording: { Seconds: 1 } },
                { Recording: { Seconds: "1", Level: 0 } }, { Recording: { Seconds: 1, Level: "0" } },
                { Recording: { Seconds: -1, Level: 0 } },
                { Playing: 3 }, { Playing: null },
                { VoiceNotice: "loud" }, { VoiceNotice: 1 },
                { Items: [clip({ Seconds: "18" })] }, { Items: [clip({ Seconds: -1 })] }
            ]
            for (let i = 0; i < bad.length; ++i)
                compare(parse(bad[i]), null, "must be a protocol error: " + JSON.stringify(bad[i]))
            // JSON cannot carry Infinity as such, but 1e999 reads as Infinity.
            compare(chat.parseReply('{"State":"ready","Used":0,"Recording":{"Seconds":1e999,"Level":0}}', false), null)
        }

        function test_mic_is_absent_until_the_broker_allows_it_data() {
            return [{ tag: "absent", extra: {} }, { tag: "false", extra: { CanRecord: false } }]
        }

        function test_mic_is_absent_until_the_broker_allows_it(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view(data.extra))
            const mic = byName(chat, "aiMic")
            const send = byName(chat, "aiSend")
            const review = byName(chat, "aiReviewMode")
            const composer = composerOf(chat)
            verify(mic !== null, "aiMic must exist")
            compare(mic.visible, false)
            compare(mic.width, 0, "a hidden microphone takes no width")

            composer.text = "Bản nháp còn nguyên"
            review.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(send, "activeFocus", true, 500, "Tab goes from Ask Review to send")
            const sendRight = rectIn(send, chat).r

            composer.forceActiveFocus()
            composer.select(2, 7)
            const selected = composer.selectedText
            apply(chat, view({ CanRecord: true }))
            compare(mic.visible, true, "a later true shows the microphone")
            compare(mic.width, 28)
            compare(composer.text, "Bản nháp còn nguyên")
            compare(composer.activeFocus, true)
            compare(composer.selectedText, selected)
            near(rectIn(send, chat).r, sendRight, "send stays at the right edge")

            review.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(mic, "activeFocus", true, 500, "Ask Review → micro")
            keyClick(Qt.Key_Tab)
            tryCompare(send, "activeFocus", true, 500, "micro → gửi")

            // A button that goes away does not take the keys with it.
            mic.forceActiveFocus()
            apply(chat, view({}))
            compare(mic.visible, false)
            tryCompare(composer, "activeFocus", true, 500)
        }

        function test_mic_look_follows_drawing_data() {
            const out = []
            for (const w of [348, 368, 600])
                for (const dark of [true, false])
                    out.push({ tag: w + (dark ? " dark" : " light"), w: w, dark: dark })
            return out
        }

        function test_mic_look_follows_drawing(data) {
            failOnWarning(quiet)
            host.width = data.w
            applyPalette(data.dark)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const mic = byName(chat, "aiMic")
            const send = byName(chat, "aiSend")
            const attach = byName(chat, "aiAttach")
            const box = byName(chat, "aiComposer")
            const review = byName(chat, "aiReviewMode")
            const chip = byName(chat, "aiModelChip")
            const wide = data.w >= 520
            const gap = wide ? 8 : 4
            const inset = wide ? 12 : 8
            const ink = data.dark ? { text: "#f2f5fa", accent: "#6bb4ff", disabled: "#8493a9", panel: "#161a22" }
                : { text: "#141c2b", accent: "#005cc5", disabled: "#647084", panel: "#f5f7fa" }

            compare(mic.enabled, true)
            compare(mic.Accessible.name, "Ghi âm")
            compare(mic.width, wide ? 32 : 28)
            compare(mic.height, wide ? 32 : 28)
            near(rectIn(send, box).x - rectIn(mic, box).r, gap, "micro sits left of send")
            near(box.width - rectIn(send, box).r, inset, "send right inset")
            near(rectIn(attach, box).x, inset, "＋ left inset")
            verify(rectIn(review, box).r + gap <= rectIn(mic, box).x + 0.6, "no overlap with Ask Review")
            near(rectIn(chip, box).x - rectIn(attach, box).r, gap, "tool gap")
            if (data.w === 348)
                // 348 less 12 px of panel padding and 8 px of composer inset on each side.
                near(rectIn(send, box).r - rectIn(attach, box).x, 308, "row width at 348")

            const glyph = walk(mic, n => n.objectName === "aiGlyph", [], [], false)[0]
            compare(glyph.name, "mic")
            compare(glyph.width, 20)
            compare(colorHex(glyph.color), ink.text)
            compare(mic.background.border.width, 0)
            compare(mic.topPadding + mic.bottomPadding + mic.leftPadding + mic.rightPadding, 0)
            mic.forceActiveFocus(Qt.TabFocusReason)
            compare(mic.background.border.width, 2)
            compare(colorHex(mic.background.border.color), ink.accent)
            composerOf(chat).forceActiveFocus()

            const five = []
            for (let i = 0; i < 5; ++i)
                five.push(fileItem("f" + i, "t" + i + ".txt"))
            apply(chat, view({ CanRecord: true, Items: five }))
            compare(mic.visible, true)
            compare(mic.enabled, false, "five items leave no room for a clip")
            compare(mic.Accessible.name, "Không thể ghi âm khi đã đủ 5 mục")
            compare(colorHex(glyph.color), ink.disabled)
            compare(mic.background.border.width, 0)
            compare(mic.background.color.a, 0, "only the ink says that it cannot be used")
            compare(mic.background.radius, 8)
        }

        function test_mic_works_only_when_ready_and_never_hides_stop() {
            failOnWarning(quiet)
            const chat = loadChat()
            const mic = byName(chat, "aiMic")
            for (const st of ["offline", "login", "connecting", "choose", "streaming", "interrupted", "failed", "limit", "closed"]) {
                apply(chat, view({ State: st, CanRecord: true }))
                compare(mic.enabled, false, st)
            }
            apply(chat, view({ State: "streaming", CanRecord: true }))
            const send = byName(chat, "aiSend")
            compare(send.visible, true)
            compare(send.enabled, true)
            compare(byName(chat, "aiStopGlyph").visible, true, "■ stays beside the microphone")
            verify(rectIn(mic, chat).r <= rectIn(send, chat).x, "the microphone never covers ■")

            apply(chat, view({ CanRecord: true }))
            compare(mic.enabled, true)
            // A request that changes state is waiting for its answer.
            chat.enqueue("folder-remove:x")
            wait(5)
            compare(mic.enabled, false, "pending request")
            click(mic)
            answer(view({ CanRecord: true }))
            compare(verbs(), ["folder-remove:x"])
            compare(mic.enabled, true)

            // A poll is not such a request, but what waits behind it is.
            chat.pollNow()
            compare(mic.enabled, true, "a poll alone does not lock the microphone")
            chat.enqueue("folder-remove:y")
            compare(mic.enabled, false, "queued request")
        }

        function test_start_replaces_tools_row_and_locks_the_rest() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, page({ CanRecord: true, Items: [fileItem("a", "a.txt")], Next: "1:0",
                Models: [{ Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                    { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }],
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ", Language: "" }] }))
            const composer = composerOf(chat)
            composer.text = "Nháp @x"
            composer.cursorPosition = composer.length
            const mic = byName(chat, "aiMic")
            const recorder = byName(chat, "aiRecorder")
            const attach = byName(chat, "aiAttach")
            const send = byName(chat, "aiSend")
            verify(recorder !== null, "aiRecorder must exist")
            compare(recorder.visible, false)
            const toolsTop = rectIn(send, chat).y
            compare(chat.modelCanOpen, true, "the menu could open before the recording")
            chat.activateModelChip()
            tryCompare(byName(chat, "aiModelMenu"), "opened", true, 500)
            chat.activateModelChip()
            tryCompare(byName(chat, "aiModelMenu"), "opened", false, 500)
            const boxHeight = byName(chat, "aiComposer").height

            click(mic)
            click(mic)
            waitForRequest("rec-start")
            compare(verbs(), ["rec-start"], "a double click starts once")
            compare(send.enabled, false, "no send while the recording starts")
            const items = [fileItem("a", "a.txt")]
            answer(view(Object.assign(rec(18.9, 0.75), { Items: items })))

            compare(recorder.visible, true)
            recorderOf(chat)
            compare(attach.visible, false, "the recorder replaces the tools row")
            compare(send.visible, false)
            compare(mic.visible, false)
            const doneBtn = byName(chat, "aiRecordDone")
            compare(doneBtn.height, 28)
            near(rectIn(doneBtn, chat).y, toolsTop, "same place as the tools row")
            compare(byName(chat, "aiComposer").height, boxHeight, "the composer keeps its height")
            const done = byName(chat, "aiRecordDone")
            tryCompare(done, "activeFocus", true, 1000, "Xong gets the first focus")

            const icon = walk(byName(recorder, "aiRecordState"), n => n.objectName === "aiGlyph", [], [], false)[0]
            compare(icon.name, "mic")
            compare(icon.width, 16)
            compare(colorHex(icon.color), "#ff808b")
            const label = textNode(recorder, "Đang ghi")
            verify(label && label.font.weight === Font.DemiBold)
            compare(colorHex(label.color), "#ff808b")
            compare(label.font.pixelSize, 13)
            const time = textNode(recorder, "00:18")
            verify(time, "time: " + JSON.stringify(texts(recorder)))
            compare(colorHex(time.color), "#f2f5fa")

            const bars = allByName(recorder, "aiRecordBar")
            compare(bars.length, 10)
            const heights = [4, 8, 16, 12, 8, 20, 12, 16, 8, 4]
            for (let i = 0; i < 10; ++i) {
                compare(bars[i].height, heights[i], "bar " + i)
                compare(bars[i].radius, 4)
                compare(colorHex(bars[i].color), i < 8 ? "#6bb4ff" : "#303846", "bar " + i)
            }
            near(bars[1].x - (bars[0].x + bars[0].width), 4, "bar gap")
            const meter = byName(recorder, "aiRecordMeter")
            compare(meter.height, 20)

            // Draft, cards and transcript stay.
            compare(composer.text, "Nháp @x")
            compare(byName(chat, "aiStripList").count, 1)
            verify(texts(chat).indexOf("Câu cũ") !== -1)

            // Enter does not send, and nothing else is offered.
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            chat.submit()
            compare(composer.text, "Nháp @x")
            compare(chat.canAttach, false)
            keyClick(Qt.Key_Space)
            keyClick(Qt.Key_At, Qt.ShiftModifier)
            wait(5)
            compare(chat.mentionOpen, false, "@ stays closed while recording")
            const dropArea = byName(chat, "aiDropArea")
            const drag = { hasUrls: true, urls: ["file:///tmp/a.png"], accepted: true, accept: function() { this.accepted = true } }
            dropArea.handleDragEnter(drag)
            compare(drag.accepted, false, "no drag while recording")
            const drop = { hasUrls: true, urls: ["file:///tmp/a.png"], accepted: true, accept: function() { this.accepted = true } }
            dropArea.handleDrop(drop)
            compare(drop.accepted, false, "no drop while recording")
            chat.attachUrls(["file:///tmp/a.png"])
            chat.foldersRequested()
            compare(byName(chat, "aiFolderPopup").opened, false)
            chat.activateModelChip()
            compare(byName(chat, "aiModelMenu").opened, false)
            compare(chat.modelCanOpen, false)
            compare(verbs(), ["rec-start"])

            // One level value, no history.
            apply(chat, view(Object.assign(rec(19, 0.25), { Items: items })))
            const lit = allByName(recorder, "aiRecordBar").filter(b => colorHex(b.color) === "#6bb4ff")
            compare(lit.length, 3)

            // A false CanRecord does not hide the recorder.
            apply(chat, view({ CanRecord: false, Recording: { Seconds: 20, Level: 0 }, Items: items }))
            compare(recorder.visible, true)

            const moving = walk(recorder, n => /Animation|Animator|ShaderEffect|Timer/.test(String(n)), [], [], true)
            compare(moving.length, 0, "no animation, shader or timer in the recorder")
        }

        function test_open_popups_close_when_recording_shows_up() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            click(byName(chat, "aiAttach"))
            const menu = byName(chat, "aiAttachMenu")
            tryCompare(menu, "opened", true, 500)
            apply(chat, view(rec(1, 0)))
            compare(menu.visible, false)
            tryCompare(byName(chat, "aiRecordDone"), "activeFocus", true, 1000)

            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.forceActiveFocus()
            composer.insert(0, "@")
            composer.cursorPosition = 1
            compare(chat.mentionOpen, true)
            apply(chat, view(rec(1, 0)))
            compare(chat.mentionOpen, false)
        }

        function test_recorder_geometry_and_colours_data() { return test_mic_look_follows_drawing_data() }

        function test_recorder_geometry_and_colours(data) {
            failOnWarning(quiet)
            host.width = data.w
            applyPalette(data.dark)
            const chat = loadChat()
            apply(chat, view(rec(120, 1)))
            const recorder = recorderOf(chat)
            const box = byName(chat, "aiComposer")
            const cancel = byName(chat, "aiRecordCancel")
            const done = byName(chat, "aiRecordDone")
            const meter = byName(recorder, "aiRecordMeter")
            const state = byName(recorder, "aiRecordState")
            const label = textNode(recorder, "Đang ghi")
            const time = textNode(recorder, "02:00")
            verify(label && label.visible && time && meter.visible)
            compare(time.truncated, false)
            compare(label.truncated, false)
            const wide = data.w >= 520
            const inset = wide ? 12 : 8
            const control = wide ? 32 : 28
            const ink = data.dark ? { text: "#f2f5fa", accent: "#6bb4ff", accentText: "#08182e" }
                : { text: "#141c2b", accent: "#005cc5", accentText: "#ffffff" }
            near(rectIn(recorder, box).x, inset, "row left inset")
            near(box.width - rectIn(recorder, box).r, inset, "row right inset")
            near(box.height - rectIn(recorder, box).b, 8, "row bottom inset")
            near(rectIn(state, recorder).x, 0, "state")
            near(rectIn(time, recorder).x - rectIn(state, recorder).r, 8, "state → time")
            near(rectIn(meter, recorder).x - rectIn(time, recorder).r, 8, "time → meter")
            near(rectIn(cancel, recorder).x - rectIn(meter, recorder).r, 8, "meter → Hủy")
            near(rectIn(done, recorder).x - rectIn(cancel, recorder).r, 8, "Hủy → Xong")
            near(rectIn(done, recorder).r, recorder.width, "Xong at the right edge")
            verify(meter.width >= 24)

            for (const b of [cancel, done]) {
                compare(b.height, control)
                compare(b.background.radius, 8)
                compare(b.background.height, control)
                compare(b.background.width, b.width)
                compare(b.leftPadding, 8)
                compare(b.rightPadding, 8)
                compare(b.topPadding, 0)
                compare(b.bottomPadding, 0)
                compare(b.contentItem.truncated, false)
                compare(b.contentItem.font.pixelSize, 13)
                compare(b.contentItem.font.weight, Font.Medium)
                near(b.width, Math.max(control, b.contentItem.implicitWidth + 16), "button width")
            }
            compare(cancel.contentItem.text, "Hủy")
            compare(done.contentItem.text, "Xong")
            compare(cancel.Accessible.name, "Hủy")
            compare(done.Accessible.name, "Xong")
            compare(colorHex(cancel.contentItem.color), ink.text)
            compare(colorHex(done.contentItem.color), ink.accentText)
            compare(colorHex(done.background.color), ink.accent)

            tryCompare(done, "activeFocus", true, 1000)
            compare(done.background.border.width, 2)
            compare(colorHex(done.background.border.color), ink.text)
            compare(cancel.background.border.width, 0)
            cancel.forceActiveFocus(Qt.TabFocusReason)
            compare(cancel.background.border.width, 2)
            compare(colorHex(cancel.background.border.color), ink.accent)
        }

        function test_tab_order_and_cancel_button() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Nháp"
            startRecording(chat)
            const cancel = byName(chat, "aiRecordCancel")
            const done = byName(chat, "aiRecordDone")
            keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
            tryCompare(cancel, "activeFocus", true, 500, "Shift+Tab: Xong → Huỷ")
            keyClick(Qt.Key_Tab)
            tryCompare(done, "activeFocus", true, 500, "Tab: Huỷ → Xong")
            cancel.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            click(cancel)
            waitForRequest("rec-cancel")
            compare(verbs(), ["rec-start", "rec-cancel"], "cancel is sent once")
            answer(view({ CanRecord: true }))
            compare(byName(chat, "aiRecorder").visible, false)
            tryCompare(composer, "activeFocus", true, 500)
            compare(composer.text, "Nháp")
            compare(byName(chat, "aiStrip").visible, false)
            compare(verbs(), ["rec-start", "rec-cancel"], "nothing was queued behind it")
        }

        function test_done_makes_a_card_and_sends_nothing() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Nghe giúp mình"
            startRecording(chat)
            const done = byName(chat, "aiRecordDone")
            click(done)
            click(done)
            keyClick(Qt.Key_Space)
            waitForRequest("rec-stop")
            compare(verbs(), ["rec-start", "rec-stop"], "Xong is sent once")
            answer(view({ CanRecord: true, Items: [clip()] }))
            tryCompare(composer, "activeFocus", true, 500)
            compare(composer.text, "Nghe giúp mình")
            compare(byName(chat, "aiRecorder").visible, false)
            compare(byName(chat, "aiMic").visible, true)
            const card = cardOf(chat, "v1")
            verify(byName(card, "aiItemPlay") !== null, "the card has a play button")
            verify(byName(card, "aiItemRemove") !== null)
            verify(texts(card).indexOf("00:18 · 576 KB") !== -1, JSON.stringify(texts(card)))
            verify(texts(card).indexOf("Ghi âm 1.wav") !== -1)
            compare(verbs(), ["rec-start", "rec-stop"], "stopping never sends")
        }

        function test_escape_keeps_only_the_recording_data() {
            return [
                { tag: "Xong", at: "aiRecordDone" },
                { tag: "composer", at: "composer" },
                { tag: "header", at: "aiHeaderSettings" },
                { tag: "card", at: "aiItemRemove" },
                { tag: "settings menu", at: "menu" },
                { tag: "nothing focused", at: "" }
            ]
        }

        function test_escape_keeps_only_the_recording(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [fileItem("a", "a.txt")]
            apply(chat, view({ CanRecord: true, Items: items }))
            startRecording(chat, { Items: items })
            const composer = composerOf(chat)
            const menu = byName(chat, "aiSettingsMenu")
            if (data.at === "composer") {
                composer.forceActiveFocus()
            } else if (data.at === "menu") {
                click(byName(chat, "aiHeaderSettings"))
                tryCompare(menu, "opened", true, 500)
            } else if (data.at === "") {
                Window.window.activeFocusItem.focus = false
            } else {
                byName(chat, data.at).forceActiveFocus()
            }
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            waitForRequest("rec-stop")
            compare(verbs(), ["rec-start", "rec-stop"])
            compare(scene.hostEscapes, 0, "Esc must not reach the panel")
            if (data.at === "menu")
                compare(menu.opened, true, "Esc must not close another popup")
            answer(view({ CanRecord: true, Items: items.concat([clip()]) }))
            tryCompare(composer, "activeFocus", true, 500)
            compare(byName(chat, "aiStripList").count, 2, "the cards stay and the clip joins them")
            verify(byName(cardOf(chat, "v1"), "aiItemRemove") !== null, "the clip can be removed")
            compare(verbs(), ["rec-start", "rec-stop"], "a second Esc queues nothing, and nothing is sent")
        }

        // The window behind must not close under an Esc pressed once more.
        function test_a_second_escape_while_the_end_is_on_its_way_data() {
            return [{ tag: "sent", how: "sent" }, { tag: "behind-a-poll", how: "queued" },
                    { tag: "behind-the-start", how: "start" },
                    { tag: "the-microphone-did-not-open", how: "failed" },
                    { tag: "the-session-failed", how: "dead" }]
        }

        function test_a_second_escape_while_the_end_is_on_its_way(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const pending = data.how !== "sent" && data.how !== "queued"
            if (pending) {
                click(byName(chat, "aiMic"))
                waitForRequest("rec-start")
            } else {
                startRecording(chat)
                if (data.how === "queued")
                    waitForRequest("poll:")
            }
            keyClick(Qt.Key_Escape)
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 0, "before the end is answered")
            if (data.how === "dead") {
                // The worker is gone and the end that was queued for it with it: nothing
                // is on its way.
                answer(view({ State: "failed" }))
                compare(verbs(), ["rec-start"])
                keyClick(Qt.Key_Escape)
                compare(scene.hostEscapes, 1)
                return
            }
            // A start that is still unanswered is dropped, as before; a clip is kept.
            const end = pending ? "rec-cancel" : "rec-stop"
            if (data.how === "queued")
                answer(view(rec(1, 0)))
            else if (data.how === "start")
                answer(view(rec(0, 0)))
            else if (data.how === "failed")
                answer(view({ CanRecord: true, VoiceNotice: "microphone" }))
            waitForRequest(end)
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 0, "while the end is on its way")
            compare(verbs().filter(v => v.indexOf("rec-") === 0), ["rec-start", end])
            answer(view({ CanRecord: true }))
            // Nothing is on its way any more: Esc belongs to the panel again.
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 1)
        }

        function test_escape_before_the_broker_answers() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            click(byName(chat, "aiMic"))
            waitForRequest("rec-start")
            keyClick(Qt.Key_Escape)
            answer(view(rec(0, 0)))
            waitForRequest("rec-cancel")
            compare(scene.hostEscapes, 0)
            answer(view({ CanRecord: true }))
            tryCompare(composerOf(chat), "activeFocus", true, 500)
            compare(byName(chat, "aiRecorder").visible, false)
            // Without a recording Esc belongs to the panel again.
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 1)
        }

        // A start that is dropped with the worker is not waited for either.
        function test_a_start_dropped_with_the_session_leaves_escape_to_the_panel_data() {
            return [{ tag: "told-by-a-reply", how: "reply" }, { tag: "found-by-the-queue", how: "queue" }]
        }

        function test_a_start_dropped_with_the_session_leaves_escape_to_the_panel(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            chat.pollNow()
            waitForRequest("poll:")
            click(byName(chat, "aiMic"))
            if (data.how === "queue") {
                // Something that goes on without a worker waits behind the start.
                verify(chat.enqueue("export-close"))
                chat.phase = "failed"
                refuse("com.macosglass.IslandAI1.Error.FolderRejected")
                waitForRequest("export-close")
            } else {
                answer(view({ State: "failed" }))
            }
            compare(verbs().filter(v => v.indexOf("rec-") === 0), [])
            keyClick(Qt.Key_Escape)
            compare(scene.hostEscapes, 1)
            compare(verbs().filter(v => v.indexOf("rec-") === 0), [])
        }

        function test_refused_starts_say_why_data() {
            return [
                { tag: "NoRoom", error: "com.macosglass.IslandAI1.Error.NoRoom",
                    text: "Nếu thêm Ghi âm.wav, tổng dung lượng của lượt này sẽ vượt quá 20 MB." },
                { tag: "InvalidAction", error: "com.macosglass.IslandAI1.Error.InvalidAction", text: "Chưa thực hiện được. Hãy thử lại." }
            ]
        }

        function test_refused_starts_say_why(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            composerOf(chat).text = "Nháp"
            const mic = byName(chat, "aiMic")
            click(mic)
            waitForRequest("rec-start")
            refuse(data.error)
            compare(chat.phase, "ready", "the session goes on")
            compare(noticeTexts(chat), [data.text])
            compare(byName(chat, "aiRecorder").visible, false)
            compare(mic.visible, true)
            compare(mic.enabled, true)
            tryCompare(mic, "activeFocus", true, 500)
            compare(composerOf(chat).text, "Nháp")
        }

        function test_refused_start_drops_the_queued_end_data() {
            return [
                { tag: "Esc, NoRoom", error: "com.macosglass.IslandAI1.Error.NoRoom" },
                { tag: "Esc, InvalidAction", error: "com.macosglass.IslandAI1.Error.InvalidAction" },
                { tag: "hidden", error: "com.macosglass.IslandAI1.Error.InvalidAction", hide: true }
            ]
        }

        function test_refused_start_drops_the_queued_end(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const mic = byName(chat, "aiMic")
            click(mic)
            waitForRequest("rec-start")
            if (data.hide)
                host.visible = false
            else
                keyClick(Qt.Key_Escape)
            compare(chat.queuedCount, 1, "the end waits behind the start")
            refuse(data.error)
            wait(60)
            compare(verbs(), ["rec-start"], "it would end a recording of another panel")
            compare(chat.queuedCount, 0)
            if (data.hide) {
                host.visible = true
                waitForRequest("poll:")
                answer(view({ CanRecord: true }))
            }
            compare(mic.enabled, true)
            // The next recording can still be ended.
            startRecording(chat)
            keyClick(Qt.Key_Escape)
            tryVerify(() => verbs().indexOf("rec-stop") !== -1, 1000, JSON.stringify(verbs()))
        }

        function test_lost_microphone_hides_the_button_and_says_why() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Mình muốn bổ sung một ý."
            const mic = byName(chat, "aiMic")
            click(mic)
            waitForRequest("rec-start")
            // The broker takes CanRecord away until its next successful check.
            answer(view({ VoiceNotice: "microphone" }))
            compare(noticeTexts(chat), ["Không thể ghi âm vì không tìm thấy micro."])
            compare(mic.visible, false, "the drawing hides the button")
            compare(mic.width, 0)
            compare(composer.text, "Mình muốn bổ sung một ý.")
            tryCompare(composer, "activeFocus", true, 500)
            apply(chat, view({ VoiceNotice: "microphone" }))
            compare(mic.visible, false)
            apply(chat, view({ CanRecord: true }))
            compare(mic.visible, true)
        }

        function test_can_record_alone_decides_the_microphone() {
            failOnWarning(quiet)
            const chat = loadChat()
            const mic = byName(chat, "aiMic")
            apply(chat, view({ CanRecord: true }))
            apply(chat, view({ CanRecord: true, VoiceNotice: "microphone" }))
            compare(mic.visible, true, "the panel keeps no memory of its own")
            apply(chat, view({ VoiceNotice: "microphone" }))
            compare(mic.visible, false)
            apply(chat, view({ CanRecord: true, VoiceNotice: "microphone" }))
            compare(mic.visible, true)
        }

        function test_voice_notice_shows_once() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            const tooShort = "Đoạn ghi quá ngắn, chưa được thêm."
            startRecording(chat)
            click(byName(chat, "aiRecordDone"))
            waitForRequest("rec-stop")
            answer(view({ CanRecord: true, VoiceNotice: "short" }))
            compare(noticeTexts(chat), [tooShort])
            tryCompare(composer, "activeFocus", true, 500)
            compare(byName(chat, "aiStrip").visible, false, "no card for a short clip")
            // Nothing of this panel may still be waiting when it is replaced below.
            waitForRequest("poll:")
            answer(page({ CanRecord: true, VoiceNotice: "short" }))

            apply(chat, page({ CanRecord: true, VoiceNotice: "short" }))
            compare(noticeTexts(chat), [tooShort])
            keyClick(Qt.Key_A)
            compare(noticeTexts(chat), [], "editing the draft dismisses it")
            apply(chat, page({ CanRecord: true, VoiceNotice: "short" }))
            compare(noticeTexts(chat), [], "the same notice does not come back")

            // Not after a tab change either.
            const again = loadChat()
            apply(again, page({ CanRecord: true, VoiceNotice: "short" }))
            compare(noticeTexts(again), [])

            // The next recording may be short too.
            startRecording(again)
            click(byName(again, "aiRecordDone"))
            waitForRequest("rec-stop")
            answer(view({ CanRecord: true, VoiceNotice: "short" }))
            compare(noticeTexts(again), [tooShort])
        }

        function test_recording_that_ends_by_itself() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            const timer = pollTimer(chat)
            tryCompare(scene.held, "length", 1, 1000)
            compare(timer.interval, 250, "poll every 250 ms while recording")
            answer(view(rec(120, 0.5)))
            compare(timer.running, true)
            compare(timer.interval, 250)
            waitForRequest("poll:")
            answer(view({ CanRecord: true, Items: [clip({ Seconds: 120, Bytes: 3840044 })] }))
            compare(byName(chat, "aiRecorder").visible, false)
            compare(byName(chat, "aiAttach").visible, true)
            tryCompare(composerOf(chat), "activeFocus", true, 500)
            cardOf(chat, "v1")
            verify(texts(byName(chat, "aiStripList")).indexOf("02:00 · 3,7 MB") !== -1)
            compare(timer.running, false, "no timer when idle")
            compare(verbs(), ["rec-start"])
        }

        function test_poll_interval_while_playing() {
            failOnWarning(quiet)
            const chat = loadChat()
            const timer = pollTimer(chat)
            verify(timer !== undefined)
            const items = [clip()]
            apply(chat, view({ Items: items }))
            compare(timer.running, false)
            const play = byName(cardOf(chat, "v1"), "aiItemPlay")
            click(play)
            waitForRequest("rec-play:v1")
            answer(view({ Items: items, Playing: "v1" }))
            compare(timer.running, true)
            compare(timer.interval, 250)
            waitForRequest("poll:")
            answer(view({ State: "streaming", Items: items, Playing: "v1" }))
            compare(timer.interval, 40, "the faster interval wins")
            waitForRequest("poll:")
            answer(view({ Items: items }))
            compare(timer.running, false, "the clip ended and nothing polls")
            compare(byName(chat, "aiItemPlay").contentItem.children[0].name, "play")
        }

        function test_hidden_panel_stops_the_recording_data() {
            return [{ tag: "idle link", busy: false }, { tag: "poll in flight", busy: true }]
        }

        function test_hidden_panel_stops_the_recording(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            if (data.busy)
                waitForRequest("poll:")
            host.visible = false
            if (data.busy) {
                compare(verbs(), ["rec-start"], "waits for the poll")
                answer(view(rec(3, 0.1)))
            }
            waitForRequest("rec-stop")
            compare(verbs(), ["rec-start", "rec-stop"])
            answer(view({ CanRecord: true, Items: [clip()] }))
            compare(scene.held.length, 0, "a hidden panel does not poll")
            host.visible = true
            waitForRequest("poll:")
            answer(view({ CanRecord: true, Items: [clip()] }))
            compare(byName(chat, "aiStripList").count, 1, "the clip is a card")
            compare(byName(chat, "aiRecorder").visible, false)
            compare(verbs(), ["rec-start", "rec-stop"])
        }

        // The question takes the recorder's place: nothing may go on recording unseen.
        function test_the_question_before_sign_out_stops_the_recording_data() {
            return [ { tag: "recording", started: true }, { tag: "starting", started: false } ]
        }
        function test_the_question_before_sign_out_stops_the_recording(d) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            if (d.started) {
                startRecording(chat)
            } else {
                click(byName(chat, "aiMic"))
                waitForRequest("rec-start")
            }
            chat.openShareNotice("signout", null)
            if (!d.started)
                answer(view(rec(0, 0)))
            waitForRequest("rec-stop")
            answer(view({ CanRecord: true, Items: [clip()] }))
            compare(chat.recording, false)
            compare(verbs(), ["rec-start", "rec-stop"], "the clip is kept")
            compare(chat.shareNoticeMode, "signout")
            compare(byName(chat, "aiShareCancel").activeFocus, true)
        }

        function test_destroy_while_recording_data() {
            return [
                { tag: "recording", busy: false, want: ["rec-start", "rec-stop"] },
                { tag: "poll in flight", busy: true, want: ["rec-start", "rec-stop"] }
            ]
        }

        function test_destroy_while_recording(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            if (data.busy)
                waitForRequest("poll:")
            chatSentinel.createObject(chat)
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            compare(verbs(), data.want)
            // Late answers to a destroyed panel stay silent.
            while (scene.held.length > 0)
                answer(view({}))
            wait(30)
            compare(verbs(), data.want)
        }

        function test_destroy_keeps_the_users_choice_data() {
            return [{ tag: "Huỷ", want: "rec-cancel" }, { tag: "Esc", want: "rec-stop" }]
        }

        function test_destroy_keeps_the_users_choice(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            waitForRequest("poll:")
            if (data.tag === "Esc")
                keyClick(Qt.Key_Escape)
            else
                byName(chat, "aiRecordCancel").clicked()
            chatSentinel.createObject(chat)
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            compare(verbs(), ["rec-start", data.want], "a cancelled clip is not kept, another is")
        }

        function test_destroy_when_idle_or_already_stopping_sends_nothing() {
            failOnWarning(quiet)
            let chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            chatSentinel.createObject(chat)
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            compare(verbs(), [])

            chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            click(byName(chat, "aiRecordDone"))
            waitForRequest("rec-stop")
            chatSentinel.createObject(chat)
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 2, 2000)
            compare(verbs(), ["rec-start", "rec-stop"])
        }

        function test_card_play_stop_keys_and_updates() {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [clip(), clip({ ID: "v2", Name: "Ghi âm 2.wav", Seconds: 6, Bytes: 196608, Warn: "silent" })]
            apply(chat, view({ Items: items }))
            const list = byName(chat, "aiStripList")
            const card = cardOf(chat, "v1")
            const play = byName(card, "aiItemPlay")
            const remove = byName(card, "aiItemRemove")
            compare(play.width, 28)
            compare(play.height, 28)
            compare(play.background.radius, 14)
            compare(play.background.width, 28)
            compare(play.background.border.width, 1)
            compare(colorHex(play.background.border.color), "#6bb4ff")
            compare(play.topPadding + play.bottomPadding + play.leftPadding + play.rightPadding, 0)
            const glyph = walk(play, n => n.objectName === "aiGlyph", [], [], false)[0]
            compare(glyph.name, "play")
            compare(glyph.width, 16)
            compare(colorHex(glyph.color), "#6bb4ff")
            compare(play.Accessible.name, "Nghe lại")
            near(rectIn(play, card).x, 8, "play button left inset")
            near(rectIn(play, card).y, 14, "play button centred on the text rows")
            near(rectIn(textNode(card, "Ghi âm 1.wav"), card).x - rectIn(play, card).r, 8, "gap before the name")

            // The silent clip says so, and can still be played and removed.
            const silent = cardOf(chat, "v2")
            verify(texts(silent).indexOf("Không nghe thấy tiếng") !== -1)
            verify(texts(silent).indexOf("00:06 · 192 KB") === -1, "the warning takes the line of type and size")
            compare(byName(silent, "aiItemPlay").enabled, true)
            compare(byName(silent, "aiItemRemove").enabled, true)

            play.forceActiveFocus(Qt.TabFocusReason)
            compare(play.background.border.width, 2)
            keyClick(Qt.Key_Tab)
            tryCompare(remove, "activeFocus", true, 500, "play/stop → ×")
            keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
            tryCompare(play, "activeFocus", true, 500)

            keyClick(Qt.Key_Return)
            waitForRequest("rec-play:v1")
            compare(verbs(), ["rec-play:v1"])
            keyClick(Qt.Key_Return)
            compare(verbs(), ["rec-play:v1"], "one verb until the broker answers")
            answer(view({ Items: items, Playing: "v1" }))
            compare(byName(card, "aiItemPlay"), play, "the delegate is kept")
            compare(play.activeFocus, true, "focus is kept")
            compare(glyph.name, "stop")
            compare(play.Accessible.name, "Dừng nghe")
            compare(byName(silent, "aiItemPlay").contentItem.children[0].name, "play")

            keyClick(Qt.Key_Space)
            waitForRequest("rec-play-stop")
            compare(verbs(), ["rec-play:v1", "rec-play-stop"])
            answer(view({ Items: items }))
            compare(glyph.name, "play")

            keyClick(Qt.Key_Enter)
            waitForRequest("rec-play:v1")
            answer(view({ Items: items, Playing: "v1" }))

            // Removing a clip that is playing is just detach.
            scene.sentRequests = []
            scene.held = []
            click(remove)
            waitForRequest("detach:v1")
            compare(verbs(), ["detach:v1"])
            answer(view({ Items: [items[1]] }))
            compare(list.count, 1)

            // Not while recording: the broker refuses it.
            apply(chat, view(Object.assign(rec(1, 0), { Items: [items[1]] })))
            const other = byName(list, "aiItemPlay")
            compare(other.enabled, false)
            compare(byName(list, "aiItemRemove").enabled, true)
        }

        function test_narrow_warning_card_keeps_drawn_play_button() {
            failOnWarning(quiet)
            host.width = 348
            const chat = loadChat()
            apply(chat, view({ Items: [fileItem("a", "a.txt"), clip({ Warn: "silent" })] }))
            const card = cardOf(chat, "v1")
            const play = byName(card, "aiItemPlay")
            compare(play.width, 28)
            compare(play.height, 28)
            compare(walk(play, n => n.objectName === "aiGlyph", [], [], false)[0].width, 16)
        }

        // ---- a start that has not been sent yet ----

        function test_ending_a_queued_start_sends_nothing_data() {
            return [{ tag: "Esc" }, { tag: "hidden" }, { tag: "destroyed" }]
        }

        function test_ending_a_queued_start_sends_nothing(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Nháp"
            chat.pollNow()
            waitForRequest("poll:")
            const mic = byName(chat, "aiMic")
            click(mic)
            compare(verbs(), [], "rec-start waits behind the poll")
            if (data.tag === "Esc") {
                keyClick(Qt.Key_Escape)
                tryCompare(composer, "activeFocus", true, 500)
                compare(scene.hostEscapes, 0)
            } else if (data.tag === "hidden") {
                host.visible = false
            } else {
                chatSentinel.createObject(chat)
                loader.setSource("")
                tryCompare(scene, "destroyedChats", 1, 2000)
            }
            answer(view({ CanRecord: true }))
            wait(60)
            compare(verbs(), [], "the microphone must not open after the user left")
            if (data.tag === "destroyed")
                return
            if (data.tag === "hidden") {
                host.visible = true
                waitForRequest("poll:")
                answer(view({ CanRecord: true }))
            }
            compare(byName(chat, "aiRecorder").visible, false)
            compare(mic.enabled, true, "the flags are reset")
            compare(chat.canAttach, true)
            compare(verbs(), [])
        }

        // ---- a double click across the two rows ----

        function holds(item, ref, at) {
            const r = rectIn(item, ref)
            return item.visible && at.x >= r.x && at.x < r.r && at.y >= r.y && at.y < r.b
        }

        function test_second_click_after_done_does_nothing_data() {
            return [
                { tag: "right part, on Gửi", fx: 0.9, under: "aiSend", verb: "turn:" },
                { tag: "left part, on the microphone", fx: 0.1, under: "aiMic", verb: "rec-start" }
            ]
        }

        function test_second_click_after_done_does_nothing(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            composerOf(chat).text = "Nháp"
            startRecording(chat)
            waitForRequest("poll:")
            answer(view(rec(1, 0)))
            settle()
            const done = byName(chat, "aiRecordDone")
            const at = done.mapToItem(chat, done.width * data.fx, done.height / 2)
            mouseClick(chat, at.x, at.y)
            waitForRequest("rec-stop")
            answer(view({ CanRecord: true, Items: [clip()] }))
            waitForPolish(Window.window)
            const under = byName(chat, data.under)
            verify(holds(under, chat, at), data.under + " must be under the pointer now")
            compare(under.enabled, true, "the row does not look disabled")
            mouseClick(chat, at.x, at.y)
            compare(chat.queuedCount, 0)
            compare(verbs(), ["rec-start", "rec-stop"])
            compare(composerOf(chat).text, "Nháp")

            waitForRequest("poll:")
            answer(view({ CanRecord: true, Items: [clip()] }))
            wait(Qt.styleHints.mouseDoubleClickInterval + 50)
            mouseClick(chat, at.x, at.y)
            compare(verbs().length, 3, "a later click works: " + JSON.stringify(verbs()))
            verify(verbs()[2].indexOf(data.verb) === 0, verbs()[2])
        }

        function test_second_click_after_the_microphone_does_nothing() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const mic = byName(chat, "aiMic")
            const at = mic.mapToItem(chat, mic.width / 2, mic.height / 2)
            mouseClick(chat, at.x, at.y)
            waitForRequest("rec-start")
            answer(view(rec(0, 0)))
            recorderOf(chat)
            const done = byName(chat, "aiRecordDone")
            const cancel = byName(chat, "aiRecordCancel")
            verify(holds(done, chat, at) || holds(cancel, chat, at), "Xong or Huỷ must be under the pointer now")
            compare(done.enabled && cancel.enabled, true, "the row does not look disabled")
            mouseClick(chat, at.x, at.y)
            compare(chat.queuedCount, 0)
            compare(verbs(), ["rec-start"])

            waitForRequest("poll:")
            answer(view(rec(1, 0)))
            wait(Qt.styleHints.mouseDoubleClickInterval + 50)
            mouseClick(chat, at.x, at.y)
            // The recording polls on, so the verb may be waiting behind a poll.
            compare(verbs().length + chat.queuedCount, 2, "a later click works: " + JSON.stringify(verbs()))
        }

        function test_keys_work_right_after_the_rows_swap() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            compare(byName(chat, "aiSwapGuard").enabled, true)
            keyClick(Qt.Key_Return)
            tryVerify(() => verbs().indexOf("rec-stop") !== -1 || chat.queuedCount === 1, 1000)
        }

        function test_opening_the_tab_holds_no_click_back() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const guard = byName(chat, "aiSwapGuard")
            compare(guard.enabled, false)
            host.visible = false
            wait(20)
            host.visible = true
            compare(guard.enabled, false)
        }

        // ---- a held Return or Enter ----

        function keyEvent(key, repeat) {
            return { key: key, modifiers: 0, isAutoRepeat: repeat, accepted: false }
        }

        // QtTest cannot send a repeated key. A spy put where the handler looks proves the
        // wiring with a real key; the same function then gets the repeat.
        function spyKeys(item, name) {
            const original = item[name]
            const seen = []
            item[name] = function (event, composing) {
                seen.push(event.isAutoRepeat)
                original(event, composing)
            }
            return seen
        }

        function test_held_key_acts_once_data() {
            const rows = []
            for (const target of ["mic", "cancel", "done", "play", "stop", "remove", "composer"]) {
                rows.push({ tag: target + " Return", target: target, key: Qt.Key_Return })
                rows.push({ tag: target + " Enter", target: target, key: Qt.Key_Enter })
            }
            return rows
        }

        function test_held_key_acts_once(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [clip()]
            const composer = composerOf(chat)
            let item = null
            let verb = ""
            if (data.target === "mic") {
                apply(chat, view({ CanRecord: true }))
                item = byName(chat, "aiMic")
                verb = "rec-start"
            } else if (data.target === "cancel" || data.target === "done") {
                apply(chat, view({ CanRecord: true }))
                startRecording(chat)
                item = byName(chat, data.target === "done" ? "aiRecordDone" : "aiRecordCancel")
                verb = data.target === "done" ? "rec-stop" : "rec-cancel"
                // Nothing may be in flight, or the verb of the key would wait in the queue.
                waitForRequest("poll:")
                answer(view(rec(1, 0)))
                scene.sentRequests = []
            } else if (data.target === "composer") {
                apply(chat, view({ Items: items }))
                composer.text = "Nháp"
                item = composer
                verb = "turn:"
            } else {
                apply(chat, view(data.target === "stop" ? { Items: items, Playing: "v1" } : { Items: items }))
                item = byName(cardOf(chat, "v1"), data.target === "remove" ? "aiItemRemove" : "aiItemPlay")
                verb = data.target === "play" ? "rec-play:v1" : (data.target === "stop" ? "rec-play-stop" : "detach:v1")
            }
            item.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(item, "activeFocus", true, 1000)
            const name = data.target === "composer" ? "handleEnter" : "pressKey"
            const seen = spyKeys(item, name)

            const repeated = keyEvent(data.key, true)
            item[name](repeated, false)
            compare(verbs(), [], "a held key must do nothing more")
            if (data.target === "composer") {
                compare(repeated.accepted, true, "swallowed, without a new line")
                compare(composer.text, "Nháp")
            }
            seen.length = 0
            keyClick(data.key)
            compare(seen, [false], "the handler goes through the same function")
            compare(verbs().length, 1, JSON.stringify(verbs()))
            verify(verbs()[0].indexOf(verb) === 0, verbs()[0])
        }

        function test_held_key_on_done_does_not_send_the_clip_data() {
            return [{ tag: "Return", key: Qt.Key_Return }, { tag: "Enter", key: Qt.Key_Enter }]
        }

        function test_held_key_on_done_does_not_send_the_clip(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Nháp"
            startRecording(chat)
            keyClick(data.key)
            waitForRequest("rec-stop")
            answer(view({ CanRecord: true, Items: [clip()] }))
            tryCompare(composer, "activeFocus", true, 500)
            // The key is still down: its repeats now arrive in the composer.
            const repeated = keyEvent(data.key, true)
            composer.handleEnter(repeated, false)
            compare(repeated.accepted, true)
            compare(verbs(), ["rec-start", "rec-stop"])
            compare(composer.text, "Nháp")
        }

        // ---- rec-check ----

        function audioPage(extra) {
            return page(Object.assign({ Audio: true }, extra || {}))
        }

        function quietAfter(count) {
            wait(80)
            compare(verbs().length, count, JSON.stringify(scene.sentRequests))
            compare(scene.held.length, 0, "nothing else is asked: " + JSON.stringify(scene.sentRequests))
        }

        function test_parse_reply_validates_audio() {
            failOnWarning(quiet)
            const chat = loadChat()
            const parse = extra => chat.parseReply(JSON.stringify(view(extra)), false)
            verify(parse({ Audio: true }) !== null)
            verify(parse({ Audio: false }) !== null)
            for (const bad of [{ Audio: "yes" }, { Audio: 1 }, { Audio: null }])
                compare(parse(bad), null, JSON.stringify(bad))
        }

        function test_new_panel_checks_the_microphone_once() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage())
            waitForRequest("rec-check")
            const mic = byName(chat, "aiMic")
            const send = byName(chat, "aiSend")
            composerOf(chat).text = "Chào"
            compare(mic.visible, false, "hidden as it was until the reply")
            compare(send.enabled, true, "the check does not block sending")
            answer(view({ Audio: true, CanRecord: true }))
            compare(mic.visible, true)
            compare(mic.enabled, true)
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true }))
            quietAfter(1)
            compare(pollTimer(chat).running, false, "never on a timer")
        }

        function test_check_needs_audio_and_a_session_data() {
            return [
                { tag: "ready", state: "ready", want: true },
                { tag: "choose", state: "choose", want: true },
                { tag: "streaming", state: "streaming", want: true },
                { tag: "interrupted", state: "interrupted", want: true },
                { tag: "connecting", state: "connecting", want: false },
                { tag: "login", state: "login", want: false },
                { tag: "limit", state: "limit", want: false },
                { tag: "no audio", state: "ready", want: false, silent: true }
            ]
        }

        function test_check_needs_audio_and_a_session(data) {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(data.silent ? page({ State: data.state }) : audioPage({ State: data.state }))
            if (data.want) {
                waitForRequest("rec-check")
                compare(verbs(), ["rec-check"])
                return
            }
            wait(30)
            compare(verbs(), [])
            chat.pollNow()
            waitForRequest("poll:")
            answer(audioPage())
            if (data.silent) {
                // An allowed phase without audio settles it for this showing.
                wait(60)
                compare(verbs(), [])
                return
            }
            waitForRequest("rec-check")
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true }))
            quietAfter(1)
        }

        function test_hidden_tab_owes_no_check() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage({ State: "connecting" }))
            chat.pollNow()
            waitForRequest("poll:")
            host.visible = false
            answer(audioPage())
            wait(60)
            compare(verbs(), [])
        }

        function test_no_check_while_recording() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage(rec(2, 0.5)))
            recorderOf(chat)
            wait(30)
            compare(verbs(), [])
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true }))
            wait(60)
            compare(verbs(), [], "the chance of this showing has passed")
        }

        function test_check_again_each_time_the_tab_is_shown() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage({ CanRecord: true }))
            waitForRequest("rec-check")
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true }))
            const composer = composerOf(chat)
            composer.text = "Chào"
            const mic = byName(chat, "aiMic")
            const send = byName(chat, "aiSend")

            host.visible = false
            wait(20)
            host.visible = true
            waitForRequest("poll:")
            compare(verbs(), ["rec-check"], "only after the page says what the session takes")
            answer(audioPage({ CanRecord: true }))
            waitForRequest("rec-check")
            compare(mic.visible, true)
            compare(mic.enabled, true, "usable while the check runs")
            compare(send.enabled, true)
            // A click meanwhile is kept and sent after the answer.
            click(send)
            compare(verbs(), ["rec-check", "rec-check"])
            compare(send.enabled, false)
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("turn:")
            answer(view({ State: "streaming", Used: 1, Audio: true, CanRecord: true }))
            const seen = verbs()
            compare(seen.length, 3)
            compare(seen.slice(0, 2), ["rec-check", "rec-check"])
            verify(seen[2].indexOf("turn:") === 0)
            const payload = JSON.parse(seen[2].slice(5))
            compare(payload.Text, "Chào")
            compare(payload.Items, [])
            compare(payload.Confirm, false)
            compare(payload.Chat, "")
            verify(typeof payload.Token === "string" && payload.Token.length > 0)
        }

        function test_check_again_when_reopened_at_a_later_cursor() {
            failOnWarning(quiet)
            const chat = loadLive()
            const hydrated = audioPage({ CanRecord: true, Next: "1:0",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ", Language: "" }] })
            const later = audioPage({ CanRecord: true, Next: "1:0" })
            answer(hydrated)
            waitForRequest("rec-check")
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("poll:edit:1:0")
            answer(later)
            host.visible = false
            wait(20)
            host.visible = true
            waitForRequest("poll:edit:1:0")
            answer(later)
            waitForRequest("rec-check")
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("poll:edit:1:0")
            answer(later)
            quietAfter(2)
            compare(verbs(), ["rec-check", "rec-check"])
        }

        function test_check_after_leaving_during_a_recording() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage({ CanRecord: true }))
            waitForRequest("rec-check")
            answer(view({ Audio: true, CanRecord: true }))
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true }))
            startRecording(chat, { Audio: true })
            waitForRequest("poll:")
            host.visible = false
            host.visible = true
            answer(audioPage(rec(3, 0.1)))
            waitForRequest("rec-stop")
            compare(verbs(), ["rec-check", "rec-start", "rec-stop"], "no check while recording")
            answer(view({ Audio: true, CanRecord: true, Items: [clip()] }))
            waitForRequest("poll:")
            answer(audioPage({ CanRecord: true, Items: [clip()] }))
            wait(60)
            compare(verbs(), ["rec-check", "rec-start", "rec-stop"],
                "that showing came while recording: no check for it")
        }

        function test_refused_check_is_silent() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(audioPage({ CanRecord: true }))
            waitForRequest("rec-check")
            refuse("com.macosglass.IslandAI1.Error.InvalidAction")
            compare(chat.phase, "ready")
            compare(noticeTexts(chat), [])
            compare(byName(chat, "aiMic").visible, true)
            compare(byName(chat, "aiMic").enabled, true)
            quietAfter(1)
        }

        function test_stop_stays_usable_while_connecting() {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [clip(), clip({ ID: "v2", Name: "Ghi âm 2.wav" })]
            apply(chat, view({ Items: items, Playing: "v2" }))
            // The strip shows the newest clip, so that one is playing.
            const stop = byName(cardOf(chat, "v2"), "aiItemPlay")
            const other = byName(cardOf(chat, "v1"), "aiItemPlay")
            apply(chat, view({ State: "connecting", Items: items, Playing: "v2" }))
            compare(stop.enabled, true, "what is playing can always be stopped")
            compare(other.enabled, false)
            click(stop)
            waitForRequest("rec-play-stop")
        }

        // 3: the notice goes with its cause
        function test_notice_after_the_microphone_returns_data() {
            return [
                { tag: "microphone", notice: "microphone", left: [] },
                { tag: "short", notice: "short", left: ["Đoạn ghi quá ngắn, chưa được thêm."] }
            ]
        }

        function test_notice_after_the_microphone_returns(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            apply(chat, view({ VoiceNotice: data.notice }))
            compare(noticeTexts(chat).length, 1)
            apply(chat, view({ CanRecord: true, VoiceNotice: data.notice }))
            compare(byName(chat, "aiMic").visible, true)
            compare(noticeTexts(chat), data.left)
        }

        // ---- the request queue ----

        function drain(reply) {
            for (let i = 0; i < 24 && scene.held.length > 0; ++i)
                answer(view(reply))
        }

        function test_one_detach_per_card() {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [fileItem("a", "a.txt"), fileItem("b", "b.txt")]
            apply(chat, view({ Items: items }))
            chat.pollNow()
            waitForRequest("poll:")
            const remove = byName(cardOf(chat, "a"), "aiItemRemove")
            for (let i = 0; i < 10; ++i)
                remove.clicked()
            compare(chat.queuedCount, 1)
            answer(view({ Items: items }))
            waitForRequest("detach:a")
            remove.clicked()
            compare(chat.queuedCount, 0, "none behind the one in flight")
        }

        function test_recording_can_always_be_ended_data() {
            return [{ tag: "Esc", want: "rec-stop" }, { tag: "Xong", want: "rec-stop" },
                    { tag: "Huỷ", want: "rec-cancel" }]
        }

        function test_recording_can_always_be_ended(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            startRecording(chat)
            // Now, so that the click below does not wait and answer the poll held here.
            settle()
            waitForRequest("poll:")
            for (let i = 0; i < 12; ++i)
                chat.enqueue("folder-remove:" + i)
            compare(chat.queuedCount, 8, "the queue is full")
            if (data.tag === "Esc")
                keyClick(Qt.Key_Escape)
            else
                click(byName(chat, data.tag === "Xong" ? "aiRecordDone" : "aiRecordCancel"))
            compare(chat.queuedCount, 9)
            drain(rec(1, 0))
            verify(verbs().indexOf(data.want) !== -1, JSON.stringify(verbs()))
        }

        function test_refused_share_leaves_no_stale_queue() {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view({ CanRecord: true }))
            composerOf(chat).text = "Chào"
            chat.submit()
            waitForRequest("turn:")
            refuse("com.macosglass.IslandAI1.Error.ConsentRequired")
            chat.openShareNotice("consent", { Text: "Chào", Items: [], Confirm: false })
            chat.acceptShareNotice()
            waitForRequest("share-accept")
            compare(chat.queuedCount, 1)
            refuse("com.macosglass.IslandAI1.Error.InvalidAction")
            compare(chat.queuedCount, 0)
            compare(byName(chat, "aiMic").enabled, true)
            const seen = verbs()
            compare(seen.length, 2)
            verify(seen[0].indexOf("turn:") === 0)
            const payload = JSON.parse(seen[0].slice(5))
            compare(payload.Text, "Chào")
            compare(payload.Items, [])
            compare(payload.Confirm, false)
            compare(payload.Chat, "")
            verify(typeof payload.Token === "string" && payload.Token.length > 0)
            compare(seen[1], "share-accept")
        }

        // ---- a narrow panel ----

        function test_model_chip_stays_clear_of_review_mode_data() {
            const rows = []
            const longName = "Gemini 4 Fluorine Pro Extended Preview"
            for (const w of [260, 300, 348, 368]) {
                for (const state of ["ready", "streaming"]) {
                    rows.push({ tag: w + " " + state, w: w, state: state, name: "Gemini 4 Hydrogen" })
                    rows.push({ tag: w + " " + state + " long", w: w, state: state, name: longName })
                }
            }
            return rows
        }

        function test_model_chip_stays_clear_of_review_mode(data) {
            failOnWarning(quiet)
            host.width = data.w
            const chat = loadChat()
            apply(chat, view({ State: data.state, CanRecord: true,
                Models: [{ Value: "gemini-4-hydrogen", Name: data.name, Current: true }],
                Efforts: [{ Value: "medium", Name: "Medium", Current: true }] }))
            waitForPolish(Window.window)
            const chip = byName(chat, "aiModelChip")
            const review = byName(chat, "aiReviewMode")
            const mic = byName(chat, "aiMic")
            compare(mic.visible, true)
            const parts = ["aiModelLock", "aiModelName", "aiModelEffort", "aiModelCaret"]
                .map(n => byName(chip, n)).filter(n => n.visible)
            for (const part of parts)
                verify(rectIn(part, chip).r <= chip.width + 0.6,
                    part.objectName + " ends at " + rectIn(part, chip).r + " of " + chip.width)
            verify(rectIn(chip, chat).r <= rectIn(review, chat).x + 0.6, "chip before review mode")
            verify(rectIn(review, chat).r <= rectIn(mic, chat).x + 0.6, "review mode before the microphone")
            compare(byName(chip, "aiModelEffort").visible, data.w >= 348)
            // 40 px shows about four letters; 260 has no room for that even without the effort.
            const name = byName(chip, "aiModelName")
            if (data.w >= 300)
                verify(name.width >= Math.min(Math.ceil(name.implicitWidth), 40),
                    "only " + name.width + " px of the model name")
        }

        // ---- a new clip is in view ----

        function inStrip(chat, id) {
            const list = byName(chat, "aiStripList")
            const card = cardOf(chat, id)
            tryVerify(() => {
                const x = card.mapToItem(list, 0, 0).x
                return x >= -0.5 && x + card.width <= list.width + 0.5
            }, 1000, "card " + id + " at " + card.mapToItem(list, 0, 0).x + " + " + card.width + " of " + list.width)
        }

        function test_new_clip_is_scrolled_into_view_data() {
            return [{ tag: "Xong", warn: "" }, { tag: "Xong silent", warn: "silent" },
                { tag: "ends by itself", warn: "silent", alone: true }]
        }

        function test_new_clip_is_scrolled_into_view(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            const items = [fileItem("a", "a.txt"), fileItem("b", "b.txt")]
            apply(chat, view({ CanRecord: true, Items: items }))
            cardOf(chat, "a")
            startRecording(chat, { Items: items })
            const after = items.concat([clip({ Warn: data.warn })])
            if (data.alone) {
                waitForRequest("poll:")
            } else {
                click(byName(chat, "aiRecordDone"))
                waitForRequest("rec-stop")
            }
            answer(view({ CanRecord: true, Items: after }))
            inStrip(chat, "v1")
            tryCompare(composerOf(chat), "activeFocus", true, 500)
        }

        function test_new_panel_shows_the_last_clip() {
            failOnWarning(quiet)
            const chat = loadLive()
            answer(page({ Items: [fileItem("a", "a.txt"), fileItem("b", "b.txt"), clip()] }))
            composerOf(chat).forceActiveFocus()
            inStrip(chat, "v1")
            compare(composerOf(chat).activeFocus, true)
        }

        // ---- card geometry ----

        function test_icons_are_centred_on_the_text_rows_data() {
            return [{ tag: "368", w: 368 }, { tag: "600", w: 600 }]
        }

        function test_icons_are_centred_on_the_text_rows(data) {
            failOnWarning(quiet)
            host.width = data.w
            const chat = loadChat()
            apply(chat, view({ Items: [fileItem("a", "a.txt"), clip()] }))
            let card = cardOf(chat, "a")
            compare(card.height, 56)
            near(rectIn(byName(card, "aiItemIcon"), card).y, 16, "type icon")
            near(rectIn(byName(card, "aiItemRemove"), card).y, 14, "×")
            card = cardOf(chat, "v1")
            near(rectIn(byName(card, "aiItemPlay"), card).y, 14, "play")
            near(rectIn(byName(card, "aiItemRemove"), card).y, 14, "× of the clip")

            apply(chat, view({ Items: [clip({ Warn: "silent" })] }))
            card = cardOf(chat, "v1")
            compare(card.height, 56)
            near(rectIn(byName(card, "aiItemPlay"), card).y, 14, "play in the warning card")
            near(rectIn(byName(card, "aiItemRemove"), card).y, 14, "× in the warning card")
            const name = rectIn(byName(card, "aiItemName"), card)
            const words = rectIn(textNode(card, "Không nghe thấy tiếng"), card)
            near(words.y, name.b, "the warning is the second line")
            near(card.height - words.b, 9, "bottom padding")
        }

        // ---- names and room ----

        function test_disabled_microphone_says_why_data() {
            const five = []
            for (let i = 0; i < 5; ++i)
                five.push({ ID: "f" + i, Kind: "text", Name: "t" + i + ".txt", Bytes: 4096 })
            return [
                { tag: "streaming", extra: { State: "streaming" }, name: "Không thể ghi âm khi đang trả lời" },
                { tag: "choose", extra: { State: "choose" }, name: "Cần chọn mô hình trước khi ghi âm" },
                { tag: "choose, full", extra: { State: "choose", Items: five }, name: "Cần chọn mô hình trước khi ghi âm" },
                { tag: "full", extra: { Items: five }, name: "Không thể ghi âm khi đã đủ 5 mục" }
            ]
        }

        function test_disabled_microphone_says_why(data) {
            failOnWarning(quiet)
            const chat = loadChat()
            apply(chat, view(Object.assign({ CanRecord: true }, data.extra)))
            const mic = byName(chat, "aiMic")
            compare(mic.enabled, false)
            compare(mic.Accessible.name, data.name)
        }

        function test_hidden_microphone_gives_the_model_name_room() {
            failOnWarning(quiet)
            host.width = 348
            const chat = loadChat()
            const models = [{ Value: "gemini-4-m", Name: "Gemini 4 Fluorine Pro Extended Preview", Current: true }]
            apply(chat, view({ Models: models }))
            const name = byName(chat, "aiModelName")
            tryCompare(name, "truncated", true)
            const free = name.width
            apply(chat, view({ CanRecord: true }))
            tryVerify(() => Math.abs(free - name.width - 32) <= 0.6, 1000,
                "28 px button and 4 px gap: " + free + " → " + name.width)
            apply(chat, view({}))
            tryCompare(name, "width", free)
        }

        function test_new_glyphs_use_absolute_paths() {
            failOnWarning(quiet)
            const chat = loadChat()
            const glyph = walk(chat, n => n.objectName === "aiGlyph", [], [], true)[0]
            for (const name of ["mic", "stop"]) {
                const p = glyph.paths[name]
                verify(typeof p === "string" && p.length > 0, "AiGlyph must define " + name)
                verify(!/[mlhvcsqtaz]/.test(p) && p.indexOf("rect") === -1, name + ": " + p)
            }
        }
    }
}
