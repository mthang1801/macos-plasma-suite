import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft
import "drawing.js" as Drawing

Item {
    id: scene
    width: 640
    height: 520

    property var sentRequests: []
    property var queuedReplies: []
    property bool holdReplies: false
    property var heldCallbacks: []
    property bool autoAnswerPolls: false
    property string autoPollReply: ""
    property int destroyedChats: 0
    property int destroyedOverlays: 0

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

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            if (scene.autoAnswerPolls && req.indexOf("poll:") === 0) {
                const pReply = replyObj.createObject(scene, {
                    isError: false,
                    value: scene.autoPollReply,
                    error: ({ name: "" })
                })
                Qt.callLater(function() { resolve(pReply) })
                return
            }
            scene.sentRequests.push(req)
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
        name: "ModelMenu"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.holdReplies = false
            scene.autoAnswerPolls = false
            scene.autoPollReply = ""
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.destroyedChats = 0
            scene.destroyedOverlays = 0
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
            waitForPolish(popupLayout)
            wait(20)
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

        function inside(chat, node, label) {
            const item = node.background ? node.background : node
            const p = item.mapToItem(chat, 0, 0)
            verify(p.x >= -0.5 && p.x + item.width <= chat.width + 0.5,
                label + " leaves panel horizontally: " + p.x + " + " + item.width + " vs " + chat.width)
            verify(p.y >= -0.5 && p.y + item.height <= chat.height + 0.5,
                label + " leaves panel vertically: " + p.y + " + " + item.height + " vs " + chat.height)
        }

        function twoModels(cur) {
            return [
                { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: cur === undefined ? true : cur === "hydrogen" },
                { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: cur === "helium" }
            ]
        }

        function threeEfforts(cur) {
            const c = cur || "medium"
            return [
                { Value: "low", Name: "Low", Current: c === "low" },
                { Value: "medium", Name: "Medium", Current: c === "medium" },
                { Value: "high", Name: "High", Current: c === "high" }
            ]
        }

        function sixEfforts(cur) {
            const c = cur || "medium"
            return [
                { Value: "minimal", Name: "Minimal", Current: c === "minimal" },
                { Value: "low", Name: "Low", Current: c === "low" },
                { Value: "medium", Name: "Medium", Current: c === "medium" },
                { Value: "high", Name: "High", Current: c === "high" },
                { Value: "max", Name: "Max", Current: c === "max" },
                { Value: "turbo", Name: "Turbo", Current: c === "turbo" }
            ]
        }

        function twelveModels(curIdx) {
            const names = [
                "Gemini 4 Hydrogen Pro Extended Preview",
                "Gemini 4 Helium Flash Preview 12-2026",
                "Gemini 4 Lithium Pro Long Context Preview",
                "Gemini 4 Beryllium Flash Lite Experimental",
                "Gemini 4 Boron Pro Latest Preview",
                "Gemini 4 Carbon Flash Multimodal Preview",
                "Gemini 4 Nitrogen Pro Experimental 12-2026",
                "Gemini 4 Oxygen Flash Long Context Preview",
                "Gemini 4 Fluorine Pro Extended Preview",
                "Gemini 4 Neon Flash Lite Preview 12-2026",
                "Gemini 4 Sodium Pro Multimodal Preview",
                "Gemini 4 Magnesium Flash Extended Preview"
            ]
            const out = []
            for (let i = 0; i < names.length; ++i)
                out.push({ Value: "gemini-4-m" + i, Name: names[i], Current: i === curIdx })
            return out
        }

        function threeCards() {
            return [
                { ID: "i1", Kind: "pdf", Name: "t1.pdf", Bytes: 4096, Warn: "", Thumb: "" },
                { ID: "i2", Kind: "text", Name: "t2.txt", Bytes: 4096, Warn: "", Thumb: "" },
                { ID: "i3", Kind: "image", Name: "t3.png", Bytes: 4096, Warn: "", Thumb: "" }
            ]
        }

        function replyObjJson(opts) {
            const o = {
                State: opts.state || "ready",
                Model: opts.model !== undefined ? opts.model : "gemini-4-hydrogen",
                Used: opts.used !== undefined ? opts.used : 0
            }
            if (opts.desktop !== undefined)
                o.Desktop = Boolean(opts.desktop)
            if (opts.lazy !== undefined)
                o.Lazy = Boolean(opts.lazy)
            if (opts.items !== undefined)
                o.Items = opts.items
            if (opts.models !== undefined)
                o.Models = opts.models
            if (opts.efforts !== undefined)
                o.Efforts = opts.efforts
            if (opts.notice !== undefined)
                o.ModelNotice = opts.notice
            if (opts.hint !== undefined)
                o.Hint = opts.hint
            if (opts.page) {
                o.Next = opts.next || "0:0"
                o.More = Boolean(opts.more)
                o.Blocks = opts.blocks !== undefined ? opts.blocks : null
                o.Delta = opts.delta || ""
            }
            return o
        }

        function applyReply(chat, opts) {
            const parsed = chat.parseReply(JSON.stringify(replyObjJson(opts)), Boolean(opts.page))
            verify(parsed !== null, "reply must parse: " + JSON.stringify(replyObjJson(opts)))
            chat.acceptPage(parsed, false)
            waitForPolish(popupLayout)
            wait(15)
        }

        // Deliver the reply to a verb and answer the poll that follows it 40 ms later. Left to
        // chance, a slow computer sends that poll in the middle of the next step.
        function finishVerb(pollOpts) {
            const sent = scene.sentRequests.length
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson(Object.assign({ page: true }, pollOpts))) }]
            verify(scene.flushOneReply())
            tryVerify(() => scene.sentRequests.length === sent + 1, 1000)
            verify(scene.sentRequests[sent].startsWith("poll:"))
            verify(scene.flushOneReply())
            tryCompare(scene.heldCallbacks, "length", 0)
        }

        function activateWindow() {
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 500)
            }
        }

        function test_parse_reply_and_catalog_updates() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)

            // Valid choose + Models + Efforts + ModelNotice values.
            for (const notice of ["", "missing", "failed"]) {
                const raw = JSON.stringify({
                    State: "choose",
                    Model: "",
                    Used: 0,
                    Models: twoModels(),
                    Efforts: threeEfforts(),
                    ModelNotice: notice
                })
                const ok = chat.parseReply(raw, false)
                verify(ok !== null, "parseReply must accept ModelNotice=" + JSON.stringify(notice))
            }

            // Bounds: 32 models and 8 efforts pass; 33 and 9 fail.
            const m32 = []
            for (let i = 0; i < 32; ++i)
                m32.push({ Value: "gemini-m" + i, Name: "Model " + i, Current: i === 0 })
            const e8 = []
            for (let i = 0; i < 8; ++i)
                e8.push({ Value: "e" + i, Name: "E" + i, Current: i === 0 })
            verify(chat.parseReply(JSON.stringify({ State: "ready", Used: 0, Models: m32, Efforts: e8 }), false) !== null)
            verify(chat.parseReply(JSON.stringify({ State: "ready", Used: 0, Models: m32.concat([{ Value: "gemini-x", Name: "X", Current: false }]) }), false) === null,
                "33 models must be rejected")
            verify(chat.parseReply(JSON.stringify({ State: "ready", Used: 0, Efforts: e8.concat([{ Value: "e8", Name: "E8", Current: false }]) }), false) === null,
                "9 efforts must be rejected")

            // Invalid shapes rejected.
            const bad = [
                { State: "ready", Used: 0, Models: null },
                { State: "ready", Used: 0, Efforts: null },
                { State: "ready", Used: 0, Models: "bad" },
                { State: "ready", Used: 0, Efforts: {} },
                { State: "ready", Used: 0, Models: [{ Value: 1, Name: "A", Current: false }] },
                { State: "ready", Used: 0, Models: [{ Value: "gemini-a", Name: 2, Current: false }] },
                { State: "ready", Used: 0, Models: [{ Value: "gemini-a", Name: "A", Current: "yes" }] },
                { State: "ready", Used: 0, Efforts: [{ Value: "low", Name: "Low" }] },
                { State: "ready", Used: 0, Models: [null] },
                { State: "choose", Used: 0, ModelNotice: "other" },
                { State: "choose", Used: 0, ModelNotice: 42 }
            ]
            for (let i = 0; i < bad.length; ++i)
                compare(chat.parseReply(JSON.stringify(bad[i]), false), null, "bad reply #" + i + " must be rejected")

            // Reply without Models or Efforts changes nothing.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: threeEfforts() })
            compare(chat.modelList.length, 2)
            compare(chat.effortList.length, 3)

            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen" })
            compare(chat.modelList.length, 2, "missing Models key must change nothing")
            compare(chat.effortList.length, 3, "missing Efforts key must change nothing")

            // Empty list means empty.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", efforts: [] })
            compare(chat.modelList.length, 2)
            compare(chat.effortList.length, 0, "empty Efforts must clear efforts")
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: [] })
            compare(chat.modelList.length, 0, "empty Models must clear models")
        }

        function test_chip_text_elision_and_no_list_data() {
            return [
                { tag: "348", w: 348 },
                { tag: "368", w: 368 },
                { tag: "600", w: 600 }
            ]
        }

        function test_chip_text_elision_and_no_list(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = data.w
            const chat = loadChat(data.w === 600 ? 472 : 350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            verify(chip !== null, "aiModelChip must exist")
            verify(chip instanceof T.AbstractButton, "aiModelChip must be one button")
            verify(menu !== null, "aiModelMenu must exist")

            // Without a list (offline, login, smoke fixture): shows legacy label, no tab stop, does not open.
            for (const st of [{ state: "offline", model: "Gemini" }, { state: "login", model: "" }, { state: "ready", model: "fixture" }]) {
                chat.phase = st.state
                chat.modelName = st.model || "Gemini"
                waitForPolish(popupLayout)
                compare(chip.activeFocusOnTab, false, "no list in " + st.state + " must not open/tab")
                const spark = findByName(chip, "aiModelSpark", [], false)
                compare(spark, null, "the drawn chip has no spark, at " + data.w)
                compare(findByName(chip, "aiModelName", [], false).text, st.model || "Gemini")
                compare(findByName(chip, "aiModelEffort", [], false).text, " · Medium")
                mouseClick(chip)
                wait(15)
                compare(menu.opened, false, "no list in " + st.state + " must not open menu")
            }

            // With a list: strips leading "Gemini 4 ", shows effort with " · ", one tab stop only.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: threeEfforts("high") })
            compare(chip.activeFocusOnTab, true)
            const innerTabStops = findAll(chip.contentItem, n => n.activeFocusOnTab === true, [], [], true)
            compare(innerTabStops.length, 0, "chip must have only one tab stop")
            const nameLbl = findByName(chip, "aiModelName", [], false)
            const effLbl = findByName(chip, "aiModelEffort", [], false)
            const caretLbl = findByName(chip, "aiModelCaret", [], false)
            verify(nameLbl && effLbl && caretLbl)
            // Full name stays while it fits (368 without mic and 600); shared prefix drops first when it does not (348).
            const family = data.w >= 368 ? "Gemini 4 " : ""
            compare(nameLbl.text, family + "Hydrogen")
            compare(effLbl.text, " · High")
            compare(caretLbl.name, "caret")
            compare(nameLbl.textFormat, Text.PlainText)
            compare(effLbl.textFormat, Text.PlainText)

            // No prefix stripped when not starting with "Gemini 4 "; no separator when no efforts.
            applyReply(chat, {
                state: "ready",
                model: "gemini-other",
                models: [{ Value: "gemini-other", Name: "<b>Other</b>", Current: true }],
                efforts: []
            })
            compare(nameLbl.text, "<b>Other</b>")
            compare(findByName(chip, "aiModelEffort", [], false), null, "effort and separator must hide when Efforts empty")

            // Long model name: ONLY model name elides; " · ", effort and arrow stay complete.
            applyReply(chat, {
                state: "ready",
                model: "gemini-4-m1",
                models: twelveModels(1),
                efforts: threeEfforts("medium")
            })
            waitForPolish(popupLayout)
            // Does not fit even at 600 px, so the shared prefix drops before eliding the end.
            compare(nameLbl.text, "Helium Flash Preview 12-2026")
            compare(nameLbl.elide, Text.ElideRight)
            if (data.w < 600)
                compare(nameLbl.truncated, true, "long model name must elide at " + data.w)
            const effNow = findByName(chip, "aiModelEffort", [], false)
            verify(effNow !== null && effNow.truncated === false, "effort must never truncate at " + data.w)
            compare(effNow.text, " · Medium")
            compare(caretLbl.width, 12, "arrow must stay whole at " + data.w)
            const cRight = caretLbl.mapToItem(chip, caretLbl.width, 0).x
            verify(cRight <= chip.width + 0.5, "arrow must stay inside chip at " + data.w)

            // In state choose: says "Chọn mô hình".
            applyReply(chat, { state: "choose", model: "", models: twoModels("none"), efforts: [], notice: "missing" })
            compare(nameLbl.text, "Chọn mô hình")
            compare(findByName(chip, "aiModelEffort", [], false), null)
        }

        function test_open_close_keys_and_actions() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            applyReply(chat, { state: "ready", model: "gemini-4-helium", models: [
                { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: false },
                { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: true }
            ], efforts: threeEfforts("medium") })
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            const composer = findComposer(chat, [])
            const nameLbl = findByName(chip, "aiModelName", [], false)
            verify(chip && menu && composer && nameLbl)

            // Keep draft, cards and transcript across connecting.
            composer.text = "Bản nháp giữ nguyên"
            applyReply(chat, {
                state: "ready",
                model: "gemini-4-helium",
                items: threeCards(),
                page: true,
                next: "1:0",
                blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu cũ", Language: "" }]
            })
            // applyReply bypasses dispatch("poll:..."), so mark the session hydrated as a real initial poll would.
            chat.hasHydrated = true
            compare(findByName(chat, "aiStripList", [], false).count, 3)

            // Open by click; opens at current model (index 1); chip text turns accent while open.
            activateWindow()
            mouseClick(chip)
            tryCompare(menu, "opened", true, 500)
            compare(menu.focusZone, "model")
            compare(menu.focusedModelIndex, 1, "menu must open at current model")
            compare(colorHex(nameLbl.color), "#6bb4ff", "open chip uses accent color")

            // Esc closes and returns focus to chip.
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "opened", false, 500)
            tryCompare(chip, "activeFocus", true, 500)
            compare(colorHex(nameLbl.color), "#f2f5fa", "closed chip returns to the text ink")

            // Open by Space, Return, Enter, and Alt+Down.
            for (const opener of [
                { key: Qt.Key_Space, mod: Qt.NoModifier, label: "Space" },
                { key: Qt.Key_Return, mod: Qt.NoModifier, label: "Return" },
                { key: Qt.Key_Enter, mod: Qt.NoModifier, label: "Enter" },
                { key: Qt.Key_Down, mod: Qt.AltModifier, label: "Alt+Down" }
            ]) {
                chip.forceActiveFocus()
                keyClick(opener.key, opener.mod)
                tryCompare(menu, "opened", true, 500, opener.label + " must open model menu")
                keyClick(Qt.Key_Escape)
                tryCompare(menu, "opened", false, 500)
                tryCompare(chip, "activeFocus", true, 500)
            }

            // Choosing the CURRENT model only closes the menu (no request).
            scene.sentRequests = []
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            compare(menu.focusedModelIndex, 1)
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", false, 500)
            wait(20)
            compare(scene.sentRequests.length, 0, "choosing current model must enqueue nothing")
            tryCompare(chip, "activeFocus", true, 500)

            // Choosing a DIFFERENT model enqueues model:<value> once, closes menu, keeps draft/cards/transcript in connecting.
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-helium" })) }]
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Up)
            compare(menu.focusedModelIndex, 0)
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", false, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["model:gemini-4-hydrogen"])
            finishVerb({ state: "connecting", model: "gemini-4-helium", items: threeCards(), next: "1:0" })
            compare(chat.phase, "connecting")
            compare(composer.text, "Bản nháp giữ nguyên", "connecting after choice must keep draft")
            compare(findByName(chat, "aiStripList", [], false).count, 3, "connecting after choice must keep cards")
            verify(allTexts(chat).indexOf("Câu cũ") !== -1, "connecting after choice must keep transcript")

            // InvalidAction keeps previous model on chip.
            applyReply(chat, { state: "ready", model: "gemini-4-helium" })
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidAction" } }]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            // A refused verb asks for the view.
            finishVerb({ state: "ready", model: "gemini-4-helium", items: threeCards(), next: "1:0" })
            compare(nameLbl.text, "Helium", "InvalidAction must keep previous model on chip")

            // Choosing an effort enqueues effort:<value>; choosing current effort only closes.
            scene.sentRequests = []
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Down) // effort row 0, col 0 (Low)
            compare(menu.focusZone, "effort")
            compare(menu.focusedEffortIndex, 0)
            keyClick(Qt.Key_Right) // Medium (current!)
            compare(menu.focusedEffortIndex, 1)
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", false, 500)
            wait(20)
            compare(scene.sentRequests.length, 0, "choosing current effort must enqueue nothing")

            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-helium" })) }]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Down) // Low
            keyClick(Qt.Key_Right) // Medium
            keyClick(Qt.Key_Right) // High
            compare(menu.focusedEffortIndex, 2)
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["effort:high"])
            finishVerb({ state: "connecting", model: "gemini-4-helium", items: threeCards(), next: "1:0" })

            // "Đặt lại mặc định" enqueues model:default.
            applyReply(chat, { state: "ready", model: "gemini-4-helium" })
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-helium" })) }]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Down) // effort
            keyClick(Qt.Key_Down) // reset
            compare(menu.focusZone, "reset")
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["model:default"])
            finishVerb({ state: "connecting", model: "gemini-4-helium", items: threeCards(), next: "1:0" })

            // Outside click / closing tab closes menu.
            applyReply(chat, { state: "ready", model: "gemini-4-helium" })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            host.visible = false
            tryCompare(menu, "opened", false, 500)
        }

        function test_effort_wrapping_and_keyboard_navigation() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()

            // Empty efforts hides "Mức suy luận" section completely.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: [] })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            verify(allTexts(menu).indexOf("Mức suy luận") === -1, "Mức suy luận must hide when Efforts is empty")
            keyClick(Qt.Key_Down) // model 1
            keyClick(Qt.Key_Down) // reset (skips effort)
            compare(menu.focusZone, "reset")
            keyClick(Qt.Key_Up)
            compare(menu.focusZone, "model")
            compare(menu.focusedModelIndex, 1)
            keyClick(Qt.Key_Escape)

            // The drawing has four equal columns: 6 efforts wrap into 4 and 2 cells.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: sixEfforts("medium") })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            verify(allTexts(menu).indexOf("Mức suy luận") !== -1)
            compare(menu.effortRows.length, 2, "6 efforts must wrap to 2 rows")
            compare(menu.effortRows[0].length, 4)
            compare(menu.effortRows[1].length, 2)

            keyClick(Qt.Key_Down) // model 1
            keyClick(Qt.Key_Down) // effort row 0 col 0 (idx 0)
            compare(menu.focusZone, "effort")
            compare(menu.focusedEffortIndex, 0)
            keyClick(Qt.Key_Right) // idx 1
            compare(menu.focusedEffortIndex, 1)
            keyClick(Qt.Key_Down) // row 1 col 1 (idx 5)
            compare(menu.focusedEffortIndex, 5)
            keyClick(Qt.Key_Left) // idx 4
            compare(menu.focusedEffortIndex, 4)
            keyClick(Qt.Key_Right) // idx 5
            compare(menu.focusedEffortIndex, 5)
            keyClick(Qt.Key_Up) // row 0 col 1 (idx 1)
            compare(menu.focusedEffortIndex, 1)
            keyClick(Qt.Key_Down) // row 1 col 1 (idx 5)
            keyClick(Qt.Key_Down) // reset
            compare(menu.focusZone, "reset")
            keyClick(Qt.Key_Escape)

            // 3 efforts with one very long label wraps when it does not fit in 254 px.
            applyReply(chat, {
                state: "ready",
                model: "gemini-4-hydrogen",
                models: twoModels(),
                efforts: [
                    { Value: "low", Name: "Low", Current: false },
                    { Value: "ext", Name: "Very Extended Reasoning Level", Current: true },
                    { Value: "high", Name: "High", Current: false }
                ]
            })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            verify(menu.effortRows.length >= 2, "long effort label must wrap to a second row")
            keyClick(Qt.Key_Escape)
        }

        // A press sends the chip's tip away until the pointer has left the chip.
        function test_a_pressed_model_chip_keeps_its_tip_away_data() {
            return [{ tag: "mouse", keys: false }, { tag: "space", keys: true }]
        }
        function test_a_pressed_model_chip_keeps_its_tip_away(d) {
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: sixEfforts("medium") })
            waitForPolish(popupLayout)
            // As on a desktop: offscreen there are no hover effects.
            chip.hoverEnabled = true
            const rest = () => mouseMove(chip, chip.width / 2, chip.height / 2)
            const leave = () => {
                mouseMove(chat, chat.width / 2, 20)
                wait(20)
            }
            leave()
            rest()
            tryCompare(chip.tip, "visible", true, 700)

            if (d.keys) {
                chip.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Space)
            } else {
                mouseClick(chip)
            }
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false, 500)
            wait(600)
            compare(chip.tip.visible, false, "pressed, and the pointer has not left")
            mouseMove(chip, chip.width / 2 + 2, chip.height / 2)
            wait(600)
            compare(chip.tip.visible, false, "moving on it is not leaving it")
            leave()
            rest()
            tryCompare(chip.tip, "visible", true, 700, "it left and came back")

            // Or the focus comes to it again by Tab.
            mouseClick(chip)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false, 500)
            findComposer(chat, []).forceActiveFocus()
            chip.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(chip.tip, "visible", true, 700, "Tab brings it back")
            leave()
            // A key press with the pointer elsewhere takes nothing from the pointer later.
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false, 500)
            findComposer(chat, []).forceActiveFocus()
            rest()
            tryCompare(chip.tip, "visible", true, 700)
            leave()
        }

        // The pointer left while the composer had made way for a question.
        function test_a_model_chip_left_while_it_was_gone_names_its_model_again() {
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: sixEfforts("medium") })
            waitForPolish(popupLayout)
            chip.hoverEnabled = true
            mouseMove(chip, chip.width / 2, chip.height / 2)
            mouseClick(chip)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false, 500)
            chat.openShareNotice("consent", { Text: "x", Items: [] })
            waitForPolish(popupLayout)
            wait(20)
            mouseMove(chat, chat.width / 2, 20)
            wait(20)
            chat.closeShareNotice(false)
            waitForPolish(popupLayout)
            wait(20)
            mouseMove(chip, chip.width / 2, chip.height / 2)
            tryCompare(chip.tip, "visible", true, 700)
            mouseMove(chat, chat.width / 2, 20)
        }

        function test_rows_have_roles_and_the_mark_is_said() {
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: sixEfforts("medium") })
            chip.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            const names = twoModels().map(m => m.Name), efforts = sixEfforts("medium").map(e => e.Name)
            const rows = findAll(menu.contentItem, n => n.objectName === "aiModelRow", [], [], false)
                .sort((a, b) => a.index - b.index)
            compare(rows.length, 2)
            rows.forEach((row, i) => {
                compare(row.Accessible.role, Accessible.RadioButton)
                compare(row.Accessible.name, names[i])
                compare(row.Accessible.checkable, true)
                compare(row.Accessible.checked, i === 0)
            })
            const cells = findAll(menu.contentItem, n => n.objectName === "aiEffortCell", [], [], false)
            compare(cells.length, 6)
            for (const cell of cells) {
                compare(cell.Accessible.role, Accessible.RadioButton)
                compare(cell.Accessible.name, cell.modelData.name)
                compare(cell.Accessible.checkable, true)
                compare(cell.Accessible.checked, cell.modelData.name === "Medium")
            }
            const reset = findByName(menu.contentItem, "aiModelReset", [], false)
            compare(reset.Accessible.role, Accessible.Button)
            compare(reset.Accessible.name, "Đặt lại mặc định")

            compare(menu.said, names[0] + ", 1/2")
            keyClick(Qt.Key_Down)
            compare(menu.said, names[1] + ", 2/2")
            keyClick(Qt.Key_Down)
            compare(menu.said, efforts[0] + ", 1/6")
            keyClick(Qt.Key_Right)
            compare(menu.said, efforts[1] + ", 2/6")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(menu.said, "Đặt lại mặc định")
            keyClick(Qt.Key_Escape)
        }

        function test_locked_states_and_reason_notice() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = 368 // below 400 px: lock MUST still show!
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            const composer = findComposer(chat, [])
            activateWindow()

            const lockedCases = [
                { state: "streaming", used: 1, want: "Chờ Gemini trả lời xong để đổi mô hình." },
                { state: "connecting", used: 1, want: "Đang kết nối, chờ xong để đổi mô hình." },
                { state: "limit", used: 5, want: "Đã đủ 5 lượt, không thể đổi mô hình." }
            ]
            for (const c of lockedCases) {
                applyReply(chat, { state: c.state, used: c.used, model: "gemini-4-hydrogen", models: twoModels(), efforts: threeEfforts("medium") })
                const lockGlyph = findByName(chip, "aiModelLock", [], false)
                verify(lockGlyph !== null, "lock glyph must show below 400 px in " + c.state)
                compare(lockGlyph.name, "lock")
                compare(lockGlyph.width, 12)
                compare(colorHex(lockGlyph.color), "#8493a9")
                compare(findByName(chip, "aiModelSpark", [], false), null, "spark must hide when locked in " + c.state)
                compare(colorHex(findByName(chip, "aiModelName", [], false).color), "#8493a9")
                compare(chip.activeFocusOnTab, true, "locked chip stays reachable by Tab in " + c.state)
                compare(chip.enabled, true, "locked chip stays reachable by mouse in " + c.state)

                // Click shows reason with lock glyph; Space too; menu never opens.
                mouseClick(chip)
                wait(15)
                compare(menu.opened, false, "locked chip must not open menu in " + c.state)
                const notice = findByName(chat, "aiDockNotice", [], false)
                verify(notice !== null, "locked chip must show dock notice in " + c.state)
                verify(allTexts(notice).indexOf(c.want) !== -1, "expected '" + c.want + "' got " + JSON.stringify(allTexts(notice)))
                const glyphs = findAll(notice, n => n.objectName === "aiGlyph", [], [], false)
                compare(glyphs.length, 1)
                compare(glyphs[0].name, "lock", "locked notice must use lock glyph")

                // Editing composer clears notice like other notices.
                composer.text = "edit-" + c.state
                wait(10)
                compare(findByName(chat, "aiDockNotice", [], false), null, "lock notice must clear on edit")
                chip.forceActiveFocus()
                keyClick(Qt.Key_Space)
                wait(15)
                compare(menu.opened, false)
                verify(findByName(chat, "aiDockNotice", [], false) !== null, "Space on locked chip must show notice")
                composer.text = ""
                wait(10)
            }
        }

        function test_choose_missing_and_failed_states() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            const composer = findComposer(chat, [])
            const attach = findByName(chat, "aiAttach", [], false)
            const send = findByName(chat, "aiSend", [], false)
            const dropArea = findByName(chat, "aiDropArea", [], true)
            const mention = findByName(chat, "aiMention", [], true)
            activateWindow()

            // Stage a card and draft before entering choose.
            composer.text = "Gợi ý lịch trình"
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", items: threeCards(), models: twoModels(), efforts: [] })

            // Enter choose/missing: draft & cards stay, send disabled, Enter does nothing, +, drop, paste, @ disabled.
            applyReply(chat, { state: "choose", model: "", items: threeCards(), models: twoModels("none"), efforts: [], notice: "missing" })
            compare(composer.text, "Gợi ý lịch trình")
            compare(findByName(chat, "aiStripList", [], false).count, 3)
            compare(send.enabled, false, "send must be disabled in choose")
            compare(attach.enabled, false, "+ must be disabled in choose")
            compare(findByName(chip, "aiModelName", [], false).text, "Chọn mô hình")

            const drag = { hasUrls: true, urls: ["file:///tmp/a.png"], accepted: true, accept: function() { this.accepted = true } }
            dropArea.handleDragEnter(drag)
            compare(drag.accepted, false, "drop must be rejected in choose")

            scene.sentRequests = []
            composer.forceActiveFocus()
            keyClick(Qt.Key_Return)
            wait(15)
            compare(scene.sentRequests.length, 0, "Enter must not send in choose")

            const evPaste = { key: Qt.Key_V, modifiers: Qt.ControlModifier, matches: function(k) { return k === StandardKey.Paste }, accepted: false }
            composer.handlePasteKey(evPaste, false)
            compare(evPaste.accepted, false, "paste must not run in choose")
            compare(scene.sentRequests.length, 0)

            composer.text = "@bao"
            composer.cursorPosition = 4
            wait(20)
            compare(mention.opened, false, "@ must not open in choose")
            composer.text = "Gợi ý lịch trình"

            // Removing a card still works in choose!
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "choose", model: "", items: threeCards().slice(1), models: twoModels("none"), efforts: [], notice: "missing" })) }]
            const removeBtn = findByName(findByName(chat, "aiStripList", [], false), "aiItemRemove", [], false)
            verify(removeBtn !== null)
            removeBtn.clicked()
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["detach:i1"])
            finishVerb({ state: "choose", model: "", items: threeCards().slice(1), notice: "missing" })
            compare(findByName(chat, "aiStripList", [], false).count, 2)

            // Opening menu in missing shows warning line of model-choose.
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            verify(allTexts(menu).indexOf("Cần chọn lại mô hình.") !== -1, "missing menu must show warning line")
            compare(menu.height, 162, "model-choose menu height must be 162")
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "opened", false, 500)

            // Now pick a model with untrusted long name -> connecting -> failed.
            const xssLong = "<b>Gemini 4 Super Long Experimental Model</b>"
            applyReply(chat, {
                state: "ready",
                model: "gemini-4-hydrogen",
                models: [
                    { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                    { Value: "gemini-4-bad", Name: xssLong, Current: false }
                ],
                efforts: []
            })
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-hydrogen" })) }]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Down) // xssLong
            keyClick(Qt.Key_Return)
            tryCompare(menu, "opened", false, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["model:gemini-4-bad"])
            finishVerb({ state: "connecting", model: "gemini-4-hydrogen" })

            // connecting -> failed keeps menu closed and shows exact PlainText shortName sentence.
            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", notice: "failed" })
            compare(menu.opened, false, "failed must keep menu closed")
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null, "failed must show dock notice")
            const wantFail = "Không đổi được sang " + chat.shortName(xssLong) + ". Hãy chọn lại mô hình."
            const failNodes = findAll(notice, n => n instanceof Text && n.text === wantFail, [], [], false)
            compare(failNodes.length, 1, "expected exact failure sentence: " + wantFail + " got " + JSON.stringify(allTexts(notice)))
            compare(failNodes[0].textFormat, Text.PlainText, "failure notice must use PlainText")
            compare(findAll(notice, n => n.objectName === "aiGlyph", [], [], false)[0].name, "warn")

            // Failed arriving while menu is open closes it immediately and keeps focus on chip.
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", notice: "failed", page: true })
            compare(menu.opened, false, "failed must close open menu")
            tryCompare(chip, "activeFocus", true, 500)
            verify(findByName(chat, "aiDockNotice", [], false) !== null, "failure notice must stay until choice or edit")

            // Edit clears failure notice and keeps it cleared across polls.
            composer.text = "Đã sửa"
            wait(10)
            compare(findByName(chat, "aiDockNotice", [], false), null, "edit must clear failure notice")
            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", notice: "failed", page: true })
            compare(findByName(chat, "aiDockNotice", [], false), null, "dismissed failure notice must stay cleared on poll")

            // Next choice resets dismissal so a new failure shows again.
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-hydrogen" })) }]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Down) // xssLong
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            finishVerb({ state: "connecting", model: "gemini-4-hydrogen" })
            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", notice: "failed" })
            verify(findByName(chat, "aiDockNotice", [], false) !== null, "new failed choice must show notice again")
        }

        function test_current_model_can_be_chosen_again_after_a_failure() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            // A refused change leaves the CLI on the old model, so the catalogue still marks it.
            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", models: twoModels(), efforts: threeEfforts("medium"), notice: "failed" })
            const current = chat.modelList.filter(m => m.Current)[0].Value
            const connecting = { isError: false, value: JSON.stringify(replyObjJson({ state: "connecting", model: "gemini-4-hydrogen" })) }

            scene.sentRequests = []
            scene.queuedReplies = [connecting]
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["model:" + current])
            finishVerb({ state: "connecting", model: "gemini-4-hydrogen" })

            applyReply(chat, { state: "choose", model: "gemini-4-hydrogen", notice: "failed" })
            const effort = chat.effortList.filter(e => e.Current)[0]
            scene.sentRequests = []
            scene.queuedReplies = [connecting]
            chat.chooseEffort(effort.Value, effort.Name, true)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["effort:" + effort.Value])
            scene.flushOneReply()
        }

        function test_no_login_hint_once_signed_in() {
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const hint = () => allTexts(chat).filter(t => t.indexOf("đăng nhập Google") !== -1).length
            // The trial's broker says how to sign in.
            applyReply(chat, { state: "login", model: "", hint: "Mở trình duyệt và đăng nhập Google." })
            compare(hint(), 1, "The hint belongs to the login")
            applyReply(chat, { state: "choose", model: "", models: twoModels("none"), efforts: [], notice: "missing" })
            compare(hint(), 0, "The drawing has no text here")
            applyReply(chat, { state: "connecting", model: "" })
            compare(hint(), 0, "A model change is not a login")
        }

        // The notice in the dock is under the menu, so the menu says it too.
        function test_menu_says_that_the_model_did_not_change() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(350, false)
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            applyReply(chat, { state: "choose", model: "", models: twoModels("none"), efforts: [], notice: "failed" })
            const notice = findByName(chat, "aiDockNotice", [], false)
            verify(notice !== null, "the dock says it while the menu is closed")
            const dockText = allTexts(notice)[0]
            verify(/^Không đổi được sang .+\. Hãy chọn lại mô hình\.$/.test(dockText), dockText)
            mouseClick(chip)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            waitForRendering(menu.background)
            const line = findAll(menu.contentItem, n => n instanceof Text && n.text === dockText, [], [], false)[0]
            verify(line !== undefined, "menu texts: " + allTexts(menu.contentItem))
            compare(line.truncated, false)
            const face = menu.background
            const end = line.mapToItem(face, line.width, line.height)
            verify(end.x <= face.width && end.y <= face.height, "the whole sentence is in the menu")
            fuzzyCompare(chip.mapToItem(chat, 0, 0).y - face.mapToItem(chat, 0, face.height).y, 4, 0.5,
                         "4 px above the chip")
            inside(chat, menu, "model menu with the failure")
        }

        function test_clicking_the_composer_closes_the_menu() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            // The menu of the drawing lies over the composer's text; only the wide panel leaves a strip of it free.
            host.width = 600
            const chat = loadChat(472, false)
            loader.Layout.preferredHeight = 472
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            const composer = findComposer(chat, [])
            activateWindow()
            applyReply(chat, { state: "ready", models: twoModels(), efforts: [] })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            verify(composer.mapToItem(chat, 4, 8).x < menu.background.mapToItem(chat, 0, 0).x, "the strip is free")
            mouseClick(composer, 4, 8)
            tryCompare(menu, "opened", false, 500)
            compare(composer.activeFocus, true, "The click must keep the focus in the composer")
        }

        function test_chip_ring_digits_and_whole_rows() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = 600
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            applyReply(chat, { state: "ready", models: twelveModels(6), efforts: sixEfforts("high") })
            const name = findByName(chip, "aiModelName", [], false)
            const effort = findByName(chip, "aiModelEffort", [], false)
            const caret = findByName(chip, "aiModelCaret", [], false)
            // The symbol font has its own small digits.
            verify(name.font.family !== "Noto Sans Symbols 2", "Names with digits need the text font")
            verify(effort.font.family !== "Noto Sans Symbols 2")
            chip.forceActiveFocus(Qt.TabFocusReason)
            const ring = chip.background.border.width
            compare(ring, 2)
            const nameLeft = name.mapToItem(chip, 0, 0).x
            verify(nameLeft >= ring + 1, "The focus ring must not touch the first glyph: " + nameLeft)
            const caretRight = caret.mapToItem(chip, caret.width, 0).x
            verify(caretRight <= chip.width - ring - 1, "The focus ring must not touch the arrow: " + caretRight)

            host.width = 368
            waitForPolish(popupLayout)
            wait(20)
            compare(name.truncated, true)
            verify(effort.x - (name.x + name.contentWidth) <= 1.5, "No hole between the elided name and the effort")

            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            const list = findByName(menu, "aiModelList", [], false)
            verify(list.height >= 28)
            compare(list.height % 28, 0, "Only whole rows")
            compare(list.contentY % 28, 0, "The first row is not cut")
        }

        function test_menu_geometry_and_desktop_style_data() {
            return [
                { tag: "348", w: 348, h: 350, pad: 12, menuW: 324, effortH: 184, simpleH: 132, catH: 212, listH: 84 },
                { tag: "368", w: 368, h: 350, pad: 12, menuW: 342, effortH: 184, simpleH: 132, catH: 212, listH: 84 },
                { tag: "600", w: 600, h: 472, pad: 16, menuW: 420, effortH: 200, simpleH: 144, catH: 360, listH: 224 }
            ]
        }

        function test_menu_geometry_and_desktop_style(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            host.width = data.w
            const chat = loadChat(data.h, false)
            chat.transportEnabled = true
            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            const compBox = findByName(chat, "aiComposer", [], false)
            activateWindow()

            // From the chip's left edge, or as far right as the panel's padding lets it.
            const left = () => Math.round(Math.min(chip.mapToItem(chat, 0, 0).x, data.w - data.pad - menu.width))
            const placed = what => {
                const at = menu.background.mapToItem(chat, 0, 0)
                compare(Math.round(at.x), left(), what + " left edge")
                fuzzyCompare(chip.mapToItem(chat, 0, 0).y - at.y - menu.height, 4, 0.5, what + " 4 px above the chip")
            }
            const drawn = Drawing.tokens[chat.theme.dark ? "dark" : "light"]

            // 1. model-effort: padding 8 on all four sides, the drawing's colors.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: threeEfforts("medium") })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            compare(menu.width, data.menuW)
            compare(menu.height, data.effortH)
            placed("model-effort")
            compare(menu.topInset, 0)
            compare(menu.bottomInset, 0)
            compare(menu.leftInset, 0)
            compare(menu.rightInset, 0)
            compare(colorHex(menu.background.color), drawn.raised)
            compare(colorHex(menu.background.border.color), drawn.outline)
            compare(menu.background.border.width, 1)
            compare(menu.background.radius, 12)

            const rows = findAll(menu, n => n.objectName === "aiModelRow", [], [], false)
            compare(rows.length, 2)
            const r0At = rows[0].mapToItem(menu.background, 0, 0)
            compare(r0At.x, 8, "left padding")
            compare(r0At.y, 8 + 24, "top padding (8) + header (24)")
            compare(menu.background.width - (r0At.x + rows[0].width), 8, "right padding 8")
            compare(colorHex(rows[0].color), drawn.bubble, "the chosen model is filled")
            compare(rows[0].border.width, 2, "walked with keys, the focused row has a ring")
            compare(colorHex(rows[0].border.color), drawn.accent)
            const resetBtn = findByName(menu, "aiModelReset", [], false)
            verify(resetBtn !== null)
            const resetBR = resetBtn.mapToItem(menu.background, resetBtn.width, resetBtn.height)
            compare(menu.background.width - resetBR.x, 8, "reset right padding 8")
            compare(menu.background.height - resetBR.y, 8, "bottom padding 8")
            inside(chat, menu, "model-effort at " + data.w)
            keyClick(Qt.Key_Escape)

            // 2. model-simple: no efforts.
            applyReply(chat, { state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: [] })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            compare(menu.width, data.menuW)
            compare(menu.height, data.simpleH)
            keyClick(Qt.Key_Escape)

            // 3. model-many: 12 models, opens at index 9 scrolled into view, opacity rule for offscreen rows.
            applyReply(chat, { state: "ready", model: "gemini-4-m9", models: twelveModels(9), efforts: threeEfforts("medium") })
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            waitForPolish(popupLayout)
            wait(20)
            compare(menu.width, data.menuW)
            compare(menu.height, data.catH)
            placed("model-many")
            const listView = findByName(menu, "aiModelList", [], false)
            verify(listView !== null)
            compare(listView.height, data.listH)
            verify(listView.contentHeight > listView.height, "12 models must scroll")
            compare(menu.focusedModelIndex, 9, "must open at current model index 9")
            const curRow = listView.itemAtIndex(9)
            verify(curRow !== null && curRow.opacity === 1, "current model row 9 must be visible on open")
            verify(curRow.y >= listView.contentY - 0.5 && curRow.y + curRow.height <= listView.contentY + listView.height + 0.5,
                "current model row 9 must be inside viewport")
            const allModelRows = findAll(listView, n => n.objectName === "aiModelRow", [], [], true)
            for (const mr of allModelRows) {
                const offscreen = mr.y >= listView.contentY + listView.height || mr.y + mr.height <= listView.contentY
                if (offscreen)
                    compare(mr.opacity, 0, "offscreen model row must have opacity 0 for software renderer")
            }
            verify(allTexts(menu).indexOf("12 mục") === -1, "the drawing has no count")
            inside(chat, menu, "model-many at " + data.w)
            keyClick(Qt.Key_Escape)

            // 4. At 348x350 with 12 models, 6 efforts, and 3 cards: stays inside panel, list scrolls, rest visible.
            if (data.w === 348) {
                applyReply(chat, { state: "ready", model: "gemini-4-m1", items: threeCards(), models: twelveModels(1), efforts: sixEfforts("high") })
                chip.forceActiveFocus()
                keyClick(Qt.Key_Space)
                tryCompare(menu, "opened", true, 500)
                waitForPolish(popupLayout)
                wait(20)
                inside(chat, menu, "12 models + 6 efforts + 3 cards at 348x350")
                verify(listView.contentHeight > listView.height, "model list must scroll")
                const rReset = findByName(menu, "aiModelReset", [], false)
                const rResetP = rReset.mapToItem(menu.background, 0, 0)
                verify(rResetP.y + rReset.height <= menu.background.height - 7.5, "reset row must stay in view")
                verify(allTexts(menu).indexOf("Mức suy luận") !== -1)
                verify(allTexts(menu).indexOf("Turbo") !== -1)
                keyClick(Qt.Key_Escape)
            }
        }

        function test_glyphs_idle_timers_and_destroy_open_menu() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true
            const chat = loadChat(350, false)
            chat.transportEnabled = true
            applyReply(chat, { state: "ready", model: "gemini-4-m1", models: twelveModels(1), efforts: sixEfforts("medium") })

            // AiGlyph check & lock: absolute commands only, no rect/circle, check strokeWidth 1.8.
            const glyphs = findAll(chat, n => n.objectName === "aiGlyph", [], [], true)
            verify(glyphs.length >= 1)
            for (const gName of ["check", "lock"]) {
                verify(typeof glyphs[0].paths[gName] === "string" && glyphs[0].paths[gName].length > 0, "AiGlyph must define " + gName)
                verify(!/[mlhvcsqtaz]/.test(glyphs[0].paths[gName]), gName + " must use absolute SVG commands only")
                verify(glyphs[0].paths[gName].indexOf("rect") === -1)
            }

            // No running timers when idle (closed or open).
            for (const t of findTimers(chat, [], []))
                verify(!t.running, "no timer may run when idle: " + t.objectName)

            const chip = findByName(chat, "aiModelChip", [], false)
            const menu = findByName(chat, "aiModelMenu", [], true)
            activateWindow()
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500)
            for (const t of findTimers(chat, [], []))
                verify(!t.running, "no timer may run with model menu open: " + t.objectName)

            // Verify check glyph uses strokeWidth 1.8 (scaled).
            const checkGlyphs = findAll(menu, n => n.objectName === "aiGlyph" && n.name === "check", [], [], false)
            verify(checkGlyphs.length >= 1)
            const sp = checkGlyphs[0].data.find(d => d.strokeWidth !== undefined)
            verify(sp !== undefined)
            verify(Math.abs(sp.strokeWidth - (1.8 * checkGlyphs[0].width / 24)) <= 0.01, "check stroke width must be 1.8 * size / 24")

            // Destroy chat with menu open -> zero warnings, zero leaks.
            chatSentinel.createObject(chat)
            overlaySentinel.createObject(menu)
            const overlay = T.Overlay.overlay
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            tryCompare(scene, "destroyedOverlays", 1, 2000)
            if (typeof gc === "function")
                gc()
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "no visible overlay child may leak on destroy")
        }

        function familyModels(cur) {
            return [["gemini-4-hydrogen", "Gemini 4 Hydrogen"], ["claude-sonnet-4-6", "Claude Sonnet 4.6"],
                ["orchestrator-neon", "Orchestrator (Neon)"], ["custom-local-model", "Custom Model"]]
                .map(m => ({ Value: m[0], Name: m[1], Current: cur === m[0] }))
        }
        function fourEfforts(cur) {
            return [["low", "Low"], ["medium", "Medium"], ["high", "High"], ["xhigh", "Extra"]]
                .map(e => ({ Value: e[0], Name: e[1], Current: cur === e[0] }))
        }
        function loadDesktopChat(models, efforts) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true; host.width = 600
            const chat = loadChat(472, false)
            chat.transportEnabled = true; activateWindow()
            const cur = models.find(m => m.Current)
            applyReply(chat, { desktop: true, state: "ready", model: cur ? cur.Value : "", models: models, efforts: efforts })
            return chat
        }
        function glyphPathOf(icon, label) {
            verify(icon !== null && icon.visible && icon.width > 0 && icon.height > 0, label + " must be visible")
            const p = icon.paths && icon.paths[icon.name]
            verify(typeof p === "string" && p.length > 0 && !/[mlhvcsqtaz]/.test(p), label + " must use absolute AiGlyph path")
            return p
        }
        function verifyAscendingBarPaths(paths, label) {
            compare(new Set(paths).size, 4, label + ": 4 distinct bar paths")
            const b = paths.map(p => (p.match(/M/g) || []).length)
            verify(b[0] >= 1 && b[0] < b[1] && b[1] < b[2] && b[2] < b[3] && b[3] >= 4, label + ": 1-4 ascending bars " + JSON.stringify(b))
        }
        function test_desktop_model_family_icons_and_check() {
            const list = familyModels("gemini-4-hydrogen"), chat = loadDesktopChat(list, fourEfforts("medium"))
            const chip = findByName(chat, "aiModelChip", [], false), menu = findByName(chat, "aiModelMenu", [], true)
            mouseClick(chip); tryCompare(menu, "opened", true, 500); waitForPolish(popupLayout)
            const rows = findAll(menu.contentItem, n => n.objectName === "aiModelRow", [], [], false).sort((a, b) => a.index - b.index)
            compare(rows.length, 4)
            const rowPaths = rows.map((row, i) => {
                const icon = findByName(row, "aiModelIcon", [], false), p = glyphPathOf(icon, "row aiModelIcon #" + i)
                const lbl = findAll(row, n => n instanceof Text && String(n.text).length > 0, [], [], false)[0]
                verify(lbl !== undefined && icon.mapToItem(row, icon.width, 0).x <= lbl.mapToItem(row, 0, 0).x + 1)
                compare(findAll(row, n => n.paths !== undefined && n.name === "check", [], [], false).length, i === 0 ? 1 : 0)
                return p
            })
            compare(new Set(rowPaths).size, 4, "Gemini, Claude, Orchestrator and fallback need distinct AiGlyphs")
            keyClick(Qt.Key_Escape); tryCompare(menu, "opened", false, 500)
            for (let i = 0; i < list.length; ++i) {
                applyReply(chat, { desktop: true, state: "ready", model: list[i].Value, models: familyModels(list[i].Value), efforts: fourEfforts("medium") })
                const ci = findByName(chip, "aiModelIcon", [], false), lbl = findByName(chip, "aiModelName", [], false)
                compare(glyphPathOf(ci, "chip aiModelIcon " + list[i].Name), rowPaths[i])
                verify(ci.mapToItem(chip, ci.width, 0).x <= lbl.mapToItem(chip, 0, 0).x + 1)
            }
        }
        function test_desktop_effort_bar_glyphs_and_menu_compat() {
            const chat = loadDesktopChat(twoModels(), fourEfforts("medium"))
            const chip = findByName(chat, "aiModelChip", [], false), menu = findByName(chat, "aiModelMenu", [], true)
            chip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true, 500); waitForPolish(popupLayout)
            verify(allTexts(menu).indexOf("Mức suy luận") !== -1, "model menu must keep effort section")
            const cells = findAll(menu.contentItem, n => n.objectName === "aiEffortCell", [], [], false).sort((a, b) => a.modelData.index - b.modelData.index)
            compare(cells.length, 4)
            verifyAscendingBarPaths(cells.map(cell => {
                const icon = findByName(cell, "aiEffortIcon", [], false), p = glyphPathOf(icon, "cell aiEffortIcon " + cell.modelData.name)
                const lbl = findByName(cell, "aiEffortName", [], false)
                const ri = icon.mapToItem(cell, 0, 0), rl = lbl.mapToItem(cell, 0, 0)
                verify(ri.x + icon.width <= rl.x + 1 || rl.x + lbl.width <= ri.x + 1)
                compare(findAll(cell, n => n.paths !== undefined && n.name === "check", [], [], false).length, cell.modelData.current ? 1 : 0)
                return p
            }), "model menu effort cells")
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ desktop: true, state: "connecting", model: "gemini-4-hydrogen" })) }]
            keyClick(Qt.Key_Down); keyClick(Qt.Key_Down); keyClick(Qt.Key_Right); keyClick(Qt.Key_Right)
            compare(menu.focusZone, "effort"); compare(menu.focusedEffortIndex, 2)
            keyClick(Qt.Key_Return); tryCompare(menu, "opened", false, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500); compare(scene.sentRequests, ["effort:high"])
            finishVerb({ desktop: true, state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: fourEfforts("high") })
        }
        function test_desktop_separate_effort_dropdown_actions_and_locks() {
            const chat = loadDesktopChat(twoModels(), fourEfforts("medium"))
            const modelChip = findByName(chat, "aiModelChip", [], false), effortChip = findByName(chat, "aiEffortChip", [], false)
            verify(effortChip !== null, "desktop with usable efforts must show aiEffortChip")
            const effortMenu = findByName(chat, "aiEffortMenu", [], true)
                || (effortChip.popup && effortChip.popup.objectName === "aiEffortMenu" ? effortChip.popup : null)
                || (T.Overlay.overlay ? findByName(T.Overlay.overlay, "aiEffortMenu", [], true) : null)
            verify(effortMenu !== null, "desktop effort selector must provide aiEffortMenu")
            compare(findByName(modelChip, "aiModelEffort", [], false), null, "desktop model chip must not duplicate effort")
            verify(allTexts(modelChip).every(t => t.indexOf(" · ") === -1 && t.indexOf("Medium") === -1))
            const chipIcon0 = glyphPathOf(findByName(effortChip, "aiEffortIcon", [], false), "aiEffortChip icon")
            verify(allTexts(effortChip).indexOf("Medium") !== -1 && String(effortChip.Accessible.name || "").indexOf("Medium") !== -1)

            const openMenu = () => { mouseClick(effortChip); tryCompare(effortMenu, "opened", true, 500); waitForPolish(popupLayout); waitForRendering(effortMenu.background) }
            const opt = name => findAll(effortMenu.contentItem, n => n instanceof Text && String(n.text).trim() === name, [], [], false)[0]
            openMenu(); inside(chat, effortMenu, "aiEffortMenu")
            const mIcons = findAll(effortMenu.contentItem, n => n.objectName === "aiEffortIcon", [], [], false)
                .sort((a, b) => a.mapToItem(effortMenu.contentItem, 0, 0).y - b.mapToItem(effortMenu.contentItem, 0, 0).y)
            compare(mIcons.length, 4)
            const mPaths = mIcons.map((ic, i) => glyphPathOf(ic, "aiEffortMenu icon #" + i))
            verifyAscendingBarPaths(mPaths, "aiEffortMenu"); compare(chipIcon0, mPaths[1])
            const chks = findAll(effortMenu.contentItem, n => n.paths !== undefined && n.name === "check", [], [], false), med = opt("Medium")
            verify(med !== undefined && chks.length === 1 && Math.abs(chks[0].mapToItem(effortMenu.contentItem, 0, chks[0].height / 2).y - med.mapToItem(effortMenu.contentItem, 0, med.height / 2).y) < 16)

            scene.sentRequests = []; mouseClick(med, med.width / 2, med.height / 2)
            tryCompare(effortMenu, "opened", false, 500); wait(20); compare(scene.sentRequests.length, 0)

            openMenu(); const extra = opt("Extra"); verify(extra !== undefined)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ desktop: true, state: "connecting", model: "gemini-4-hydrogen" })) }]
            mouseClick(extra, extra.width / 2, extra.height / 2)
            tryCompare(effortMenu, "opened", false, 500); tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["effort:xhigh"])
            finishVerb({ desktop: true, state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: fourEfforts("xhigh") })
            compare(scene.sentRequests.filter(r => r.indexOf("effort:") === 0), ["effort:xhigh"])
            verify(allTexts(effortChip).indexOf("Extra") !== -1)
            compare(glyphPathOf(findByName(effortChip, "aiEffortIcon", [], false), "updated aiEffortChip icon"), mPaths[3])

            effortChip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space); tryCompare(effortMenu, "opened", true, 500)
            for (const st of [{ state: "streaming", used: 1 }, { state: "connecting", used: 1 }, { state: "limit", used: 5 }]) {
                applyReply(chat, { desktop: true, state: st.state, used: st.used, model: "gemini-4-hydrogen", models: twoModels(), efforts: fourEfforts("xhigh") })
                compare(effortMenu.opened, false, "aiEffortMenu must close in " + st.state); scene.sentRequests = []
                if (effortChip.visible) {
                    mouseClick(effortChip)
                    if (effortChip.enabled) { effortChip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space) }
                    wait(20)
                }
                compare(effortMenu.opened, false, "locked aiEffortChip must not open in " + st.state)
                compare(scene.sentRequests.filter(r => r.indexOf("effort:") === 0).length, 0)
            }
        }

        function test_desktop_model_icon_before_list_and_unknown_effort() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true; host.width = 366
            const chat = loadChat(350, false)
            chat.transportEnabled = true; activateWindow()
            const chip = findByName(chat, "aiModelChip", [], false)

            // Real desktop lazy idle and known model before Models list arrives: show family icon, no fake effort chip.
            applyReply(chat, { desktop: true, lazy: true, state: "idle", model: "" })
            compare(findByName(chat, "aiEffortChip", [], false), null, "lazy desktop without Efforts must not fake effort chip")
            const lazyIcon = findByName(chip, "aiModelIcon", [], false)
            const lazyPath = glyphPathOf(lazyIcon, "lazy desktop Gemini aiModelIcon")
            const nameLbl = findByName(chip, "aiModelName", [], false)
            verify(lazyIcon.mapToItem(chip, lazyIcon.width, 0).x <= nameLbl.mapToItem(chip, 0, 0).x + 1)

            applyReply(chat, { desktop: true, lazy: true, state: "ready", model: "gemini-4-hydrogen" })
            compare(nameLbl.text, "Hydrogen")
            compare(glyphPathOf(findByName(chip, "aiModelIcon", [], false), "known gemini before list"), lazyPath)

            applyReply(chat, { desktop: true, state: "ready", model: "claude-sonnet-4-6" })
            const preClaudePath = glyphPathOf(findByName(chip, "aiModelIcon", [], false), "known claude before list")
            verify(preClaudePath !== lazyPath, "known claude before list must not use Gemini icon")

            // Match populated catalog family icons, and hide model icon in choose phase.
            applyReply(chat, { desktop: true, state: "ready", model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("medium") })
            compare(glyphPathOf(findByName(chip, "aiModelIcon", [], false), "populated Gemini"), lazyPath)
            applyReply(chat, { desktop: true, state: "ready", model: "claude-sonnet-4-6", models: familyModels("claude-sonnet-4-6"), efforts: fourEfforts("medium") })
            compare(glyphPathOf(findByName(chip, "aiModelIcon", [], false), "populated Claude"), preClaudePath)
            applyReply(chat, { desktop: true, state: "choose", model: "", models: familyModels("none"), efforts: [], notice: "missing" })
            compare(findByName(chip, "aiModelIcon", [], false), null, "choose phase must not show model family icon")
        }

        function test_desktop_unknown_and_unselected_effort_icons() {
            // Capture standard 1-4 ascending effort bar paths, then verify unselected and unknown efforts never imply Medium.
            const chat = loadDesktopChat(twoModels(), fourEfforts("medium"))
            const chip = findByName(chat, "aiModelChip", [], false)
            const effortChip = findByName(chat, "aiEffortChip", [], false)
            const effortMenu = findByName(chat, "aiEffortMenu", [], true)
            const modelMenu = findByName(chat, "aiModelMenu", [], true)
            mouseClick(effortChip); tryCompare(effortMenu, "opened", true, 500); waitForPolish(popupLayout)
            const stdPaths = findAll(effortMenu.contentItem, n => n.objectName === "aiEffortIcon", [], [], false)
                .sort((a, b) => a.mapToItem(effortMenu.contentItem, 0, 0).y - b.mapToItem(effortMenu.contentItem, 0, 0).y)
                .map((ic, i) => glyphPathOf(ic, "std effort #" + i))
            keyClick(Qt.Key_Escape); tryCompare(effortMenu, "opened", false, 500)

            const unselected = [{ Value: "low", Name: "Low", Current: false }, { Value: "high", Name: "High", Current: false }]
            applyReply(chat, { desktop: true, state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: unselected })
            verify(effortChip.visible, "unselected 2+ effort catalog must still show aiEffortChip")
            const nonePath = glyphPathOf(findByName(effortChip, "aiEffortIcon", [], false), "unselected aiEffortIcon")
            verify(stdPaths.indexOf(nonePath) === -1, "unselected effort icon must not imply Medium or any 1-4 level bar")
            verify(String(effortChip.Accessible.name || "").indexOf("Medium") === -1)

            const unknownEfforts = [{ Value: "low", Name: "Low", Current: false }, { Value: "turbo", Name: "Turbo", Current: true }]
            applyReply(chat, { desktop: true, state: "ready", model: "gemini-4-hydrogen", models: twoModels(), efforts: unknownEfforts })
            const unkPath = glyphPathOf(findByName(effortChip, "aiEffortIcon", [], false), "unknown effort chip icon")
            verify(stdPaths.indexOf(unkPath) === -1, "unknown effort icon must not imply Medium or any 1-4 level bar")

            mouseClick(effortChip); tryCompare(effortMenu, "opened", true, 500); waitForPolish(popupLayout)
            const turboRow = findAll(effortMenu.contentItem, n => n.objectName === "aiEffortRow" && n.name === "Turbo", [], [], false)[0]
            verify(turboRow !== undefined)
            compare(glyphPathOf(findByName(turboRow, "aiEffortIcon", [], false), "unknown effort menu icon"), unkPath)
            keyClick(Qt.Key_Escape); tryCompare(effortMenu, "opened", false, 500)

            mouseClick(chip); tryCompare(modelMenu, "opened", true, 500); waitForPolish(popupLayout)
            const turboCell = findAll(modelMenu.contentItem, n => n.objectName === "aiEffortCell" && n.modelData.name === "Turbo", [], [], false)[0]
            verify(turboCell !== undefined)
            compare(glyphPathOf(findByName(turboCell, "aiEffortIcon", [], false), "unknown model-menu effort icon"), unkPath)
            keyClick(Qt.Key_Escape); tryCompare(modelMenu, "opened", false, 500)
        }

        function test_desktop_effort_tooltip_keyboard_and_model_switch() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            scene.holdReplies = true; host.width = 260
            const chat = loadChat(300, false)
            chat.transportEnabled = true; activateWindow()
            applyReply(chat, { desktop: true, state: "ready", model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("medium") })
            const modelChip = findByName(chat, "aiModelChip", [], false)
            const effortChip = findByName(chat, "aiEffortChip", [], false)
            const effortMenu = findByName(chat, "aiEffortMenu", [], true)
            verify(effortChip !== null && effortChip.visible)
            compare(allTexts(effortChip).length, 0, "narrow aiEffortChip must collapse to icon-only")
            verify(effortChip.tip !== undefined && effortChip.tip !== null, "collapsed aiEffortChip must expose an accessible tooltip")
            effortChip.hoverEnabled = true
            const rest = () => mouseMove(effortChip, effortChip.width / 2, effortChip.height / 2)
            const leave = () => { mouseMove(chat, 8, 20); wait(20) }

            // Hover shows level inside panel without covering chip, hides when menu opens, and never sticks.
            leave(); rest()
            tryCompare(effortChip.tip, "visible", true, 700, "hovering collapsed effort chip must show tooltip")
            verify(String(effortChip.tip.text).indexOf("Medium") !== -1, "effort tooltip must name current level: " + effortChip.tip.text)
            const tipAt = effortChip.tip.background.mapToItem(chat, 0, 0)
            const chipAt = effortChip.mapToItem(chat, 0, 0)
            verify(tipAt.x >= -0.5 && tipAt.x + effortChip.tip.width <= chat.width + 0.5 && tipAt.y >= -0.5, "effort tooltip must fit inside chat")
            verify(tipAt.y + effortChip.tip.height <= chipAt.y + 0.5, "effort tooltip must sit above effort chip without overlap")

            mouseClick(effortChip); tryCompare(effortMenu, "opened", true, 500)
            compare(effortChip.tip.visible, false, "effort tooltip must hide when effort menu opens")
            keyClick(Qt.Key_Escape); tryCompare(effortMenu, "opened", false, 500)
            wait(600); compare(effortChip.tip.visible, false, "effort tooltip must not stick after closing menu")
            mouseMove(effortChip, effortChip.width / 2 + 2, effortChip.height / 2)
            wait(600); compare(effortChip.tip.visible, false, "moving inside effort chip must not revive suppressed tooltip")
            leave(); rest()
            tryCompare(effortChip.tip, "visible", true, 700, "leaving and returning must show effort tooltip again")
            applyReply(chat, { desktop: true, state: "streaming", used: 1, model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("medium") })
            compare(effortChip.tip.visible, false, "locking effort chip must clear tooltip")

            // Keyboard Tab onto collapsed effort chip shows tooltip immediately, Space opens & hides it, keys pick exact effort.
            applyReply(chat, { desktop: true, state: "ready", model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("medium") })
            leave(); findComposer(chat, []).forceActiveFocus()
            effortChip.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(effortChip.tip, "visible", true, 200, "Tab focus on collapsed effort chip must show tooltip")
            keyClick(Qt.Key_Space); tryCompare(effortMenu, "opened", true, 500)
            compare(effortChip.tip.visible, false, "opening effort menu by key must hide tooltip")
            compare(effortMenu.current, 1)
            keyClick(Qt.Key_Down); compare(effortMenu.current, 2)
            keyClick(Qt.Key_Up); compare(effortMenu.current, 1)
            keyClick(Qt.Key_Tab); compare(effortMenu.current, 2)
            keyClick(Qt.Key_Backtab); compare(effortMenu.current, 1)
            keyClick(Qt.Key_Down); compare(effortMenu.current, 2)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ desktop: true, state: "connecting", model: "gemini-4-hydrogen" })) }]
            keyClick(Qt.Key_Return); tryCompare(effortMenu, "opened", false, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500)
            compare(scene.sentRequests, ["effort:high"])
            finishVerb({ desktop: true, state: "ready", model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("high") })
            verify(String(effortChip.tip.text).indexOf("High") !== -1)

            // Keyboard-open then pointer-click a row must return focus to composer.
            effortChip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space)
            tryCompare(effortMenu, "opened", true, 500); waitForPolish(popupLayout)
            const lowRow = findAll(effortMenu.contentItem, n => n.objectName === "aiEffortRow" && n.name === "Low", [], [], false)[0]
            verify(lowRow !== undefined)
            scene.sentRequests = []
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(replyObjJson({ desktop: true, state: "connecting", model: "gemini-4-hydrogen" })) }]
            verify(effortMenu.height >= 4 * 28, "re-opened effort menu after list refresh must keep full height, got " + effortMenu.height)
            mouseClick(lowRow); tryCompare(effortMenu, "opened", false, 500)
            tryVerify(() => scene.sentRequests.length === 1, 500); compare(scene.sentRequests, ["effort:low"])
            tryCompare(findComposer(chat, []), "activeFocus", true, 500, "clicking effort row after key-open must focus composer")
            finishVerb({ desktop: true, state: "ready", model: "gemini-4-hydrogen", models: familyModels("gemini-4-hydrogen"), efforts: fourEfforts("low") })

            // Switching to a model with 1 effort closes open effort menu, hides chip, and updates model icon.
            const geminiPath = glyphPathOf(findByName(modelChip, "aiModelIcon", [], false), "before model switch")
            effortChip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space); tryCompare(effortMenu, "opened", true, 500)
            applyReply(chat, { desktop: true, state: "ready", model: "claude-sonnet-4-6", models: familyModels("claude-sonnet-4-6"),
                efforts: [{ Value: "medium", Name: "Medium", Current: true }] })
            compare(effortMenu.opened, false, "switching to single-effort model must close effort menu")
            compare(effortChip.visible, false, "single-effort model must hide effort chip")
            verify(glyphPathOf(findByName(modelChip, "aiModelIcon", [], false), "after model switch") !== geminiPath)
        }
    }
}
