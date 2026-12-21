import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest

Item {
    id: scene
    width: 560
    height: 600
    readonly property var chat: loader.item

    property var sentRequests: []
    property var queuedReplies: []
    property int destroyedReplies: 0
    property bool holdReplies: false
    property var heldCallbacks: []
    property int menuDestroyed: 0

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
        id: menuSentinel
        QtObject {
            Component.onDestruction: scene.menuDestroyed += 1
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
            scene.sentRequests.push(String(msg.arguments[0]))
            const next = scene.queuedReplies.shift()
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
            if (scene.holdReplies) {
                scene.heldCallbacks.push(deliver)
            } else {
                Qt.callLater(deliver)
            }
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

    TestCase {
        name: "SpecLayout"
        when: windowShown

        function cleanup() {
            scene.holdReplies = false
            scene.heldCallbacks = []
            host.visible = true
            loader.setSource("")
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.menuDestroyed = 0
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
            scene.holdReplies = false
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.destroyedReplies = 0
            scene.menuDestroyed = 0
            host.visible = true
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: Boolean(transportOn),
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            chat.availableHeight = availH
            waitForPolish(popupLayout)
            wait(50)
        }

        function findComposer(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node instanceof TextEdit && !node.readOnly)
                return node
            if (node.contentItem) {
                const hit = findComposer(node.contentItem, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findComposer(node.data[i], seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findComposer(node.children[i], seen)
                if (hit)
                    return hit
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
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findAgentPanel(node.data[i], seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findAgentPanel(node.children[i], seen)
                if (hit)
                    return hit
            }
            return null
        }

        function findByName(node, name, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node.objectName === name)
                return node
            if (node.contentItem) {
                const hit = findByName(node.contentItem, name, seen, includeHidden)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findByName(node.data[i], name, seen, includeHidden)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findByName(node.children[i], name, seen, includeHidden)
                if (hit)
                    return hit
            }
            return null
        }

        function colorHex(c) {
            function h2(v) {
                const n = Math.max(0, Math.min(255, Math.round(v * 255)))
                return (n < 16 ? "0" : "") + n.toString(16)
            }
            return "#" + h2(c.r) + h2(c.g) + h2(c.b)
        }

        function lin(c) {
            return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
        }

        function lum(c) {
            return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
        }

        function contrast(fg, bg) {
            const a = fg.a !== undefined ? fg.a : 1
            const eff = Qt.rgba(fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a), 1)
            const l1 = lum(eff)
            const l2 = lum(bg)
            return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)
        }

        function rectIn(item, ref) {
            const p = item.mapToItem(ref, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height, r: p.x + item.width, b: p.y + item.height }
        }

        function labelColor(item) {
            if (item.contentItem && item.contentItem.color !== undefined)
                return item.contentItem.color
            return item.color !== undefined ? item.color : item.palette.buttonText
        }

        function test_header_and_palette_data() {
            return [
                {
                    tag: "dark",
                    winBg: "#191e27",
                    winText: "#f5f7fc",
                    bg: "#191e27",
                    fg: "#f5f7fc",
                    sub: "#c4cedf",
                    card: "#272f3c",
                    accent: "#96e8da",
                    line: "#8492a6"
                },
                {
                    tag: "light",
                    winBg: "#f8fafc",
                    winText: "#182230",
                    bg: "#f8fafc",
                    fg: "#182230",
                    sub: "#425267",
                    card: "#e6ecf4",
                    accent: "#006351",
                    line: "#68768a"
                }
            ]
        }

        function test_header_and_palette(data) {
            host.width = 550
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(350, false)

            // Header title, actions, and frame geometry/tokens.
            const frame = findByName(chat, "aiFrame", [], false)
            verify(frame !== null, "Expected visible aiFrame")
            compare(frame.radius, 18, "aiFrame radius must be 18")
            compare(frame.border.width, 1, "aiFrame border.width must be 1")
            compare(colorHex(frame.border.color), data.line, "aiFrame border color must equal line")
            compare(colorHex(frame.color), data.bg, "aiFrame background color must equal bg")

            const title = findByName(chat, "aiHeaderTitle", [], false)
            const hist = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            verify(title !== null, "Expected visible aiHeaderTitle")
            verify(hist !== null, "Expected visible aiHeaderHistory")
            verify(newBtn !== null, "Expected visible aiHeaderNew")
            verify(settings !== null, "Expected visible aiHeaderSettings")

            compare(title.text, "✦ Island AI", "Title text must match mockup")
            compare(title.font.bold, true, "Title must be bold")
            compare(title.font.pixelSize, 16, "Title must be 16 px at width > 400")
            compare(colorHex(labelColor(title)), data.fg, "Title color must equal fg")

            compare(hist.text, "Lịch sử", "History text must match mockup")
            compare(newBtn.text, "＋ Cuộc mới", "New chat text must match mockup")
            compare(settings.text, "⚙", "Settings text must match mockup")
            compare(hist.font.pixelSize, 14, "History font must be 14 px")
            compare(newBtn.font.pixelSize, 14, "New chat font must be 14 px")
            compare(settings.font.pixelSize, 14, "Settings font must be 14 px")
            compare(colorHex(labelColor(hist)), data.sub, "History color must equal sub")
            compare(colorHex(labelColor(newBtn)), data.sub, "New chat color must equal sub")
            compare(colorHex(labelColor(settings)), data.sub, "Settings color must equal sub")
            compare(hist.opacity, 1, "Disabled History must keep full opacity so contrast stays >= 4.5")
            compare(hist.contentItem.opacity, 1, "Disabled History label must keep full opacity")
            compare(hist.enabled, false, "History must be disabled in trial")
            compare(hist.Accessible.name, "Lịch sử", "History Accessible.name mismatch")
            compare(hist.Accessible.description, "Chưa có trong bản thử", "History Accessible.description mismatch")
            compare(newBtn.Accessible.name, "Cuộc mới", "New chat Accessible.name mismatch")
            compare(settings.Accessible.name, "Cài đặt", "Settings Accessible.name must use spec term 'Cài đặt'")

            const panel = findAgentPanel(chat, [])
            verify(panel !== null, "Expected AgentPanel child")

            const rt = rectIn(title, frame)
            const rh = rectIn(hist, frame)
            const rn = rectIn(newBtn, frame)
            const rs = rectIn(settings, frame)
            const rp = rectIn(panel, frame)
            verify(Math.abs(rt.x - 14) <= 0.5, "Left padding at width > 400 must be 14, got " + rt.x)
            verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 14) <= 0.5, "Top padding at width > 400 must be 14")
            verify(Math.abs((frame.width - rs.r) - 14) <= 0.5, "Right padding at width > 400 must be 14, got " + (frame.width - rs.r))
            verify(rt.x < rh.x && rh.r <= rn.x && rn.r <= rs.x, "Header items must appear left-to-right: title, history, new, settings")
            verify(Math.abs((rn.x - rh.r) - 12) <= 0.5, "Gap between Lịch sử and ＋ Cuộc mới must be 12, got " + (rn.x - rh.r))
            verify(Math.abs((rs.x - rn.r) - 12) <= 0.5, "Gap between ＋ Cuộc mới and ⚙ must be 12, got " + (rs.x - rn.r))
            const headerBottom = Math.max(rt.b, rh.b, rn.b, rs.b)
            verify(Math.abs((rp.y - headerBottom) - 10) <= 0.5, "Row gap between header and transcript must be 10, got " + (rp.y - headerBottom))

            // Theme tokens and WCAG contrast ratios (including rendered pixel check for disabled Lịch sử).
            verify("theme" in chat && chat.theme !== null, "TrialChat must expose theme")
            compare(colorHex(chat.theme.bg), data.bg, "theme.bg mismatch")
            compare(colorHex(chat.theme.fg), data.fg, "theme.fg mismatch")
            compare(colorHex(chat.theme.sub), data.sub, "theme.sub mismatch")
            compare(colorHex(chat.theme.card), data.card, "theme.card mismatch")
            compare(colorHex(chat.theme.accent), data.accent, "theme.accent mismatch")
            compare(colorHex(chat.theme.line), data.line, "theme.line mismatch")
            compare(colorHex(chat.theme.accentText), data.bg, "theme.accentText must equal bg")

            const cFg = contrast(chat.theme.fg, chat.theme.bg)
            const cSub = contrast(chat.theme.sub, chat.theme.bg)
            const cLine = contrast(chat.theme.line, chat.theme.bg)
            verify(cFg >= 4.5, "fg on bg contrast must be >= 4.5, got " + cFg.toFixed(2))
            verify(cSub >= 4.5, "sub on bg contrast must be >= 4.5, got " + cSub.toFixed(2))
            verify(cLine >= 3.0, "line on bg contrast must be >= 3.0, got " + cLine.toFixed(2))

            const img = grabImage(scene)
            verify(img && img.width > 0 && img.height > 0, "grabImage failed")
            const sx = img.width / scene.width
            const sy = img.height / scene.height
            const framePos = frame.mapToItem(scene, 0, 0)
            const bgSample = img.pixel(Math.round((framePos.x + 14 + rt.w + 20) * sx), Math.round((framePos.y + 14 + rt.h / 2) * sy))
            compare(colorHex(bgSample), data.bg, "Rendered header background pixel must match bg")
            verify(contrast(labelColor(hist), bgSample) >= 4.5, "Disabled Lịch sử contrast on rendered bg must be >= 4.5")
        }

        function test_breakpoints() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 401
            loadChat(350, false)

            const frame = findByName(chat, "aiFrame", [], false)
            const title = findByName(chat, "aiHeaderTitle", [], false)
            const hist = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], true)
            verify(frame && title && hist && newBtn && settings, "All header controls must exist")

            // Width 401: above <= 400 breakpoint.
            compare(chat.compact, false, "compact must be false at width 401")
            compare(chat.narrow, false, "narrow must be false at width 401")
            compare(frame.padding, 14, "padding must be 14 at width 401")
            compare(title.font.pixelSize, 16, "title must be 16 px at width 401")
            compare(settings.visible, true, "⚙ must be visible at width 401")
            let rt = rectIn(title, frame), rh = rectIn(hist, frame), rn = rectIn(newBtn, frame), rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 14) <= 0.5, "Left padding at 401 must be 14, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 14) <= 0.5, "Right padding at 401 must be 14, got " + (frame.width - rs.r))
            verify(Math.abs((rn.x - rh.r) - 12) <= 0.5, "Header gap at 401 must be 12, got " + (rn.x - rh.r))
            verify(Math.abs((rs.x - rn.r) - 12) <= 0.5, "Header gap at 401 must be 12, got " + (rs.x - rn.r))

            // Width 400 (inclusive <= 400 boundary) and 399: compact branch.
            const compactWidths = [400, 399]
            for (let i = 0; i < compactWidths.length; ++i) {
                const w = compactWidths[i]
                host.width = w
                waitForPolish(popupLayout)
                wait(30)
                compare(chat.width, w)
                compare(chat.compact, true, "compact must be true at width " + w)
                compare(chat.narrow, false, "narrow must be false at width " + w)
                compare(frame.padding, 10, "padding must be 10 at width " + w)
                compare(title.font.pixelSize, 14, "title must be 14 px at width " + w)
                compare(settings.visible, true, "⚙ must be visible at width " + w)
                rt = rectIn(title, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
                verify(Math.abs(rt.x - 10) <= 0.5, "Left padding at " + w + " must be 10, got " + rt.x)
                verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 10) <= 0.5, "Top padding at " + w + " must be 10")
                verify(Math.abs((frame.width - rs.r) - 10) <= 0.5, "Right padding at " + w + " must be 10, got " + (frame.width - rs.r))
                verify(rt.x < rh.x && rh.r <= rn.x && rn.r <= rs.x, "Header order must hold at width " + w)
                verify(Math.abs((rn.x - rh.r) - 6) <= 0.5, "Header gap at " + w + " must be 6, got " + (rn.x - rh.r))
                verify(Math.abs((rs.x - rn.r) - 6) <= 0.5, "Header gap at " + w + " must be 6, got " + (rs.x - rn.r))
            }

            // Width 261: just above <= 260 breakpoint, ⚙ still visible and inside padding.
            host.width = 261
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, false, "narrow must be false at width 261")
            compare(settings.visible, true, "⚙ must stay visible at width 261")
            rt = rectIn(title, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 10) <= 0.5, "Left padding at 261 must be 10, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 10) <= 0.5, "Right padding at 261 must be 10, got " + (frame.width - rs.r))
            verify(rt.r <= rh.x + 0.5 && rh.r <= rn.x + 0.5 && rn.r <= rs.x + 0.5, "Header items must not overlap at width 261")

            // Width 260 (inclusive <= 260 boundary): ⚙ hidden, ＋ Cuộc mới aligns to right padding 10.
            host.width = 260
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, true, "narrow must be true at width 260")
            compare(settings.visible, false, "⚙ must be hidden at width 260")
            rt = rectIn(title, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame)
            verify(Math.abs(rt.x - 10) <= 0.5, "Left padding at 260 must be 10, got " + rt.x)
            verify(Math.abs((frame.width - rn.r) - 10) <= 0.5, "Right padding at 260 must be 10, got " + (frame.width - rn.r))
            verify(Math.abs((rn.x - rh.r) - 6) <= 0.5, "Header gap at 260 must be 6, got " + (rn.x - rh.r))
        }

        function test_new_chat_enabled_matches_broker() {
            host.width = 550
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)
            chat.transportEnabled = true

            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            verify(newBtn !== null)

            // Go broker (tests/agyvm/interactive.go) accepts "reset" ONLY when
            // v.State == "interrupted" && v.Used < trialLimit (5).
            const nonResetStates = ["offline", "login", "connecting", "ready", "streaming", "limit", "failed", "closed"]
            chat.used = 1
            for (let i = 0; i < nonResetStates.length; ++i) {
                chat.phase = nonResetStates[i]
                compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled in state " + nonResetStates[i])
            }

            chat.phase = "interrupted"
            chat.used = 4
            compare(newBtn.enabled, true, "＋ Cuộc mới must be enabled when interrupted and used < 5")

            chat.used = 5
            compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled when interrupted and used >= 5 (broker trialLimit)")

            // Hold reply in-flight to verify pending disables ＋ Cuộc mới and prevents duplicate reset.
            chat.used = 2
            compare(newBtn.enabled, true)
            scene.holdReplies = true
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "connecting", Model: "fixture", Used: 2 }) }]
            mouseClick(newBtn)
            compare(chat.pending, true)
            compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled while pending")
            mouseClick(newBtn)
            compare(scene.sentRequests.length, 1, "Pending reset must not dispatch a second time")
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "connecting")
            compare(newBtn.enabled, false)
        }

        function test_settings_menu_keyboard_and_focus_return() {
            host.width = 550
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)
            chat.transportEnabled = true

            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            const composer = findComposer(chat, [])
            verify(newBtn && settings && menu && composer, "Expected header buttons, menu and composer")

            // Tab order: ＋ Cuộc mới (when enabled) -> ⚙ -> composer, skipping disabled Lịch sử.
            chat.phase = "interrupted"
            chat.used = 1
            waitForPolish(popupLayout)
            newBtn.forceActiveFocus()
            compare(Window.window.activeFocusItem, newBtn)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", settings, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", composer, 500)

            // Keyboard open with Space + live status/action updates while open + Escape returns focus to composer.
            chat.phase = "offline"
            chat.used = 1
            settings.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 1000)
            const statusItem = findByName(menu, "aiStatusMenuItem", [], true)
            verify(statusItem !== null)
            compare(statusItem.text, "1/5  ·  Mở Konsole")
            verify(findByName(menu, "aiRetryMenuItem", [], true) !== null)

            chat.used = 3
            chat.phase = "streaming"
            compare(statusItem.text, "3/5  ·  Đang trả lời", "Status item must update live while menu is open")
            verify(findByName(menu, "aiLogoutMenuItem", [], true) !== null, "Action item must switch to Đăng xuất live")
            verify(findByName(menu, "aiRetryMenuItem", [], true) === null)

            keyClick(Qt.Key_Escape)
            tryCompare(menu, "opened", false, 1000)
            tryCompare(composer, "activeFocus", true, 500)

            // Keyboard open with Return -> Down -> Return triggers Đăng xuất exactly once and returns focus to composer.
            chat.phase = "ready"
            settings.forceActiveFocus()
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", true, 1000)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 3 }) }]
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", false, 1000)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1, "Keyboard activation must dispatch logout exactly once")
            compare(scene.sentRequests[0], "logout")
            tryCompare(composer, "activeFocus", true, 500)

            // Clicking ⚙ a second time while menu is open closes it instead of reopening.
            chat.phase = "offline"
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            mouseClick(settings)
            tryCompare(menu, "opened", false, 1000)
            tryCompare(composer, "activeFocus", true, 500)
        }

        function test_settings_menu_pending_and_narrow() {
            host.width = 550
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)
            chat.transportEnabled = true

            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            verify(settings && menu)

            // No dispatch while pending: action item disables and ignores click/triggered.
            chat.phase = "offline"
            scene.holdReplies = true
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "ready", Model: "fixture", Used: 3, Next: "0:0", More: false, Blocks: [], Delta: "" }) }]
            chat.reconnect()
            compare(chat.pending, true)
            compare(scene.sentRequests.length, 1)
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const actionWhilePending = findByName(menu, "aiRetryMenuItem", [], true) || findByName(menu, "aiLogoutMenuItem", [], true)
            verify(actionWhilePending !== null)
            compare(actionWhilePending.enabled, false, "Menu action must be disabled while pending")
            mouseClick(actionWhilePending)
            actionWhilePending.triggered()
            compare(scene.sentRequests.length, 1, "Must not dispatch while pending")
            menu.close()
            tryCompare(menu, "opened", false, 1000)
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)

            // Shrinking to narrow (<= 260) while menu is open closes menu cleanly.
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            host.width = 260
            waitForPolish(popupLayout)
            tryCompare(menu, "opened", false, 1000)
            compare(settings.visible, false)
        }

        function test_settings_menu_palette_and_contrast_data() {
            return test_header_and_palette_data()
        }

        function test_settings_menu_palette_and_contrast(data) {
            host.width = 550
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(350, false)
            chat.phase = "ready"
            chat.used = 2

            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            verify(settings && menu)

            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            waitForPolish(popupLayout)
            wait(50)

            const statusItem = findByName(menu, "aiStatusMenuItem", [], true)
            const logoutItem = findByName(menu, "aiLogoutMenuItem", [], true)
            verify(statusItem && logoutItem)

            // Sample rendered menu background inside the open popup.
            const img = grabImage(scene)
            verify(img && img.width > 0 && img.height > 0, "grabImage failed")
            const sx = img.width / scene.width
            const sy = img.height / scene.height
            const menuBgItem = menu.background
            verify(menuBgItem !== null, "Expected menu background item")
            const mp = menuBgItem.mapToItem(scene, 0, 0)
            const menuBgPixel = img.pixel(Math.round((mp.x + menuBgItem.width - 6) * sx), Math.round((mp.y + 6) * sy))

            const statusCol = labelColor(statusItem)
            const cStatus = contrast(statusCol, menuBgPixel)
            verify(cStatus >= 4.5, "Disabled status MenuItem contrast must be >= 4.5, got " + cStatus.toFixed(2)
                + " (" + colorHex(statusCol) + " on " + colorHex(menuBgPixel) + ")")

            compare(colorHex(menuBgPixel), data.bg, "Menu background must use mockup bg token, got " + colorHex(menuBgPixel))
            verify(menuBgItem.border !== undefined, "Menu background must draw border")
            compare(colorHex(menuBgItem.border.color), data.line, "Menu border must use mockup line token")
            verify(contrast(menuBgItem.border.color, menuBgPixel) >= 3.0, "Menu border contrast must be >= 3.0")

            const actionCol = labelColor(logoutItem)
            const cAction = contrast(actionCol, menuBgPixel)
            verify(cAction >= 4.5, "Enabled action MenuItem contrast must be >= 4.5, got " + cAction.toFixed(2)
                + " (" + colorHex(actionCol) + " on " + colorHex(menuBgPixel) + ")")

            // Disabled action item (closed state) must also maintain >= 4.5 contrast.
            chat.phase = "closed"
            wait(30)
            compare(logoutItem.enabled, false)
            const disabledActionCol = labelColor(logoutItem)
            const cDisabledAction = contrast(disabledActionCol, menuBgPixel)
            verify(cDisabledAction >= 4.5, "Disabled action MenuItem contrast must be >= 4.5, got " + cDisabledAction.toFixed(2))
        }

        function test_unload_and_hide_with_menu_open() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 550
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)

            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            verify(settings && menu)

            // Open menu, attach destruction sentinel, then unload Loader while menu is open.
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            menuSentinel.createObject(menu)
            const overlay = T.Overlay.overlay
            verify(overlay !== null, "Expected Overlay.overlay")
            verify(overlay.children.some(c => c.visible), "Open menu must be visible in Overlay.overlay before unload")

            loader.setSource("")
            tryCompare(scene, "menuDestroyed", 1, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            const leaked = overlay.children.filter(c => c.visible)
            compare(leaked.length, 0, "No visible popup may leak in Overlay.overlay after Loader unload")

            // Reload, open menu, then hide host container -> menu must close cleanly.
            loadChat(350, false)
            const settings2 = findByName(chat, "aiHeaderSettings", [], false)
            const menu2 = findByName(chat, "aiSettingsMenu", [], true)
            mouseClick(settings2)
            tryCompare(menu2, "opened", true, 1000)
            host.visible = false
            tryCompare(menu2, "opened", false, 1000)
            host.visible = true
        }

        function test_header_actions_and_settings_menu() {
            host.width = 550
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)
            chat.transportEnabled = true
            scene.sentRequests = []

            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const menu = findByName(chat, "aiSettingsMenu", [], true)
            verify(newBtn !== null && settings !== null && menu !== null, "Header buttons and settings menu must exist")

            // Offline state: ＋ Cuộc mới disabled; menu shows status + Thử lại only.
            chat.phase = "offline"
            chat.used = 2
            waitForPolish(popupLayout)
            compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled when offline")

            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const statusItem = findByName(menu, "aiStatusMenuItem", [], true)
            const retryItem = findByName(menu, "aiRetryMenuItem", [], true)
            verify(statusItem !== null && retryItem !== null, "Status and Thử lại menu items must exist when offline")
            verify(findByName(menu, "aiLogoutMenuItem", [], true) === null, "Đăng xuất must be absent when offline")
            compare(statusItem.text, "2/5  ·  Mở Konsole", "Status item must show n/5 · state")
            compare(statusItem.enabled, false, "Status item must be informational only")
            compare(retryItem.visible, true, "Thử lại must be visible when offline")
            compare(retryItem.text, "Thử lại")
            verify(retryItem.y >= 0 && retryItem.y + retryItem.height <= menu.height + 0.5, "Thử lại must fit inside menu bounds")

            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "interrupted", Model: "fixture", Used: 2, Next: "0:0", More: false, Blocks: [], Delta: "" })
            }]
            mouseClick(retryItem)
            tryCompare(chat, "pending", false, 2000)
            tryCompare(menu, "visible", false, 1000)
            compare(scene.sentRequests.length, 1)
            compare(scene.sentRequests[0], "poll:0:0", "Thử lại must call reconnect()")
            compare(chat.phase, "interrupted")

            // Interrupted state: ＋ Cuộc mới enabled and dispatches reset.
            compare(newBtn.enabled, true, "＋ Cuộc mới must be enabled when interrupted and not pending")
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const logoutItem = findByName(menu, "aiLogoutMenuItem", [], true)
            verify(logoutItem !== null, "Đăng xuất menu item must exist when online")
            verify(findByName(menu, "aiRetryMenuItem", [], true) === null, "Thử lại must be absent when online")
            compare(statusItem.text, "2/5  ·  Bị ngắt", "Status item must update when online")
            compare(logoutItem.visible, true, "Đăng xuất must be visible when online")
            compare(logoutItem.text, "Đăng xuất")
            compare(logoutItem.enabled, true, "Đăng xuất must be enabled when interrupted and not pending")
            verify(logoutItem.y >= 0 && logoutItem.y + logoutItem.height <= menu.height + 0.5, "Đăng xuất must fit inside menu bounds")
            menu.close()
            tryCompare(menu, "visible", false, 1000)

            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "connecting", Model: "fixture", Used: 2 })
            }]
            mouseClick(newBtn)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 2)
            compare(scene.sentRequests[1], "reset", "＋ Cuộc mới must dispatch reset")
            compare(newBtn.enabled, false, "＋ Cuộc mới must disable after leaving interrupted")

            // Ready state: Đăng xuất dispatches logout.
            chat.phase = "ready"
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const logoutReady = findByName(menu, "aiLogoutMenuItem", [], true)
            verify(logoutReady !== null && logoutReady.enabled, "Đăng xuất must be enabled when ready")
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "closed", Model: "", Used: 2 })
            }]
            mouseClick(logoutReady)
            tryCompare(chat, "pending", false, 2000)
            tryCompare(menu, "visible", false, 1000)
            compare(scene.sentRequests.length, 3)
            compare(scene.sentRequests[2], "logout", "Đăng xuất must dispatch logout")
            compare(chat.phase, "closed")
            compare(logoutReady.enabled, false, "Đăng xuất must be disabled when closed")
        }
    }
}
