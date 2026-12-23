import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft
import "drawing.js" as Drawing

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

    Canvas {
        id: pixelSampler
        visible: false
        width: 1200
        height: 1000
        renderTarget: Canvas.Image
        renderStrategy: Canvas.Immediate
    }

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

    // The drawing's panel, or where its panel would be if a menu were where the drawing has it.
    Item { id: drawnPanel }
    DrawingCheck { id: drawing; test: spec; panel: drawnPanel }

    TestCase {
        id: spec
        name: "SpecLayout"
        when: windowShown

        function cleanup() {
            scene.holdReplies = false
            scene.heldCallbacks = []
            host.visible = true
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.menuDestroyed = 0
            scene.noticeDestroyed = 0
            AiDraft.clear()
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
            loader.Layout.preferredHeight = -1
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
            const drawn = Drawing.tokens[data.tag]
            compare(frame.radius, 16, "aiFrame radius must be 16")
            compare(frame.border.width, 0, "the panel has no outline")
            compare(colorHex(frame.color), drawn.panel, "aiFrame background color must be the panel token")

            const title = findByName(chat, "aiHeaderTitle", [], false)
            const brand = findByName(chat, "aiHeaderBrand", [], false)
            const hist = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            verify(title !== null, "Expected visible aiHeaderTitle")
            verify(brand !== null, "Expected visible aiHeaderBrand")
            verify(hist !== null, "Expected visible aiHeaderHistory")
            verify(newBtn !== null, "Expected visible aiHeaderNew")
            verify(settings !== null, "Expected visible aiHeaderSettings")

            compare(title.text, "Island AI", "Title text must match the drawing")
            compare(title.font.weight, Font.DemiBold)
            compare(title.font.pixelSize, 16)
            compare(colorHex(title.color), drawn.text, "Title color")

            const histText = findByName(hist, "aiHeaderHistoryText", [], false)
            const newText = findByName(newBtn, "aiHeaderNewText", [], false)
            compare(histText.text, "Lịch sử", "History text must match the drawing")
            compare(newText.text, "Cuộc mới", "New chat text must match the drawing")
            compare(histText.font.pixelSize, 13)
            compare(newText.font.pixelSize, 13)
            compare(colorHex(histText.color), drawn.secondary, "History ink")
            compare(colorHex(newText.color), drawn.disabled, "New chat cannot be used yet")
            compare(colorHex(findByName(settings, "aiGlyph", [], false).color), drawn.secondary, "Settings ink")
            compare(hist.enabled, true)
            compare(hist.Accessible.name, "Lịch sử", "History Accessible.name mismatch")
            compare(newBtn.Accessible.name, "Cuộc mới", "New chat Accessible.name mismatch")
            compare(settings.Accessible.name, "Cài đặt", "Settings Accessible.name must use spec term 'Cài đặt'")

            const panel = findAgentPanel(chat, [])
            verify(panel !== null, "Expected AgentPanel child")

            const rt = rectIn(brand, frame)
            const rh = rectIn(hist, frame)
            const rn = rectIn(newBtn, frame)
            const rs = rectIn(settings, frame)
            const rp = rectIn(panel, frame)
            verify(Math.abs(rt.x - 16) <= 0.5, "Left inset from 520 px is 16, got " + rt.x)
            verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 16) <= 0.5, "Top inset from 520 px is 16")
            verify(Math.abs((frame.width - rs.r) - 16) <= 0.5, "Right inset from 520 px is 16, got " + (frame.width - rs.r))
            verify(rt.x < rh.x && rh.r <= rn.x && rn.r <= rs.x, "Header items must appear left-to-right: title, history, new, settings")
            verify(Math.abs((rn.x - rh.r) - 8) <= 0.5, "Gap between Lịch sử and Cuộc mới, got " + (rn.x - rh.r))
            verify(Math.abs((rs.x - rn.r) - 8) <= 0.5, "Gap between Cuộc mới and the gear, got " + (rs.x - rn.r))
            const headerBottom = Math.max(rt.b, rh.b, rn.b, rs.b)
            verify(Math.abs((rp.y - headerBottom) - 8) <= 0.5, "Row gap between header and transcript must be 8, got " + (rp.y - headerBottom))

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
            const bgSample = img.pixel(Math.round((framePos.x + 16 + rt.w + 20) * sx), Math.round((framePos.y + 16 + rt.h / 2) * sy))
            compare(colorHex(bgSample), drawn.panel, "Rendered header background pixel")
            verify(contrast(histText.color, bgSample) >= 4.5, "Lịch sử contrast on rendered bg must be >= 4.5")
            verify(contrast(newText.color, bgSample) >= 4.5, "The disabled ink must still be read")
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
            // The drawing marks the focused composer with a 2 px ring and no layout change.
            const ring = findByName(compBox, "aiComposerFocus", [], true)
            verify(ring !== null, "aiComposerFocus must exist")
            const ringBefore = compBox.height
            composer.forceActiveFocus()
            compare(ring.visible, true)
            compare(ring.border.width, 2)
            compare(String(ring.border.color), String(chat.theme.accent))
            compare(ring.width, compBox.width)
            compare(ring.height, compBox.height)
            compare(compBox.height, ringBefore)
            attach.forceActiveFocus()
            compare(ring.visible, false)
            compare(colorHex(compBox.color), data.card, "aiComposer background must equal card")
            compare(colorHex(compBox.border.color), data.line, "aiComposer border color must equal line when unfocused")
            const rBox = rectIn(compBox, frame)
            verify(Math.abs((frame.height - rBox.b) - 16) <= 0.5,
                "Bottom inset of aiComposer inside aiFrame must be 16 from 520 px, got " + (frame.height - rBox.b))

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
            compare(attach.enabled, false, "Attach must stay disabled when offline")
            compare(attach.Accessible.name, "Chưa thể thêm", "Attach Accessible.name mismatch")
            compare(attach.opacity, 1, "Disabled attach must keep full opacity")
            compare(colorHex(labelColor(attach)), data.sub, "Disabled attach color must equal sub")

            const chipSpark = findByName(modelChip, "aiModelSpark", [], false)
            const chipName = findByName(modelChip, "aiModelName", [], false)
            const chipEffort = findByName(modelChip, "aiModelEffort", [], false)
            const chipCaret = findByName(modelChip, "aiModelCaret", [], false)
            verify(chipSpark && chipName && chipEffort && chipCaret, "Expected model chip spark, name, effort and caret")
            compare(chipSpark.text + " " + chipName.text + chipEffort.text + " " + chipCaret.text, "✦ Hydrogen · Medium ▾", "Model chip text must match mockup")
            compare(chipName.font.pixelSize, 13, "Model chip font must be 13 px")
            compare(chipName.elide, Text.ElideRight, "Model chip must elide right")
            compare(colorHex(chipName.color), data.fg, "Model chip color must equal fg")
            compare(colorHex(chipEffort.color), data.fg, "Model effort color must equal fg")
            compare(colorHex(chipCaret.color), data.fg, "Model caret color must equal fg")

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
            compare(chipSpark.text + " " + chipName.text + chipEffort.text + " " + chipCaret.text, "✦ Hydrogen · Medium ▾", "Model normalization must feed aiModelChip")

            // Send button: 26 x 26 accent circle, ↑ bold in bg.
            compare(send.width, 26, "aiSend width must be 26")
            compare(send.height, 26, "aiSend height must be 26")
            compare(send.Accessible.name, "Gửi", "aiSend Accessible.name when ready")
            verify(send.background && send.background.radius === 13, "aiSend background must be a 26 px circle (radius 13)")
            // The 2026-12-22 drawing: an outline while there is nothing to send.
            compare(send.enabled, false)
            compare(colorHex(send.background.color), colorHex(compBox.color), "An empty composer has no accent fill")
            composer.text = "a"
            compare(send.enabled, true)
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
            const brand = findByName(chat, "aiHeaderBrand", [], false)
            const hist = findByName(chat, "aiHeaderHistory", [], false)
            const newBtn = findByName(chat, "aiHeaderNew", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], true)
            const compBox = findByName(chat, "aiComposer", [], false)
            verify(frame && title && hist && newBtn && settings && compBox, "All header and composer controls must exist")

            // Below 520 px the panel has 12 px of padding and no outline.
            compare(chat.compact, false, "compact must be false at width 401")
            compare(chat.narrow, false, "narrow must be false at width 401")
            compare(frame.padding, 12, "padding must be 12 at width 401")
            compare(title.font.pixelSize, 16, "title must be 16 px at width 401")
            compare(settings.visible, true, "⚙ must be visible at width 401")
            let rt = rectIn(brand, frame), rh = rectIn(hist, frame), rn = rectIn(newBtn, frame), rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 12) <= 0.5, "Left inset at 401 must be 12, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 12) <= 0.5, "Right inset at 401 must be 12, got " + (frame.width - rs.r))
            verify(Math.abs((rn.x - rh.r) - 4) <= 0.5, "Header gap at 401 must be 4, got " + (rn.x - rh.r))
            verify(Math.abs((rs.x - rn.r) - 4) <= 0.5, "Header gap at 401 must be 4, got " + (rs.x - rn.r))
            verifyToolsRow(compBox, 12, 10, 8, "w=401")

            // Width 400 (inclusive <= 400 boundary) and 399: the compact composer, the same header.
            const compactWidths = [400, 399]
            for (let i = 0; i < compactWidths.length; ++i) {
                const w = compactWidths[i]
                host.width = w
                waitForPolish(popupLayout)
                wait(30)
                compare(chat.width, w)
                compare(chat.compact, true, "compact must be true at width " + w)
                compare(chat.narrow, false, "narrow must be false at width " + w)
                compare(frame.padding, 12, "padding must be 12 at width " + w)
                compare(title.font.pixelSize, 16, "title must be 16 px at width " + w)
                compare(settings.visible, true, "⚙ must be visible at width " + w)
                rt = rectIn(brand, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
                verify(Math.abs(rt.x - 12) <= 0.5, "Left inset at " + w + " must be 12, got " + rt.x)
                // The 28 px buttons are centred in the 32 px header.
                verify(Math.abs(Math.min(rt.y, rh.y, rn.y, rs.y) - 14) <= 0.5, "Top inset at " + w + " must be 14")
                verify(Math.abs((frame.width - rs.r) - 12) <= 0.5, "Right inset at " + w + " must be 12, got " + (frame.width - rs.r))
                verify(rt.x < rh.x && rh.r <= rn.x && rn.r <= rs.x, "Header order must hold at width " + w)
                verify(Math.abs((rn.x - rh.r) - 4) <= 0.5, "Header gap at " + w + " must be 4, got " + (rn.x - rh.r))
                verify(Math.abs((rs.x - rn.r) - 4) <= 0.5, "Header gap at " + w + " must be 4, got " + (rs.x - rn.r))
                verifyToolsRow(compBox, 12, 10, 5, "w=" + w)
            }

            // Width 261: just above <= 260 breakpoint, ⚙ still visible, composer padding 10 x 12, tools gap 5.
            host.width = 261
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, false, "narrow must be false at width 261")
            compare(settings.visible, true, "⚙ must stay visible at width 261")
            rt = rectIn(brand, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 12) <= 0.5, "Left inset at 261 must be 12, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 12) <= 0.5, "Right inset at 261 must be 12, got " + (frame.width - rs.r))
            verify(rt.r <= rh.x + 0.5 && rh.r <= rn.x + 0.5 && rn.r <= rs.x + 0.5, "Header items must not overlap at width 261")
            // Below 368 the tools row widens by 6 on each side and its gap is 3.
            verifyToolsRow(compBox, 6, 10, 3, "w=261")

            // Width 260 (inclusive <= 260 boundary): ⚙ hidden, composer padding 8, tools gap 4.
            host.width = 260
            waitForPolish(popupLayout)
            wait(30)
            compare(chat.compact, true)
            compare(chat.narrow, true, "narrow must be true at width 260")
            compare(settings.visible, false, "⚙ must be hidden at width 260")
            rt = rectIn(brand, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame)
            verify(Math.abs(rt.x - 12) <= 0.5, "Left inset at 260 must be 12, got " + rt.x)
            verify(Math.abs((frame.width - rn.r) - 12) <= 0.5, "Right inset at 260 must be 12, got " + (frame.width - rn.r))
            verify(Math.abs((rn.x - rh.r) - 4) <= 0.5, "Header gap at 260 must be 4, got " + (rn.x - rh.r))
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
            const chipName = findByName(modelChip, "aiModelName", [], false)
            const chipEffort = findByName(modelChip, "aiModelEffort", [], false)
            const chipCaret = findByName(modelChip, "aiModelCaret", [], false)
            verify(chipName && chipEffort && chipCaret)
            compare(chipName.truncated, true, "Long model chip must elide first at width 368")
            compare(chipEffort.truncated, false, "Effort must stay whole at width 368")
            compare(chipCaret.truncated, false, "Caret must stay whole at width 368")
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
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Sandbox · Không MCP", [], [], false).length === 1,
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

            // Streaming keeps the active mode hint without the old Stop-ends-session warning.
            chat.phase = "streaming"
            waitForPolish(popupLayout)
            notices = liveNotices()
            compare(notices.length, 1)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Auto chỉ minh họa · Công cụ bị khóa", [], [], false).length === 1,
                "Streaming must keep Auto hint instead of old stop warning")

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
            const drawn = Drawing.tokens[data.tag]
            compare(colorHex(unhlBg), drawn.raised, data.tag + " popup bg pixel")
            compare(colorHex(hlBg), drawn.bubble, data.tag + " the chosen mode is filled")
            compare(colorHex(bg.border.color), drawn.outline, data.tag + " popup border color")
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
            // Styled scroll bars own their fade timers (org.kde.desktop).
            if (node instanceof T.ScrollBar) return out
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
            compare(liveText.text, "Sandbox · Không MCP", "Cleared protocol error must leave liveNoticeText")

            composer.text = "Nội dung lỗi"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.example.InvalidTurn" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(liveText.text, "Kiểm tra nội dung và giới hạn 4 KiB.", "InvalidTurn error must render in liveNoticeText")
            composer.text = "Sửa lại"
            compare(chat.note, "")
            compare(liveText.text, "Sandbox · Không MCP", "Editing composer must clear InvalidTurn notice")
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

            // Clicking stop dispatches 'cancel'.
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "interrupted", Model: "fixture", Used: 1 }) }]
            mouseClick(send)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 2)
            compare(scene.sentRequests[1], "cancel", "Clicking stop must dispatch cancel")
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

            // Tab order: ＋ Cuộc mới (when enabled) -> ⚙ -> transcriptFocus (.ap-body tabindex="0") -> composer, skipping disabled Lịch sử.
            const transcriptFocus = findByName(chat, "transcriptFocus", [], false)
            verify(transcriptFocus !== null)
            chat.phase = "interrupted"
            chat.used = 1
            waitForPolish(popupLayout)
            newBtn.forceActiveFocus()
            compare(Window.window.activeFocusItem, newBtn)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", settings, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", composer, 500)

            // Keyboard open with Space + live status/action updates while open + Escape returns focus to the gear.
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
            tryCompare(settings, "activeFocus", true, 500)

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
            tryCompare(settings, "activeFocus", true, 500)

            // Clicking ⚙ a second time while menu is open closes it instead of reopening.
            chat.phase = "offline"
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            mouseClick(settings)
            tryCompare(menu, "opened", false, 1000)
            tryCompare(settings, "activeFocus", true, 500)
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

            // Sample the rendered menu background. A grab of the scene holds only its top left
            // part at a scale above 1, so the background is grabbed by itself.
            const menuBgItem = menu.background
            verify(menuBgItem !== null, "Expected menu background item")
            let menuBgPixel = null
            sampleGrab(menuBgItem, function(pxAt) { menuBgPixel = pxAt(menuBgItem.width - 8, 8) })

            const statusCol = labelColor(statusItem)
            const cStatus = contrast(statusCol, menuBgPixel)
            verify(cStatus >= 4.5, "Disabled status MenuItem contrast must be >= 4.5, got " + cStatus.toFixed(2)
                + " (" + colorHex(statusCol) + " on " + colorHex(menuBgPixel) + ")")

            const drawn = Drawing.tokens[data.tag]
            compare(colorHex(menuBgPixel), drawn.raised, "Menu background token, got " + colorHex(menuBgPixel))
            verify(menuBgItem.border !== undefined, "Menu background must draw border")
            compare(colorHex(menuBgItem.border.color), drawn.outline, "Menu border token")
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

        function test_rows_match_mockup_data() {
            return test_header_and_palette_data()
        }

        function colorDist(a, b) {
            return Math.abs(a.r - b.r) + Math.abs(a.g - b.g) + Math.abs(a.b - b.b)
        }

        function sampleGrab(item, fn, scale) {
            const s = scale && scale > 0 ? scale : 1
            const w = Math.max(1, Math.ceil(item.width * s))
            const h = Math.max(1, Math.ceil(item.height * s))
            let got = null
            item.grabToImage(function(res) { got = res }, Qt.size(w, h))
            tryVerify(() => got !== null, 2000, "grabToImage timed out")
            const u = String(got.url)
            pixelSampler.loadImage(u)
            tryVerify(() => pixelSampler.isImageLoaded(u), 2000, "Canvas failed to load grabToImage result")
            const ctx = pixelSampler.getContext("2d")
            ctx.reset()
            ctx.clearRect(0, 0, w, h)
            ctx.drawImage(u, 0, 0, w, h)
            const imgData = ctx.getImageData(0, 0, w, h).data
            function pxAt(x, y) {
                const ix = Math.max(0, Math.min(w - 1, Math.floor(x)))
                const iy = Math.max(0, Math.min(h - 1, Math.floor(y)))
                const off = (iy * w + ix) * 4
                return Qt.rgba(imgData[off] / 255, imgData[off + 1] / 255, imgData[off + 2] / 255, imgData[off + 3] / 255)
            }
            try {
                fn(pxAt, w, h)
            } finally {
                pixelSampler.unloadImage(u)
            }
        }

        function inkClustersIn(pxAt, rx, ry, rw, rh, bgCol, frac) {
            const x0 = Math.max(0, Math.floor(rx))
            const y0 = Math.max(0, Math.floor(ry))
            const x1 = Math.max(x0 + 1, Math.ceil(rx + rw))
            const y1 = Math.max(y0 + 1, Math.ceil(ry + rh))
            const W = x1 - x0
            const H = y1 - y0
            const dists = new Array(W * H)
            let peak = 0
            for (let y = 0; y < H; ++y) {
                for (let x = 0; x < W; ++x) {
                    const c = pxAt(x0 + x, y0 + y)
                    const dr = c.r - bgCol.r, dg = c.g - bgCol.g, db = c.b - bgCol.b
                    const d = Math.sqrt(dr * dr + dg * dg + db * db)
                    dists[y * W + x] = d
                    if (d > peak) peak = d
                }
            }
            const thr = peak * (frac || 0.25)
            const runs = []
            let inRun = false, rs = 0
            for (let x = 0; x < W; ++x) {
                let any = false
                for (let y = 0; y < H; ++y) {
                    if (dists[y * W + x] >= thr) { any = true; break }
                }
                if (any && !inRun) { rs = x; inRun = true }
                else if (!any && inRun) { runs.push([rs, x - 1]); inRun = false }
            }
            if (inRun) runs.push([rs, W - 1])
            const clusters = []
            for (let i = 0; i < runs.length; ++i) {
                let minY = H, maxY = -1
                for (let x = runs[i][0]; x <= runs[i][1]; ++x) {
                    for (let y = 0; y < H; ++y) {
                        if (dists[y * W + x] >= thr) {
                            if (y < minY) minY = y
                            if (y > maxY) maxY = y
                        }
                    }
                }
                clusters.push({
                    x: x0 + runs[i][0],
                    w: runs[i][1] - runs[i][0] + 1,
                    top: y0 + minY,
                    bot: y0 + maxY,
                    h: maxY - minY + 1
                })
            }
            return clusters
        }

        function inkLineBandsIn(pxAt, rx, ry, rw, rh, bgCol, frac) {
            const x0 = Math.max(0, Math.floor(rx))
            const y0 = Math.max(0, Math.floor(ry))
            const x1 = Math.max(x0 + 1, Math.ceil(rx + rw))
            const y1 = Math.max(y0 + 1, Math.ceil(ry + rh))
            const W = x1 - x0
            const H = y1 - y0
            const rowMax = new Array(H)
            let peak = 0
            for (let y = 0; y < H; ++y) {
                let m = 0
                for (let x = 0; x < W; ++x) {
                    const c = pxAt(x0 + x, y0 + y)
                    const dr = c.r - bgCol.r, dg = c.g - bgCol.g, db = c.b - bgCol.b
                    const d = Math.sqrt(dr * dr + dg * dg + db * db)
                    if (d > m) m = d
                }
                rowMax[y] = m
                if (m > peak) peak = m
            }
            const thr = peak * (frac || 0.25)
            const bands = []
            let inBand = false, bs = 0
            for (let y = 0; y < H; ++y) {
                if (rowMax[y] >= thr && !inBand) { bs = y; inBand = true }
                else if (rowMax[y] < thr && inBand) { bands.push({ top: y0 + bs, bot: y0 + y - 1, h: y - bs }); inBand = false }
            }
            if (inBand) bands.push({ top: y0 + bs, bot: y0 + H - 1, h: H - bs })
            return bands
        }

        function test_rows_match_mockup(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 550
            applyPalette(data.winText, data.winBg, data.winBg)
            loadChat(472, false)
            // TrialChat.implicitHeight caps at 350 for the default popup; pin the mockup's 472 px height here.
            loader.Layout.preferredHeight = 472
            waitForPolish(popupLayout)
            wait(50)

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const composer = findComposer(chat, [])
            verify(panel && list && settings && composer, "Expected AgentPanel, transcript, settings, composer")

            // 1. Transcript panel is borderless with no radius-6 frame, padding 3/6/3/0.
            verify(!(panel instanceof Rectangle) || panel.border.width === 0,
                "AgentPanel must be borderless (got border.width=" + (panel.border ? panel.border.width : -1) + ")")
            compare(list.topMargin, 3, "transcript topMargin must be 3")
            compare(list.bottomMargin, 3, "transcript bottomMargin must be 3")
            compare(list.anchors.margins, 0, "transcript must not have a 1 px inner frame margin")

            // 2. Short question, wrapping long question, prose, error, code, diff, table.
            const shortQ = "Ngắn?"
            const longQ = "Máy ảo này chạy hệ điều hành gì và có bao nhiêu RAM? Giữ kết quả trên máy để kiểm tra."
            const replyText = "Mình sẽ yêu cầu Island kiểm tra thông tin máy. Bạn có thể xem kết quả ngay trong thẻ cục bộ."
            const codeSnippet = "const longLine = \"" + "x".repeat(90) + "\""
            const diffSnippet = "-old\n+new"
            const tableSnippet = "a | b\n1 | 2"

            // Batch A: short question + long question + Gemini prose reply (fits in view for pixel checks).
            panel.showNotice("")
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 1,
                Next: "3:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: shortQ, Language: "" },
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: longQ, Language: "" },
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: replyText, Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)

            // No "Bạn" label anywhere.
            compare(findAll(list, n => n instanceof Text && String(n.text).indexOf("Bạn") === 0 && String(n.text) === "Bạn", [], [], false).length, 0,
                "User row must not render 'Bạn' label")

            const shortNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === shortQ, [], [], false)[0]
            const longNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === longQ, [], [], false)[0]
            const replyNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === replyText, [], [], false)[0]
            verify(shortNode && longNode && replyNode, "Expected short user, long user and prose reply nodes")

            const shortBubble = shortNode.parent
            const longBubble = longNode.parent
            verify(shortBubble instanceof Rectangle && longBubble instanceof Rectangle, "User bubbles must be Rectangles")
            const contentW = panel.width - 6
            const rShort = rectIn(shortBubble, panel)
            const rLong = rectIn(longBubble, panel)

            // Top padding 3, right padding 6, right-aligned, fit-to-content, max-width 85%.
            verify(Math.abs(rShort.y - 3) <= 0.5, "First user row top must be 3 px (padding-top), got " + rShort.y)
            verify(Math.abs(contentW - rShort.r) <= 0.5, "Short user bubble must be right-aligned with 6 px right padding, right=" + rShort.r + " expected=" + contentW)
            verify(Math.abs(contentW - rLong.r) <= 0.5, "Long user bubble must be right-aligned with 6 px right padding, right=" + rLong.r + " expected=" + contentW)
            verify(Math.abs(rShort.w - (Math.ceil(shortNode.implicitWidth) + 24)) <= 1.0,
                "Short user bubble must fit its content + 24 px horiz padding, got w=" + rShort.w + " implicitTextW=" + shortNode.implicitWidth)
            verify(rShort.w < contentW * 0.5, "Short question bubble must not stretch unnecessarily")
            verify(rLong.w <= contentW * 0.85 + 0.5, "User bubble width must be <= 85% of content width (" + (contentW * 0.85) + "), got " + rLong.w)
            verify(longNode.lineCount > 1, "Long question must wrap within 85% width")

            // Card fill, no border, padding 9 x 12, radius 14.
            compare(colorHex(shortBubble.color), data.card, "User bubble fill must equal card")
            compare(shortBubble.border.width, 0, "User bubble must have no border")
            compare(shortBubble.radius, 14, "User bubble base radius must be 14")
            compare(longBubble.border.width, 0, "Long user bubble must have no border")
            compare(shortNode.x, 12, "User text left padding must be 12")
            compare(shortNode.y, 9, "User text top padding must be 9")
            verify(Math.abs((shortBubble.width - (shortNode.x + shortNode.width)) - 12) <= 0.5, "User text right padding must be 12")
            verify(Math.abs((shortBubble.height - (shortNode.y + shortNode.height)) - 9) <= 1.0, "User text bottom padding must be 9")

            // Assistant label: text "✦ Gemini" bold 14 px, FixedHeight 21 (14 * 1.5), accent color, left padding 0, 12 px below user bubble.
            const geminiLabels = findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)
            compare(geminiLabels.length, 1, "Expected '✦ Gemini' label above prose reply")
            const gLabel = geminiLabels[0]
            compare(gLabel.font.bold, true, "'✦ Gemini' label must be bold")
            compare(gLabel.font.pixelSize, 14, "'✦ Gemini' label must be 14 px")
            compare(gLabel.lineHeightMode, Text.FixedHeight, "'✦ Gemini' lineHeightMode must be FixedHeight")
            verify(Math.abs(gLabel.lineHeight - gLabel.font.pixelSize * 1.5) < 0.01, "'✦ Gemini' lineHeight must be 21 (14 * 1.5), got " + gLabel.lineHeight)
            compare(colorHex(gLabel.color), data.accent, "'✦ Gemini' color must equal accent")
            const rLabel = rectIn(gLabel, panel)
            verify(Math.abs(rLabel.x - 0) <= 0.5, "Assistant label left edge must be 0 (padding-left: 0), got " + rLabel.x)
            verify(Math.abs((rLabel.y - rLong.b) - 12) <= 0.5, "Gap below user bubble to '✦ Gemini' must be 12 px, got " + (rLabel.y - rLong.b))

            // Zero drawn 6x6 rotated diamonds.
            compare(findAll(panel, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false).length, 0,
                "All drawn sparkle diamonds must be removed")

            // Prose and user text: font 14 px, FixedHeight 21 (14 * 1.5), Text.Wrap, fg color, left edge 0.
            compare(shortNode.font.pixelSize, 14, "User text font must be 14 px")
            compare(shortNode.lineHeightMode, Text.FixedHeight, "User text lineHeightMode must be FixedHeight")
            verify(Math.abs(shortNode.lineHeight - shortNode.font.pixelSize * 1.5) < 0.01, "User text lineHeight must be 21 (14 * 1.5), got " + shortNode.lineHeight)
            // Qt Text.Wrap (WrapAtWordBoundaryOrAnywhere) matches CSS overflow-wrap: anywhere;
            // Text.WrapAnywhere acts like word-break: break-all and broke "kết"/"trong" mid-word vs the mockup.
            compare(shortNode.wrapMode, Text.Wrap, "User text wrapMode must be Text.Wrap (overflow-wrap: anywhere)")
            compare(colorHex(shortNode.color), data.fg, "User text color must equal fg")
            compare(replyNode.font.pixelSize, 14, "Prose font must be 14 px")
            compare(replyNode.lineHeightMode, Text.FixedHeight, "Prose lineHeightMode must be FixedHeight")
            verify(Math.abs(replyNode.lineHeight - replyNode.font.pixelSize * 1.5) < 0.01, "Prose lineHeight must be 21 (14 * 1.5), got " + replyNode.lineHeight)
            compare(replyNode.wrapMode, Text.Wrap, "Prose wrapMode must be Text.Wrap (overflow-wrap: anywhere)")
            compare(colorHex(replyNode.color), data.fg, "Prose color must equal fg")
            const rReply = rectIn(replyNode, panel)
            verify(Math.abs(rReply.x - 0) <= 0.5, "Prose left edge must be 0 (padding-left: 0), got " + rReply.x)
            verify(Math.abs((panel.width - rReply.r) - 6) <= 0.5, "Prose right edge must leave 6 px right padding")
            // Pixel colors for rendered ink checks.
            const bgCol = chat.theme.bg
            const cardCol = chat.theme.card
            // Two-line user question bubble height matches mockup (~60 px, within 2 px) and line pitch ~21 px.
            verify(Math.abs(longBubble.height - 60) <= 2,
                "Two-line user bubble height must match mockup (~60 px +/- 2), got " + longBubble.height)
            sampleGrab(longBubble, function(bpx) {
                const bands = inkLineBandsIn(bpx, 8, 4, longBubble.width - 16, longBubble.height - 8, cardCol, 0.25)
                compare(bands.length, 2, "Expected 2 rendered text lines inside two-line user bubble")
                const pitch = bands[1].top - bands[0].top
                verify(Math.abs(pitch - 21) <= 2, "User bubble line pitch must be ~21 px (mockup 21), got " + pitch)
            })
            sampleGrab(chat, function(cpx) {
                const rrInChat = rectIn(replyNode, chat)
                const bands = inkLineBandsIn(cpx, rrInChat.x, rrInChat.y, rrInChat.w, rrInChat.h, bgCol, 0.25)
                compare(bands.length, 2, "Expected 2 rendered text lines inside assistant prose")
                const pitch = bands[1].top - bands[0].top
                verify(Math.abs(pitch - 21) <= 2, "Prose line pitch must be ~21 px (mockup 21), got " + pitch)
            })
            // Qt Quick TextArea cannot set lineHeight (verified explicitly).
            verify(!("lineHeight" in composer), "Qt TextArea does not expose lineHeight")

            // Pixel sampling via grabToImage (avoids TestCase.grabImage's offscreen 560x600 crop at HiDPI).
            const ppInChat = panel.mapToItem(chat, 0, 0)
            sampleGrab(chat, function(cpx) {
                const leftEdgePx = cpx(ppInChat.x + 0.5, ppInChat.y + panel.height * 0.8)
                compare(colorHex(leftEdgePx), Drawing.tokens[data.tag].panel,
                        "Transcript left edge must be borderless (panel), got " + colorHex(leftEdgePx))
            })

            // Four corners of longBubble (transparent outside rounded arcs, card inside; guaranteed large enough for 14/14/3/14).
            const bw = Math.floor(longBubble.width)
            const bh = Math.floor(longBubble.height)
            sampleGrab(longBubble, function(bpx) {
                // (1, 1) inward: outside radius-14 arc (transparent) for TL/TR/BL; inside radius-3 arc (card) for BR.
                verify(bpx(1, 1).a < 0.08, "TL (1,1) must be outside radius-14 (transparent), got a=" + bpx(1, 1).a)
                verify(bpx(bw - 2, 1).a < 0.08, "TR (1,1) must be outside radius-14 (transparent), got a=" + bpx(bw - 2, 1).a)
                verify(bpx(1, bh - 2).a < 0.08, "BL (1,1) must be outside radius-14 (transparent), got a=" + bpx(1, bh - 2).a)
                verify(bpx(bw - 2, bh - 2).a > 0.92 && colorDist(bpx(bw - 2, bh - 2), cardCol) < 0.08,
                    "BR (1,1) must be inside radius-3 (card), got " + colorHex(bpx(bw - 2, bh - 2)) + " a=" + bpx(bw - 2, bh - 2).a)
                // Extreme BR corner pixel (bw-1, bh-1) is outside radius-3 arc (not square 0 px).
                verify(bpx(bw - 1, bh - 1).a < 0.5,
                    "BR extreme corner must be rounded (radius 3, a < 0.5), got a=" + bpx(bw - 1, bh - 1).a)
                // Radius-14 interior (6, 6) inward is filled card on TL, TR, BL.
                verify(bpx(6, 6).a > 0.92 && colorDist(bpx(6, 6), cardCol) < 0.08, "TL (6,6) must be filled card")
                verify(bpx(bw - 7, 6).a > 0.92 && colorDist(bpx(bw - 7, 6), cardCol) < 0.08, "TR (6,6) must be filled card")
                verify(bpx(6, bh - 7).a > 0.92 && colorDist(bpx(6, bh - 7), cardCol) < 0.08, "BL (6,6) must be filled card")
                // No notch at corner patch boundaries (w-2, h-13) and (w-13, h-2).
                verify(bpx(bw - 2, bh - 13).a > 0.92 && colorDist(bpx(bw - 2, bh - 13), cardCol) < 0.08, "BR patch right edge must have no notch")
                verify(bpx(bw - 13, bh - 2).a > 0.92 && colorDist(bpx(bw - 13, bh - 2), cardCol) < 0.08, "BR patch bottom edge must have no notch")
            })
            // Native-DPR corner patch check across 1x, 1.5x, 2x: zero notch along the whole right/bottom seam (y in [h-18, h-4], x in [w-18, w-4]).
            const dpr = scene.Screen.devicePixelRatio || 1
            sampleGrab(longBubble, function(spx, sw, sh) {
                for (let dy = 4; dy <= 18; ++dy) {
                    const p = spx(sw - 1 - Math.ceil(1.5 * dpr), sh - 1 - Math.round(dy * dpr))
                    verify(p.a > 0.92 && colorDist(p, cardCol) < 0.08,
                        "Native-DPR (" + dpr + ") BR right seam notch at dy=" + dy + " a=" + p.a)
                }
                for (let dx = 4; dx <= 18; ++dx) {
                    const p = spx(sw - 1 - Math.round(dx * dpr), sh - 1 - Math.ceil(1.5 * dpr))
                    verify(p.a > 0.92 && colorDist(p, cardCol) < 0.08,
                        "Native-DPR (" + dpr + ") BR bottom seam notch at dx=" + dx + " a=" + p.a)
                }
            }, dpr)

            // 3. Focus-visible outline: ONLY after keyboard Tab/Backtab focus, NOT mouse or OtherFocusReason.
            const transcriptFocus = findByName(panel, "transcriptFocus", [], false)
            const outline = findByName(panel, "transcriptFocusOutline", [], true)
            verify(transcriptFocus !== null && outline !== null, "Expected transcriptFocus and transcriptFocusOutline items")
            compare(outline.visible, false, "Focus outline must be hidden initially")

            // Mouse click on transcript bottom area -> no outline.
            mouseClick(list, list.width * 0.5, list.height - 10)
            wait(20)
            compare(transcriptFocus.activeFocus, true, "Mouse click must focus transcript region")
            compare(outline.visible, false, "Focus outline must stay hidden after mouse click")

            // Programmatic forceActiveFocus() (OtherFocusReason) -> no outline.
            transcriptFocus.forceActiveFocus()
            wait(20)
            compare(outline.visible, false, "Focus outline must stay hidden on OtherFocusReason")

            // Keyboard Tab from settings -> transcript gets focus-visible 2 px accent outline offset by 2 px.
            settings.forceActiveFocus()
            compare(Window.window.activeFocusItem, settings)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            compare(outline.visible, true, "Focus outline must appear after keyboard Tab focus")
            compare(outline.border.width, 2, "Focus outline must be 2 px wide")
            compare(colorHex(outline.border.color), data.accent, "Focus outline must use accent color")
            const ro = rectIn(outline, panel)
            verify(Math.abs(ro.x - (-4)) <= 0.5 && Math.abs(ro.y - (-4)) <= 0.5
                && Math.abs(ro.w - (panel.width + 8)) <= 0.5 && Math.abs(ro.h - (panel.height + 8)) <= 0.5,
                "Focus outline must sit 2 px outside panel with 2 px stroke (margins: -4)")
            wait(20)
            sampleGrab(chat, function(cpx) {
                const outlinePx = cpx(ppInChat.x - 3, ppInChat.y + panel.height * 0.5)
                const offsetGapPx = cpx(ppInChat.x - 1, ppInChat.y + panel.height * 0.5)
                verify(colorDist(outlinePx, chat.theme.accent) < 0.08, "Rendered focus outline pixel must match accent, got " + colorHex(outlinePx))
                verify(colorDist(offsetGapPx, chat.theme.bg) < 0.08, "2 px outline-offset gap must show bg, got " + colorHex(offsetGapPx))
            })

            // Clicking transcript while keyboard-focused clears focus-visible outline.
            mouseClick(list, list.width * 0.5, list.height - 10)
            wait(20)
            compare(outline.visible, false, "Focus outline must hide after mouse click replaces keyboard focus")

            // Tab onward to composer hides outline; Shift+Tab returns and shows it.
            settings.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            compare(outline.visible, true)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", composer, 500)
            compare(outline.visible, false, "Focus outline must hide when Tab leaves transcript")
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            compare(outline.visible, true, "Focus outline must appear on Shift+Tab back to transcript")
            composer.forceActiveFocus()
            compare(outline.visible, false)

            // 4. All other assistant delegate kinds use "✦ Gemini" bold 14 px accent, 0 diamonds, mockup tokens, and keep copy/select.
            chat.acceptPage({
                State: "ready",
                Model: "gemini",
                Used: 2,
                Next: "3:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 10, Conversation: 1, Role: "assistant", Kind: "error", Text: "Lỗi thử", Language: "" },
                    { ID: 11, Conversation: 1, Role: "notice", Kind: "text", Text: "Thông báo thử", Language: "" },
                    { ID: 12, Conversation: 1, Role: "assistant", Kind: "code", Text: codeSnippet, Language: "go" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)
            let labels = findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)
            compare(labels.length, 2, "Expected '✦ Gemini' labels on assistant error and code rows")
            for (let i = 0; i < labels.length; ++i) {
                compare(labels[i].font.bold, true)
                compare(labels[i].font.pixelSize, 14)
                compare(colorHex(labels[i].color), data.accent)
            }
            compare(findAll(panel, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false).length, 0)
            const errNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === "Lỗi thử", [], [], false)[0]
            const ntcNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === "Thông báo thử", [], [], false)[0]
            verify(errNode && ntcNode)
            compare(colorHex(errNode.color), data.fg)
            compare(colorHex(errNode.parent.color), data.card)
            compare(colorHex(errNode.parent.border.color), data.line)
            compare(colorHex(ntcNode.color), data.sub)
            compare(ntcNode.lineHeightMode, Text.FixedHeight, "Notice lineHeightMode must be FixedHeight")
            verify(Math.abs(ntcNode.lineHeight - ntcNode.font.pixelSize * 1.5) < 0.01, "Notice lineHeight must be 1.5 * pixelSize, got " + ntcNode.lineHeight)
            compare(colorHex(ntcNode.parent.color), data.card)
            compare(colorHex(ntcNode.parent.border.color), data.line)

            const copyCode = findAll(list, n => n.objectName === "copyCode", [], [], false)
            compare(copyCode.length, 1, "code block must keep copyCode button")
            compare(copyCode[0].text, "Sao chép")
            const codeEdit = findAll(list, n => n.objectName === "blockText" && String(n.text) === codeSnippet, [], [], false)[0]
            verify(codeEdit instanceof TextEdit && codeEdit.readOnly && codeEdit.selectByMouse, "code block must stay selectable read-only TextEdit")
            compare(codeEdit.wrapMode, TextEdit.NoWrap, "code block must keep NoWrap horizontal scrolling")

            // Transcript TapHandler must not steal clicks from copyCode or text selection/focus from codeEdit (even after keyboard Tab focus on transcript).
            settings.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(outline, "visible", true, 500)
            mouseClick(copyCode[0], copyCode[0].width / 2, copyCode[0].height / 2)
            tryCompare(copyCode[0], "text", "Đã chép", 500)
            compare(outline.visible, false, "Clicking copyCode must clear keyboard outline")
            settings.forceActiveFocus()
            keyClick(Qt.Key_Tab)
            tryCompare(outline, "visible", true, 500)
            mouseDoubleClickSequence(codeEdit, 18, codeEdit.height / 2)
            wait(30)
            verify(codeEdit.selectedText.length > 0, "Double-click selection in codeEdit must not be stolen by TapHandler")
            compare(codeEdit.activeFocus, true, "codeEdit must retain activeFocus after selection")
            compare(outline.visible, false, "Selecting in codeEdit must clear transcript focus-visible outline")

            // Batch C: diff + table + streaming preview footer.
            chat.acceptPage({
                State: "streaming",
                Model: "gemini",
                Used: 3,
                Next: "2:12",
                More: false,
                Delta: "Đang trả lời",
                Blocks: [
                    { ID: 20, Conversation: 1, Role: "assistant", Kind: "diff", Text: diffSnippet, Language: "diff" },
                    { ID: 21, Conversation: 1, Role: "assistant", Kind: "table", Text: tableSnippet, Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)
            labels = findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)
            compare(labels.length, 3, "Expected '✦ Gemini' labels on diff, table and streaming preview rows")
            compare(findAll(panel, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false).length, 0)
            const copyDiff = findAll(list, n => n.objectName === "copyDiff", [], [], false)
            compare(copyDiff.length, 1, "diff block must keep copyDiff button")
            const diffEdit = findAll(list, n => n.objectName === "blockText" && String(n.text) === diffSnippet, [], [], false)[0]
            const tableEdit = findAll(list, n => n.objectName === "blockText" && String(n.text) === tableSnippet, [], [], false)[0]
            verify(diffEdit instanceof TextEdit && diffEdit.readOnly && diffEdit.selectByMouse, "diff must stay selectable read-only TextEdit")
            verify(tableEdit instanceof TextEdit && tableEdit.readOnly && tableEdit.selectByMouse, "table must stay selectable read-only TextEdit")
            const previewText = findAll(list.footerItem, n => n instanceof Text && n.text === "Đang trả lời", [], [], false)[0]
            verify(previewText !== undefined, "Expected streaming preview prose text")
            compare(previewText.font.pixelSize, 14, "Preview prose font must be 14 px")
            compare(previewText.lineHeightMode, Text.FixedHeight, "Preview prose lineHeightMode must be FixedHeight")
            verify(Math.abs(previewText.lineHeight - previewText.font.pixelSize * 1.5) < 0.01, "Preview prose lineHeight must be 21 (14 * 1.5), got " + previewText.lineHeight)
            compare(previewText.wrapMode, Text.Wrap, "Preview prose wrapMode must be Text.Wrap (overflow-wrap: anywhere)")
        }

        function test_after_user_gap_all_row_kinds_and_resize() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 522
            loadChat(472, false)
            loader.Layout.preferredHeight = 472
            waitForPolish(popupLayout)
            wait(50)

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list)

            const cases = [
                {
                    name: "user->user",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Q2", Language: "" }
                    ],
                    nextTarget: () => findAll(list, n => n.objectName === "blockText" && n.text === "Q2", [], [], false)[0].parent
                },
                {
                    name: "user->prose",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "P1", Language: "" }
                    ],
                    nextTarget: () => findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)[0]
                },
                {
                    name: "user->code",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go" }
                    ],
                    nextTarget: () => findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)[0]
                },
                {
                    name: "user->error",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "error", Text: "E1", Language: "" }
                    ],
                    nextTarget: () => findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)[0]
                },
                {
                    name: "user->notice",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: "N1", Language: "" }
                    ],
                    nextTarget: () => findAll(list, n => n.objectName === "blockText" && n.text === "N1", [], [], false)[0].parent
                }
            ]
            for (let i = 0; i < cases.length; ++i) {
                panel.showNotice("")
                chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "", Blocks: cases[i].blocks }, true)
                waitForPolish(popupLayout)
                wait(30)
                const ub = findAll(list, n => n.objectName === "blockText" && n.text === "Q1", [], [], false)[0].parent
                const nxt = cases[i].nextTarget()
                verify(ub && nxt, cases[i].name + ": missing items")
                const gap = rectIn(nxt, panel).y - rectIn(ub, panel).b
                verify(Math.abs(gap - 12) <= 0.5, cases[i].name + ": gap after user bubble must be 12 px, got " + gap)
            }

            // user->streaming preview footer
            panel.showNotice("")
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "1:6", More: false, Delta: "stream",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" }]
            }, true)
            waitForPolish(popupLayout)
            wait(30)
            let ub = findAll(list, n => n.objectName === "blockText" && n.text === "Q1", [], [], false)[0].parent
            let prevLbl = findAll(list.footerItem, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)[0]
            verify(ub && prevLbl)
            verify(Math.abs((rectIn(prevLbl, panel).y - rectIn(ub, panel).b) - 12) <= 0.5,
                "user->preview gap must be 12 px, got " + (rectIn(prevLbl, panel).y - rectIn(ub, panel).b))

            // user->liveNotice footer
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" }]
            }, true)
            panel.showNotice("Live notice")
            waitForPolish(popupLayout)
            wait(30)
            ub = findAll(list, n => n.objectName === "blockText" && n.text === "Q1", [], [], false)[0].parent
            const liveBox = findByName(list.footerItem, "liveNoticeText", [], false).parent
            verify(ub && liveBox)
            verify(Math.abs((rectIn(liveBox, panel).y - rectIn(ub, panel).b) - 12) <= 0.5,
                "user->liveNotice gap must be 12 px, got " + (rectIn(liveBox, panel).y - rectIn(ub, panel).b))

            // User bubble fit-to-content expands cleanly when panel widens (300 -> 522) without binding loops.
            panel.showNotice("")
            host.width = 300
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Máy ảo này chạy hệ điều hành gì và có bao nhiêu RAM?", Language: "" }]
            }, true)
            waitForPolish(popupLayout)
            wait(30)
            const bub = findByName(list, "userBubble", [], false)
            const txt = findByName(bub, "blockText", [], false)
            const w300 = bub.width
            verify(txt.lineCount > 1, "Should wrap at width 300")
            host.width = 522
            waitForPolish(popupLayout)
            wait(30)
            verify(bub.width > w300, "User bubble must widen when panel widens: " + w300 + " -> " + bub.width)
            compare(txt.lineCount, 1, "Should unwrap to 1 line at width 522")
            verify(Math.abs(bub.width - (Math.ceil(txt.implicitWidth) + 24)) <= 1, "Widened bubble must fit content + 24 px padding")
        }

        function test_tools_row_baseline_alignment() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            const widths = [522, 368]
            for (let i = 0; i < widths.length; ++i) {
                host.width = widths[i]
                loadChat(472, false)
                loader.Layout.preferredHeight = 472
                chat.modelName = "Hydrogen"
                waitForPolish(popupLayout)
                wait(50)

                const compBox = findByName(chat, "aiComposer", [], false)
                const chip = findByName(compBox, "aiModelChip", [], false)
                const review = findByName(compBox, "aiReviewMode", [], false)
                verify(compBox && chip && review && review.contentItem && review.indicator)

                const chipBaseY = chip.mapToItem(compBox, 0, chip.baselineOffset).y
                const revBaseY = review.contentItem.mapToItem(compBox, 0, review.contentItem.baselineOffset).y
                const indBaseY = review.indicator.mapToItem(compBox, 0, review.indicator.baselineOffset).y
                verify(Math.abs(revBaseY - chipBaseY) <= 0.5,
                    "w=" + widths[i] + ": Ask Review baseline (" + revBaseY.toFixed(2) + ") must match modelChip (" + chipBaseY.toFixed(2) + ")")
                verify(Math.abs(indBaseY - chipBaseY) <= 0.5,
                    "w=" + widths[i] + ": review indicator baseline (" + indBaseY.toFixed(2) + ") must match modelChip (" + chipBaseY.toFixed(2) + ")")

                // Confirm rendered ink baseline alignment inside aiComposer.
                sampleGrab(compBox, function(pxAt) {
                    const rm = rectIn(chip, compBox)
                    const rr = rectIn(review.contentItem, compBox)
                    const mClusters = inkClustersIn(pxAt, rm.x, rm.y, rm.w, rm.h, chat.theme.card, 0.25)
                    const rClusters = inkClustersIn(pxAt, rr.x, rr.y, rr.w, rr.h, chat.theme.card, 0.25)
                    const hasSpark = widths[i] >= 400
                    verify(mClusters.length >= (hasSpark ? 2 : 1) && rClusters.length >= 1, "Expected ink clusters for modelChip and Ask Review")
                    // At 1x/1.5x without '✦ ', 'H' and 'y' merge into one cluster with 'y' descender; use first tall non-descender cluster.
                    const hCluster = mClusters.slice(hasSpark ? 1 : 0).find(c => c.w <= 10 && c.h >= 9)
                    verify(hCluster !== undefined, "w=" + widths[i] + ": expected non-descender tall ink cluster in modelChip")
                    const hBot = hCluster.bot
                    const aBot = rClusters[0].bot
                    verify(Math.abs(aBot - hBot) <= 0.5,
                        "w=" + widths[i] + ": rendered ink baseline of 'A' (" + aBot + ") must match 'H' (" + hBot + ")")
                })
            }
        }

        function test_symbol_glyph_ink_ratios() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 522
            loadChat(472, false)
            loader.Layout.preferredHeight = 472
            chat.modelName = "Hydrogen"
            const panel = findAgentPanel(chat, [])
            verify(panel !== null)
            panel.showNotice("")
            chat.acceptPage({
                State: "ready",
                Model: "gemini-4-hydrogen-medium",
                Used: 1,
                Next: "2:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Máy ảo này chạy hệ điều hành gì và có bao nhiêu RAM? Giữ kết quả trên máy.", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Mình sẽ yêu cầu Island kiểm tra thông tin máy. Bạn có thể xem kết quả ngay trong thẻ cục bộ.", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(60)

            const attach = findByName(chat, "aiAttach", [], false)
            const chip = findByName(chat, "aiModelChip", [], false)
            const list = findByName(panel, "transcript", [], false)
            const gLabel = findAll(list, n => n instanceof Text && n.text === "✦ Gemini", [], [], false)[0]
            verify(attach && chip && gLabel)

            // Reference ratios measured from Firefox rendering standalone mockup-dark.html
            // (threshold 35% of peak fg-bg distance, matching inkClustersIn below) at the same
            // scale (1x, 1.5x, 2x via CSS zoom, because headless Firefox --screenshot keeps
            // 1x backing scale regardless of layout.css.devPixelsPerPx) with "Noto Sans Symbols 2"
            // after system-ui so U+2726 compares the same glyph family as QML/Fedora 43 guest
            // instead of host Adwaita Mono fallback:
            //   1x:   gem ✦/G=11/10, tool ＋/H=14/9,  tool ✦/H=10/9
            //   1.5x: gem ✦/G=17/15, tool ＋/H=21/14, tool ✦/H=15/14
            //   2x:   gem ✦/G=22/21, tool ＋/H=27/18, tool ✦/H=20/18
            const refsByScale = {
                "1": {
                    gemStar: 11 / 10,
                    toolPlus: 14 / 9,
                    toolStar: 10 / 9
                },
                "1.5": {
                    gemStar: 17 / 15,
                    toolPlus: 21 / 14,
                    toolStar: 15 / 14
                },
                "2": {
                    gemStar: 22 / 21,
                    toolPlus: 27 / 18,
                    toolStar: 20 / 18
                }
            }

            const dpr = scene.Screen.devicePixelRatio || 1
            const refs = dpr >= 1.75 ? refsByScale["2"] : (dpr >= 1.25 ? refsByScale["1.5"] : refsByScale["1"])
            sampleGrab(chat, function(pxAt) {
                const bg = chat.theme.bg
                const card = chat.theme.card
                function clusters(item, padY, refBg) {
                    const r = rectIn(item, chat)
                    return inkClustersIn(pxAt, (r.x - 1) * dpr, (r.y - padY) * dpr, (r.w + 2) * dpr, (r.h + 2 * padY) * dpr, refBg, 0.35)
                }

                const cGem = clusters(gLabel, 2, bg)
                verify(cGem.length >= 2, "Expected ✦ and Gemini clusters in assistantLabel")
                const rGemStar = cGem[0].h / cGem[1].h

                const cAttach = clusters(attach, 2, card)
                verify(cAttach.length >= 1, "Expected ＋ cluster in aiAttach")

                const cChip = clusters(chip, 2, card)
                verify(cChip.length >= 2, "Expected ✦ and Hydrogen clusters in aiModelChip")
                const capH = cChip[1].h
                const rToolPlus = cAttach[0].h / capH
                const rToolStar = cChip[0].h / capH

                const checks = [
                    ["assistant ✦/G", rGemStar, refs.gemStar, cGem[0].h, cGem[1].h],
                    ["tools ＋/H", rToolPlus, refs.toolPlus, cAttach[0].h, capH],
                    ["tools ✦/H", rToolStar, refs.toolStar, cChip[0].h, capH]
                ]
                const failures = []
                for (let i = 0; i < checks.length; ++i) {
                    const name = checks[i][0], got = checks[i][1], ref = checks[i][2], gh = checks[i][3], ch = checks[i][4]
                    const relErr = Math.abs(got - ref) / ref
                    if (relErr > 0.15)
                        failures.push(name + " ratio=" + got.toFixed(3) + " (" + gh + "/" + ch + ") vs mockup " + ref.toFixed(3) + " (err=" + (relErr * 100).toFixed(1) + "%)")
                }
                verify(failures.length === 0, "Symbol ink ratios outside +/-15% of mockup: " + failures.join("; "))
            }, dpr)
        }

        function test_mockup_line_height_and_bubble_height() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 522
            loadChat(472, false)
            loader.Layout.preferredHeight = 472
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list)
            panel.showNotice("")
            const q = "Máy ảo này chạy hệ điều hành gì và có bao nhiêu RAM? Giữ kết quả trên máy."
            const a = "Mình sẽ yêu cầu Island kiểm tra thông tin máy. Bạn có thể xem kết quả ngay trong thẻ cục bộ."
            chat.acceptPage({
                State: "ready", Model: "gemini-4-hydrogen-medium", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: q, Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: a, Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(50)

            const uNode = findAll(list, n => n.objectName === "blockText" && n.text === q, [], [], false)[0]
            const aNode = findAll(list, n => n.objectName === "blockText" && n.text === a, [], [], false)[0]
            verify(uNode && aNode)
            const uBubble = uNode.parent
            compare(uNode.lineCount, 2, "Mockup question must wrap onto 2 lines at panel width 522")
            compare(aNode.lineCount, 2, "Mockup reply must wrap onto 2 lines at panel width 522")

            const errs = []
            if (Math.abs(uBubble.height - 60) > 2)
                errs.push("userBubble.height=" + uBubble.height + " (expected 60 +/- 2)")
            sampleGrab(uBubble, function(bpx) {
                const bands = inkLineBandsIn(bpx, 8, 4, uBubble.width - 16, uBubble.height - 8, chat.theme.card, 0.25)
                if (bands.length !== 2)
                    errs.push("userBubble bands=" + bands.length)
                else {
                    const pitch = bands[1].top - bands[0].top
                    if (Math.abs(pitch - 21) > 2)
                        errs.push("userBubble pitch=" + pitch + " (expected 21 +/- 2)")
                }
            })
            sampleGrab(chat, function(cpx) {
                const ra = rectIn(aNode, chat)
                const bands = inkLineBandsIn(cpx, ra.x, ra.y, ra.w, ra.h, chat.theme.bg, 0.25)
                if (bands.length !== 2)
                    errs.push("prose bands=" + bands.length)
                else {
                    const pitch = bands[1].top - bands[0].top
                    if (Math.abs(pitch - 21) > 2)
                        errs.push("prose pitch=" + pitch + " (expected 21 +/- 2)")
                }
            })
            verify(errs.length === 0, "Line-height metrics mismatch mockup: " + errs.join("; "))
        }

        // ---- The header and the menus, as drawn ----

        readonly property var drawnSizes: [{ tag: "366", w: 366, h: 350 }, { tag: "600", w: 600, h: 472 }]

        function drawnData(tags) {
            const rows = []
            for (const tag of tags)
                for (const theme of ["light", "dark"])
                    for (const size of drawnSizes)
                        rows.push({ tag: (tag.length ? tag + "-" : "") + theme + "-" + size.tag, of: tag,
                                    theme: theme, w: size.w, h: size.h, suffix: "-" + theme + "-" + size.tag })
            return rows
        }

        function loadDrawn(d) {
            host.width = d.w
            if (d.theme === "dark")
                applyPalette("#f2f5fa", "#161a22", "#161a22")
            else
                applyPalette("#141c2b", "#f5f7fa", "#f5f7fa")
            loadChat(d.h, false)
            loader.Layout.preferredHeight = d.h
            chat.availableHeight = d.h
            chat.transportEnabled = true
            waitForPolish(popupLayout)
            tryCompare(chat, "height", d.h)
            tryCompare(chat, "width", d.w)
            Window.window.requestActivate()
            drawnPanel.parent = chat
            drawnPanel.x = 0
            drawnPanel.y = 0
            drawnPanel.width = d.w
            drawnPanel.height = d.h
        }

        // Opens one menu of the tab the way the owner does, with what the drawing shows in it.
        function openDrawnMenu(of) {
            chat.used = 2
            chat.phase = "ready"
            chat.modelList = [{ Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                              { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }]
            chat.effortList = ["Low", "Medium", "High", "Extra"].map(name => ({
                Value: name.toLowerCase(), Name: name, Current: name === "Medium" }))
            waitForPolish(popupLayout)
            wait(20)
            const byName = name => findByName(chat, name, [], false)
            let button = null, popup = null
            if (of === "gear") {
                button = byName("aiHeaderSettings")
                popup = findByName(chat, "aiSettingsMenu", [], true)
                mouseClick(button)
            } else if (of === "plus") {
                button = byName("aiAttach")
                popup = findByName(chat, "aiAttachMenu", [], true)
                mouseClick(button)
            } else if (of === "model") {
                button = byName("aiModelChip")
                popup = findByName(chat, "aiModelMenu", [], true)
                mouseClick(button)
            } else if (of === "review") {
                button = byName("aiReviewMode")
                popup = button.popup
                mouseClick(button)
            } else if (of === "folder") {
                button = byName("aiAttach")
                popup = findByName(chat, "aiFolderPopup", [], true)
                // Nothing answers here; an empty answer would end the session and close the list.
                scene.holdReplies = true
                chat.foldersRequested()
            } else {
                button = byName("aiComposer")
                popup = findByName(chat, "aiMention", [], true)
                popup.hasReply = true
                popup.decoratedFolders = [{ folderId: "a", mentionLabel: "Dự án" }, { folderId: "b", mentionLabel: "Nhóm" },
                                          { folderId: "c", mentionLabel: "Tài liệu" }]
                popup.matches = [{ Name: "Báo cáo tháng 12.pdf", Folder: "a", Rel: "Báo cáo tháng 12.pdf" },
                                 { Name: "Báo cáo tuần.txt", Folder: "b", Rel: "Báo cáo tuần.txt" },
                                 { Name: "Biểu đồ báo cáo.png", Folder: "c", Rel: "Biểu đồ báo cáo.png" }]
                popup.open()
            }
            tryCompare(popup, "opened", true, 1000)
            waitForPolish(popupLayout)
            wait(30)
            return { button: button, popup: popup }
        }

        function test_menu_sits_4px_from_its_button_data() {
            return drawnData(["gear", "plus", "model", "review"])
        }
        function test_menu_sits_4px_from_its_button(d) {
            loadDrawn(d)
            const open = openDrawnMenu(d.of)
            const menu = open.popup.background
            const m = menu.mapToItem(chat, 0, 0)
            const b = open.button.mapToItem(chat, 0, 0)
            const gap = d.of === "gear" ? m.y - (b.y + open.button.height) : b.y - (m.y + menu.height)
            fuzzyCompare(gap, 4, 0.5, d.tag + " gap " + gap)
            const pad = d.w < 520 ? 12 : 16
            verify(m.x >= pad - 0.5 && m.x + menu.width <= chat.width - pad + 0.5,
                   d.tag + " menu from " + m.x + " to " + (m.x + menu.width))
            open.popup.close()
        }

        function test_mention_list_sits_4px_above_composer_data() {
            return drawnData([""])
        }
        function test_mention_list_sits_4px_above_composer(d) {
            loadDrawn(d)
            const open = openDrawnMenu("mention")
            const menu = open.popup.background
            const m = menu.mapToItem(chat, 0, 0)
            const c = open.button.mapToItem(chat, 0, 0)
            fuzzyCompare(c.y - (m.y + menu.height), 4, 0.5, "gap")
            fuzzyCompare(m.x, c.x, 0.5, "left edge of the composer")
        }

        function test_menus_fit_in_260x200_data() {
            const rows = ["gear", "plus", "model", "review", "mention", "folder"].map(of => ({ tag: of, of: of }))
            // With a notice in the dock, which pushes the composer and leaves less room.
            for (const of of ["plus", "model", "review", "mention", "folder"])
                rows.push({ tag: of + "-notice", of: of, notice: true })
            return rows
        }

        // Inside the panel, with some height, and over its button only when there is no room above it.
        function placedWell(open) {
            const face = open.popup.background
            const m = face.mapToItem(chat, 0, 0)
            const b = open.button.mapToItem(chat, 0, 0)
            verify(m.x >= -0.5 && m.x + face.width <= chat.width + 0.5, "sideways " + m.x + " + " + face.width)
            verify(m.y >= -0.5 && m.y + face.height <= chat.height + 0.5, "outside " + m.y + " + " + face.height)
            verify(face.height >= 44, "height " + face.height)
            const above = m.y + face.height <= b.y - 3.5, below = m.y >= b.y + open.button.height + 3.5
            verify(above || below || b.y - 8 < 44,
                   "covers its button: menu " + m.y + " to " + (m.y + face.height) + ", button at " + b.y)
        }

        function test_menus_fit_in_260x200(d) {
            host.width = 260
            applyPalette("#141c2b", "#f5f7fa", "#f5f7fa")
            loadChat(200, false)
            chat.transportEnabled = true
            tryCompare(chat, "height", 200)
            if (d.of === "gear") {
                // The gear is hidden at this width.
                host.width = 261
                waitForPolish(popupLayout)
            }
            if (d.notice)
                chat.showDockNotice(["Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi."], false)
            placedWell(openDrawnMenu(d.of))
        }

        function test_menus_stay_placed_while_the_panel_changes_data() {
            return ["gear", "plus", "model", "review", "mention", "folder"].map(of => ({ tag: of, of: of }))
        }
        function test_menus_stay_placed_while_the_panel_changes(d) {
            host.width = 366
            applyPalette("#141c2b", "#f5f7fa", "#f5f7fa")
            loadChat(350, false)
            chat.transportEnabled = true
            const open = openDrawnMenu(d.of)
            for (const width of [450, 600, 265]) {
                host.width = width
                waitForPolish(popupLayout)
                wait(30)
                compare(open.popup.opened, true, "still open at " + width)
                placedWell(open)
            }
        }

        function headerBar() {
            const bar = findByName(chat, "aiHeader", [], false)
            verify(bar !== null, "aiHeader")
            return bar
        }

        function test_header_matches_drawing_data() {
            return drawnData(["empty", "opened"])
        }
        function test_header_matches_drawing(d) {
            loadDrawn(d)
            chat.used = 2
            // The drawing shows "Cuộc mới" in its ink; today it can only be used after a cut.
            chat.phase = "interrupted"
            const bar = headerBar()
            const state = d.of + d.suffix
            if (d.of === "opened") {
                bar.title = Drawing.states[state].titleText.text
                bar.showsChat = true
            }
            waitForPolish(popupLayout)
            wait(30)
            const byName = name => findByName(chat, name, [], false)
            const brand = byName("aiHeaderBrand")
            drawing.matches(byName("aiFrame"), state, "panel")
            drawing.matches(bar, state, "head")
            drawing.matches(brand, state, "title")
            drawing.matches(findByName(brand, "aiGlyph", [], false), state, "titleIcon")
            drawing.matches(byName("aiHeaderTitle"), state, "titleText")
            drawing.matches(byName("aiHeaderHistory"), state, "history")
            drawing.matches(byName("aiHeaderNew"), state, "new")
            drawing.matches(byName("aiHeaderSettings"), state, "gear")
            compare(String(findByName(byName("aiHeaderSettings"), "aiGlyph", [], false).color),
                    Drawing.states[state].gear.fg)
            const icons = d.of === "opened" && d.w < 520
            compare(findByName(chat, "aiHeaderHistoryText", [], true).visible, !icons)
        }

        function test_long_title_is_elided_and_leaves_the_buttons() {
            loadDrawn({ w: 366, h: 350, theme: "light" })
            const bar = headerBar()
            bar.title = "Một cuộc trò chuyện rất dài ".repeat(3).slice(0, 80)
            compare(bar.title.length, 80)
            for (const showsChat of [true, false]) {
                bar.showsChat = showsChat
                waitForPolish(popupLayout)
                wait(20)
                const title = findByName(chat, "aiHeaderTitle", [], false)
                const history = findByName(chat, "aiHeaderHistory", [], false)
                compare(title.truncated, true)
                const right = title.mapToItem(chat, title.width, 0).x
                const left = history.mapToItem(chat, 0, 0).x
                verify(right <= left - 4 + 0.5, "title ends at " + right + ", history starts at " + left)
                verify(title.width > 40, "a title can still be read: " + title.width)
            }
        }

        function shownNamed(node, name, out, seen) {
            if (!node || !node.visible || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (node.objectName === name)
                out.push(node)
            if (node.contentItem)
                shownNamed(node.contentItem, name, out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                shownNamed(node.children[i], name, out, seen)
            return out
        }

        // The menu is measured from its own corner; where it is on the panel is checked above.
        function placeDrawnPanel(menu, drawn) {
            const at = menu.mapToItem(chat, 0, 0)
            drawnPanel.x = at.x - drawn.x
            drawnPanel.y = at.y - drawn.y
        }

        function test_menus_match_the_drawing_data() {
            return drawnData(["settings-menu", "attach-menu", "review-menu", "model-effort", "mention-results"])
        }
        function test_menus_match_the_drawing(d) {
            loadDrawn(d)
            const of = { "settings-menu": "gear", "attach-menu": "plus", "review-menu": "review",
                         "model-effort": "model", "mention-results": "mention" }[d.of]
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const open = openDrawnMenu(of)
            const popup = open.popup
            placeDrawnPanel(popup.background, drawn.menu)
            drawing.matches(popup, state, "menu")
            const inMenu = name => findByName(popup.contentItem, name, [], false)
            const all = name => shownNamed(popup.contentItem, name, [], [])
            const check = (item, name) => drawing.matches(item, state, name)
            if (of === "gear") {
                check(inMenu("aiStatusMenuItem"), "menuRow0")
                check(inMenu("aiLogoutMenuItem"), "menuRow1")
                drawnPanel.x = 0
                drawnPanel.y = 0
                check(popup, "menu")
                check(open.button, "gear")
            } else if (of === "plus") {
                const rows = [inMenu("aiAttachFilesItem"), inMenu("aiAttachFoldersItem")]
                rows.forEach((row, i) => {
                    check(row, "menuRow" + i)
                    check(findByName(row, "aiGlyph", [], false), "menuIcon" + i)
                })
            } else if (of === "review") {
                const rows = [inMenu("aiReviewAsk"), inMenu("aiReviewAuto")]
                check(rows[0], "menuRow0")
                check(rows[1], "menuRow1")
                check(findByName(rows[0], "aiGlyph", [], false), "menuCheck")
            } else if (of === "model") {
                // The toolbar of the narrow panel already puts the chip where the drawing has it.
                if (d.w === 366) {
                    drawnPanel.x = 0
                    drawnPanel.y = 0
                    check(popup, "menu")
                    placeDrawnPanel(popup.background, drawn.menu)
                }
                check(inMenu("aiModelLabel"), "menuLabel0")
                check(inMenu("aiEffortLabel"), "menuLabel1")
                const rows = all("aiModelRow"), cells = all("aiEffortCell")
                compare(rows.length, 2)
                compare(cells.length, 4)
                rows.forEach((row, i) => check(row, "menuRow" + i))
                cells.forEach((cell, i) => check(cell, "effort" + i))
                // The chosen effort has a check mark before its name: not colour alone.
                waitForRendering(popup.contentItem)
                cells.forEach((cell, i) => {
                    const mark = findByName(cell, "aiGlyph", [], false)
                    compare(mark !== null && mark.visible, i === 1, "check mark on effort " + i)
                })
                const mark = findByName(cells[1], "aiGlyph", [], false)
                const word = findByName(cells[1], "aiEffortName", [], false)
                const left = mark.mapToItem(cells[1], 0, 0).x
                compare([mark.name, mark.width], ["check", 16])
                verify(Qt.colorEqual(mark.color, word.color), "the mark has the name's ink")
                fuzzyCompare(word.mapToItem(cells[1], 0, 0).x - left - mark.width, 4, 1)
                fuzzyCompare(left, cells[1].width - word.mapToItem(cells[1], word.width, 0).x, 1.5)
                check(findByName(rows[0], "aiGlyph", [], false), "menuCheck")
                check(inMenu("aiModelReset"), "effortReset")
            } else {
                check(inMenu("aiMentionLabel"), "menuLabel0")
                const rows = all("aiMentionRow")
                compare(rows.length, 3)
                rows.forEach((row, i) => {
                    check(row, "menuRow" + i)
                    check(findByName(row, "aiGlyph", [], false), "menuIcon" + i)
                    check(findByName(row, "aiMentionName", [], false), "menuRowText" + i)
                    check(findByName(row, "aiMentionLocation", [], false), "location" + i)
                })
            }
        }
    }
}
