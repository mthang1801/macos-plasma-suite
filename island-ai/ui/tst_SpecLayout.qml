import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft
import "drawing.js" as Drawing
import "codeBlock.js" as CodeBlock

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
            scene.sentRequests.push(String(msg.arguments[0]))
            const next = scene.queuedReplies.shift() || scene.unchanged(String(msg.arguments[0]))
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

        // Views make their delegates, and layouts place them, in polishes that no
        // fixed wait promises.
        function waitUntilLaidOut() {
            let top = popupLayout
            while (top.parent)
                top = top.parent
            const owes = item => isPolishScheduled(item) || Array.prototype.some.call(item.children, owes)
            tryVerify(() => !owes(top), 1000)
        }

        function cleanup() {
            scene.holdReplies = false
            scene.heldCallbacks = []
            host.visible = true
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.lastState = null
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
            waitUntilLaidOut()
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
                { tag: "dark", winBg: "#191e27", winText: "#f5f7fc" },
                { tag: "light", winBg: "#f8fafc", winText: "#182230" }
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
            // The drawing shows the header of a connected session.
            findByName(chat, "aiHeader", [], false).historyEnabled = true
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
            compare(colorHex(chat.theme.panel), drawn.panel, "theme.panel mismatch")
            compare(colorHex(chat.theme.text), drawn.text, "theme.text mismatch")
            compare(colorHex(chat.theme.secondary), drawn.secondary, "theme.secondary mismatch")
            compare(colorHex(chat.theme.hover), drawn.hover, "theme.hover mismatch")
            compare(colorHex(chat.theme.accent), drawn.accent, "theme.accent mismatch")
            compare(colorHex(chat.theme.outline), drawn.outline, "theme.outline mismatch")
            compare(colorHex(chat.theme.accentText), drawn.accentText, "theme.accentText mismatch")

            const cFg = contrast(chat.theme.text, chat.theme.panel)
            const cSub = contrast(chat.theme.secondary, chat.theme.panel)
            const cLine = contrast(chat.theme.outline, chat.theme.panel)
            verify(cFg >= 4.5, "text on panel contrast must be >= 4.5, got " + cFg.toFixed(2))
            verify(cSub >= 4.5, "secondary on panel contrast must be >= 4.5, got " + cSub.toFixed(2))
            verify(cLine >= 3.0, "outline on panel contrast must be >= 3.0, got " + cLine.toFixed(2))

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

            const insetX = expectedPadX
            const insetY = expectedPadY
            const control = chat.width >= 520 ? 32 : 28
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
            compare(send.width, control, label + ": send width must stay " + control)
            compare(send.height, control, label + ": send height must stay " + control)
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
            waitUntilLaidOut()

            const frame = findByName(chat, "aiFrame", [], false)
            const compBox = findByName(chat, "aiComposer", [], false)
            const composer = findComposer(chat, [])
            const attach = findByName(chat, "aiAttach", [], false)
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const review = findByName(chat, "aiReviewMode", [], false)
            const send = findByName(chat, "aiSend", [], false)
            verify(frame && compBox && composer && attach && modelChip && review && send,
                "Expected aiFrame, aiComposer, composer, aiAttach, aiModelChip, aiReviewMode, aiSend")

            const drawn = Drawing.tokens[data.tag]
            // .ap-input: radius 16, 1 px outline, raised, padding 8 top and bottom and 12 at the sides from 520 px.
            compare(compBox.radius, 16, "aiComposer radius must be 16")
            compare(compBox.border.width, 1, "aiComposer border.width must be 1")
            // Focus is a 2 px accent line and moves nothing.
            const boxBefore = compBox.height
            composer.forceActiveFocus()
            compare(compBox.border.width, 2)
            compare(colorHex(compBox.border.color), drawn.accent)
            compare(compBox.height, boxBefore)
            attach.forceActiveFocus()
            compare(compBox.border.width, 1)
            compare(colorHex(compBox.color), drawn.raised, "aiComposer background must equal raised")
            compare(colorHex(compBox.border.color), drawn.outline, "aiComposer border color must equal outline when unfocused")
            const rBox = rectIn(compBox, frame)
            verify(Math.abs((frame.height - rBox.b) - 16) <= 0.5,
                "Bottom inset of aiComposer inside aiFrame must be 16 from 520 px, got " + (frame.height - rBox.b))

            // Text area: placeholder, font 14 px, plain text, wrap, colors.
            compare(composer.placeholderText, "Nhập câu hỏi…", "An empty transcript asks the first question")
            compare(composer.font.pixelSize, 14, "Composer font must be 14 px")
            compare(composer.textFormat, TextEdit.PlainText, "Composer must stay plain text")
            compare(composer.wrapMode, TextEdit.Wrap, "Composer must wrap text")
            compare(colorHex(composer.color), drawn.text, "Composer text color")
            compare(colorHex(composer.placeholderTextColor), drawn.secondary, "Placeholder color")

            const compScroll = findAll(compBox, n => n instanceof T.ScrollView, [], [], false)[0]
            verify(compScroll !== undefined, "Expected composer ScrollView inside aiComposer")
            const rScroll = rectIn(compScroll, compBox)
            verify(Math.abs(rScroll.x - 12) <= 0.5, "Composer text left inset must be 12, got " + rScroll.x)
            verify(Math.abs(rScroll.y - 8) <= 0.5, "Composer text top inset must be 8, got " + rScroll.y)
            verify(Math.abs((compBox.width - rScroll.r) - 12) <= 0.5, "Composer text right inset must be 12, got " + (compBox.width - rScroll.r))

            // Tools row lives inside aiComposer, 8 px below the text area, in the drawn order.
            verify(isDescendant(attach, compBox) && isDescendant(modelChip, compBox)
                && isDescendant(review, compBox) && isDescendant(send, compBox),
                "Tools row items must be children of aiComposer")
            const toolsTop = Math.min(rectIn(attach, compBox).y, rectIn(modelChip, compBox).y,
                rectIn(review, compBox).y, rectIn(send, compBox).y)
            verify(Math.abs((toolsTop - rScroll.b) - 8) <= 0.5,
                "Tools row must sit 8 px below text area, got " + (toolsTop - rScroll.b))
            verifyToolsRow(compBox, 12, 8, 8, data.tag + " @ 550")

            const plus = findByName(attach, "aiGlyph", [], false)
            compare(plus.name, "plus", "Attach shows the drawn icon")
            compare(plus.width, 20)
            compare(attach.enabled, false, "Attach must stay disabled when offline")
            compare(attach.Accessible.name, "Thêm tệp", "Attach Accessible.name mismatch")
            compare(attach.opacity, 1, "Disabled attach must keep full opacity")
            compare(colorHex(plus.color), drawn.disabled, "Disabled attach ink")

            const chipName = findByName(modelChip, "aiModelName", [], false)
            const chipEffort = findByName(modelChip, "aiModelEffort", [], false)
            const chipCaret = findByName(modelChip, "aiModelCaret", [], false)
            verify(chipName && chipEffort && chipCaret, "Expected model chip name, effort and caret")
            compare(findByName(modelChip, "aiModelSpark", [], false), null, "The drawn chip has no spark")
            compare(chipName.text + chipEffort.text, "Hydrogen · Medium", "Model chip text")
            compare(chipCaret.name, "caret")
            compare(chipName.font.pixelSize, 12, "Model chip font must be 12 px")
            compare(chipName.elide, Text.ElideRight, "Model chip must elide right")
            compare(colorHex(chipName.color), drawn.text, "Model chip color")
            compare(colorHex(chipEffort.color), drawn.text, "Model effort color")
            compare(colorHex(chipCaret.color), drawn.text, "Model caret color")

            verify(review instanceof T.ComboBox, "aiReviewMode must stay a ComboBox")
            compare(review.displayText, "Ask Review", "Default review mode must be Ask Review")
            compare(review.model.length, 2, "Review ComboBox must keep 2 items")
            compare(review.model[0], "Ask Review")
            compare(review.model[1], "Auto")
            compare(review.font.pixelSize, 12, "Review mode font must be 12 px")
            compare(colorHex(labelColor(review)), drawn.text, "Review mode color")
            compare(findByName(review, "aiReviewCaret", [], false).name, "caret", "Review mode shows the drawn caret")

            // acceptPage model normalization still maps gemini-4-hydrogen-medium -> Hydrogen.
            chat.acceptPage({ State: "ready", Model: "gemini-4-hydrogen-medium", Used: 0, Next: "0:0", More: false, Blocks: [], Delta: "" }, true)
            compare(chipName.text + chipEffort.text, "Hydrogen · Medium", "Model normalization must feed aiModelChip")

            // Send button: a 32 px circle from 520 px.
            compare(send.width, 32, "aiSend width")
            compare(send.height, 32, "aiSend height")
            compare(send.Accessible.name, "Chưa thể gửi", "aiSend Accessible.name while there is nothing to send")
            compare(send.background.radius, 16, "aiSend background must be a circle")
            compare(send.enabled, false)
            compare(colorHex(send.background.color), drawn.panel, "An empty composer has no accent fill")
            composer.text = "a"
            compare(send.enabled, true)
            compare(send.Accessible.name, "Gửi", "aiSend Accessible.name when ready")
            compare(colorHex(send.background.color), drawn.accent, "aiSend background must equal accent")
            compare(send.opacity, 1, "aiSend must keep full opacity")
            const sendGlyph = findByName(send.contentItem, "aiGlyph", [], false)
            compare(sendGlyph.name, "arrow", "aiSend shows the arrow when not streaming")
            compare(colorHex(sendGlyph.color), drawn.accentText)
            compare(findByName(send.contentItem, "aiStopGlyph", [], false), null, "Stop must be hidden when not streaming")

            // Streaming state: same circle with the stop icon, Accessible.name 'Dừng'.
            chat.phase = "streaming"
            wait(20)
            compare(send.width, 32)
            compare(send.height, 32)
            compare(send.background.radius, 16)
            compare(colorHex(send.background.color), drawn.accent)
            compare(send.Accessible.name, "Dừng trả lời", "aiSend Accessible.name when streaming")
            const stop = findByName(send.contentItem, "aiStopGlyph", [], false)
            verify(stop !== null, "Streaming shows the stop icon")
            const stopGlyph = findByName(stop, "aiGlyph", [], false)
            compare(stopGlyph.name, "stop")
            compare(colorHex(stopGlyph.color), drawn.accentText)
            compare(shownNamed(send.contentItem, "aiGlyph", [], []).length, 1, "the arrow must hide while streaming")

            // Composer grows with content up to a bounded cap and scrolls inside.
            const h1 = compScroll.height
            composer.text = "Dòng 1\nDòng 2\nDòng 3"
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            const h3 = compScroll.height
            verify(h3 > h1, "Composer must grow from 1 line (" + h1 + ") to 3 lines (" + h3 + ")")
            composer.text = "Dòng dài\n".repeat(20)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            const h20 = compScroll.height
            verify(h20 <= 64.5, "Composer height must stay bounded (<= 64 px), got " + h20)
            verify(compScroll.contentItem && compScroll.contentItem.contentHeight > compScroll.contentItem.height,
                "Overflowing composer must scroll inside")

            // Contrast checks for composer tokens.
            verify(contrast(composer.color, compBox.color) >= 4.5, "Composer text contrast on raised must be >= 4.5")
            verify(contrast(composer.placeholderTextColor, compBox.color) >= 4.5, "Placeholder contrast on raised must be >= 4.5")
            verify(contrast(compBox.border.color, host.bgColor) >= 3.0, "Composer border contrast on bg must be >= 3.0")
            verify(contrast(compBox.border.color, compBox.color) >= 3.0, "Composer border contrast on raised must be >= 3.0")
            verify(contrast(stopGlyph.color, send.background.color) >= 4.5, "Send glyph contrast on accent must be >= 4.5")
        }

        function test_breakpoints() {
            applyPalette("#f5f7fc", "#191e27", "#191e27")
            host.width = 401
            loadChat(350, false)
            chat.modelName = "Hydrogen"
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()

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
            verifyToolsRow(compBox, 8, 8, 4, "w=401")

            // Width 400 (inclusive <= 400 boundary) and 399: the compact composer, the same header.
            const compactWidths = [400, 399]
            for (let i = 0; i < compactWidths.length; ++i) {
                const w = compactWidths[i]
                host.width = w
                waitForPolish(popupLayout)
                wait(30)
                waitUntilLaidOut()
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
                verifyToolsRow(compBox, 8, 8, 4, "w=" + w)
            }

            // Width 261: just above <= 260 breakpoint, ⚙ still visible; the composer is as at 366.
            host.width = 261
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            compare(chat.compact, true)
            compare(chat.narrow, false, "narrow must be false at width 261")
            compare(settings.visible, true, "⚙ must stay visible at width 261")
            rt = rectIn(brand, frame); rh = rectIn(hist, frame); rn = rectIn(newBtn, frame); rs = rectIn(settings, frame)
            verify(Math.abs(rt.x - 12) <= 0.5, "Left inset at 261 must be 12, got " + rt.x)
            verify(Math.abs((frame.width - rs.r) - 12) <= 0.5, "Right inset at 261 must be 12, got " + (frame.width - rs.r))
            verify(rt.r <= rh.x + 0.5 && rh.r <= rn.x + 0.5 && rn.r <= rs.x + 0.5, "Header items must not overlap at width 261")
            verifyToolsRow(compBox, 8, 8, 4, "w=261")

            // Width 260 (inclusive <= 260 boundary): ⚙ hidden.
            host.width = 260
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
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
            waitUntilLaidOut()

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
            compare(chipCaret.width, 12, "Caret must stay whole at width 368")
            verifyToolsRow(compBox, 8, 8, 4, "w=368 long model")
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

            function topNotices() {
                return findAll(list.headerItem, n => n.objectName === "aiTopNotice", [], [], false)
            }
            function liveNotices() {
                return findAll(list.footerItem, n => n.objectName === "liveNotice", [], [], false)
            }

            // Default sandbox hint scrolls once at the top of transcript, 0 committed blocks, no footer notice.
            compare(panel.blockCount, 0)
            let notices = topNotices()
            compare(notices.length, 1, "Expected exactly one top notice row in transcript header")
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Chạy trong môi trường cách ly, không dùng công cụ.", [], [], false).length === 1,
                "Initial notice must match drawing")
            compare(liveNotices().length, 0, "No footer error strip initially")

            // Auto hint replaces sandbox hint at the top.
            const review = findByName(compBox, "aiReviewMode", [], false)
            verify(review !== null)
            review.activated(1)
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            notices = topNotices()
            compare(notices.length, 1)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Auto chỉ minh họa · Công cụ bị khóa", [], [], false).length === 1,
                "Auto selection must replace notice with Auto hint")

            // Streaming keeps the active mode hint without the old Stop-ends-session warning.
            chat.phase = "streaming"
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            notices = topNotices()
            compare(notices.length, 1)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Auto chỉ minh họa · Công cụ bị khóa", [], [], false).length === 1,
                "Streaming must keep Auto hint instead of old stop warning")

            // chat.note shows in footer AiStrip without replacing top notice or growing blockModel.
            chat.note = "Lỗi thứ nhất"
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            notices = liveNotices()
            compare(notices.length, 1)
            compare(topNotices().length, 1)
            compare(panel.blockCount, 0, "Live notice must stay out of persisted blockModel")
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Lỗi thứ nhất", [], [], false).length === 1)

            chat.note = "Lỗi thứ hai"
            waitForPolish(popupLayout)
            waitUntilLaidOut()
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
            waitUntilLaidOut()
            compare(chat.note, "", "Editing composer must clear chat.note")
            verify(findAll(list, n => n instanceof Text && String(n.text).indexOf("Lỗi thứ hai") !== -1, [], [], false).length === 0,
                "Cleared note must disappear from transcript")
            compare(liveNotices().length, 0)
            compare(topNotices().length, 1)
            compare(panel.blockCount, 0)

            // Also verify AgentPanel.showNotice() API replaces notice directly without growing blockModel.
            panel.showNotice("Thông báo trực tiếp")
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            notices = liveNotices()
            compare(notices.length, 1)
            compare(panel.blockCount, 0)
            verify(findAll(notices[0], n => n instanceof Text && n.text === "Thông báo trực tiếp", [], [], false).length === 1)
            panel.showNotice("")
            waitForPolish(popupLayout)
            waitUntilLaidOut()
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
            waitUntilLaidOut()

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
                waitUntilLaidOut()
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
            waitUntilLaidOut()
            tryCompare(popup, "opened", false, 1000)
            compare(popup.visible, false, "Review popup must close when entering narrow width")
            host.width = 368
            waitForPolish(popupLayout)
            waitUntilLaidOut()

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
            waitUntilLaidOut()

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
            waitUntilLaidOut()
            verify(list.contentHeight > list.height + 60, "Transcript must overflow")

            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            waitUntilLaidOut()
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
            waitUntilLaidOut()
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
            waitUntilLaidOut()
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
            compare(findByName(list.footerItem, "liveNotice", [], true), null, "Cleared protocol error must hide error strip")
            compare(findByName(list.headerItem, "aiTopNoticeText", [], true).text,
                "Chạy trong môi trường cách ly, không dùng công cụ.", "Top notice remains intact")

            composer.text = "Nội dung lỗi"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(findByName(list.footerItem, "liveNoticeText", [], false).text, "Chưa thực hiện được. Hãy thử lại.", "InvalidTurn error must render in liveNoticeText")
            composer.text = "Sửa lại"
            compare(chat.note, "")
            compare(findByName(list.footerItem, "liveNotice", [], true), null, "Editing composer must clear InvalidTurn notice")
            chat.transportEnabled = false

            // 1000 notice updates lifecycle/leak check (fresh panel, 0 blocks).
            loadChat(350, false)
            const panel2 = findAgentPanel(chat, [])
            const list2 = findByName(panel2, "transcript", [], false)
            const noticeLoader = findByName(list2.footerItem, "liveNoticeLoader", [], true)
            verify(panel2 && list2 && noticeLoader)
            panel2.showNotice("Khởi tạo")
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
            waitUntilLaidOut()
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
            compare(colorHex(compBox.border.color), Drawing.tokens[data.tag].outline, "Unfocused composer border must equal outline")
            composer.forceActiveFocus()
            wait(20)
            compare(composer.activeFocus, true)
            compare(colorHex(compBox.border.color), Drawing.tokens[data.tag].accent, "Focused composer border must equal accent")
            verify(contrast(compBox.border.color, chat.theme.panel) >= 3.0, "Focused border contrast on panel must be >= 3.0")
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
                    waitUntilLaidOut()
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
            waitUntilLaidOut()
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
                compare(send.Accessible.name, "Chưa thể gửi")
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
            // The heartbeat of the streaming answer goes out when the machine gets to it.
            const verbs = () => scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
            compare(verbs().length, 1, "Enter must send exactly once")
            verify(scene.sentRequests[0].indexOf("turn:") === 0, "Enter must send turn:")
            const sentTurn = JSON.parse(scene.sentRequests[0].slice(5))
            compare(sentTurn.Text, "Gửi bằng Enter")
            compare(sentTurn.Items, [])
            compare(sentTurn.Confirm, false)
            compare(sentTurn.Chat, "")
            verify(typeof sentTurn.Token === "string" && sentTurn.Token.length > 0)
            compare(chat.phase, "streaming")

            // Enter while streaming must not send.
            composer.text = "Không gửi khi đang stream"
            composer.cursorPosition = composer.text.length
            keyClick(Qt.Key_Return)
            wait(20)
            compare(verbs().length, 1, "Enter while streaming must not send")

            // Stop state: enabled only while streaming && !stopQueued.
            compare(send.Accessible.name, "Dừng trả lời")
            compare(send.enabled, true, "Stop must be enabled while streaming and not stopQueued")
            chat.stopQueued = true
            compare(send.enabled, false, "Stop must be disabled when stopQueued")
            chat.stopQueued = false
            compare(send.enabled, true)

            // Clicking stop dispatches 'cancel'.
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "interrupted", Model: "fixture", Used: 1 }) }]
            mouseClick(send)
            tryCompare(chat, "pending", false, 2000)
            compare(verbs().length, 2)
            compare(verbs()[1], "cancel", "Clicking stop must dispatch cancel")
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

            // ＋ Cuộc mới is local: enabled in every signed-in state, disabled only in offline, login, closed.
            const signedOutStates = ["offline", "login", "closed"]
            chat.used = 1
            for (let i = 0; i < signedOutStates.length; ++i) {
                chat.phase = signedOutStates[i]
                compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled in state " + signedOutStates[i])
            }
            const signedInStates = ["interrupted", "connecting", "choose", "ready", "streaming", "limit", "failed"]
            chat.used = 5
            for (let i = 0; i < signedInStates.length; ++i) {
                chat.phase = signedInStates[i]
                compare(newBtn.enabled, true, "＋ Cuộc mới must be enabled in state " + signedInStates[i])
            }

            // Clicking ＋ sends chat-new (broker resets when interrupted) and ignores duplicate clicks while pending.
            chat.phase = "interrupted"
            chat.used = 2
            scene.holdReplies = true
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "connecting", Model: "fixture", Used: 2, View: 2, Access: "open" }) }]
            mouseClick(newBtn)
            compare(chat.pending, true)
            mouseClick(newBtn)
            compare(scene.sentRequests, ["chat-new"], "Pending chat-new must not dispatch a second time")
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "connecting")
            compare(newBtn.enabled, true)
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
            waitUntilLaidOut()
            newBtn.forceActiveFocus()
            compare(Window.window.activeFocusItem, newBtn)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", settings, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            keyClick(Qt.Key_Tab)
            // Interrupted with no notice on the page: the strip's "Bắt đầu cuộc mới".
            tryCompare(Window.window.activeFocusItem, "objectName", "aiStripAction", 500)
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
            compare(statusItem.text, "1/5  ·  Đang tắt")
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
            // The question starts on "Hủy".
            tryVerify(() => findByName(chat, "aiSignOutConfirm", [], false) !== null, 1000)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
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
            waitUntilLaidOut()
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
            waitUntilLaidOut()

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
            waitUntilLaidOut()
            compare(newBtn.enabled, false, "＋ Cuộc mới must be disabled when offline")

            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const statusItem = findByName(menu, "aiStatusMenuItem", [], true)
            const retryItem = findByName(menu, "aiRetryMenuItem", [], true)
            verify(statusItem !== null && retryItem !== null, "Status and Thử lại menu items must exist when offline")
            verify(findByName(menu, "aiLogoutMenuItem", [], true) === null, "Đăng xuất must be absent when offline")
            compare(statusItem.text, "2/5  ·  Đang tắt", "Status item must show n/5 · state")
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
            compare(scene.sentRequests[0], "poll:edit:0:0", "Thử lại must call reconnect()")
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
            compare(scene.sentRequests[1], "chat-new", "＋ Cuộc mới must dispatch chat-new")
            compare(newBtn.enabled, true, "＋ Cuộc mới stays enabled while signed in")

            // Ready state: Đăng xuất dispatches logout.
            chat.phase = "ready"
            mouseClick(settings)
            tryCompare(menu, "opened", true, 1000)
            const logoutReady = findByName(menu, "aiLogoutMenuItem", [], true)
            verify(logoutReady !== null && logoutReady.enabled, "Đăng xuất must be enabled when ready")
            mouseClick(logoutReady)
            tryVerify(() => findByName(chat, "aiSignOutConfirm", [], false) !== null, 1000)
            const confirm = findByName(chat, "aiSignOutConfirm", [], false)
            tryCompare(confirm, "guarded", false, 2000)
            wait(40)
            // Queued only now: a poll during the question would take it.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "closed", Model: "", Used: 2 })
            }]
            scene.sentRequests = []
            mouseClick(confirm)
            tryCompare(chat, "pending", false, 2000)
            tryCompare(menu, "visible", false, 1000)
            compare(scene.sentRequests, ["logout"], "Đăng xuất must dispatch logout")
            compare(chat.phase, "closed")
            const logoutClosed = findByName(menu, "aiLogoutMenuItem", [], true)
            compare(logoutClosed.enabled, false, "Đăng xuất must be disabled when closed")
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
            waitUntilLaidOut()

            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const settings = findByName(chat, "aiHeaderSettings", [], false)
            const composer = findComposer(chat, [])
            verify(panel && list && settings && composer, "Expected AgentPanel, transcript, settings, composer")

            // 1. Transcript panel is borderless with zero ListView margins; 12 px gutter sits inside rows.
            verify(!(panel instanceof Rectangle) || panel.border.width === 0,
                "AgentPanel must be borderless (got border.width=" + (panel.border ? panel.border.width : -1) + ")")
            compare(list.topMargin, 0, "transcript topMargin must be 0")
            compare(list.bottomMargin, 0, "transcript bottomMargin must be 0")
            compare(list.anchors.margins, 0, "transcript must not have a 1 px inner frame margin")

            const drawn = Drawing.tokens[data.tag]

            // 2. Short question, wrapping long question, prose, error, code, diff, table.
            const shortQ = "Ngắn?"
            const longQ = "Máy ảo này chạy hệ điều hành gì và có bao nhiêu RAM? Giữ kết quả trên máy để kiểm tra."
            const replyText = "Mình sẽ yêu cầu Island kiểm tra thông tin máy. Bạn có thể xem kết quả ngay trong thẻ cục bộ."
            const codeSnippet = "const longLine = \"" + "x".repeat(90) + "\""
            const diffSnippet = "-old\n+new"
            const tableSnippet = "a | b\n1 | 2"

            // Batch A: short question + long question + Gemini prose reply (fits in view for pixel checks).
            panel.notice = ""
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
            waitUntilLaidOut()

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
            const contentW = panel.width - 12
            const rShort = rectIn(shortBubble, panel)
            const rLong = rectIn(longBubble, panel)

            // Top 0, right gutter 12, right-aligned, fit-to-content, max-width 85%.
            verify(Math.abs(rShort.y - 0) <= 0.5, "First user row top must be 0 px, got " + rShort.y)
            verify(Math.abs(contentW - rShort.r) <= 0.5, "Short user bubble must be right-aligned with 12 px right gutter, right=" + rShort.r + " expected=" + contentW)
            verify(Math.abs(contentW - rLong.r) <= 0.5, "Long user bubble must be right-aligned with 12 px right gutter, right=" + rLong.r + " expected=" + contentW)
            verify(Math.abs(rShort.w - (Math.ceil(shortNode.implicitWidth) + 24)) <= 1.0,
                "Short user bubble must fit its content + 24 px horiz padding, got w=" + rShort.w + " implicitTextW=" + shortNode.implicitWidth)
            verify(rShort.w < contentW * 0.5, "Short question bubble must not stretch unnecessarily")
            verify(rLong.w <= contentW * 0.85 + 0.5, "User bubble width must be <= 85% of content width (" + (contentW * 0.85) + "), got " + rLong.w)
            verify(longNode.lineCount > 1, "Long question must wrap within 85% width")

            // Bubble fill, no border, padding 8 x 12, radius 16.
            compare(colorHex(shortBubble.color), drawn.bubble, "User bubble fill must equal bubble token")
            compare(shortBubble.border.width, 0, "User bubble must have no border")
            compare(shortBubble.radius, 16, "User bubble base radius must be 16")
            compare(longBubble.border.width, 0, "Long user bubble must have no border")
            compare(shortNode.x, 12, "User text left padding must be 12")
            compare(shortNode.y, 8, "User text top padding must be 8")
            verify(Math.abs((shortBubble.width - (shortNode.x + shortNode.width)) - 12) <= 0.5, "User text right padding must be 12")
            verify(Math.abs((shortBubble.height - (shortNode.y + shortNode.height)) - 8) <= 1.0, "User text bottom padding must be 8")

            // Assistant label: AiGlyph "spark" (16 px, accent) + "Gemini" DemiBold 14/20 (text), left 0, 12 px below user bubble.
            const geminiLabels = findAll(list, n => n.objectName === "assistantLabel", [], [], false)
            compare(geminiLabels.length, 1, "Expected assistantLabel above prose reply")
            const gLabel = geminiLabels[0]
            const gIcon = findByName(gLabel, "aiGlyph", [], false)
            const gText = findByName(gLabel, "assistantLabelText", [], false)
            verify(gIcon && gText)
            compare(gIcon.name, "spark")
            compare(gIcon.width, 16)
            compare(colorHex(gIcon.color), drawn.accent)
            compare(gText.text, "Gemini")
            compare(gText.font.weight, Font.DemiBold)
            compare(gText.font.pixelSize, 14)
            compare(gText.lineHeightMode, Text.FixedHeight)
            compare(gText.lineHeight, 20)
            compare(colorHex(gText.color), drawn.text)
            const rLabel = rectIn(gLabel, panel)
            verify(Math.abs(rLabel.x - 0) <= 0.5, "Assistant label left edge must be 0, got " + rLabel.x)
            verify(Math.abs((rLabel.y - rLong.b) - 12) <= 0.5, "Gap below user bubble to assistantLabel must be 12 px, got " + (rLabel.y - rLong.b))

            // Zero drawn 6x6 rotated diamonds.
            compare(findAll(panel, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false).length, 0,
                "All drawn sparkle diamonds must be removed")

            // Prose and user text: font 14 px, FixedHeight 21, Text.Wrap, text token, left edge 0.
            compare(shortNode.font.pixelSize, 14, "User text font must be 14 px")
            compare(shortNode.lineHeightMode, Text.FixedHeight, "User text lineHeightMode must be FixedHeight")
            verify(Math.abs(shortNode.lineHeight - shortNode.font.pixelSize * 1.5) < 0.01, "User text lineHeight must be 21 (14 * 1.5), got " + shortNode.lineHeight)
            compare(shortNode.wrapMode, Text.Wrap, "User text wrapMode must be Text.Wrap (overflow-wrap: anywhere)")
            compare(colorHex(shortNode.color), drawn.text, "User text color must equal text token")
            compare(replyNode.font.pixelSize, 14, "Prose font must be 14 px")
            compare(replyNode.lineHeightMode, Text.FixedHeight, "Prose lineHeightMode must be FixedHeight")
            verify(Math.abs(replyNode.lineHeight - replyNode.font.pixelSize * 1.5) < 0.01, "Prose lineHeight must be 21 (14 * 1.5), got " + replyNode.lineHeight)
            compare(replyNode.wrapMode, Text.Wrap, "Prose wrapMode must be Text.Wrap (overflow-wrap: anywhere)")
            compare(colorHex(replyNode.color), drawn.text, "Prose color must equal text token")
            const rReply = rectIn(replyNode, panel)
            verify(Math.abs(rReply.x - 0) <= 0.5, "Prose left edge must be 0, got " + rReply.x)
            verify(Math.abs((panel.width - rReply.r) - 12) <= 0.5, "Prose right edge must leave 12 px right gutter")
            // Pixel colors for rendered ink checks.
            const bgCol = Qt.color(drawn.panel)
            const cardCol = Qt.color(drawn.bubble)
            // Two-line user question bubble height matches drawing (58 px = 8 + 42 + 8) and line pitch ~21 px.
            verify(Math.abs(longBubble.height - 58) <= 2,
                "Two-line user bubble height must match drawing (~58 px +/- 2), got " + longBubble.height)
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

            // Keyboard Tab from settings -> transcript gets focus-visible 2 px accent outline (left edge clears copyBtn at -theme.gap).
            settings.forceActiveFocus()
            compare(Window.window.activeFocusItem, settings)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", transcriptFocus, 500)
            compare(outline.visible, true, "Focus outline must appear after keyboard Tab focus")
            compare(outline.border.width, 2, "Focus outline must be 2 px wide")
            compare(colorHex(outline.border.color), drawn.accent, "Focus outline must use accent color")
            const ro = rectIn(outline, panel)
            const leftPad = panel.theme.gap
            verify(Math.abs(ro.x - (-leftPad)) <= 0.5 && Math.abs(ro.y - (-4)) <= 0.5
                && Math.abs(ro.w - (panel.width + leftPad + 4)) <= 0.5 && Math.abs(ro.h - (panel.height + 8)) <= 0.5,
                "Focus outline must sit at -theme.gap on the left and 2 px outside elsewhere")
            wait(20)
            sampleGrab(chat, function(cpx) {
                const outlinePx = cpx(ppInChat.x - leftPad + 1, ppInChat.y + panel.height * 0.5)
                const offsetGapPx = cpx(ppInChat.x - 1, ppInChat.y + panel.height * 0.5)
                verify(colorDist(outlinePx, Qt.color(drawn.accent)) < 0.08, "Rendered focus outline pixel must match accent, got " + colorHex(outlinePx))
                verify(colorDist(offsetGapPx, Qt.color(drawn.panel)) < 0.08, "Outline-offset gap must show panel, got " + colorHex(offsetGapPx))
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

            // 4. All other assistant delegate kinds use assistantLabel (spark + Gemini), 0 diamonds, drawing tokens, and keep copy/select.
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
            waitUntilLaidOut()
            let labels = findAll(list, n => n.objectName === "assistantLabel", [], [], false)
            compare(labels.length, 2, "Expected assistantLabel on assistant error and code rows")
            for (let i = 0; i < labels.length; ++i) {
                compare(findByName(labels[i], "assistantLabelText", [], false).font.weight, Font.DemiBold)
                compare(findByName(labels[i], "assistantLabelText", [], false).font.pixelSize, 14)
                compare(colorHex(findByName(labels[i], "aiGlyph", [], false).color), drawn.accent)
            }
            compare(findAll(panel, n => n instanceof Rectangle && n.rotation === 45 && n.width === 6 && n.height === 6, [], [], false).length, 0)
            const errNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === "Lỗi thử", [], [], false)[0]
            const ntcNode = findAll(list, n => n.objectName === "blockText" && String(n.text) === "Thông báo thử", [], [], false)[0]
            verify(errNode && ntcNode)
            compare(colorHex(errNode.color), drawn.error)
            compare(colorHex(errNode.parent.color), drawn.errTint)
            verify(errNode.parent.border.width === 0
                || (errNode.parent.border.width === 1 && String(errNode.parent.border.color) === "#000000"),
                "Error strip must draw no border")
            compare(colorHex(ntcNode.color), drawn.secondary)
            compare(ntcNode.lineHeightMode, Text.FixedHeight, "Notice lineHeightMode must be FixedHeight")
            verify(Math.abs(ntcNode.lineHeight - ntcNode.font.pixelSize * 1.5) < 0.01, "Notice lineHeight must be 1.5 * pixelSize, got " + ntcNode.lineHeight)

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
            CodeBlock.waitPlaced(spec, copyCode[0])
            mouseClick(copyCode[0], copyCode[0].width / 2, copyCode[0].height / 2)
            tryCompare(copyCode[0], "text", "Đã sao chép", 500)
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
            waitUntilLaidOut()
            labels = findAll(list, n => n.objectName === "assistantLabel", [], [], false)
            compare(labels.length, 3, "Expected assistantLabel on diff, table and streaming preview rows")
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
            waitUntilLaidOut()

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
                    nextTarget: () => findAll(list, n => n.objectName === "assistantLabel", [], [], false)[0]
                },
                {
                    name: "user->code",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go" }
                    ],
                    nextTarget: () => findAll(list, n => n.objectName === "assistantLabel", [], [], false)[0]
                },
                {
                    name: "user->error",
                    blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "error", Text: "E1", Language: "" }
                    ],
                    nextTarget: () => findAll(list, n => n.objectName === "assistantLabel", [], [], false)[0]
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
                panel.notice = ""
                panel.showNotice("")
                chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "", Blocks: cases[i].blocks }, true)
                waitForPolish(popupLayout)
                wait(30)
                waitUntilLaidOut()
                const ub = findAll(list, n => n.objectName === "blockText" && n.text === "Q1", [], [], false)[0].parent
                const nxt = cases[i].nextTarget()
                verify(ub && nxt, cases[i].name + ": missing items")
                const gap = rectIn(nxt, panel).y - rectIn(ub, panel).b
                verify(Math.abs(gap - 12) <= 0.5, cases[i].name + ": gap after user bubble must be 12 px, got " + gap)
            }

            // user->streaming preview footer
            panel.notice = ""
            panel.showNotice("")
            chat.acceptPage({
                State: "streaming", Model: "gemini", Used: 1, Next: "1:6", More: false, Delta: "stream",
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1", Language: "" }]
            }, true)
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            let ub = findAll(list, n => n.objectName === "blockText" && n.text === "Q1", [], [], false)[0].parent
            let prevLbl = findAll(list.footerItem, n => n.objectName === "assistantLabel", [], [], false)[0]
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
            waitUntilLaidOut()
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
            waitUntilLaidOut()
            const bub = findByName(list, "userBubble", [], false)
            const txt = findByName(bub, "blockText", [], false)
            const w300 = bub.width
            verify(txt.lineCount > 1, "Should wrap at width 300")
            host.width = 522
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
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
                waitUntilLaidOut()

                const compBox = findByName(chat, "aiComposer", [], false)
                const chip = findByName(compBox, "aiModelChip", [], false)
                const review = findByName(compBox, "aiReviewMode", [], false)
                verify(compBox && chip && review && review.contentItem && review.indicator)

                const chipBaseY = chip.mapToItem(compBox, 0, chip.baselineOffset).y
                const revBaseY = review.contentItem.mapToItem(compBox, 0, review.contentItem.baselineOffset).y
                const textMid = review.contentItem.mapToItem(compBox, 0, review.contentItem.height / 2).y
                const iconMid = review.indicator.mapToItem(compBox, 0, review.indicator.height / 2).y
                verify(Math.abs(revBaseY - chipBaseY) <= 0.5,
                    "w=" + widths[i] + ": Ask Review baseline (" + revBaseY.toFixed(2) + ") must match modelChip (" + chipBaseY.toFixed(2) + ")")
                verify(Math.abs(iconMid - textMid) <= 0.5,
                    "w=" + widths[i] + ": review icon (" + iconMid.toFixed(2) + ") must be centred on its text (" + textMid.toFixed(2) + ")")

                // Confirm rendered ink baseline alignment inside aiComposer.
                sampleGrab(compBox, function(pxAt) {
                    const rm = rectIn(findByName(chip, "aiModelName", [], false), compBox)
                    const rr = rectIn(review.contentItem, compBox)
                    const mClusters = inkClustersIn(pxAt, rm.x, rm.y, rm.w, rm.h, chip.background.color, 0.25)
                    const rClusters = inkClustersIn(pxAt, rr.x, rr.y, rr.w, rr.h, review.background.color, 0.25)
                    verify(mClusters.length >= 1 && rClusters.length >= 1, "Expected ink clusters for modelChip and Ask Review")
                    // 'H' and 'y' can merge into one cluster with the descender; use the first tall one without.
                    const hCluster = mClusters.find(c => c.w <= 10 && c.h >= 8)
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
            waitUntilLaidOut()

            const list = findByName(panel, "transcript", [], false)
            const gLabel = findAll(list, n => n.objectName === "assistantLabel", [], [], false)[0]
            verify(gLabel)
            const gIcon = findByName(gLabel, "aiGlyph", [], false)
            const gText = findByName(gLabel, "assistantLabelText", [], false)
            verify(gIcon && gText)
            compare(gIcon.name, "spark")
            compare(gIcon.width, 16)
            compare(gIcon.height, 16)
            compare(colorHex(gIcon.color), Drawing.tokens.dark.accent)
            compare(gText.text, "Gemini")
            verify(Math.abs((gIcon.y + gIcon.height / 2) - (gText.y + gText.height / 2)) <= 0.5,
                "spark icon must stay vertically centred beside Gemini text")
            verify(gText.x - (gIcon.x + gIcon.width) === 4, "4 px gap between spark icon and Gemini text")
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
            waitUntilLaidOut()

            const uNode = findAll(list, n => n.objectName === "blockText" && n.text === q, [], [], false)[0]
            const aNode = findAll(list, n => n.objectName === "blockText" && n.text === a, [], [], false)[0]
            verify(uNode && aNode)
            const uBubble = uNode.parent
            compare(uNode.lineCount, 2, "Mockup question must wrap onto 2 lines at panel width 522")
            compare(aNode.lineCount, 2, "Mockup reply must wrap onto 2 lines at panel width 522")

            const errs = []
            if (Math.abs(uBubble.height - 58) > 2)
                errs.push("userBubble.height=" + uBubble.height + " (expected 58 +/- 2)")
            sampleGrab(uBubble, function(bpx) {
                const bands = inkLineBandsIn(bpx, 8, 4, uBubble.width - 16, uBubble.height - 8, Qt.color(Drawing.tokens.dark.bubble), 0.25)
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
                const bands = inkLineBandsIn(cpx, ra.x, ra.y, ra.w, ra.h, Qt.color(Drawing.tokens.dark.panel), 0.25)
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
            waitUntilLaidOut()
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
            waitUntilLaidOut()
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
            waitUntilLaidOut()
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
                waitUntilLaidOut()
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
                waitUntilLaidOut()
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
            bar.historyEnabled = true
            const state = d.of + d.suffix
            if (d.of === "opened") {
                bar.title = Drawing.states[state].titleText.text
                bar.showsChat = true
            }
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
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
                waitUntilLaidOut()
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

        // ---- The composer and what stands around it, as drawn ----

        readonly property var menuStates: ({ "attach-menu": "plus", "review-menu": "review",
                                             "model-effort": "model", "mention-results": "mention" })

        function stageComposer(of, d) {
            const drawn = Drawing.states[of + d.suffix]
            loadDrawn(d)
            // The first poll is answered with nothing; later ones wait.
            wait(30)
            scene.holdReplies = true
            chat.canRecord = true
            chat.used = 2
            chat.phase = "ready"
            chat.modelList = [{ Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                              { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }]
            chat.effortList = ["Low", "Medium", "High", "Extra"].map(name => ({
                Value: name.toLowerCase(), Name: name, Current: name === "Medium" }))
            if (["focused", "streaming", "stopped", "recording"].indexOf(of) !== -1) {
                findAgentPanel(chat, []).acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "2:0", Delta: "",
                    Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi" },
                             { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Câu trả lời" }] }, true)
            }
            const composer = findComposer(chat, [])
            // A typed draft has the panel's ink; the placeholder does not.
            if (drawn.draft && drawn.draft.fg === drawn.panel.fg)
                composer.text = drawn.draft.text
            if (of === "focused" || of === "mention-results")
                composer.forceActiveFocus()
            if (of === "streaming")
                chat.phase = "streaming"
            if (of === "attachments" || of === "consent-first") {
                const items = [{ ID: "a", Kind: "pdf", Name: drawn.attachmentName0.text, Bytes: 482304 }]
                if (of === "attachments")
                    items.push({ ID: "b", Kind: "text", Name: drawn.attachmentName1.text, Bytes: 2048, Warn: "secret" })
                chat.syncItems(items)
            }
            if (of === "consent-first")
                chat.openShareNotice("consent", { Text: "", Items: ["a"] })
            if (of === "recording")
                chat.acceptPage({ State: "ready", CanRecord: true, Recording: { Seconds: 18, Level: 1 } })
            const open = menuStates[of] ? openDrawnMenu(menuStates[of]) : null
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            if (!open && ["focused", "consent-first"].indexOf(of) === -1)
                scene.forceActiveFocus()
            wait(20)
            return { composer: composer, menu: open ? open.popup : null }
        }

        // The model and effort are two texts so that the name can be cut first.
        function pickerDiffers(item, state, name) {
            const drawn = Drawing.states[state][name]
            const at = item.mapToItem(chat, 0, 0)
            const found = []
            const off = (got, expected) => Math.abs(got - expected) > 1.000001
            if (off(at.x, drawn.x) || off(at.y, drawn.y) || off(item.width, drawn.w) || off(item.height, drawn.h))
                found.push("box " + at.x + "," + at.y + " " + item.width + "x" + item.height)
            if (String(item.background.color) !== drawn.bg)
                found.push("background " + item.background.color)
            if (item.background.radius !== drawn.radius)
                found.push("radius " + item.background.radius)
            const words = ["aiModelName", "aiModelEffort"].map(n => findByName(item, n, [], false)).filter(t => t)
            const shown = words.map(t => t.text).join("")
            if (shown !== drawn.text)
                found.push("text " + JSON.stringify(shown))
            for (const t of words) {
                if (String(t.color) !== drawn.fg || t.font.pixelSize !== drawn.size || t.font.weight !== drawn.weight)
                    found.push("font " + t.color + " " + t.font.pixelSize + " " + t.font.weight)
                if (t.truncated)
                    found.push("cut off: " + t.text)
            }
            return found.length ? state + " " + name + ": " + found.join("; ") : ""
        }

        function test_composer_matches_drawing_data() {
            return drawnData(["empty", "focused", "streaming", "stopped", "error", "attachments", "model-effort",
                              "mention-results", "recording", "consent-first", "attach-menu", "review-menu"])
        }
        function test_composer_matches_drawing(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const staged = stageComposer(d.of, d)
            const byName = name => findByName(chat, name, [], false)
            const found = []
            const check = (item, name) => {
                const difference = drawing.differences(item, state, name)
                if (difference)
                    found.push(difference)
            }
            const inked = (item, name) => {
                const glyph = item ? findByName(item, "aiGlyph", [], false) : null
                // Decided against the drawing: a microphone that cannot be used does not look usable.
                const ink = name === "mic" && d.of === "streaming" ? Drawing.tokens[d.theme].disabled : drawn[name].fg
                if (!glyph || String(glyph.color) !== ink)
                    found.push(name + " glyph: expected " + ink + ", got " + (glyph ? glyph.color : "none"))
            }
            if (d.of === "consent-first") {
                compare(byName("aiComposer"), null, "the question takes the composer's place")
                const notice = byName("aiShareNotice")
                const part = name => notice ? findByName(notice, name, [], false) : null
                check(notice, "dialog")
                check(part("aiShareIcon"), "dialogIcon")
                check(part("aiShareTitle"), "dialogTitle")
                check(part("aiShareText"), "dialogText")
                check(part("aiShareCancel"), "dialogAction0")
                check(part("aiShareConfirm"), "dialogAction1")
            } else {
                check(byName("aiComposer"), "composer")
                check(staged.composer, "draft")
            }
            if (d.of === "attachments" || d.of === "consent-first") {
                check(byName("aiStrip"), "attachments")
                const cards = shownNamed(chat, "aiAttachmentCard", [], []).sort((a, b) => a.index - b.index)
                compare(cards.length, d.of === "attachments" ? 2 : 1)
                cards.forEach((card, i) => {
                    check(card, "attachment" + i)
                    check(findByName(card, "aiItemIcon", [], false), "attachmentIcon" + i)
                    check(findByName(card, "aiItemName", [], false), "attachmentName" + i)
                    check(findByName(card, "aiItemMeta", [], false), "attachmentMeta" + i)
                    check(findByName(card, "aiItemRemove", [], false), "attachmentRemove" + i)
                    inked(findByName(card, "aiItemRemove", [], false), "attachmentRemove" + i)
                })
            }
            if (d.of === "recording") {
                const recorder = byName("aiRecorder")
                check(recorder, "record")
                const words = byName("aiRecordState")
                check(words, "recordState")
                check(words ? findByName(words, "aiGlyph", [], false) : null, "recordIcon")
                check(byName("aiRecordTime"), "recordTime")
                check(byName("aiRecordMeter"), "meter")
                const bars = shownNamed(chat, "aiRecordBar", [], [])
                compare(bars.length, 10)
                bars.forEach((bar, i) => check(bar, "meterBar" + i))
                check(byName("aiRecordCancel"), "recordCancel")
                check(byName("aiRecordDone"), "recordDone")
            } else if (d.of !== "consent-first") {
                for (const [name, objectName] of [["add", "aiAttach"], ["mic", "aiMic"], ["send", "aiSend"]]) {
                    const button = byName(objectName)
                    check(button, name)
                    inked(button, name)
                }
                const chip = byName("aiModelChip"), review = byName("aiReviewMode")
                const picker = pickerDiffers(chip, state, "model")
                if (picker)
                    found.push(picker)
                check(review, "review")
                const locked = d.of === "streaming"
                check(findByName(chip, locked ? "aiModelLock" : "aiModelCaret", [], false), "modelIcon")
                check(findByName(review, locked ? "aiReviewLock" : "aiReviewCaret", [], false), "reviewIcon")
            }
            if (staged.menu)
                check(staged.menu, "menu")
            verify(found.length === 0, found.join("\n"))
        }

        function test_disabled_tools_match_drawing_data() { return drawnData(["ended", "resume-failed"]) }
        function test_disabled_tools_match_drawing(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn(d)
            wait(30)
            scene.holdReplies = true
            chat.canRecord = true
            chat.phase = "closed"
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            scene.forceActiveFocus()
            const state = d.of + d.suffix
            const found = []
            for (const [name, objectName] of [["add", "aiAttach"], ["mic", "aiMic"]]) {
                const drawn = Drawing.states[state][name]
                const button = findByName(chat, objectName, [], false)
                compare(button.enabled, false, name)
                const difference = drawing.differences(button, state, name)
                if (difference)
                    found.push(difference)
                const glyph = findByName(button, "aiGlyph", [], false)
                if (String(glyph.color) !== drawn.fg)
                    found.push(name + " glyph: expected " + drawn.fg + ", got " + glyph.color)
                if (button.background.radius !== drawn.radius)
                    found.push(name + " radius: expected " + drawn.radius + ", got " + button.background.radius)
            }
            verify(found.length === 0, found.join("\n"))
        }

        // ---- the offline page offers to try again ----

        readonly property var lost: ({ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } })

        function goOffline(w, h) {
            host.width = w
            loadChat(h, false)
            loader.Layout.preferredHeight = h
            chat.availableHeight = h
            scene.queuedReplies = [lost]
            chat.transportEnabled = true
            tryCompare(chat, "phase", "offline", 2000)
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            Window.window.requestActivate()
            tryVerify(() => Window.window.active, 500)
            return findAgentPanel(chat, [])
        }

        // Whole inside the panel, and below what stands above it.
        function seenWhole(item, panel) {
            const r = item.mapToItem(panel, 0, 0, item.width, item.height)
            const list = findByName(panel, "transcript", [], false)
            const notice = list.headerItem && list.headerItem.visible ? list.headerItem.height : 0
            return r.x >= -0.5 && r.x + r.width <= panel.width + 0.5
                && r.y >= notice - 0.5 && r.y + r.height <= panel.height + 0.5
        }

        function test_the_offline_page_offers_to_try_again_data() {
            const rows = []
            for (const [w, h] of [[366, 350], [600, 472]])
                for (const by of ["pointer", "Return", "Enter", "Space"])
                    rows.push({ tag: by + "-" + w + "x" + h, w: w, h: h, by: by })
            return rows
        }
        function test_the_offline_page_offers_to_try_again(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const panel = goOffline(d.w, d.h)
            const button = findByName(panel, "aiEmptyAction", [], false)
            verify(button !== null, "missing aiEmptyAction")
            const words = findByName(panel, "aiEmptyText", [], false)
            verify(words !== null && words.text.indexOf("Thử lại") !== -1)
            compare(button.text, "Thử lại")
            compare(button.Accessible.name, "Thử lại")
            compare(button.enabled, true)
            compare(button.height, chat.theme.control)
            verify(Qt.colorEqual(button.contentItem.color, chat.theme.accent))
            verify(seenWhole(words, panel) && seenWhole(button, panel), "cut off")
            const under = words.mapToItem(panel, 0, words.height).y
            fuzzyCompare(button.mapToItem(panel, 0, 0).y, under + chat.theme.gap, 1)
            fuzzyCompare(button.mapToItem(panel, button.width / 2, 0).x,
                         words.mapToItem(panel, words.width / 2, 0).x, 1)

            // What the menu entry does: one call, and the next one waits for its end.
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [lost]
            const press = () => {
                if (d.by === "pointer") {
                    mouseClick(button)
                } else {
                    button.forceActiveFocus(Qt.TabFocusReason)
                    keyClick(Qt["Key_" + d.by])
                }
            }
            press()
            compare(scene.sentRequests, ["poll:edit:0:0"])
            compare(chat.pending, true)
            compare(button.enabled, false, "off while a try is running")
            verify(Qt.colorEqual(button.contentItem.color, chat.theme.disabled))
            mouseClick(button)
            keyClick(Qt.Key_Return)
            compare(scene.sentRequests, ["poll:edit:0:0"])
            scene.holdReplies = false
            scene.flushHeldReplies()
            tryCompare(chat, "pending", false, 2000)
            compare(button.enabled, true)

            // A broker that answers takes the button away.
            scene.queuedReplies = [{ isError: false,
                value: JSON.stringify({ State: "ready", Model: "fixture", Used: 2, Next: "0:0", More: false, Blocks: [], Delta: "" }) }]
            waitForPolish(popupLayout)
            press()
            tryCompare(chat, "phase", "ready", 2000)
            compare(findByName(panel, "aiEmptyAction", [], false), null)
        }

        function test_the_offline_button_is_reached_by_tab() {
            const panel = goOffline(366, 350)
            const button = findByName(panel, "aiEmptyAction", [], false)
            verify(button !== null, "missing aiEmptyAction")
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            const page = findByName(panel, "transcriptFocus", [], false)
            gear.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab)
            tryCompare(button, "activeFocus", true, 500)
            verify(button.background.border.width > 0)
            keyClick(Qt.Key_Tab)
            tryCompare(page, "activeFocus", true, 500)
            keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
            tryCompare(button, "activeFocus", true, 500)
            keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
            tryCompare(gear, "activeFocus", true, 500)
        }

        // The try takes the button off, and the focus with it: it goes back, or on.
        function test_the_focus_comes_back_after_a_try_data() {
            const rows = []
            for (const by of ["key", "pointer"])
                for (const end of ["failed", "answered"])
                    rows.push({ tag: end + "-by-" + by, byKey: by === "key", end: end, moved: false })
            rows.push({ tag: "failed-after-moving-away", byKey: true, end: "failed", moved: true })
            rows.push({ tag: "answered-after-moving-away", byKey: true, end: "answered", moved: true })
            return rows
        }
        function test_the_focus_comes_back_after_a_try(d) {
            const panel = goOffline(366, 350)
            const button = findByName(panel, "aiEmptyAction", [], false)
            const composer = findComposer(chat, [])
            const gear = findByName(chat, "aiHeaderSettings", [], false)
            const answered = { isError: false,
                value: JSON.stringify({ State: "ready", Model: "fixture", Used: 2, Next: "0:0", More: false, Blocks: [], Delta: "" }) }
            const press = () => {
                scene.holdReplies = true
                scene.queuedReplies = [d.end === "failed" ? lost : answered]
                if (d.byKey) {
                    button.forceActiveFocus(Qt.TabFocusReason)
                    keyClick(Qt.Key_Return)
                } else {
                    mouseClick(button)
                }
                compare(button.enabled, false)
            }
            const settle = () => {
                scene.holdReplies = false
                scene.flushHeldReplies()
                tryCompare(chat, "pending", false, 2000)
                waitForPolish(popupLayout)
                wait(60)
            }
            press()
            if (d.moved)
                gear.forceActiveFocus(Qt.TabFocusReason)
            settle()
            if (d.moved) {
                compare(gear.activeFocus, true, "the focus was taken from where the user went")
                return
            }
            if (d.end === "answered") {
                tryCompare(composer, "activeFocus", true, 500)
                keyClick(Qt.Key_A)
                compare(composer.text, "a")
                return
            }
            tryCompare(button, "activeFocus", true, 500)
            compare(button.visualFocus, d.byKey)
            compare(button.background.border.width, d.byKey ? chat.theme.focus : 0)
            // And the same once more.
            press()
            settle()
            tryCompare(button, "activeFocus", true, 500)
            compare(button.visualFocus, d.byKey)
        }

        // A try that the menu began, or the broker's return, moves no focus here.
        function test_only_a_press_on_the_button_brings_the_focus_back() {
            const panel = goOffline(366, 350)
            const button = findByName(panel, "aiEmptyAction", [], false)
            const composer = findComposer(chat, [])
            button.forceActiveFocus(Qt.TabFocusReason)
            scene.queuedReplies = [lost]
            chat.reconnect()
            tryCompare(chat, "pending", false, 2000)
            wait(60)
            compare(button.visualFocus, false)
            compare(composer.activeFocus, false)

            // Pressed without the focus, as a screen reader does it: none is given.
            Window.window.activeFocusItem.focus = false
            scene.queuedReplies = [{ isError: false,
                value: JSON.stringify({ State: "ready", Model: "fixture", Used: 2, Next: "0:0", More: false, Blocks: [], Delta: "" }) }]
            button.clicked()
            tryCompare(chat, "phase", "ready", 2000)
            wait(60)
            compare(composer.activeFocus, false)
        }

        function test_only_the_offline_page_has_the_button_data() {
            return ["", "connecting", "choose", "ready", "streaming", "login", "interrupted", "limit", "failed", "closed"]
                .map(phase => ({ tag: phase || "none", phase: phase }))
        }
        function test_only_the_offline_page_has_the_button(d) {
            const panel = goOffline(366, 350)
            verify(findByName(panel, "aiEmptyAction", [], false) !== null, "missing aiEmptyAction")
            chat.phase = d.phase
            waitForPolish(popupLayout)
            compare(findByName(panel, "aiEmptyAction", [], false), null)
        }

        // Every height from the full one down: the words make way, never the button.
        function test_in_a_low_window_the_text_goes_before_the_button_data() {
            return [{ tag: "366", w: 366 }, { tag: "260", w: 260 }]
        }
        function test_in_a_low_window_the_text_goes_before_the_button(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const panel = goOffline(d.w, 350)
            const button = findByName(panel, "aiEmptyAction", [], false)
            verify(button !== null, "missing aiEmptyAction")
            let alone = 0
            for (let h = 350; h >= 150; h -= 2) {
                loader.Layout.preferredHeight = h
                chat.availableHeight = h
                waitForPolish(popupLayout)
                waitUntilLaidOut()
                if (panel.height < button.height)
                    break
                verify(seenWhole(button, panel), "the button is cut at " + h + " (panel " + panel.height + ")")
                const words = findByName(panel, "aiEmptyText", [], false)
                if (words)
                    verify(seenWhole(words, panel), "the text is cut at " + h + " (panel " + panel.height + ")")
                else
                    ++alone
            }
            verify(alone > 0, "the text never made way")
        }

        // A note ends the empty page: the top notice that had made way comes back,
        // and that must not cost the list its end.
        function test_a_note_in_a_low_window_keeps_the_end_followed_data() {
            return [{ tag: "offline page", phase: "offline" }, { tag: "ready page", phase: "ready" }]
        }
        function test_a_note_in_a_low_window_keeps_the_end_followed(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            host.width = 366
            let gaveWay = 0
            for (let h = 150; h <= 300; h += 4) {
                loadChat(h, false)
                loader.Layout.preferredHeight = h
                chat.availableHeight = h
                chat.phase = d.phase
                waitForPolish(popupLayout)
                waitUntilLaidOut()
                const panel = findAgentPanel(chat, [])
                const list = findByName(panel, "transcript", [], false)
                if (!panel.showTopNotice)
                    ++gaveWay
                chat.note = "Lỗi kết nối."
                waitForPolish(popupLayout)
                wait(50)
                compare(panel.followTail, true, "the end is no longer followed at " + h)
                compare(panel.hasNewMessages, false, "Tin mới at " + h)
                tryVerify(() => list.atYEnd, 500, "the list is not at its end at " + h)
            }
            verify(gaveWay > 0, "the top notice never made way")
        }

        function test_short_panel_data() {
            const rows = []
            for (const [w, h] of [[366, 200], [260, 200], [366, 350]])
                for (const of of ["card", "card-notice", "rejected", "consent", "secret"])
                    rows.push({ tag: of + "-" + w + "x" + h, of: of, w: w, h: h })
            return rows
        }
        function test_short_panel(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: d.w, h: d.h, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.canRecord = true
            chat.phase = "ready"
            const items = [{ ID: "a", Kind: "pdf", Name: "Kế hoạch triển khai quý IV.pdf", Bytes: 482304 }]
            if (d.of === "consent")
                items.push({ ID: "b", Kind: "text", Name: "Cấu hình.txt", Bytes: 2048 })
            if (d.of === "secret")
                items.splice(0, 1, ...["a", "b", "c"].map(id => ({ ID: id, Kind: "text", Bytes: 2048, Warn: "secret",
                    Name: "cấu hình máy chủ sản xuất và khoá bí mật " + id + ".env" })))
            chat.syncItems(items)
            findComposer(chat, []).text = "Xem giúp mình tệp này."
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            if (d.of === "card-notice")
                chat.showDockNotice(["Không hỗ trợ video.mp4."])
            if (d.of === "rejected")
                chat.showDockNotice(chat.formatRejectedLines([
                    { Name: "phần mềm cài đặt rất dài tên.exe", Reason: "type" },
                    { Name: "video buổi họp.mp4", Reason: "type" },
                    { Name: "ảnh chụp toàn cảnh.png", Reason: "image-size" },
                    { Name: "dữ liệu.bin", Reason: "type" }]))
            if (d.of === "consent")
                chat.openShareNotice("consent", { Text: "", Items: ["a", "b"] })
            if (d.of === "secret")
                chat.openShareNotice("secret", { Text: "", Items: ["a", "b", "c"] })
            waitForPolish(popupLayout)
            wait(80)
            waitUntilLaidOut()

            const bottom = d.h - 12
            const on = (item, ref) => item.mapToItem(ref, 0, 0, item.width, item.height)
            const inPanel = (item, what) => {
                const r = on(item, chat)
                verify(r.y >= 0 && r.y + r.height <= bottom + 0.5,
                    what + " spans " + r.y + " to " + (r.y + r.height) + ", the content ends at " + bottom)
            }
            const strip = findByName(chat, "aiStrip", [], true)
            if (d.of === "consent" || d.of === "secret") {
                const dialog = findByName(chat, "aiShareNotice", [], false)
                inPanel(dialog, "dialog")
                for (const name of ["aiShareCancel", "aiShareConfirm"]) {
                    const button = findByName(dialog, name, [], false)
                    inPanel(button, name)
                    const r = on(button, dialog)
                    verify(r.y + r.height <= dialog.height + 0.5, name + " inside the dialog")
                    compare(button.height, 28, name)
                }
                compare(strip.visible, d.h === 350, "the cards give way first")
                if (strip.visible) {
                    compare(strip.height, 56, "one row beside the question")
                    verify(on(strip, chat).y + strip.height <= on(dialog, chat).y - 8 + 0.5)
                }
                const body = findByName(dialog, "aiShareBody", [], false)
                if (d.h === 200 || d.of === "secret") {
                    verify(body.contentHeight > body.height + 1, "the words scroll")
                    findByName(dialog, "aiShareConfirm", [], false).forceActiveFocus(Qt.TabFocusReason)
                    for (let i = 0; i < 40; ++i)
                        keyClick(Qt.Key_Down)
                    fuzzyCompare(body.contentY + body.height, body.contentHeight, 0.5, "the keys reach the last word")
                    for (let i = 0; i < 40; ++i)
                        keyClick(Qt.Key_Up)
                    compare(body.contentY, 0)
                } else {
                    verify(body.contentHeight <= body.height + 0.5, "nothing to scroll")
                }
                return
            }

            const box = findByName(chat, "aiComposer", [], false)
            inPanel(box, "composer")
            const scroll = findAll(box, n => n instanceof T.ScrollView, [], [], false)[0]
            verify(scroll.height >= 24, "one line of text, got " + scroll.height)
            const send = findByName(chat, "aiSend", [], false)
            inPanel(send, "send")
            compare(send.height, 28)
            compare(strip.visible, d.h === 350, "the cards give way first")
            if (strip.visible)
                verify(on(strip, chat).y + strip.height <= on(box, chat).y - 8 + 0.5)
            if (d.of === "card")
                return
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null && notice.height >= 28, "the notice is shown")
            inPanel(notice, "notice")
            verify(on(notice, chat).y + notice.height <= on(box, chat).y - 8 + 0.5, "above the composer")
            const body = findByName(notice, "aiDockNoticeBody", [], false)
            verify(body !== null, "the notice has a body that scrolls")
            verify(body.clip && on(body, notice).y + body.height <= notice.height + 0.5)
            if (d.of === "rejected" && d.h === 200)
                verify(body.contentHeight > body.height + 1, "this notice does not fit")
            if (body.contentHeight > body.height + 1) {
                verify(body.interactive, "a cut notice scrolls")
                compare(findByName(notice, "aiScrollThumb", [], false).visible, true)
                compare(body.activeFocusOnTab, true, "the keys can reach a cut notice")
                body.forceActiveFocus(Qt.TabFocusReason)
                for (let i = 0; i < 40; ++i)
                    keyClick(Qt.Key_Down)
                fuzzyCompare(body.contentY + body.height, body.contentHeight, 0.5, "down to the last line")
                for (let i = 0; i < 40; ++i)
                    keyClick(Qt.Key_Up)
                compare(body.contentY, 0)
            }
        }

        function test_files_and_refusals_in_one_reply_data() {
            return [{ tag: "366x350", w: 366, h: 350 }, { tag: "260x350", w: 260, h: 350 },
                    { tag: "600x480", w: 600, h: 480 }]
        }
        function test_files_and_refusals_in_one_reply(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: d.w, h: d.h, theme: "light" })
            wait(30)
            const rejected = [{ Name: "phần mềm cài đặt rất dài tên.exe", Reason: "type" },
                              { Name: "video buổi họp.mp4", Reason: "type" },
                              { Name: "ảnh chụp toàn cảnh.png", Reason: "image-size" },
                              { Name: "dữ liệu.bin", Reason: "type" }]
            const page = { State: "ready", Model: "gemini-4-hydrogen", Used: 0, Next: "0:0", More: false, Delta: "",
                Items: [{ ID: "a", Kind: "text", Name: "một.txt", Bytes: 2048 },
                        { ID: "b", Kind: "text", Name: "hai.txt", Bytes: 2048 }] }
            chat.sessionBus = { asyncCall: function (msg, resolve, reject) {
                const value = String(msg.arguments[0]) === "paste" ? Object.assign({ Rejected: rejected }, page) : page
                Qt.callLater(resolve, replyObj.createObject(scene, { value: JSON.stringify(value) }))
            } }
            chat.phase = "ready"
            compare(chat.stagedCount, 0)
            chat.enqueue("paste")
            tryVerify(() => chat.dockNoticeLines.length > 0, 2000)
            tryCompare(chat, "pending", false, 2000)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()

            compare(chat.stagedCount, 2)
            const on = item => item.mapToItem(chat, 0, 0, item.width, item.height)
            const strip = findByName(chat, "aiStrip", [], true)
            compare(strip.visible, true, "files that would be sent are on screen")
            verify(strip.height >= 56)
            const notice = findByName(chat, "aiDockNotice", [], false)
            const box = findByName(chat, "aiComposer", [], false)
            verify(on(strip).y >= 0 && on(strip).y + strip.height <= on(notice).y - 8 + 0.5)
            verify(on(notice).y + notice.height <= on(box).y - 8 + 0.5)
            verify(on(box).y + box.height <= d.h - 12 + 0.5)
            const send = findByName(chat, "aiSend", [], false)
            compare(send.enabled, true)
            verify(on(send).y + send.height <= d.h - 12 + 0.5)
            compare(chat.dockNoticeLines, chat.formatRejectedLines(rejected), "measured with the cards in place")
        }

        function test_overflowing_cards_keep_their_words_data() {
            return [366, 456, 472, 600].map(w => ({ tag: String(w), w: w }))
        }
        function test_overflowing_cards_keep_their_words(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: d.w, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            const items = textFiles(5)
            items[0].Warn = "silent"
            items[0].Kind = "audio"
            chat.syncItems(items)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const strip = findByName(chat, "aiStrip", [], false)
            compare(strip.hasOverflow, true)
            const metas = shownNamed(chat, "aiItemMeta", [], [])
            verify(metas.length > 0)
            const warned = metas.find(m => m.text === "Không nghe thấy tiếng")
            compare(warned.truncated, false, "the warning is whole")
            const thumb = thumbOf(strip)
            const cards = shownNamed(chat, "aiAttachmentCard", [], [])
            const first = cards.filter(c => c.mapToItem(strip, 0, 0).y === 0)
            compare(first.length, strip.columns, "the view lays out the columns that the strip counts")
            for (const card of cards)
                verify(card.mapToItem(strip, card.width, 0).x <= thumb.x + 0.5, "card " + card.index)
        }

        function test_the_ring_of_a_cut_notice_covers_nothing() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 200, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.showDockNotice(["Không hỗ trợ một tệp có tên rất dài.exe.", "Không hỗ trợ video.mp4.", "và 2 tệp khác"])
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const notice = findByName(chat, "aiDockNotice", [], false)
            const body = findByName(notice, "aiDockNoticeBody", [], false)
            body.forceActiveFocus(Qt.TabFocusReason)
            compare(body.activeFocus, true)
            const thumb = findByName(notice, "aiScrollThumb", [], false)
            const icon = findByName(notice, "aiGlyph", [], false)
            const rings = findAll(notice, n => n instanceof Rectangle && n.border.width === 2, [notice], [], false)
                .filter((r, i, all) => r.border.width === 2 && all.indexOf(r) === i)
            compare(rings.length, 1, "one ring")
            const ring = rings[0].mapToItem(notice, 0, 0, rings[0].width, rings[0].height)
            for (const [what, item] of [["icon", icon], ["thumb", thumb]]) {
                const r = item.mapToItem(notice, 0, 0, item.width, item.height)
                verify(r.x >= ring.x + 2 && r.x + r.width <= ring.x + ring.width - 2,
                    what + " spans " + r.x + " to " + (r.x + r.width) + ", the ring " + ring.x + " to " + (ring.x + ring.width))
            }
        }

        function test_cards_come_back_to_the_top_data() {
            return [{ tag: "cards removed", count: 5, left: 2, width: 366 },
                    { tag: "panel widened", count: 4, left: 4, width: 600 }]
        }
        function test_cards_come_back_to_the_top(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.syncItems(textFiles(d.count))
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const strip = findByName(chat, "aiStrip", [], false)
            const list = findByName(strip, "aiStripList", [], false)
            list.positionViewAtEnd()
            wait(20)
            verify(list.contentY > list.originY, "scrolled down")
            if (d.left < d.count)
                chat.syncItems(textFiles(d.left))
            host.width = d.width
            tryCompare(chat, "width", d.width)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            compare(strip.hasOverflow, false)
            const first = shownNamed(chat, "aiAttachmentCard", [], []).find(c => c.index === 0)
            fuzzyCompare(first.mapToItem(strip, 0, 0).y, 0, 0.5, "the first row is whole")
        }

        function textFiles(count) {
            const items = []
            for (let i = 0; i < count; ++i)
                items.push({ ID: "f" + i, Kind: "text", Name: "tệp " + i + ".txt", Bytes: 2048 })
            return items
        }

        function thumbOf(strip) {
            return findAll(strip, n => n instanceof Rectangle && n.width === 4, [], [], false)[0]
        }

        function test_scroll_thumb_follows_the_view() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.syncItems(textFiles(5))
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const strip = findByName(chat, "aiStrip", [], false)
            const list = findByName(strip, "aiStripList", [], false)
            const thumb = thumbOf(strip)
            compare(thumb.y, 0, "at the top")
            list.positionViewAtEnd()
            wait(20)
            fuzzyCompare(thumb.y + thumb.height, strip.height, 1, "at the end")
            // Taking away a card above the view moves where the list starts.
            chat.syncItems(textFiles(5).slice(1))
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            list.positionViewAtBeginning()
            wait(20)
            compare(thumb.y, 0, "back at the top")
            list.positionViewAtEnd()
            wait(20)
            fuzzyCompare(thumb.y + thumb.height, strip.height, 1, "at the end again")
        }

        function test_scroll_thumb_stays_off_the_cards_data() {
            return [366, 456, 600].map(w => ({ tag: String(w), w: w }))
        }
        function test_scroll_thumb_stays_off_the_cards(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: d.w, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.syncItems(textFiles(5))
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const strip = findByName(chat, "aiStrip", [], false)
            compare(strip.hasOverflow, true)
            const thumb = thumbOf(strip)
            verify(thumb.x + thumb.width <= strip.width + 0.5)
            for (const card of shownNamed(chat, "aiAttachmentCard", [], [])) {
                const r = card.mapToItem(strip, 0, 0, card.width, card.height)
                verify(r.x + r.width <= thumb.x + 0.5, "card " + card.index + " ends at " + (r.x + r.width)
                    + ", the thumb starts at " + thumb.x)
            }
        }

        function test_toolbar_never_overflows_data() {
            return [260, 320, 366, 440, 519, 520, 600].map(w => ({ tag: String(w), w: w }))
        }
        function test_toolbar_never_overflows(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: d.w, h: 350, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.canRecord = true
            chat.phase = "ready"
            chat.modelList = [{ Value: "gemini-4-nitrogen", Name: "Gemini 4 Nitrogen Pro Experimental 12-2026",
                                Current: true }]
            chat.effortList = [{ Value: "medium", Name: "Medium", Current: true }]
            findComposer(chat, []).text = "Xin chào"
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            const wide = d.w >= 520
            const inset = wide ? 12 : 8, step = wide ? 8 : 4, control = wide ? 32 : 28
            const composer = findByName(chat, "aiComposer", [], false)
            const box = composer.mapToItem(chat, 0, 0, composer.width, composer.height)
            const tools = ["aiAttach", "aiModelChip", "aiReviewMode", "aiMic", "aiSend"]
                .map(name => findByName(chat, name, [], false))
            const rects = tools.map(tool => tool.mapToItem(chat, 0, 0, tool.width, tool.height))
            const names = tools.map(tool => tool.objectName)
            fuzzyCompare(rects[0].x, box.x + inset, 0.5, "the row starts at the inset")
            fuzzyCompare(rects[4].x + rects[4].width, box.x + box.width - inset, 0.5, "the row ends at the inset")
            rects.forEach((rect, i) => {
                fuzzyCompare(rect.height, control, 0.5, names[i] + " height")
                fuzzyCompare(rect.y, rects[0].y, 0.5, names[i] + " is on the row")
                verify(rect.y + rect.height <= box.y + box.height - 8 + 0.5, names[i] + " inside the composer")
                if (i > 0)
                    verify(rect.x >= rects[i - 1].x + rects[i - 1].width + step - 0.5,
                           names[i] + " at " + rect.x + " over " + names[i - 1] + " ending "
                           + (rects[i - 1].x + rects[i - 1].width))
            })
            for (const i of [0, 3, 4])
                fuzzyCompare(rects[i].width, control, 0.5, names[i] + " width")
            verify(rects[1].width <= (wide ? 196 : 140) + 0.5, "model " + rects[1].width)
            fuzzyCompare(rects[2].width, wide ? 108 : 86, 0.5, "review width")
            verify(!tools[2].contentItem.truncated, "Ask Review is whole")
            const chip = tools[1]
            const parts = ["aiModelName", "aiModelEffort", "aiModelCaret"]
                .map(name => findByName(chip, name, [], false)).filter(part => part)
            verify(parts.length >= 2, "name and caret are shown")
            for (const part of parts) {
                const inside = part.mapToItem(chip, 0, 0, part.width, part.height)
                verify(inside.x >= -0.5 && inside.x + inside.width <= chip.width + 0.5,
                       part.objectName + " from " + inside.x + " to " + (inside.x + inside.width) + " of " + chip.width)
            }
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
            // The drawing's lit row is the one under the pointer.
            const hovered = of === "gear" ? "aiLogoutMenuItem" : of === "plus" ? "aiAttachFilesItem" : ""
            if (hovered) {
                const row = inMenu(hovered)
                mouseMove(row, row.width / 2 - 4, row.height / 2)
                mouseMove(row, row.width / 2, row.height / 2)
                tryCompare(row, "highlighted", true, 500)
            }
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

        // ---- The conversation area, as drawn ----

        function test_conversation_matches_drawing_data() {
            return drawnData(["empty", "conversation", "streaming", "stopped", "error"])
        }
        function test_conversation_matches_drawing(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const tokens = Drawing.tokens[d.theme]
            loadDrawn(d)
            wait(30)
            scene.holdReplies = true
            chat.used = 2
            chat.phase = "ready"
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list, "Expected AgentPanel and transcript")
            const found = []
            const check = (item, name) => {
                const difference = drawing.differences(item, state, name)
                if (difference)
                    found.push(difference)
            }
            const byName = (root, name) => findByName(root, name, [], false)
            const checkTopNotice = () => {
                check(byName(list.headerItem, "aiTopNotice"), "notice")
                check(byName(list.headerItem, "aiTopNoticeIcon"), "noticeIcon")
                check(byName(list.headerItem, "aiTopNoticeText"), "noticeText")
            }

            if (d.of === "empty") {
                waitForPolish(popupLayout)
                wait(40)
                waitUntilLaidOut()
                checkTopNotice()
                check(byName(panel, "aiEmptyTitle"), "centerTitle")
                check(byName(panel, "aiEmptyText"), "centerText")
            } else if (d.of === "conversation") {
                const now = new Date()
                const ended1431 = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 14, 31, 0, 0).getTime()
                const ended1432 = new Date(now.getFullYear(), now.getMonth(), now.getDate(), 14, 32, 0, 0).getTime()
                const blocks = [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question0.text, Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.reply0.text, Language: "",
                      Message: 2, Ended: ended1431, Millis: 3000, Status: "done", Rating: "" },
                    { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question1.text, Language: "" }
                ]
                if (d.w >= 520)
                    blocks.push({ ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.lead.text, Language: "" })
                blocks.push(
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "Dùng <b>set</b> để bỏ các tên trùng nhau.", Language: "" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "Dùng <b>sorted</b> để xếp tên theo thứ tự.", Language: "" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "code", Text: drawn.codeText.text, Language: drawn.codeLang.text,
                      Message: d.w >= 520 ? 0 : 4, Ended: d.w >= 520 ? 0 : ended1432, Millis: d.w >= 520 ? 0 : 8000,
                      Status: d.w >= 520 ? "" : "done", Rating: "" }
                )
                if (d.w >= 520)
                    blocks.push({ ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.tail.text, Language: "",
                                  Message: 4, Ended: ended1432, Millis: 8000, Status: "done", Rating: "" })
                chat.acceptPage({ State: "ready", Model: "gemini-4-hydrogen-medium", Used: 2, Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
                waitForPolish(popupLayout)
                wait(60)
                waitUntilLaidOut()
                list.positionViewAtEnd()
                waitForPolish(popupLayout)
                wait(20)
                waitUntilLaidOut()
                // Never shift drawnPanel to fit the drawing; on 366 the sample crops 8 px below question1 (ruling GG).
                drawnPanel.y = 0
                const bubbles = shownNamed(list, "userBubble", [], []).sort((a, b) => a.mapToItem(panel, 0, 0).y - b.mapToItem(panel, 0, 0).y)
                verify(bubbles.length >= 1, "Expected visible userBubble for question1")
                const q1 = bubbles[bubbles.length - 1]
                if (d.w < 520) {
                    const r = q1.mapToItem(drawnPanel, 0, 0, q1.width, q1.height)
                    verify(Math.abs(r.y - (drawn.question1.y + 8)) <= 1,
                           state + " question1 y expected " + (drawn.question1.y + 8) + " (ruling GG), got " + r.y)
                    verify(Math.abs(r.x - drawn.question1.x) <= 3 && Math.abs(r.width - drawn.question1.w) <= 3
                           && Math.abs(r.height - drawn.question1.h) <= 1,
                           state + " question1 box mismatch: " + r.x + "," + r.y + " " + r.width + "x" + r.height)
                } else {
                    check(q1, "question1")
                }

                drawnPanel.y = 0
                const gRows = shownNamed(list, "assistantLabel", [], []).sort((a, b) => a.mapToItem(panel, 0, 0).y - b.mapToItem(panel, 0, 0).y)
                verify(gRows.length >= 1, "Expected visible assistantLabel for gemini1")
                const g1 = gRows[gRows.length - 1]
                check(g1, "gemini1")
                check(byName(g1, "aiGlyph"), "geminiIcon1")
                const listTexts = findAll(list, n => n.objectName === "blockText" && (String(n.text).indexOf("set") !== -1 || String(n.text).indexOf("sorted") !== -1) && !(n instanceof TextEdit), [], [], false)
                compare(listTexts.length, 2, "Expected 2 list item texts")
                check(listTexts[0], "listItem0")
                check(listTexts[1], "listItem1")
                if (d.w >= 520) {
                    check(findAll(list, n => n.objectName === "blockText" && String(n.text) === drawn.lead.text, [], [], false)[0], "lead")
                    check(findAll(list, n => n.objectName === "blockText" && String(n.text) === drawn.tail.text, [], [], false)[0], "tail")
                }
                CodeBlock.waitPlaced(spec, byName(list, "codeBlock"))
                check(byName(list, "codeBlock"), "code")
                check(byName(list, "codeBar"), "codeBar")
                check(byName(list, "codeLang"), "codeLang")
                check(byName(list, "copyCode"), "codeCopy")
                check(byName(list, "codeText"), "codeText")

                drawnPanel.y = 0
                const thumb = byName(panel, "aiScrollThumb")
                verify(thumb !== null, "Expected visible aiScrollThumb")
                const tRect = thumb.mapToItem(chat, 0, 0, thumb.width, thumb.height)
                if (Math.abs(tRect.x - drawn.thumb.x) > 1)
                    found.push(state + " thumb x expected " + drawn.thumb.x + ", got " + tRect.x)
                if (Math.abs(tRect.width - drawn.thumb.w) > 1)
                    found.push(state + " thumb width expected " + drawn.thumb.w + ", got " + tRect.width)
                if (String(thumb.color) !== drawn.thumb.bg)
                    found.push(state + " thumb color expected " + drawn.thumb.bg + ", got " + thumb.color)
                if (Math.abs(tRect.y + tRect.height - (drawn.thumb.y + drawn.thumb.h)) > 1)
                    found.push(state + " thumb bottom expected " + (drawn.thumb.y + drawn.thumb.h) + ", got " + (tRect.y + tRect.height))
            } else if (d.of === "streaming") {
                chat.acceptPage({
                    State: "streaming", Model: "gemini-4-hydrogen-medium", Used: 2,
                    Next: "1:" + drawn.reply0.text.length, More: false, Delta: drawn.reply0.text,
                    Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question0.text, Language: "" }]
                }, true)
                waitForPolish(popupLayout)
                wait(60)
                waitUntilLaidOut()
                checkTopNotice()
                check(byName(list, "userBubble"), "question0")
                const g0 = byName(list.footerItem, "assistantLabel")
                check(g0, "gemini0")
                check(byName(g0, "aiGlyph"), "geminiIcon0")
                check(byName(g0, "assistantLabelText"), "geminiText0")
                check(byName(g0, "assistantStatus"), "status")
                const preview = byName(list.footerItem, "previewBody")
                check(preview ? findAll(preview, n => n instanceof Text && n.text === drawn.reply0.text, [], [], false)[0] : null, "reply0")
            } else if (d.of === "stopped") {
                // Compare the stopped conversation items checked in this suite; tst_AnswerActions covers the action row.
                chat.acceptPage({
                    State: "ready", Model: "gemini-4-hydrogen-medium", Used: 2, Next: "2:0", More: false, Delta: "",
                    Blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question0.text, Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.reply0.text, Language: "", Status: "stopped" }
                    ]
                }, true)
                waitForPolish(popupLayout)
                wait(60)
                waitUntilLaidOut()
                checkTopNotice()
                check(byName(list, "userBubble"), "question0")
                const g0 = byName(list, "assistantLabel")
                check(g0, "gemini0")
                check(byName(g0, "aiGlyph"), "geminiIcon0")
                check(byName(g0, "assistantLabelText"), "geminiText0")
                check(byName(g0, "assistantStatus"), "status")
                check(findAll(list, n => n.objectName === "blockText" && String(n.text) === drawn.reply0.text, [], [], false)[0], "reply0")
            } else if (d.of === "error") {
                findComposer(chat, []).text = drawn.draft.text
                panel.errorNotice = drawn.stripText.text
                panel.errorActions = [{ text: drawn.stripAction0.text, run: () => {} }]
                waitForPolish(popupLayout)
                wait(60)
                waitUntilLaidOut()
                const strip = byName(list.footerItem, "liveNotice")
                verify(strip !== null, "Expected visible liveNotice AiStrip")
                const action = byName(strip, "aiStripAction")
                verify(action !== null, "Expected visible aiStripAction")
                action.forceActiveFocus(Qt.TabFocusReason)
                wait(20)
                checkTopNotice()
                check(strip, "strip")
                check(byName(strip, "aiStripIcon"), "stripIcon")
                check(byName(strip, "liveNoticeText"), "stripText")
                check(action, "stripAction0")
            }
            verify(found.length === 0, found.join("\n"))
        }

        function test_thumb_is_honest() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 350, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.phase = "ready"
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list)

            // Hidden when nothing scrolls.
            const thumb = findByName(panel, "aiScrollThumb", [], true)
            verify(thumb !== null, "Expected aiScrollThumb in AgentPanel")
            compare(thumb.visible, false, "thumb must be hidden when empty")
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Chào", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Chào bạn.", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            compare(thumb.visible, false, "thumb must be hidden when content fits")

            // Honest height = max(32, round(viewport^2 / content)).
            const medium = []
            for (let i = 1; i <= 14; ++i)
                medium.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Dòng kiểm tra con trượt số " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "14:0", More: false, Delta: "", Blocks: medium }, true)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            verify(list.contentHeight > list.height + 1, "medium conversation must scroll")
            compare(thumb.visible, true, "thumb must be visible when content overflows")
            const expectedH = Math.max(32, Math.round(list.height * list.height / list.contentHeight))
            compare(thumb.width, 6, "unhovered thumb width must be 6")
            compare(colorHex(thumb.color), Drawing.tokens.light.outline, "unhovered thumb color")
            fuzzyCompare(thumb.height, expectedH, 1, "thumb height = viewport^2 / content")
            // Scroll up as a user does (wheel ticks settle ListView's originY estimate).
            for (let s = 0; s < 30 && list.contentY > list.originY + 1; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
                wait(25)
                tryVerify(() => !list.moving, 1000)
            }
            verify(list.contentY <= list.originY + 1, "scroll up to top: contentY=" + list.contentY + " originY=" + list.originY + " followTail=" + panel.followTail + " tailRunning=" + findByName(panel, "tailLayout", [], true).running)
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            fuzzyCompare(thumb.y, 0, 1, "thumb at top")
            panel.scrollToLatest()
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            tryVerify(() => list.atYEnd, 500)
            fuzzyCompare(thumb.y + thumb.height, list.height, 1, "thumb at bottom")

            // Minimum height 32 for very long conversations.
            const longBlocks = []
            for (let i = 1; i <= 80; ++i)
                longBlocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Nội dung dài để kiểm tra độ cao tối thiểu của con trượt " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 3, Next: "80:0", More: false, Delta: "", Blocks: longBlocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            verify(list.height * list.height / list.contentHeight < 32, "long conversation must shrink ratio below 32")
            compare(thumb.height, 32, "thumb minimum height must be 32")

            // Hovering the 12 px gutter widens the thumb to 8 px and changes colour to secondary.
            const frame = findByName(panel, "scrollFrame", [], false)
            verify(frame !== null, "Expected scrollFrame")
            compare(frame.width, 12)
            mouseMove(frame, frame.width / 2, thumb.y + thumb.height / 2)
            tryCompare(thumb, "width", 8, 500)
            compare(colorHex(thumb.color), Drawing.tokens.light.secondary, "hovered thumb color")
        }

        function test_notice_shows_once() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 350, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.phase = "ready"
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list)
            const expectedText = Drawing.states["empty-light-366"].noticeText.text

            // Appears once at the top when empty.
            let hits = findAll(chat, n => n instanceof Text && String(n.text) === expectedText, [], [], false)
            compare(hits.length, 1, "notice must appear once when empty")
            verify(rectIn(hits[0], list).y < 24, "notice must sit at the top of the transcript")

            // Scrolls away at the bottom of a long conversation and never repeats.
            const blocks = []
            for (let i = 1; i <= 16; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Tin nhắn dài để cuộn qua thông báo đầu " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "16:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            const topNotice = findByName(list.headerItem, "aiTopNotice", [], true)
            verify(topNotice !== null, "Expected aiTopNotice in transcript.header")
            verify(rectIn(topNotice, list).b <= 0, "top notice must scroll off above viewport")
            hits = findAll(chat, n => n instanceof Text && String(n.text) === expectedText, [], [], true)
            compare(hits.length, 1, "notice must exist exactly once in the whole panel")

            // Scrolling back to the top brings it back into view.
            for (let s = 0; s < 30 && list.contentY > list.originY + 1; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
                wait(25)
                tryVerify(() => !list.moving, 1000)
            }
            verify(list.contentY <= list.originY + 1, "scroll up to top")
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            verify(rectIn(topNotice, list).y >= -0.5 && rectIn(topNotice, list).y < 1, "top notice must return to top on scroll up")
        }

        function test_header_line_only_when_scrolled() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 350, theme: "light" })
            wait(30)
            scene.holdReplies = true
            chat.phase = "ready"
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            const header = headerBar()
            const line = findByName(header, "aiHeaderLine", [], true)
            verify(panel && list && line !== null, "Expected aiHeaderLine inside AiHeader")

            // Hidden when empty and when nothing scrolls.
            compare(line.visible, false, "header line must be hidden when empty")
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi ngắn", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Câu trả lời ngắn", Language: "" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            compare(line.visible, false, "header line must be hidden when nothing scrolls")

            // Shown when scrolled down.
            const blocks = []
            for (let i = 1; i <= 16; ++i)
                blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Dòng nội dung để cuộn qua tiêu đề " + i, Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 2, Next: "16:0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(popupLayout)
            wait(60)
            waitUntilLaidOut()
            list.positionViewAtEnd()
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(line.visible, true, "header line must show when scrolled down")
            compare(line.height, 1)
            compare(colorHex(line.color), Drawing.tokens.light.hairline, "header line color must be hairline")
            fuzzyCompare(rectIn(line, header).y, header.height, 0.5, "header line sits directly under header")
            fuzzyCompare(line.width, header.width, 0.5, "header line spans header width")

            // Hidden again once scrolled back to the top.
            for (let s = 0; s < 30 && list.contentY > list.originY + 1; ++s) {
                mouseWheel(list, list.width / 2, list.height / 2, 0, 240)
                wait(25)
                tryVerify(() => !list.moving, 1000)
            }
            verify(list.contentY <= list.originY + 1, "scroll up to top")
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            compare(line.visible, false, "header line must hide again at the top")
        }

        function test_refused_status_in_header() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            chat.acceptPage({
                State: "ready", Model: "gemini-4-hydrogen-medium", Used: 1, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Tôi bắt đầu", Status: "refused", Message: 2 }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            const header = findAll(list, n => n.objectName === "assistantLabel", [], [], false)[0]
            compare(String(findByName(header, "assistantStatus", [], false).text), "Gemini từ chối trả lời.")
            const actions = findAll(list, n => n.objectName === "answerActions", [], [], false)
            compare(actions.length, 1, "a refused answer keeps its actions")
        }

        function test_stopped_status_per_answer() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
            loadDrawn({ w: 366, h: 480, theme: "light" })
            wait(30)
            scene.holdReplies = true
            const panel = findAgentPanel(chat, [])
            const list = findByName(panel, "transcript", [], false)
            verify(panel && list)

            const statusLabels = () => findAll(list, n => n.objectName === "assistantLabel", [], [], false)
                .sort((a, b) => a.mapToItem(panel, 0, 0).y - b.mapToItem(panel, 0, 0).y)
                .map(hdr => {
                    const st = findByName(hdr, "assistantStatus", [], false)
                    return st ? String(st.text) : ""
                })

            // Older multi-block stopped answer followed by a newer finished answer.
            chat.acceptPage({
                State: "ready", Model: "gemini-4-hydrogen-medium", Used: 2, Next: "5:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "A1 part 1" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "x := 1", Language: "go", Status: "stopped" },
                    { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Q2" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "A2 done", Status: "done" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(40)
            waitUntilLaidOut()
            list.positionViewAtBeginning()
            waitForPolish(popupLayout)
            waitUntilLaidOut()
            compare(statusLabels(), ["Đã dừng.", ""], "Older stopped multi-block answer must show Đã dừng., finished answer must not")

            // Disconnect/failure must never stamp Đã dừng. onto the finished answer.
            chat.acceptPage({
                State: "interrupted", Model: "gemini-4-hydrogen-medium", Used: 2, Next: "5:0", More: false, Delta: "",
                Blocks: []
            }, false)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(statusLabels(), ["Đã dừng.", ""], "interrupted state must not stamp Đã dừng. onto A2")

            chat.acceptPage({
                State: "failed", Model: "gemini-4-hydrogen-medium", Used: 2, Next: "5:0", More: false, Delta: "",
                Blocks: []
            }, false)
            waitForPolish(popupLayout)
            wait(20)
            waitUntilLaidOut()
            compare(statusLabels(), ["Đã dừng.", ""], "failed state must not stamp Đã dừng. onto A2")

            // Multi-block stopped answer arriving in different polls.
            chat.acceptPage({
                State: "ready", Model: "gemini-4-hydrogen-medium", Used: 3, Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Q3" },
                    { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "A3 poll 1" }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            compare(statusLabels(), [""], "First block without Status must not show Đã dừng.")

            chat.acceptPage({
                State: "ready", Model: "gemini-4-hydrogen-medium", Used: 3, Next: "3:0", More: false, Delta: "",
                Blocks: [
                    { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "A3 poll 2", Status: "stopped" }
                ]
            }, false)
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            compare(statusLabels(), ["Đã dừng."], "Second poll with Status=stopped must update first block header")

            // Interrupted answer keeps its red strip and shows Lượt bị ngắt.
            chat.acceptPage({
                State: "interrupted", Model: "gemini-4-hydrogen-medium", Used: 4, Next: "3:0", More: false, Delta: "",
                Blocks: [
                    { ID: 7, Conversation: 1, Role: "user", Kind: "text", Text: "Q4" },
                    { ID: 8, Conversation: 1, Role: "assistant", Kind: "text", Text: "A4 cut", Status: "interrupted" },
                    { ID: 9, Conversation: 1, Role: "notice", Kind: "error", Text: "Câu trả lời bị ngắt. Lượt này vẫn được tính và không tự gửi lại." }
                ]
            }, true)
            waitForPolish(popupLayout)
            wait(30)
            waitUntilLaidOut()
            compare(statusLabels(), ["Lượt bị ngắt."], "Interrupted answer must show Lượt bị ngắt.")
            const strip = findAll(list, n => n.objectName === "blockText" && String(n.text).indexOf("Câu trả lời bị ngắt") !== -1, [], [], false)
            compare(strip.length, 1, "Interrupted answer must keep its red strip")
        }
    }
}
