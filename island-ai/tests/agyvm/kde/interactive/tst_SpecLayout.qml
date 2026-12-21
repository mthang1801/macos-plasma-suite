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
    property int noticeDestroyed: 0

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

    Component {
        id: noticeSentinel
        QtObject {
            Component.onDestruction: scene.noticeDestroyed += 1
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
            scene.noticeDestroyed = 0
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
            scene.noticeDestroyed = 0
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
            verify(Math.abs(rt.x - 15) <= 0.5, "Left inset at width > 400 must be 15 (1 px border + 14 px padding), got " + rt.x)
            verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 15) <= 0.5, "Top inset at width > 400 must be 15 (1 px border + 14 px padding)")
            verify(Math.abs((frame.width - rs.r) - 15) <= 0.5, "Right inset at width > 400 must be 15 (1 px border + 14 px padding), got " + (frame.width - rs.r))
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
            const bgSample = img.pixel(Math.round((framePos.x + 15 + rt.w + 20) * sx), Math.round((framePos.y + 15 + rt.h / 2) * sy))
            compare(colorHex(bgSample), data.bg, "Rendered header background pixel must match bg")
            verify(contrast(labelColor(hist), bgSample) >= 4.5, "Disabled Lịch sử contrast on rendered bg must be >= 4.5")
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

        function isDescendant(item, ancestor) {
            let cur = item
            while (cur) {
                if (cur === ancestor)
                    return true
                cur = cur.parent
            }
            return false
        }

        function verifyToolsRow(compBox, expectedPadX, expectedPadY, expectedGap, label) {
            const attach = findByName(compBox, "aiAttach", [], false)
            const modelChip = findByName(compBox, "aiModelChip", [], false)
            const review = findByName(compBox, "aiReviewMode", [], false)
            const send = findByName(compBox, "aiSend", [], false)
            verify(attach && modelChip && review && send, label + ": all four tools must be visible inside aiComposer")

            const ra = rectIn(attach, compBox)
            const rm = rectIn(modelChip, compBox)
            const rr = rectIn(review, compBox)
            const rs = rectIn(send, compBox)

            const insetX = 1 + expectedPadX
            const insetY = 1 + expectedPadY
            verify(Math.abs(ra.x - insetX) <= 0.5, label + ": attach left inset must be " + insetX + ", got " + ra.x)
            verify(Math.abs((compBox.width - rs.r) - insetX) <= 0.5, label + ": send right inset must be " + insetX + ", got " + (compBox.width - rs.r))
            verify(Math.abs((compBox.height - Math.max(ra.b, rm.b, rr.b, rs.b)) - insetY) <= 0.5,
                label + ": tools bottom inset must be " + insetY + ", got " + (compBox.height - Math.max(ra.b, rm.b, rr.b, rs.b)))

            verify(ra.r <= rm.x + 0.5 && rm.r <= rr.x + 0.5 && rr.r <= rs.x + 0.5,
                label + ": tools order must be attach < model < review < send with no overlap")
            verify(Math.abs((rm.x - ra.r) - expectedGap) <= 0.5,
                label + ": gap attach->model must be " + expectedGap + ", got " + (rm.x - ra.r))
            verify(Math.abs((rr.x - rm.r) - expectedGap) <= 0.5,
                label + ": gap model->review must be " + expectedGap + ", got " + (rr.x - rm.r))
            verify(rs.x - rr.r >= expectedGap - 0.5,
                label + ": gap review->send must be >= " + expectedGap + ", got " + (rs.x - rr.r))

            const cyA = ra.y + ra.h / 2
            const cyM = rm.y + rm.h / 2
            const cyR = rr.y + rr.h / 2
            const cyS = rs.y + rs.h / 2
            verify(Math.abs(cyM - cyA) <= 1.5 && Math.abs(cyR - cyA) <= 1.5 && Math.abs(cyS - cyA) <= 1.5,
                label + ": tools must stay on one row (nowrap)")

            verify(Math.abs(attach.width - attach.implicitWidth) <= 0.5, label + ": attach must stay whole")
            verify(Math.abs(review.width - review.implicitWidth) <= 0.5, label + ": review must stay whole")
            compare(send.width, 26, label + ": send width must stay 26")
            compare(send.height, 26, label + ": send height must stay 26")
        }

        function test_composer_matches_mockup_data() {
            return test_header_and_palette_data()
        }

        function test_composer_matches_mockup(data) {
            host.width = 550
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(350, false)
            chat.modelName = "Hydrogen"
            waitForPolish(popupLayout)
            wait(50)

            const frame = findByName(chat, "aiFrame", [], false)
            const compBox = findByName(chat, "aiComposer", [], false)
            const composer = findComposer(chat, [])
            const attach = findByName(chat, "aiAttach", [], false)
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const review = findByName(chat, "aiReviewMode", [], false)
            const send = findByName(chat, "aiSend", [], false)
            verify(frame && compBox && composer && attach && modelChip && review && send,
                "Expected aiFrame, aiComposer, composer, aiAttach, aiModelChip, aiReviewMode, aiSend")

            // .ap-input box model: radius 14, 1 px line border, card bg, border-box padding 10 x 12.
            compare(compBox.radius, 14, "aiComposer radius must be 14")
            compare(compBox.border.width, 1, "aiComposer border.width must be 1")
            compare(colorHex(compBox.color), data.card, "aiComposer background must equal card")
            compare(colorHex(compBox.border.color), data.line, "aiComposer border color must equal line when unfocused")
            const rBox = rectIn(compBox, frame)
            verify(Math.abs((frame.height - rBox.b) - 15) <= 0.5,
                "Bottom inset of aiComposer inside aiFrame must be 15 (1 px border + 14 px padding), got " + (frame.height - rBox.b))

            // Text area: placeholder, font 14 px, plain text, wrap, colors.
            compare(composer.placeholderText, "Nhập câu hỏi tiếp theo…", "Placeholder must match mockup verbatim")
            compare(composer.font.pixelSize, 14, "Composer font must be 14 px")
            compare(composer.textFormat, TextEdit.PlainText, "Composer must stay plain text")
            compare(composer.wrapMode, TextEdit.Wrap, "Composer must wrap text")
            compare(colorHex(composer.color), data.fg, "Composer text color must equal fg")
            compare(colorHex(composer.placeholderTextColor), data.sub, "Placeholder color must equal sub")

            const compScroll = findAll(compBox, n => n instanceof T.ScrollView, [], [], false)[0]
            verify(compScroll !== undefined, "Expected composer ScrollView inside aiComposer")
            const rScroll = rectIn(compScroll, compBox)
            verify(Math.abs(rScroll.x - 13) <= 0.5, "Composer text left inset must be 13 (1 px border + 12 px pad), got " + rScroll.x)
            verify(Math.abs(rScroll.y - 11) <= 0.5, "Composer text top inset must be 11 (1 px border + 10 px pad), got " + rScroll.y)
            verify(Math.abs((compBox.width - rScroll.r) - 13) <= 0.5, "Composer text right inset must be 13, got " + (compBox.width - rScroll.r))

            // Tools row lives inside aiComposer, 16 px below text area, exact order and mockup glyphs.
            verify(isDescendant(attach, compBox) && isDescendant(modelChip, compBox)
                && isDescendant(review, compBox) && isDescendant(send, compBox),
                "Tools row items must be children of aiComposer")
            const toolsTop = Math.min(rectIn(attach, compBox).y, rectIn(modelChip, compBox).y,
                rectIn(review, compBox).y, rectIn(send, compBox).y)
            verify(Math.abs((toolsTop - rScroll.b) - 16) <= 0.5,
                "Tools row must sit 16 px below text area, got " + (toolsTop - rScroll.b))
            verifyToolsRow(compBox, 12, 10, 8, data.tag + " @ 550")

            compare(attach.text, "＋", "Attach button must use U+FF0B '＋'")
            compare(attach.font.pixelSize, 18, "Attach glyph must be 18 px")
            compare(attach.enabled, false, "Attach must stay disabled in trial")
            compare(attach.Accessible.name, "Chỉ văn bản", "Attach Accessible.name mismatch")
            compare(attach.opacity, 1, "Disabled attach must keep full opacity")
            compare(colorHex(labelColor(attach)), data.fg, "Attach color must equal fg")

            compare(modelChip.text, "✦ Hydrogen · Medium ▾", "Model chip text must match mockup")
            compare(modelChip.font.pixelSize, 13, "Model chip font must be 13 px")
            compare(modelChip.elide, Text.ElideRight, "Model chip must elide right")
            compare(colorHex(labelColor(modelChip)), data.fg, "Model chip color must equal fg")

            verify(review instanceof T.ComboBox, "aiReviewMode must stay a ComboBox")
            compare(review.displayText, "Ask Review", "Default review mode must be Ask Review")
            compare(review.model.length, 2, "Review ComboBox must keep 2 items")
            compare(review.model[0], "Ask Review")
            compare(review.model[1], "Auto")
            compare(review.font.pixelSize, 13, "Review mode font must be 13 px")
            compare(colorHex(labelColor(review)), data.fg, "Review mode color must equal fg")
            verify(findAll(review, n => n instanceof Text && String(n.text).indexOf("▾") !== -1, [], [], false).length >= 1,
                "Review mode must display '▾' indicator")

            // acceptPage model normalization still maps gemini-4-hydrogen-medium -> Hydrogen.
            chat.acceptPage({ State: "ready", Model: "gemini-4-hydrogen-medium", Used: 0, Next: "0:0", More: false, Blocks: [], Delta: "" }, true)
            compare(modelChip.text, "✦ Hydrogen · Medium ▾", "Model normalization must feed aiModelChip")

            // Send button: 26 x 26 accent circle, ↑ bold in bg.
            compare(send.width, 26, "aiSend width must be 26")
            compare(send.height, 26, "aiSend height must be 26")
            compare(send.Accessible.name, "Gửi", "aiSend Accessible.name when ready")
            verify(send.background && send.background.radius === 13, "aiSend background must be a 26 px circle (radius 13)")
            compare(colorHex(send.background.color), data.accent, "aiSend background must equal accent")
            compare(send.opacity, 1, "aiSend must keep full opacity")
            const sendGlyph = findAll(send.contentItem, n => n instanceof Text && n.text === "↑", [], [], false)
            compare(sendGlyph.length, 1, "aiSend must render '↑' when not streaming")
            compare(sendGlyph[0].font.bold, true, "'↑' glyph must be bold")
            compare(colorHex(sendGlyph[0].color), data.bg, "'↑' glyph color must equal bg")
            compare(findByName(send.contentItem, "aiStopGlyph", [], false), null, "Stop square must be hidden when not streaming")

            // Streaming state: same 26 px accent circle, filled square Rectangle, Accessible.name 'Dừng'.
            chat.phase = "streaming"
            wait(20)
            compare(send.width, 26)
            compare(send.height, 26)
            compare(send.background.radius, 13)
            compare(colorHex(send.background.color), data.accent)
            compare(send.Accessible.name, "Dừng", "aiSend Accessible.name when streaming must be 'Dừng'")
            compare(findAll(send.contentItem, n => n instanceof Text && n.text === "↑", [], [], false).length, 0,
                "'↑' must hide while streaming")
            const stopRect = findByName(send.contentItem, "aiStopGlyph", [], false)
            verify(stopRect instanceof Rectangle && stopRect.width >= 6 && stopRect.height === stopRect.width,
                "Streaming stop glyph must be a filled square Rectangle")
            compare(colorHex(stopRect.color), data.bg, "Stop square color must equal bg")

            // Composer grows with content up to a bounded cap and scrolls inside.
            const h1 = compScroll.height
            composer.text = "Dòng 1\nDòng 2\nDòng 3"
            waitForPolish(popupLayout)
            wait(20)
            const h3 = compScroll.height
            verify(h3 > h1, "Composer must grow from 1 line (" + h1 + ") to 3 lines (" + h3 + ")")
            composer.text = "Dòng dài\n".repeat(20)
            waitForPolish(popupLayout)
            wait(20)
            const h20 = compScroll.height
            verify(h20 <= 64.5, "Composer height must stay bounded (<= 64 px), got " + h20)
            verify(compScroll.contentItem && compScroll.contentItem.contentHeight > compScroll.contentItem.height,
                "Overflowing composer must scroll inside")

            // Contrast checks for composer tokens.
            verify(contrast(composer.color, compBox.color) >= 4.5, "Composer text contrast on card must be >= 4.5")
            verify(contrast(composer.placeholderTextColor, compBox.color) >= 4.5, "Placeholder contrast on card must be >= 4.5")
            verify(contrast(compBox.border.color, chat.theme.bg) >= 3.0, "Composer border contrast on bg must be >= 3.0")
            verify(contrast(compBox.border.color, compBox.color) >= 3.0, "Composer border contrast on card must be >= 3.0")
            verify(contrast(chat.theme.bg, send.background.color) >= 4.5, "Send glyph contrast on accent must be >= 4.5")
        }

        function test_breakpoints() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 401
            loadChat(350, false)
            chat.modelName = "Hydrogen"
            waitForPolish(popupLayout)
            wait(30)

            const frame = findByName(chat, "aiFrame", [], false)
            const title = findByName(chat, "aiHeaderTitle", [], false)
            const hist = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], true)
            const compBox = findByName(chat, "aiComposer", [], false)
            verify(frame && title && hist && newBtn && settings && compBox, "All header and composer controls must exist")

            // Width 401: above <= 400 breakpoint (1 px border + 14 px padding = 15 px inset).
            compare(chat.compact, false, "compact must be false at width 401")
            compare(chat.narrow, false, "narrow must be false at width 401")
            compare(frame.padding, 14, "padding must be 14 at width 401")
            compare(title.font.pixelSize, 16, "title must be 16 px at width 401")
            compare(settings.visible, true, "⚙ must be visible at width 401")
            let rt = rectIn(title, frame), rh = rectIn(hist, frame), rn = rectIn(newBtn, frame), rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 15) <= 0.5, "Left inset at 401 must be 15, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 15) <= 0.5, "Right inset at 401 must be 15, got " + (frame.width - rs.r))
            verify(Math.abs((rn.x - rh.r) - 12) <= 0.5, "Header gap at 401 must be 12, got " + (rn.x - rh.r))
            verify(Math.abs((rs.x - rn.r) - 12) <= 0.5, "Header gap at 401 must be 12, got " + (rs.x - rn.r))
            verifyToolsRow(compBox, 12, 10, 8, "w=401")

            // Width 400 (inclusive <= 400 boundary) and 399: compact branch (1 px border + 10 px padding = 11 px inset).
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
                verify(Math.abs(rt.x - 11) <= 0.5, "Left inset at " + w + " must be 11, got " + rt.x)
                verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 11) <= 0.5, "Top inset at " + w + " must be 11")
                verify(Math.abs((frame.width - rs.r) - 11) <= 0.5, "Right inset at " + w + " must be 11, got " + (frame.width - rs.r))
                verify(rt.x < rh.x && rh.r <= rn.x && rn.r <= rs.x, "Header order must hold at width " + w)
                verify(Math.abs((rn.x - rh.r) - 6) <= 0.5, "Header gap at " + w + " must be 6, got " + (rn.x - rh.r))
                verify(Math.abs((rs.x - rn.r) - 6) <= 0.5, "Header gap at " + w + " must be 6, got " + (rs.x - rn.r))
                verifyToolsRow(compBox, 12, 10, 5, "w=" + w)
            }

            // Width 261: just above <= 260 breakpoint, ⚙ still visible, composer padding 10 x 12, tools gap 5.
            host.width = 261
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, false, "narrow must be false at width 261")
            compare(settings.visible, true, "⚙ must stay visible at width 261")
            rt = rectIn(title, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 11) <= 0.5, "Left inset at 261 must be 11, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 11) <= 0.5, "Right inset at 261 must be 11, got " + (frame.width - rs.r))
            verify(rt.r <= rh.x + 0.5 && rh.r <= rn.x + 0.5 && rn.r <= rs.x + 0.5, "Header items must not overlap at width 261")
            verifyToolsRow(compBox, 12, 10, 5, "w=261")

            // Width 260 (inclusive <= 260 boundary): ⚙ hidden, composer padding 8, tools gap 4.
            host.width = 260
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, true, "narrow must be true at width 260")
            compare(settings.visible, false, "⚙ must be hidden at width 260")
            rt = rectIn(title, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame)
            verify(Math.abs(rt.x - 11) <= 0.5, "Left inset at 260 must be 11, got " + rt.x)
            verify(Math.abs((frame.width - rn.r) - 11) <= 0.5, "Right inset at 260 must be 11, got " + (frame.width - rn.r))
            verify(Math.abs((rn.x - rh.r) - 6) <= 0.5, "Header gap at 260 must be 6, got " + (rn.x - rh.r))
            verifyToolsRow(compBox, 8, 8, 4, "w=260")
        }

        function test_min_width_wraps_vietnamese() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 368
            loadChat(350, false)

            // 300+ chars unbroken NFD Vietnamese (combining marks) for reply and composer draft.
            const unit = "Tie\u0302\u0301ngVie\u0323\u0302tKho\u0302ngKhoa\u0309ngTra\u0306\u0301ng"
            let nfd = ""
            while (nfd.length < 300)
                nfd += unit
            nfd = nfd.slice(0, 300)
            compare(nfd.length, 300)

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const compBox = findByName(chat, "aiComposer", [], false)
            const composer = findComposer(chat, [])
            verify(panel && list && compBox && composer)

            chat.acceptPage({
                State: "ready",
                Model: "VeryLongModelNameThatForcesElisionFirstAt368px",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: nfd, Language: "" }]
            }, true)
            composer.text = nfd
            waitForPolish(popupLayout)
            wait(50)

            verify(list.contentWidth <= list.width + 0.5,
                "Transcript must not horizontally overflow at 368: contentWidth=" + list.contentWidth + " width=" + list.width)
            const replyNodes = findAll(list, n => n.objectName === "blockText" && String(n.text) === nfd, [], [], false)
            compare(replyNodes.length, 1, "Expected 300-char NFD reply block")
            verify(replyNodes[0].lineCount > 1, "300-char NFD reply must wrap across multiple lines")
            verify(replyNodes[0].width <= list.width + 0.5, "Reply text must fit within transcript width")
            verify(replyNodes[0].paintedWidth <= replyNodes[0].width + 0.5,
                "300-char NFD reply paintedWidth must not clip: paintedWidth=" + replyNodes[0].paintedWidth + " width=" + replyNodes[0].width)

            verify(composer.contentWidth <= composer.width + 0.5,
                "Composer must not horizontally overflow at 368: contentWidth=" + composer.contentWidth + " width=" + composer.width)
            verify(composer.lineCount > 1, "300-char NFD composer draft must wrap across multiple lines")

            // Model chip elides first while ＋, Ask Review ▾ and ↑ stay whole.
            const modelChip = findByName(compBox, "aiModelChip", [], false)
            verify(modelChip !== null)
            compare(modelChip.truncated, true, "Long model chip must elide first at width 368")
            verifyToolsRow(compBox, 12, 10, 5, "w=368 long model")
        }

        function test_notice_in_transcript() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 368
            loadChat(350, false)

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const compBox = findByName(chat, "aiComposer", [], false)
            const composer = findComposer(chat, [])
            verify(panel && list && compBox && composer)

            // No note label below aiComposer (panel has 3 rows only: header, transcript, composer).
            const rComp = rectIn(compBox, chat)
            const belowTexts = findAll(chat, n => (n instanceof Text || n instanceof TextEdit) && !isDescendant(n, compBox), [], [], false)
                .filter(n => rectIn(n, chat).y >= rComp.b - 1)
            compare(belowTexts.length, 0, "Expected no text/label below aiComposer, found " + belowTexts.map(n => n.text).join(", "))

            function liveNotices() {
                return findAll(list, n => n.objectName === "liveNotice", [], [], false)
            }

            // Default sandbox hint in transcript, 0 committed blocks.
            compare(panel.blockCount, 0)
            let notices = liveNotices()
            compare(notices.length, 1, "Expected exactly one live notice row in transcript")
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Sandbox · Chỉ văn bản · Không MCP", [], [], false).length === 1,
                "Initial notice must show sandbox hint")

            // Auto hint replaces sandbox hint.
            const review = findByName(compBox, "aiReviewMode", [], false)
            verify(review !== null)
            review.activated(1)
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Auto chỉ minh họa · Công cụ bị khóa", [], [], false).length === 1,
                "Auto selection must replace notice with Auto hint")

            // Streaming hint replaces Auto hint.
            chat.phase = "streaming"
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Dừng sẽ kết thúc phiên thử.", [], [], false).length === 1,
                "Streaming must replace notice with stop warning")

            // chat.note replaces (never appends) without growing blockModel.
            chat.note = "Lỗi thứ nhất"
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            compare(panel.blockCount, 0, "Live notice must stay out of persisted blockModel")
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Lỗi thứ nhất", [], [], false).length === 1)

            chat.note = "Lỗi thứ hai"
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            compare(panel.blockCount, 0, "Replacing note must not append to blockModel")
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Lỗi thứ hai", [], [], false).length === 1)
            verify(findAll(list, n => n instanceof Text && String(n.text).indexOf("Lỗi thứ nhất") !== -1, [], [], false).length === 0,
                "Previous note must be replaced, not kept")

            // Editing composer clears chat.note as today.
            chat.phase = "ready"
            composer.text = "Câu hỏi mới"
            waitForPolish(popupLayout)
            compare(chat.note, "", "Editing composer must clear chat.note")
            verify(findAll(list, n => n instanceof Text && String(n.text).indexOf("Lỗi thứ hai") !== -1, [], [], false).length === 0,
                "Cleared note must disappear from transcript")
            compare(liveNotices().length, 1)
            compare(panel.blockCount, 0)

            // Also verify AgentPanel.showNotice() API replaces notice directly without growing blockModel.
            panel.showNotice("Thông báo trực tiếp")
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            compare(panel.blockCount, 0)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Thông báo trực tiếp", [], [], false).length === 1)
            panel.showNotice("")
            waitForPolish(popupLayout)
            compare(liveNotices().length, 0, "showNotice('') must clear live notice")
        }

        function test_review_mode_combobox_data() {
            return test_header_and_palette_data()
        }

        function test_review_mode_combobox(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(350, false)

            const review = findByName(chat, "aiReviewMode", [], false)
            verify(review !== null && review instanceof T.ComboBox, "Expected visible aiReviewMode ComboBox")
            verify(review.Accessible && review.Accessible.name && review.Accessible.name.length > 0,
                "aiReviewMode must set a non-empty Accessible.name, got '" + (review.Accessible ? review.Accessible.name : "") + "'")
            compare(review.Accessible.name, "Chế độ duyệt", "aiReviewMode Accessible.name must describe the mode selector")

            // Keyboard selection while closed (Down -> Auto, Up -> Ask Review).
            review.forceActiveFocus()
            compare(review.activeFocus, true)
            keyClick(Qt.Key_Down)
            wait(20)
            compare(review.currentIndex, 1, "Key_Down must select Auto")
            compare(review.displayText, "Auto")
            compare(chat.autoDemo, true, "Key_Down must update chat.autoDemo")
            keyClick(Qt.Key_Up)
            wait(20)
            compare(review.currentIndex, 0, "Key_Up must return to Ask Review")
            compare(review.displayText, "Ask Review")
            compare(chat.autoDemo, false, "Key_Up must clear chat.autoDemo")

            // Space opens popup inside chat bounds with themed palette and WCAG contrast.
            keyClick(Qt.Key_Space)
            tryCompare(review.popup, "opened", true, 1000)
            waitForPolish(popupLayout)
            wait(50)

            const popup = review.popup
            const bg = popup.background
            verify(bg !== null, "Expected popup background")
            const rp = rectIn(bg, chat)
            verify(rp.x >= -0.5 && rp.y >= -0.5 && rp.r <= chat.width + 0.5 && rp.b <= chat.height + 0.5,
                "Review popup must stay inside chat bounds (" + chat.width + "x" + chat.height + "), got x="
                + rp.x + " y=" + rp.y + " r=" + rp.r + " b=" + rp.b)

            const delegates = findAll(popup.contentItem, n => n instanceof T.ItemDelegate, [], [], false)
            compare(delegates.length, 2, "Expected 2 visible delegates in review popup")
            const hl = delegates.find(d => d.highlighted)
            const unhl = delegates.find(d => !d.highlighted)
            verify(hl && unhl, "Expected one highlighted and one unhighlighted delegate")

            const img = grabImage(scene)
            verify(img && img.width > 0 && img.height > 0, "grabImage failed")
            const scale = scene.Screen.devicePixelRatio
            const hlPos = hl.mapToItem(scene, 0, 0)
            const unhlPos = unhl.mapToItem(scene, 0, 0)
            const hlBg = img.pixel(Math.round((hlPos.x + 4) * scale), Math.round((hlPos.y + hl.height / 2) * scale))
            const unhlBg = img.pixel(Math.round((unhlPos.x + 4) * scale), Math.round((unhlPos.y + unhl.height / 2) * scale))
            compare(colorHex(unhlBg), data.bg, data.tag + " popup bg pixel must match mockup bg")
            compare(colorHex(hlBg), data.accent, data.tag + " highlighted item bg pixel must match mockup accent")
            compare(colorHex(bg.border.color), data.line, data.tag + " popup border color must match line")
            verify(contrast(bg.border.color, unhlBg) >= 3.0, data.tag + " popup border contrast must be >= 3.0")
            verify(contrast(labelColor(hl), hlBg) >= 4.5, data.tag + " highlighted item text contrast must be >= 4.5")
            verify(contrast(labelColor(unhl), unhlBg) >= 4.5, data.tag + " unhighlighted item text contrast must be >= 4.5")

            // Keyboard navigation inside open popup: Down -> Return selects Auto and closes popup.
            keyClick(Qt.Key_Down)
            wait(20)
            compare(review.highlightedIndex, 1, "Key_Down in open popup must highlight Auto")
            keyClick(Qt.Key_Return)
            tryCompare(popup, "opened", false, 1000)
            compare(review.currentIndex, 1)
            compare(chat.autoDemo, true)

            // Escape closes popup without changing selection.
            review.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(popup, "opened", true, 1000)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Escape)
            tryCompare(popup, "opened", false, 1000)
            compare(review.currentIndex, 1, "Escape must preserve selection")
        }

        function findTimers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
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

        function test_review_mode_popup_bounds() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            const sizes = [
                { w: 368, h: 350 },
                { w: 260, h: 260 }
            ]
            for (let i = 0; i < sizes.length; ++i) {
                host.width = sizes[i].w
                loadChat(sizes[i].h, false)
                const review = findByName(chat, "aiReviewMode", [], false)
                verify(review !== null)
                const popup = review.popup

                // Opens inside chat bounds (not clipped below the bottom composer row or past edges).
                review.forceActiveFocus()
                keyClick(Qt.Key_Space)
                tryCompare(popup, "opened", true, 1000)
                waitForPolish(popupLayout)
                wait(30)
                const rp = rectIn(popup.background, chat)
                verify(rp.x >= -0.5 && rp.y >= -0.5 && rp.r <= chat.width + 0.5 && rp.b <= chat.height + 0.5,
                    "Review popup must stay inside chat bounds (" + chat.width + "x" + chat.height + "), got x="
                    + rp.x + " y=" + rp.y + " r=" + rp.r + " b=" + rp.b)
                popup.close()
                tryCompare(popup, "opened", false, 1000)
            }
        }

        function test_review_mode_popup_closes_on_narrow_hide_unload() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            loadChat(350, false)

            const review = findByName(chat, "aiReviewMode", [], false)
            verify(review !== null)
            const popup = review.popup

            // Popup closes when entering narrow (<= 260).
            review.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(popup, "opened", true, 1000)
            host.width = 260
            waitForPolish(popupLayout)
            tryCompare(popup, "opened", false, 1000)
            compare(popup.visible, false, "Review popup must close when entering narrow width")
            host.width = 368
            waitForPolish(popupLayout)

            // Popup closes on hide and leaves 0 running timers while hidden.
            review.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(popup, "opened", true, 1000)
            host.visible = false
            tryCompare(popup, "opened", false, 1000)
            compare(popup.visible, false, "Review popup must close when hidden")
            wait(30)
            const timersWhileHidden = findTimers(chat, [], [])
            for (let t = 0; t < timersWhileHidden.length; ++t)
                verify(!timersWhileHidden[t].running, "No timer may remain running while hidden: " + timersWhileHidden[t].objectName)
            host.visible = true
            waitForPolish(popupLayout)

            // Popup closes and leaves 0 visible overlay children on unload.
            review.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(popup, "opened", true, 1000)
            menuSentinel.createObject(popup)
            const overlay = T.Overlay.overlay
            verify(overlay !== null)
            loader.setSource("")
            tryCompare(scene, "menuDestroyed", 1, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            compare(overlay.children.filter(c => c.visible).length, 0, "No visible popup may leak in Overlay.overlay on unload")
        }

        function test_notice_scrolled_up_and_1000_updates() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 368
            loadChat(350, false)

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const composer = findComposer(chat, [])
            verify(panel && list && composer)

            // Seed 20 turns so transcript overflows, then scroll up away from the tail.
            const blocks = []
            for (let k = 1; k <= 20; ++k)
                blocks.push({ ID: k, Conversation: 1, Role: k % 2 ? "user" : "assistant", Kind: "text", Text: "Lượt đọc cũ " + k, Language: "" })
            chat.acceptPage({ State: "ready", Model: "fixture", Used: 5, Next: "20:0", More: false, Blocks: blocks, Delta: "" }, true)
            waitForPolish(popupLayout)
            wait(50)
            verify(list.contentHeight > list.height + 60, "Transcript must overflow")

            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            for (let s = 0; s < 6 && list.contentY > list.originY + 20; ++s)
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
            tryVerify(() => !list.moving && !list.atYEnd, 1000, "Must scroll up away from bottom")
            const pinnedY = list.contentY
            compare(panel.followTail, false)
            compare(findAll(chat, n => n.objectName === "newMessages", [], [], false).length, 0)

            // Protocol error while scrolled up: keeps reading anchor, keeps notice at bottom, raises "Tin mới".
            chat.protocolError()
            waitForPolish(popupLayout)
            wait(30)
            verify(Math.abs(list.contentY - pinnedY) <= 2, "Protocol error notice must preserve scrolled-up reading anchor")
            compare(panel.followTail, false, "Reading older messages must stay unpinned on notice")
            compare(panel.blockCount, 20, "Protocol error notice must not append to blockModel")
            const liveText = findByName(list.footerItem, "liveNoticeText", [], true)
            verify(liveText !== null && liveText.text === chat.protocolErrorNote, "Protocol error must render in liveNoticeText")
            const ind = findAll(chat, n => n.objectName === "newMessages", [], [], false)
            compare(ind.length, 1, "New notice while scrolled up must show 'Tin mới' indicator per N.2")

            // Clicking "Tin mới" jumps to bottom where liveNotice is visible inside transcript, and hides indicator.
            mouseClick(ind[0])
            tryVerify(() => list.atYEnd, 500, "Clicking 'Tin mới' must jump to bottom")
            tryCompare(panel, "hasNewMessages", false, 500)
            waitForPolish(popupLayout)
            const liveRow = findByName(list.footerItem, "liveNotice", [], false)
            verify(liveRow !== null, "liveNotice must be visible at bottom")
            const rNotice = rectIn(liveRow, list)
            verify(rNotice.y >= -0.5 && rNotice.b <= list.height + 0.5,
                "liveNotice must lie inside transcript viewport after clicking Tin mới, got y=" + rNotice.y + " b=" + rNotice.b + " list.h=" + list.height)

            // End-to-end D-Bus error -> liveNoticeText -> recovery / InvalidTurn clear paths.
            chat.transportEnabled = true
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "ready", Model: "fixture", Used: 5, Next: "20:0", More: false, Blocks: null, Delta: "" })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.note, "", "Valid D-Bus poll reply must clear protocol error note")
            compare(liveText.text, "Sandbox · Chỉ văn bản · Không MCP", "Cleared protocol error must leave liveNoticeText")

            composer.text = "Nội dung lỗi"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.InvalidTurn" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(liveText.text, "Kiểm tra nội dung và giới hạn 4 KiB.", "InvalidTurn error must render in liveNoticeText")
            composer.text = "Sửa lại"
            compare(chat.note, "")
            compare(liveText.text, "Sandbox · Chỉ văn bản · Không MCP", "Editing composer must clear InvalidTurn notice")
            chat.transportEnabled = false

            // 1000 notice updates lifecycle/leak check (fresh panel, 0 blocks).
            loadChat(350, false)
            const panel2 = findAgentPanel(chat, [])
            const list2 = findByName(panel2, "transcript", [], false)
            const noticeLoader = findByName(list2.footerItem, "liveNoticeLoader", [], true)
            verify(panel2 && list2 && noticeLoader)
            const initialItem = noticeLoader.item
            verify(initialItem !== null, "Initial liveNotice must exist")
            noticeSentinel.createObject(initialItem)

            let recreated = 0
            noticeLoader.itemChanged.connect(function() {
                if (noticeLoader.item) {
                    recreated += 1
                    noticeSentinel.createObject(noticeLoader.item)
                }
            })

            // (a) 1000 consecutive non-empty updates reuse the single NoticeRow with 0 recreations.
            for (let i = 0; i < 1000; ++i)
                panel2.showNotice("Thông báo lần " + i)
            waitForPolish(popupLayout)
            compare(recreated, 0, "1000 non-empty notice changes must reuse the single NoticeRow")
            compare(noticeLoader.item, initialItem, "NoticeRow instance identity must stay unchanged")
            compare(findAll(list2, n => n.objectName === "liveNotice", [], [], true).length, 1)
            compare(panel2.blockCount, 0, "1000 notice changes must never grow blockModel")
            compare(findByName(list2.footerItem, "liveNoticeText", [], false).text, "Thông báo lần 999")
            compare(findByName(list2.footerItem, "liveNoticeLoader", [], true), noticeLoader, "Footer Loader must be created once")

            // (b) 500 empty/non-empty toggle pairs (1000 changes) leak 0 NoticeRow objects.
            for (let i = 0; i < 500; ++i) {
                panel2.showNotice("")
                panel2.showNotice("Chu kỳ " + i)
                if (i % 100 === 0)
                    verify(findAll(list2, n => n.objectName === "liveNotice", [], [], true).length <= 1)
            }
            panel2.showNotice("")
            wait(50)
            if (typeof gc === "function")
                gc()
            wait(50)
            compare(recreated, 500, "500 empty->non-empty toggles should create 500 NoticeRow items")
            compare(scene.noticeDestroyed, 501, "All 501 NoticeRow items (initial + 500 toggles) must be destroyed, leaked=" + (501 - scene.noticeDestroyed))
            compare(findAll(list2, n => n.objectName === "liveNotice", [], [], true).length, 0)

            // (c) Final live notice is destroyed when the panel unloads.
            panel2.showNotice("Trước khi gỡ")
            compare(findAll(list2, n => n.objectName === "liveNotice", [], [], false).length, 1)
            loader.setSource("")
            tryCompare(scene, "noticeDestroyed", 502, 2000)
            if (typeof gc === "function")
                gc()
            wait(20)
        }

        function test_composer_32kib_paste_and_focus_data() {
            return test_header_and_palette_data()
        }

        function test_composer_32kib_paste_and_focus(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 368
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(260, false)

            const compBox = findByName(chat, "aiComposer", [], false)
            const composer = findComposer(chat, [])
            const headerTitle = findByName(chat, "aiHeaderTitle", [], false)
            const attach = findByName(chat, "aiAttach", [], false)
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const review = findByName(chat, "aiReviewMode", [], false)
            const send = findByName(chat, "aiSend", [], false)
            const panel = findAgentPanel(chat, [])
            verify(compBox && composer && headerTitle && attach && modelChip && review && send && panel)

            // Must remain QtQuick.Controls TextArea (Breeze spell check & context menu intact).
            verify(composer instanceof T.TextArea, "Composer must remain a QtQuick.Controls TextArea")

            // Focus indicator uses --accent border with >= 3.0 contrast on bg and card, and zero layout shift.
            const hUnfocused = compBox.height
            const wUnfocused = compBox.width
            host.forceActiveFocus()
            wait(20)
            compare(colorHex(compBox.border.color), data.line, "Unfocused composer border must equal line")
            composer.forceActiveFocus()
            wait(20)
            compare(composer.activeFocus, true)
            compare(colorHex(compBox.border.color), data.accent, "Focused composer border must equal accent")
            verify(contrast(compBox.border.color, chat.theme.bg) >= 3.0, "Focused border contrast on bg must be >= 3.0")
            verify(contrast(compBox.border.color, compBox.color) >= 3.0, "Focused border contrast on card must be >= 3.0")
            compare(compBox.height, hUnfocused, "Focusing composer must not shift composer height")
            compare(compBox.width, wUnfocused, "Focusing composer must not shift composer width")

            const compScroll = findAll(compBox, n => n instanceof T.ScrollView, [], [], false)[0]
            verify(compScroll !== undefined)
            const singleLineH = compBox.height

            // 32 KiB unbroken paste + 32 KiB multiline paste at 260 and tight 160 px heights.
            const pastes = [
                { label: "32KiB-unbroken", body: "A".repeat(32768) },
                { label: "32KiB-multiline", body: "Dòng thử 1234567890\n".repeat(1650) }
            ]
            const heights = [260, 160]
            for (let p = 0; p < pastes.length; ++p) {
                composer.text = pastes[p].body
                for (let h = 0; h < heights.length; ++h) {
                    chat.availableHeight = heights[h]
                    waitForPolish(popupLayout)
                    wait(30)
                    const tag = data.tag + " " + pastes[p].label + " @ h=" + heights[h]
                    compare(chat.height, heights[h], tag + ": chat height must remain pinned to availableHeight")
                    verify(compScroll.height <= 64.5, tag + ": composerScroll height must stay <= 64, got " + compScroll.height)
                    verify(compScroll.contentItem && compScroll.contentItem.contentHeight > compScroll.contentItem.height,
                        tag + ": 32 KiB paste must scroll inside composerScroll")
                    verify(panel.height >= 0, tag + ": transcript height must be >= 0")

                    const rHead = rectIn(headerTitle, chat)
                    const rComp = rectIn(compBox, chat)
                    const rScroll = rectIn(compScroll, chat)
                    const tools = [attach, modelChip, review, send]
                    verify(rHead.y >= 0 && rHead.b <= chat.height + 0.5, tag + ": header must stay inside chat")
                    verify(rComp.y >= rHead.b - 0.5 && rComp.b <= chat.height + 0.5,
                        tag + ": aiComposer must stay inside chat (y=" + rComp.y + " b=" + rComp.b + " chat.h=" + chat.height + ")")
                    for (let t = 0; t < tools.length; ++t) {
                        const rt = rectIn(tools[t], chat)
                        verify(rt.h > 0 && rt.y >= rScroll.b - 0.5 && rt.b <= chat.height + 0.5,
                            tag + ": tool " + tools[t].objectName + " must stay visible inside chat below text area (y=" + rt.y + " b=" + rt.b + " chat.h=" + chat.height + ")")
                    }
                }
            }

            // Clearing the draft shrinks aiComposer back to single-line height.
            chat.availableHeight = 260
            composer.clear()
            waitForPolish(popupLayout)
            wait(20)
            compare(compBox.height, singleLineH, "Clearing composer must shrink aiComposer back to 1-line height")
        }

        function test_send_states() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 550
            loadChat(350, false)
            chat.transportEnabled = true

            const send = findByName(chat, "aiSend", [], false)
            const composer = findComposer(chat, [])
            verify(send && composer)

            const nonActiveStates = ["offline", "login", "interrupted", "connecting", "failed", "limit", "closed"]
            for (let i = 0; i < nonActiveStates.length; ++i) {
                chat.phase = nonActiveStates[i]
                composer.text = "Xin chào"
                compare(send.enabled, false, "Send must be disabled in phase " + nonActiveStates[i])
                compare(send.Accessible.name, "Gửi")
            }

            // Ready state: empty/whitespace disabled, non-empty enabled, pending/morePending disabled.
            chat.phase = "ready"
            composer.text = ""
            compare(send.enabled, false, "Send must be disabled when empty")
            composer.text = "   \n\t  "
            compare(send.enabled, false, "Send must be disabled for whitespace-only draft")
            composer.text = "Xin chào"
            compare(send.enabled, true, "Send must be enabled when ready with non-empty text")
            chat.morePending = true
            compare(send.enabled, false, "Send must be disabled while morePending")
            chat.morePending = false
            chat.pending = true
            compare(send.enabled, false, "Send must be disabled while pending")
            chat.pending = false
            compare(send.enabled, true)

            // Shift+Enter inserts newline and never sends.
            composer.text = "Dòng 1"
            composer.cursorPosition = composer.text.length
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            wait(20)
            compare(scene.sentRequests.length, 0, "Shift+Enter must not send")
            compare(composer.text, "Dòng 1\n", "Shift+Enter must insert a newline")

            // Note: QML TestCase cannot synthesize QInputMethodEvent to force
            // TextEdit.inputMethodComposing=true; guard stays in TrialChat.qml.
            compare(composer.inputMethodComposing, false)

            // Enter sends once when ready and non-empty.
            composer.text = "Gửi bằng Enter"
            composer.cursorPosition = composer.text.length
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1 }) }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1, "Enter must send exactly once")
            compare(scene.sentRequests[0], "send:Gửi bằng Enter")
            compare(chat.phase, "streaming")

            // Enter while streaming must not send.
            composer.text = "Không gửi khi đang stream"
            composer.cursorPosition = composer.text.length
            keyClick(Qt.Key_Return)
            wait(20)
            compare(scene.sentRequests.length, 1, "Enter while streaming must not send")

            // Stop state: enabled only while streaming && !stopQueued.
            compare(send.Accessible.name, "Dừng")
            compare(send.enabled, true, "Stop must be enabled while streaming and not stopQueued")
            chat.stopQueued = true
            compare(send.enabled, false, "Stop must be disabled when stopQueued")
            chat.stopQueued = false
            compare(send.enabled, true)

            // Clicking stop dispatches 'stop'.
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "interrupted", Model: "fixture", Used: 1 }) }]
            mouseClick(send)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 2)
            compare(scene.sentRequests[1], "stop", "Clicking stop must dispatch stop")
            compare(chat.phase, "interrupted")
            compare(send.enabled, false)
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
