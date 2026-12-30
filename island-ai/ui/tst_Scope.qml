import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtQuick.Window
import QtTest
import "AiDraft.js" as AiDraft

// Pure-chat desktop contract: retired Agent/scope controls ("Máy này · Project · Remote",
// scope popup, locked Auto/Ask Review, and idle blank row) stay absent across sizes,
// payloads, transitions, streaming, and editing, while non-desktop simulated review,
// safety notice, streaming "Dừng" text button, stop icon/focus, keyboard, menus, and draft stay intact.
Item {
    id: scene
    width: 640
    height: 840

    property var sent: []
    property var world: ({})
    property var turns: ({})

    Loader { id: loader; width: 366; height: 350 }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    function reply(req) {
        if (turns[req]) {
            world = Object.assign({}, world, turns[req])
            for (const k in turns[req]) {
                if (turns[req][k] === undefined)
                    delete world[k]
            }
        }
        const state = Object.assign({
            State: "idle",
            Used: 0,
            Model: "gemini-4-hydrogen",
            View: 1,
            Rev: 0,
            Run: "a".repeat(32),
            Lazy: true,
            Unlimited: true,
            Desktop: true,
            Items: []
        }, world)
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
            Qt.callLater(() => {
                const call = replyObj.createObject(scene, { value: scene.reply(req) })
                resolve(call)
            })
        }
    })

    TestCase {
        id: tc
        name: "Scope"
        when: windowShown

        readonly property string safetyNotice: "Chạy trong môi trường cách ly, không dùng công cụ."
        readonly property string autoDemoNotice: "Auto chỉ minh họa · Công cụ bị khóa"

        readonly property var defaultLocks: ({
            Agent: "unverified",
            Project: "project-id-unsupported",
            ForkProject: "project-id-unsupported",
            Remote: "per-chat-unsupported",
            CLIHistory: "unverified"
        })

        readonly property var sampleModels: ([
            { Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
            { Value: "gemini-4-carbon", Name: "Gemini 4 Carbon", Current: false }
        ])

        readonly property var sampleEfforts: ([
            { Value: "medium", Name: "Medium", Current: true },
            { Value: "high", Name: "High", Current: false }
        ])

        function init() {
            AiDraft.clear()
            scene.sent = []
            scene.world = ({})
            scene.turns = ({})
            loader.visible = true
            loader.width = 366
            loader.height = 350
        }

        function cleanup() {
            loader.visible = true
            loader.setSource("")
            wait(0)
            AiDraft.clear()
        }

        function waitLayout(item) {
            waitForPolish(item)
            wait(30)
            tryVerify(() => !isPolishScheduled(item), 1000)
        }

        function loadChat(w, h, dark, extraWorld) {
            scene.world = Object.assign({
                State: "ready",
                Desktop: true,
                Lazy: true,
                Unlimited: true,
                Source: "isolated",
                Locks: defaultLocks
            }, extraWorld || ({}))
            loader.width = w
            loader.height = h
            loader.setSource("TrialChat.qml", {
                sessionBus: scene.fakeBus,
                availableHeight: h
            })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
            verify(chat !== null, "TrialChat must load")
            const bg = dark ? "#161a22" : "#f5f7fa"
            const fg = dark ? "#f2f5fa" : "#141c2b"
            chat.palette.window = bg
            chat.palette.base = bg
            chat.palette.windowText = fg
            chat.palette.text = fg
            tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
            waitLayout(chat)
            return chat
        }

        function childLists(node) {
            if (!node || typeof node !== "object")
                return []
            return [
                ("contentItem" in node && node.contentItem) ? [node.contentItem] : null,
                ("indicator" in node && node.indicator) ? [node.indicator] : null,
                ("contentData" in node) ? node.contentData : null,
                ("data" in node) ? node.data : null,
                ("children" in node) ? node.children : null
            ]
        }

        function findAllInTree(node, name, includeHidden, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (!includeHidden && node.visible === false)
                return out
            if (node.objectName === name)
                out.push(node)
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i)
                    findAllInTree(list[i], name, includeHidden, out, seen)
            }
            return out
        }

        function isShownIn(item, ancestor) {
            if (!item || item.visible === false)
                return false
            for (let p = item.parent; p && p !== ancestor; p = p.parent) {
                if (p.visible === false)
                    return false
            }
            return true
        }

        function findObj(root, name) {
            if (!root)
                return null
            const direct = findChild(root, name)
            if (direct)
                return direct
            const hits = findAllInTree(root, name, true, [], [])
            return hits.length > 0 ? hits[0] : null
        }

        function findVisible(root, name) {
            if (!root)
                return null
            const hits = findAllInTree(root, name, false, [], [])
            if (hits.length > 0)
                return hits[0]
            const direct = findChild(root, name)
            if (direct && isShownIn(direct, root))
                return direct
            return null
        }

        function findAllVisible(root, name) {
            return root ? findAllInTree(root, name, false, [], []) : []
        }

        function findScopePopup(chat) {
            return findObj(chat, "aiScopePopup")
                || (T.Overlay.overlay ? findObj(T.Overlay.overlay, "aiScopePopup") : null)
        }

        function findScopeExplanation(chat, popup) {
            return (popup ? findVisible(popup, "aiScopeExplanation") : null)
                || findVisible(chat, "aiScopeExplanation")
                || (T.Overlay.overlay ? findVisible(T.Overlay.overlay, "aiScopeExplanation") : null)
        }

        function panelOf(chat) {
            const list = findObj(chat, "transcript")
            let p = list ? list.parent : null
            while (p && p.blockCount === undefined)
                p = p.parent
            return p
        }

        function findComposer(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node instanceof TextEdit && !node.readOnly)
                return node
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i) {
                    const hit = findComposer(list[i], seen)
                    if (hit)
                        return hit
                }
            }
            return null
        }

        function collectVisibleTexts(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1 || node.visible === false)
                return out
            seen.push(node)
            if (node instanceof Text && String(node.text).length > 0)
                out.push(node)
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i)
                    collectVisibleTexts(list[i], out, seen)
            }
            return out
        }

        function collectControls(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1 || node.visible === false)
                return out
            seen.push(node)
            if (node instanceof T.ComboBox || node instanceof T.Switch || node instanceof T.CheckBox
                    || node instanceof T.TextField || node instanceof T.TextArea
                    || node instanceof T.AbstractButton || node instanceof T.Control)
                out.push(node)
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i)
                    collectControls(list[i], out, seen)
            }
            return out
        }

        function findActionButtons(root, label, excludeItems) {
            const out = []
            const seen = []
            const excluded = excludeItems || []
            function walk(n) {
                if (!n || seen.indexOf(n) !== -1 || n.visible === false
                        || (n.opacity !== undefined && n.opacity <= 0))
                    return
                seen.push(n)
                const isButton = n.down !== undefined && typeof n.clicked === "function"
                if (isButton && excluded.indexOf(n) === -1 && n.width > 0 && n.height > 0) {
                    const labels = collectVisibleTexts(n, [], []).map(t => String(t.text).trim()).filter(s => s.length > 0)
                    const matched = labels.length > 0
                        ? labels.indexOf(label) !== -1
                        : String(n.text || "").trim() === label
                    if (matched)
                        out.push(n)
                }
                const lists = childLists(n)
                for (let l = 0; l < lists.length; ++l) {
                    const list = lists[l]
                    for (let i = 0; list && i < list.length; ++i)
                        walk(list[i])
                }
            }
            walk(root)
            return out
        }

        function findStopTextAction(chat) {
            const sendBtn = findObj(chat, "aiSend")
            const stopBeside = findObj(chat, "aiStopBeside")
            const list = findActionButtons(chat, "Dừng", [sendBtn, stopBeside])
            return list.length > 0 ? list[0] : null
        }

        function findEditAction(chat, label) {
            const strip = findVisible(chat, "aiEditStrip")
            if (!strip)
                return null
            const list = findActionButtons(strip, label, [])
            return list.length > 0 ? list[0] : null
        }

        function isPopupOpen(popup) {
            if (!popup)
                return false
            if ("opened" in popup)
                return Boolean(popup.opened || popup.visible)
            return Boolean(popup.visible)
        }

        function rectIn(item, ref) {
            const p = item.mapToItem(ref, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height, r: p.x + item.width, b: p.y + item.height }
        }

        function rectsOverlap(a, b) {
            return a.x < b.r - 0.5 && b.x < a.r - 0.5 && a.y < b.b - 0.5 && b.y < a.b - 0.5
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

        function effectiveBg(item, fallback) {
            for (let cur = item; cur; cur = cur.parent) {
                if ("background" in cur && cur.background && cur.background.color && cur.background.color.a > 0.01) {
                    const c = cur.background.color
                    return Qt.rgba(c.r * c.a + fallback.r * (1 - c.a),
                                   c.g * c.a + fallback.g * (1 - c.a),
                                   c.b * c.a + fallback.b * (1 - c.a), 1)
                }
                if (cur instanceof Rectangle && cur.color && cur.color.a > 0.01) {
                    const c = cur.color
                    return Qt.rgba(c.r * c.a + fallback.r * (1 - c.a),
                                   c.g * c.a + fallback.g * (1 - c.a),
                                   c.b * c.a + fallback.b * (1 - c.a), 1)
                }
            }
            return fallback
        }

        function desktopReviewControls(chat) {
            const compBox = findVisible(chat, "aiComposer")
            const modelChip = compBox ? findVisible(compBox, "aiModelChip") : null
            if (!modelChip || !modelChip.parent)
                return []
            // Desktop adds aiEffortChip and aiQuickActionBtn beside aiModelChip; non-desktop keeps only aiReviewMode.
            const known = chat.desktop
                ? ["aiAttach", "aiModelChip", "aiEffortChip", "aiQuickActionBtn", "aiMic", "aiStopBeside", "aiSend"]
                : ["aiAttach", "aiModelChip", "aiMic", "aiStopBeside", "aiSend"]
            const out = []
            const kids = modelChip.parent.children
            for (let i = 0; i < kids.length; ++i) {
                const c = kids[i]
                if (c && c.visible === true && c.width > 0 && c.height > 0
                        && known.indexOf(c.objectName) === -1)
                    out.push(c)
            }
            return out
        }

        function verifyNoRawMetadata(nodes, forbidden, tag) {
            let combined = ""
            for (let i = 0; i < nodes.length; ++i) {
                if (!nodes[i])
                    continue
                combined += "\n" + collectVisibleTexts(nodes[i], [], []).map(t => String(t.text)).join("\n")
            }
            for (let i = 0; i < forbidden.length; ++i) {
                verify(combined.indexOf(forbidden[i]) === -1,
                    tag + ": raw helper metadata '" + forbidden[i] + "' must not appear in UI text")
            }
        }

        function verifyNoRemovedScopeUi(chat, tag, allowNonDesktopReview) {
            compare(findVisible(chat, "aiScopeMachine"), null, tag + ": Máy này control must be absent")
            compare(findVisible(chat, "aiScopeProject"), null, tag + ": Project control must be absent")
            compare(findVisible(chat, "aiScopeRemote"), null, tag + ": Remote control must be absent")
            compare(findVisible(chat, "aiDesktopReviewLock"), null, tag + ": locked Auto / Ask Review control must be absent")

            const popup = findScopePopup(chat)
            verify(!isPopupOpen(popup), tag + ": scope popup must never open")
            compare(findScopeExplanation(chat, popup), null, tag + ": scope explanation must be absent")

            const forbiddenSubs = [
                "Máy này", "Project", "Remote", "Chat cách ly", "Agent đang tắt",
                "Chưa hỗ trợ chọn Project", "Chưa hỗ trợ kết nối riêng", "Auto / Ask"
            ]
            if (!allowNonDesktopReview)
                forbiddenSubs.push("Ask Review")

            const texts = collectVisibleTexts(chat, [], []).map(t => String(t.text).trim())
            for (let i = 0; i < texts.length; ++i) {
                const s = texts[i]
                verify(s !== "·", tag + ": stray scope separator dot must not remain visible")
                for (let j = 0; j < forbiddenSubs.length; ++j) {
                    verify(s.indexOf(forbiddenSubs[j]) === -1,
                        tag + ": removed UI text '" + forbiddenSubs[j] + "' must not appear, got '" + s + "'")
                }
                if (!allowNonDesktopReview) {
                    verify(!/\bAuto\b/.test(s),
                        tag + ": removed Auto mode text must not appear on desktop, got '" + s + "'")
                }
            }

            const controls = collectControls(chat, [], [])
            for (let i = 0; i < controls.length; ++i) {
                const ctrl = controls[i]
                const a11y = ((ctrl.Accessible && ctrl.Accessible.name ? String(ctrl.Accessible.name) : "") + " "
                    + (ctrl.Accessible && ctrl.Accessible.description ? String(ctrl.Accessible.description) : "")).trim()
                if (a11y.length === 0)
                    continue
                for (let j = 0; j < forbiddenSubs.length; ++j) {
                    verify(a11y.indexOf(forbiddenSubs[j]) === -1,
                        tag + ": removed accessible label '" + forbiddenSubs[j] + "' must not appear, got '" + a11y + "'")
                }
                if (!allowNonDesktopReview) {
                    verify(!/\bAuto\b|Chế độ duyệt/.test(a11y),
                        tag + ": review mode accessible text must not appear on desktop, got '" + a11y + "'")
                }
            }
        }

        function verifyNoReviewControlOnDesktop(chat, tag, checkTools) {
            compare(chat.autoDemo, false, tag + ": desktop must never activate simulated Auto mode")
            compare(findVisible(chat, "aiDesktopReviewLock"), null, tag + ": aiDesktopReviewLock must be absent")
            const review = findObj(chat, "aiReviewMode")
            if (review !== null) {
                compare(review.visible, false, tag + ": simulated aiReviewMode must stay hidden")
                compare(review.enabled, false, tag + ": simulated aiReviewMode must stay disabled")
                compare(review.width, 0, tag + ": simulated aiReviewMode must take zero width")
                compare(review.activeFocusOnTab, false, tag + ": simulated aiReviewMode must not take Tab focus")
                compare(review.focusPolicy, Qt.NoFocus, tag + ": simulated aiReviewMode focusPolicy must be Qt.NoFocus")
                verify(review.Accessible.ignored === true || review.Accessible.role === Accessible.NoRole,
                    tag + ": hidden aiReviewMode must have no interactive accessible role")
                verify(!review.popup.opened && !review.popup.visible, tag + ": simulated aiReviewMode popup must stay closed")
            }

            const compBox = findVisible(chat, "aiComposer")
            if (!compBox)
                return review
            compare(desktopReviewControls(chat).length, 0,
                tag + ": desktop must show no review-mode control beside aiModelChip")

            if (checkTools) {
                const attach = findVisible(compBox, "aiAttach")
                const modelChip = findVisible(compBox, "aiModelChip")
                const sendBtn = findVisible(compBox, "aiSend")
                verify(attach && modelChip && sendBtn, tag + ": composer tools must be visible")
                const micBtn = findVisible(compBox, "aiMic")
                const stopBeside = findVisible(compBox, "aiStopBeside")
                const rA = rectIn(attach, compBox)
                const rMo = rectIn(modelChip, compBox)
                const rS = rectIn(sendBtn, compBox)
                const rRight = rectIn(stopBeside || micBtn || sendBtn, compBox)
                const effortChip = findVisible(compBox, "aiEffortChip")
                const quickBtn = findVisible(compBox, "aiQuickActionBtn")
                verify(quickBtn !== null && quickBtn.width > 0 && quickBtn.height > 0,
                    tag + ": desktop must expose visible aiQuickActionBtn")
                verify(String(quickBtn.Accessible.name || "").indexOf("Tác vụ") !== -1,
                    tag + ": aiQuickActionBtn must expose accessible 'Tác vụ' name, got '" + quickBtn.Accessible.name + "'")
                const rQuick = rectIn(quickBtn, compBox)
                if (effortChip) {
                    const rEff = rectIn(effortChip, compBox)
                    verify(rMo.r <= rEff.x + 0.5 && rEff.r <= rQuick.x + 0.5 && rQuick.r <= rRight.x + 0.5,
                        tag + ": aiEffortChip and aiQuickActionBtn must sit between aiModelChip and right buttons without overlap")
                } else {
                    verify(rMo.r <= rQuick.x + 0.5 && rQuick.r <= rRight.x + 0.5,
                        tag + ": aiQuickActionBtn must sit between aiModelChip and right buttons without overlap")
                }
                verify(rA.r <= rMo.x + 0.5 && rMo.r <= rRight.x + 0.5 && rS.r <= compBox.width + 0.5,
                    tag + ": attach, model chip and right buttons must stay ordered without overlap")

                const minModelW = chat.width >= 520 ? 140 : (chat.width >= 366 ? 110 : 76)
                verify(modelChip.width >= minModelW,
                    tag + ": aiModelChip must keep usable width at " + chat.width + "px (got " + modelChip.width + ")")
                const modelNameLbl = findVisible(modelChip, "aiModelName")
                verify(modelNameLbl !== null && modelNameLbl.width >= 40 && String(modelNameLbl.text).trim().length > 0,
                    tag + ": aiModelName must keep usable text (>=40px), got w=" + (modelNameLbl ? modelNameLbl.width : -1))
                if (chat.width >= 544) {
                    verify(!modelNameLbl.truncated && modelNameLbl.paintedWidth <= modelNameLbl.width + 1,
                        tag + ": aiModelName must not truncate at " + chat.width + "px")
                }
            }
            return review
        }

        function verifyNoIdleBlankRow(chat, tag) {
            compare(findVisible(chat, "aiScopeBar"), null, tag + ": idle view must not show aiScopeBar")
            compare(findStopTextAction(chat), null, tag + ": idle view must not show Dừng text button")
            const compBox = findVisible(chat, "aiComposer")
            verify(compBox !== null, tag + ": expected visible aiComposer")
            const attachStrip = findVisible(chat, "aiStrip")
            const above = findVisible(chat, "aiEditStrip")
                || findVisible(chat, "aiStatusStrip")
                || findVisible(chat, "aiDockNotice")
                || (attachStrip && attachStrip.height > 0 ? attachStrip : null)
                || panelOf(chat)
            verify(above !== null, tag + ": expected layout item above aiComposer")
            const rAbove = rectIn(above, chat)
            const rComp = rectIn(compBox, chat)
            const gap = rComp.y - rAbove.b
            verify(gap >= -0.5 && gap <= chat.theme.gap + 4,
                tag + ": idle view must not leave a blank row above aiComposer (gap="
                + gap.toFixed(1) + ", max=" + (chat.theme.gap + 4) + ")")
        }

        function verifySafetyNotice(chat, tag, checkContrast) {
            const topNotice = findVisible(chat, "aiTopNoticeText")
            verify(topNotice !== null, tag + ": desktop safety notice must remain visible")
            compare(String(topNotice.text), safetyNotice, tag + ": safety notice copy must stay intact")
            verify(!topNotice.truncated, tag + ": safety notice must not truncate")
            const rn = rectIn(topNotice, chat)
            verify(rn.x >= -0.5 && rn.r <= chat.width + 0.5, tag + ": safety notice must fit inside chat width")
            if (checkContrast) {
                const bg = effectiveBg(topNotice, chat.theme.panel)
                const ratio = contrast(topNotice.color, bg)
                verify(ratio >= 4.5, tag + ": safety notice contrast must be >= 4.5, got " + ratio.toFixed(2))
            }
        }

        function clickPencil(chat, index) {
            const bubbles = findAllVisible(chat, "userBubble")
            verify(index < bubbles.length, "userBubble index out of range")
            const bubble = bubbles[index]
            panelOf(chat).ensureItemVisible(bubble)
            mouseMove(scene, 0, 0)
            waitForPolish(chat)
            mouseMove(bubble, Math.floor(bubble.width / 2), Math.floor(bubble.height / 2))
            const row = bubble.parent ? bubble.parent.parent : chat
            tryVerify(() => findAllVisible(row, "editMessage").length === 1, 500)
            mouseClick(findAllVisible(row, "editMessage")[0])
        }

        function test_desktop_pure_chat_layout_and_absence_data() {
            return [
                { tag: "260x300-dark-narrow", w: 260, h: 300, dark: true, mic: false },
                { tag: "300x320-light-small", w: 300, h: 320, dark: false, mic: true },
                { tag: "300x320-dark-small", w: 300, h: 320, dark: true, mic: false },
                { tag: "366x350-light", w: 366, h: 350, dark: false, mic: false },
                { tag: "366x350-dark", w: 366, h: 350, dark: true, mic: true },
                { tag: "442x350-light", w: 442, h: 350, dark: false, mic: true },
                { tag: "544x472-dark", w: 544, h: 472, dark: true, mic: true },
                { tag: "600x800-light", w: 600, h: 800, dark: false, mic: false },
                { tag: "600x800-dark", w: 600, h: 800, dark: true, mic: true }
            ]
        }

        function test_desktop_pure_chat_layout_and_absence(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(data.w, data.h, data.dark, {
                CanRecord: data.mic,
                Models: sampleModels,
                Efforts: sampleEfforts
            })
            compare(chat.desktop, true)
            compare(chat.phase, "ready")
            compare(chat.note, "")
            compare(chat.theme.dark, data.dark)

            const header = findVisible(chat, "aiHeader")
            const compBox = findVisible(chat, "aiComposer")
            const composer = findComposer(chat, [])
            const attach = findVisible(compBox, "aiAttach")
            const modelChip = findVisible(compBox, "aiModelChip")
            const sendBtn = findVisible(compBox, "aiSend")
            verify(header && compBox && composer && attach && modelChip && sendBtn,
                data.tag + ": header and composer controls must remain visible")

            verifyNoRemovedScopeUi(chat, data.tag, false)
            verifyNoReviewControlOnDesktop(chat, data.tag, true)
            verifyNoIdleBlankRow(chat, data.tag)
            verifySafetyNotice(chat, data.tag, true)

            const rComp = rectIn(compBox, chat)
            verify(rComp.b <= chat.height + 0.5, data.tag + ": aiComposer must stay inside chat")
            verify(composer.width >= 200 && composer.height >= 20,
                data.tag + ": composer must keep usable area, got " + composer.width + "x" + composer.height)
            if (data.mic) {
                const micBtn = findVisible(compBox, "aiMic")
                verify(micBtn !== null && micBtn.width > 0 && micBtn.height > 0,
                    data.tag + ": aiMic must stay visible when mic is available")
            }
        }

        function test_legacy_and_unknown_payloads_stay_pure_chat_data() {
            return [
                {
                    tag: "legacy-missing-keys",
                    world: { Desktop: true, Source: undefined, Locks: undefined },
                    forbidden: ["undefined", "null", "isolated", "unverified"]
                },
                {
                    tag: "default-helper-locks",
                    world: { Desktop: true, Source: "isolated", Locks: defaultLocks },
                    forbidden: ["isolated", "unverified", "project-id-unsupported", "per-chat-unsupported", "CLIHistory", "ForkProject"]
                },
                {
                    tag: "unknown-lock-codes",
                    world: {
                        Desktop: true,
                        Source: "unknown-source-x",
                        Locks: {
                            Agent: "version-unknown",
                            Project: "raw-project-code-99",
                            ForkProject: "raw-fork-88",
                            Remote: "raw-remote-77",
                            CLIHistory: "raw-cli-66",
                            Extra: "raw-extra-55"
                        }
                    },
                    forbidden: ["unknown-source-x", "version-unknown", "raw-project-code-99", "raw-fork-88", "raw-remote-77", "raw-cli-66", "raw-extra-55"]
                },
                {
                    tag: "empty-permissive-flags",
                    world: {
                        Desktop: true,
                        Source: "native",
                        Locks: { Agent: "", Project: "", ForkProject: "", Remote: "", CLIHistory: "" }
                    },
                    forbidden: ["native", "isolated", "unverified"]
                }
            ]
        }

        function test_legacy_and_unknown_payloads_stay_pure_chat(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const extra = Object.assign({}, data.world)
            if (extra.Source === undefined)
                delete extra.Source
            if (extra.Locks === undefined)
                delete extra.Locks
            scene.world = Object.assign({
                State: "ready",
                Lazy: true,
                Unlimited: true,
                Models: sampleModels,
                Efforts: sampleEfforts
            }, extra)
            loader.width = 480
            loader.height = 420
            loader.setSource("TrialChat.qml", { sessionBus: scene.fakeBus, availableHeight: 420 })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
            tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
            waitLayout(chat)

            compare(chat.phase, "ready", data.tag + ": helper metadata must not trigger protocol error")
            compare(chat.note, "", data.tag + ": no error note expected")
            compare(chat.desktop, true)

            verifyNoRemovedScopeUi(chat, data.tag, false)
            verifyNoReviewControlOnDesktop(chat, data.tag, true)
            verifyNoIdleBlankRow(chat, data.tag)
            verifyNoRawMetadata([chat], data.forbidden, data.tag)
            verifySafetyNotice(chat, data.tag, false)

            // Pure chat send works regardless of legacy, unknown, or permissive payload fields.
            const composer = findComposer(chat, [])
            verify(composer !== null)
            scene.sent = []
            composer.forceActiveFocus()
            composer.text = "Tin nhắn thuần chat"
            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sent.some(r => r.indexOf("turn:") === 0), 2000)
            const turnReq = scene.sent.find(r => r.indexOf("turn:") === 0)
            compare(JSON.parse(turnReq.slice(5)).Text, "Tin nhắn thuần chat")
        }

        function test_desktop_streaming_and_editing_pure_chat_stop_and_focus_data() {
            return [
                { tag: "300x320-dark-small", w: 300, h: 320, dark: true, mic: false },
                { tag: "366x350-light", w: 366, h: 350, dark: false, mic: true },
                { tag: "544x472-dark", w: 544, h: 472, dark: true, mic: true }
            ]
        }

        function test_desktop_streaming_and_editing_pure_chat_stop_and_focus(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chatId = "b".repeat(32)
            const blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Câu đầu", Message: 2, Editable: true }
            ]
            scene.turns["cancel"] = { State: "ready", Live: "" }
            scene.turns['edit:{"Chat":"' + chatId + '","Message":2}'] = {
                Editing: { Message: 2, Text: "Câu đầu", Files: false }
            }
            scene.turns["edit-end"] = { Editing: undefined }

            const chat = loadChat(data.w, data.h, data.dark, {
                State: "streaming",
                Chat: chatId,
                Live: chatId,
                Access: "open",
                CanEdit: true,
                CanQueue: true,
                CanRecord: data.mic,
                Turn: { Token: "t1", State: "sent" },
                Models: sampleModels,
                Efforts: sampleEfforts,
                Blocks: blocks
            })
            const composer = findComposer(chat, [])
            const header = findVisible(chat, "aiHeader")
            const compBox = findVisible(chat, "aiComposer")
            verify(composer && header && compBox)
            compare(chat.phase, "streaming")

            // 1. Streaming (idle composer): no scope/review controls, round Stop + visible "Dừng" text button.
            verifyNoRemovedScopeUi(chat, data.tag + "/streaming-idle", false)
            verifyNoReviewControlOnDesktop(chat, data.tag + "/streaming-idle", true)
            const sendBtn = findVisible(compBox, "aiSend")
            compare(sendBtn.showStopButton, true, data.tag + ": round Stop stays available while streaming")
            compare(sendBtn.Accessible.name, "Dừng trả lời")
            verify(findVisible(sendBtn, "aiStopGlyph") !== null, data.tag + ": stop icon must stay visible on aiSend")

            let stopText = findStopTextAction(chat)
            verify(stopText !== null && stopText.enabled && stopText !== sendBtn,
                data.tag + ": visible text action Dừng must remain while streaming")
            compare(stopText.activeFocusOnTab, true, data.tag + ": Dừng text button must be reachable by Tab")
            verify(String(stopText.Accessible.name || "").indexOf("Dừng") !== -1,
                data.tag + ": Dừng text button must expose accessible name")
            const rStop = rectIn(stopText, chat)
            const rHead = rectIn(header, chat)
            const rComp = rectIn(compBox, chat)
            verify(rStop.x >= -0.5 && rStop.y >= rHead.b - 0.5 && rStop.r <= chat.width + 0.5 && rStop.b <= chat.height + 0.5,
                data.tag + ": Dừng text button must fit inside chat below header")
            verify(!rectsOverlap(rStop, rComp), data.tag + ": Dừng text button must not overlap aiComposer")

            // Keyboard activation of "Dừng" cancels stream, collapses the row, and restores focus to composer.
            stopText.forceActiveFocus(Qt.TabFocusReason)
            compare(stopText.activeFocus, true)
            scene.sent = []
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && chat.phase === "ready" && scene.sent.indexOf("cancel") !== -1, 1500)
            waitLayout(chat)
            compare(scene.sent.filter(r => r.indexOf("turn:") === 0).length, 0)
            verifyNoRemovedScopeUi(chat, data.tag + "/after-keyboard-stop", false)
            verifyNoReviewControlOnDesktop(chat, data.tag + "/after-keyboard-stop", true)
            verifyNoIdleBlankRow(chat, data.tag + "/after-keyboard-stop")
            tryCompare(composer, "activeFocus", true, 500)

            // 2. Streaming + editing: no scope/review controls, edit strip + "Dừng" + round Stop stay clean.
            scene.world = Object.assign({}, scene.world, {
                State: "streaming",
                Live: chatId,
                Turn: { Token: "t2", State: "sent" }
            })
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming", 1500)
            waitLayout(chat)

            clickPencil(chat, 0)
            tryVerify(() => !chat.pending && chat.editSynced && findVisible(chat, "aiEditStrip") !== null, 1500)
            waitLayout(chat)
            verifyNoRemovedScopeUi(chat, data.tag + "/streaming-edit", false)
            verifyNoReviewControlOnDesktop(chat, data.tag + "/streaming-edit", true)
            const editStrip = findVisible(chat, "aiEditStrip")
            const cancelEditBtn = findEditAction(chat, "Hủy sửa")
            const resendBtn = findEditAction(chat, "Gửi lại")
            stopText = findStopTextAction(chat)
            verify(cancelEditBtn && cancelEditBtn.enabled && resendBtn && resendBtn.enabled,
                data.tag + ": edit strip actions must remain usable")
            verify(stopText !== null && stopText.enabled && stopText !== sendBtn,
                data.tag + ": Dừng text button must remain while streaming + editing")
            compare(sendBtn.showStopButton, true)

            const rEdit = rectIn(editStrip, chat)
            const rStopEdit = rectIn(stopText, chat)
            const rCompEdit = rectIn(compBox, chat)
            verify(!rectsOverlap(rEdit, rStopEdit) && !rectsOverlap(rStopEdit, rCompEdit) && !rectsOverlap(rEdit, rCompEdit),
                data.tag + ": edit strip, Dừng button, and composer must not overlap")

            // 3. Stopping stream while editing leaves ready + editing with NO blank row between edit strip and composer.
            mouseClick(stopText)
            tryVerify(() => !chat.pending && chat.phase === "ready", 1500)
            waitLayout(chat)
            compare(chat.editSynced, true)
            verify(findVisible(chat, "aiEditStrip") !== null)
            verifyNoRemovedScopeUi(chat, data.tag + "/ready-edit", false)
            verifyNoReviewControlOnDesktop(chat, data.tag + "/ready-edit", true)
            verifyNoIdleBlankRow(chat, data.tag + "/ready-edit")

            // Leaving edit returns cleanly to idle pure chat with no blank row.
            mouseClick(findEditAction(chat, "Hủy sửa"))
            tryVerify(() => !chat.pending && findVisible(chat, "aiEditStrip") === null, 1500)
            waitLayout(chat)
            verifyNoRemovedScopeUi(chat, data.tag + "/after-edit-end", false)
            verifyNoIdleBlankRow(chat, data.tag + "/after-edit-end")
        }

        function test_desktop_review_mode_inert_and_tab_order() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(544, 472, true, { Models: sampleModels, Efforts: sampleEfforts })
            verifyNoRemovedScopeUi(chat, "desktop-544", false)
            const review = verifyNoReviewControlOnDesktop(chat, "desktop-544", true)
            verifyNoIdleBlankRow(chat, "desktop-544")
            verifySafetyNotice(chat, "desktop-544", true)

            const compBox = findVisible(chat, "aiComposer")
            const attach = findVisible(compBox, "aiAttach")
            const modelChip = findVisible(compBox, "aiModelChip")
            const effortChip = findVisible(compBox, "aiEffortChip")
            const quickBtn = findVisible(compBox, "aiQuickActionBtn")
            const composer = findComposer(chat, [])
            const sendBtn = findVisible(compBox, "aiSend")
            verify(compBox && attach && modelChip && quickBtn && composer && sendBtn)
            verify(effortChip !== null && effortChip.activeFocusOnTab,
                "desktop with usable effort catalog must expose keyboard-accessible aiEffortChip")
            verify(quickBtn.activeFocusOnTab && String(quickBtn.Accessible.name || "").indexOf("Tác vụ") !== -1,
                "desktop must expose keyboard-accessible Tác vụ aiQuickActionBtn")

            // Tabbing across composer tools goes attach -> modelChip -> effortChip -> quickBtn -> aiSend (and Backtab returns)
            // with no locked review control, hidden aiReviewMode, or removed scope stops.
            composer.text = "Kiểm tra Tab"
            waitLayout(chat)
            attach.forceActiveFocus(Qt.TabFocusReason)
            compare(attach.activeFocus, true)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", modelChip, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", effortChip, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", quickBtn, 500)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", sendBtn, 500)
            if (review)
                verify(!review.activeFocus)
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", quickBtn, 500)
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", effortChip, 500)
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", modelChip, 500)
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", attach, 500)
            if (review)
                verify(!review.activeFocus)

            // Programmatic focus, popup open, and activation attempts on hidden aiReviewMode stay inert.
            scene.sent = []
            if (review) {
                review.forceActiveFocus(Qt.TabFocusReason)
                compare(review.activeFocus, false, "hidden review selector must refuse programmatic focus")
                review.popup.open()
                review.activated(1)
                wait(20)
                compare(review.currentIndex, 0, "Hidden review selector index must remain reset on desktop")
                verify(!review.popup.opened && !review.popup.visible, "Review popup must stay closed on desktop")
            }
            compare(chat.autoDemo, false, "Desktop must ignore Auto activation")
            compare(chat.anyPopupOpen, false, "No popup may open from hidden review control")
            compare(scene.sent, [], "No D-Bus action may be sent from hidden review control")
        }

        function test_desktop_switch_resets_auto_and_hides_review_selector() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // Start in non-desktop mode: simulated review selector works and scope controls stay absent.
            const chat = loadChat(544, 472, true, {
                Desktop: false,
                Lazy: false,
                Unlimited: false,
                Source: undefined,
                Locks: undefined,
                Models: sampleModels,
                Efforts: sampleEfforts
            })
            compare(chat.desktop, false)
            verifyNoRemovedScopeUi(chat, "non-desktop-start", true)
            verifyNoIdleBlankRow(chat, "non-desktop-start")

            const review = findVisible(chat, "aiReviewMode")
            verify(review !== null, "Non-desktop harness must keep visible aiReviewMode")
            compare(desktopReviewControls(chat), [review], "Non-desktop must show only aiReviewMode beside model")
            compare(review.displayText, "Ask Review")
            review.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Down)
            wait(20)
            compare(review.currentIndex, 1)
            compare(chat.autoDemo, true)
            const autoNotice = findVisible(chat, "aiTopNoticeText")
            verify(autoNotice !== null && String(autoNotice.text) === autoDemoNotice,
                "Non-desktop Auto selection must keep simulated Auto safety notice")
            keyClick(Qt.Key_Space)
            tryCompare(review.popup, "opened", true, 1000)

            // Switch to desktop on the same View: resets Auto, closes review popup, hides review selector
            // completely (no locked replacement), shows no scope controls or idle blank row, restores safety notice.
            scene.world = {
                State: "ready",
                Desktop: true,
                Lazy: true,
                Unlimited: true,
                Source: "isolated",
                Locks: defaultLocks,
                Models: sampleModels,
                Efforts: sampleEfforts
            }
            chat.pollNow()
            tryVerify(() => chat.desktop === true && !chat.pending, 2000)
            waitLayout(chat)

            compare(chat.autoDemo, false, "Switching to desktop must safely reset pending simulated Auto mode")
            compare(review.currentIndex, 0, "Review ComboBox index must reset on desktop")
            verify(!review.popup.opened && !review.popup.visible, "Review popup must close when switching to desktop")
            verifyNoRemovedScopeUi(chat, "switch-to-desktop", false)
            verifyNoReviewControlOnDesktop(chat, "switch-to-desktop", true)
            verifyNoIdleBlankRow(chat, "switch-to-desktop")
            verifySafetyNotice(chat, "switch-to-desktop", true)
            review.activated(1)
            review.popup.open()
            wait(20)
            compare(chat.autoDemo, false, "Stale non-desktop mode must not re-enable Auto on desktop")
            compare(chat.anyPopupOpen, false)

            // Switch back to non-desktop: restores simulated review selector while keeping scope controls absent.
            scene.world = {
                State: "ready",
                Desktop: false,
                Lazy: false,
                Unlimited: false,
                Models: sampleModels,
                Efforts: sampleEfforts
            }
            chat.pollNow()
            tryVerify(() => chat.desktop === false && !chat.pending, 2000)
            waitLayout(chat)

            verifyNoRemovedScopeUi(chat, "switch-back-non-desktop", true)
            verifyNoIdleBlankRow(chat, "switch-back-non-desktop")
            compare(review.visible, true, "Non-desktop review selector must return when desktop becomes false")
            compare(review.enabled, true)
            verify(review.width > 0)
            compare(review.displayText, "Ask Review")
            compare(desktopReviewControls(chat), [review], "Switching off desktop must restore aiReviewMode cleanly")
        }

        function test_desktop_menus_signout_and_tab_visibility() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(366, 350, false, { Models: sampleModels, Efforts: sampleEfforts })
            verifyNoRemovedScopeUi(chat, "menus-init", false)
            verifyNoReviewControlOnDesktop(chat, "menus-init", true)
            verifyNoIdleBlankRow(chat, "menus-init")
            verifySafetyNotice(chat, "menus-init", false)

            // 1. Settings, attach, and model menus open/close cleanly and coordinate without any scope popup.
            const settingsBtn = findVisible(chat, "aiHeaderSettings")
            const settingsMenu = findObj(chat, "aiSettingsMenu")
            const attachBtn = findVisible(chat, "aiAttach")
            const attachMenu = findObj(chat, "aiAttachMenu")
            const modelChip = findVisible(chat, "aiModelChip")
            verify(settingsBtn && settingsMenu && attachBtn && attachMenu && modelChip)

            settingsBtn.clicked()
            tryCompare(settingsMenu, "opened", true, 1000)
            verify(chat.anyPopupOpen)
            verifyNoRemovedScopeUi(chat, "settings-open", false)

            attachBtn.clicked()
            tryCompare(attachMenu, "opened", true, 1000)
            tryCompare(settingsMenu, "opened", false, 1000)
            attachMenu.close()
            tryCompare(attachMenu, "opened", false, 1000)

            modelChip.clicked()
            tryCompare(chat, "anyPopupOpen", true, 1000)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "anyPopupOpen", false, 1000)

            // 2. Tab hide closes open menu and re-show stays pure chat with no blank row.
            settingsBtn.clicked()
            tryCompare(settingsMenu, "opened", true, 1000)
            loader.visible = false
            tryCompare(settingsMenu, "opened", false, 1000)
            loader.visible = true
            waitLayout(chat)
            verify(!settingsMenu.opened)
            verifyNoRemovedScopeUi(chat, "after-reshow", false)
            verifyNoReviewControlOnDesktop(chat, "after-reshow", true)
            verifyNoIdleBlankRow(chat, "after-reshow")

            // 3. Sign-out notice hides composer cleanly; dismissing restores composer without any scope bar.
            chat.sessionEntry.triggered()
            tryCompare(chat, "shareNoticeOpen", true, 1000)
            tryVerify(() => findVisible(chat, "aiSignOutConfirm") !== null, 1000)
            compare(findVisible(chat, "aiComposer"), null)
            verifyNoRemovedScopeUi(chat, "signout-notice", false)
            compare(findVisible(chat, "aiScopeBar"), null)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false, 1000)
            waitLayout(chat)
            verify(findVisible(chat, "aiComposer") !== null)
            verifyNoRemovedScopeUi(chat, "after-signout-dismiss", false)
            verifyNoReviewControlOnDesktop(chat, "after-signout-dismiss", true)
            verifyNoIdleBlankRow(chat, "after-signout-dismiss")
        }

        function test_draft_preservation_and_composer_enter_unaffected() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(520, 500, true, { Models: sampleModels, Efforts: sampleEfforts })
            verifyNoRemovedScopeUi(chat, "draft-init", false)
            verifyNoReviewControlOnDesktop(chat, "draft-init", true)
            verifyNoIdleBlankRow(chat, "draft-init")
            verifySafetyNotice(chat, "draft-init", false)

            const composer = findComposer(chat, [])
            const settingsBtn = findVisible(chat, "aiHeaderSettings")
            const settingsMenu = findObj(chat, "aiSettingsMenu")
            const modelChip = findVisible(chat, "aiModelChip")
            verify(composer && settingsBtn && settingsMenu && modelChip)
            const draft = "Bản nháp giữ nguyên 123"
            composer.text = draft
            composer.cursorPosition = 8
            waitLayout(chat)

            // Opening and dismissing menus preserves draft and sends no D-Bus actions.
            scene.sent = []
            settingsBtn.clicked()
            tryCompare(settingsMenu, "opened", true, 1000)
            keyClick(Qt.Key_Escape)
            tryCompare(settingsMenu, "opened", false, 1000)

            modelChip.clicked()
            tryCompare(chat, "anyPopupOpen", true, 1000)
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "anyPopupOpen", false, 1000)

            compare(composer.text, draft, "Opening menus must preserve composer draft")
            compare(AiDraft.get(chat.currentDraftKey()).text, draft, "Persisted draft must remain intact")
            compare(scene.sent, [], "Opening and dismissing menus must send no D-Bus actions")

            // Composer retains Shift+Enter newline and Enter send cleanly.
            composer.forceActiveFocus()
            composer.cursorPosition = composer.text.length
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            wait(20)
            compare(composer.text, draft + "\n", "Shift+Enter must still insert newline")
            compare(scene.sent, [], "Shift+Enter must not send")

            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sent.some(r => r.indexOf("turn:") === 0), 2000)
            const turnReq = scene.sent.find(r => r.indexOf("turn:") === 0)
            compare(JSON.parse(turnReq.slice(5)).Text, draft, "Enter must still send the draft")
            verifyNoRemovedScopeUi(chat, "after-draft-send", false)
        }

        function test_initial_pending_and_offline_hide_review_mode() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const held = []
            const localBus = ({ asyncCall: (msg, resolve, reject) => { held.push({ resolve: resolve, reject: reject }) } })
            function verifyInert(chat, tag) {
                verifyNoRemovedScopeUi(chat, tag, false)
                const review = verifyNoReviewControlOnDesktop(chat, tag, false)
                verifyNoIdleBlankRow(chat, tag)
                verify(review !== null, tag + ": expected aiReviewMode")
                review.popup.open()
                review.activated(1)
                wait(20)
                compare(chat.autoDemo, false, tag + ": Auto must stay inert")
                compare(review.currentIndex, 0, tag + ": review index must stay reset")
                verify(!review.popup.opened && !review.popup.visible, tag + ": popup must stay closed")
            }

            // Default transportEnabled=true with first reply held open before any page arrives.
            loader.setSource("TrialChat.qml", { sessionBus: localBus, availableHeight: 350 })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
            compare(chat.transportEnabled, true)
            tryVerify(() => held.length > 0 && chat.pending, 2000)
            waitLayout(chat)
            compare(chat.phase, "offline")
            verifyInert(chat, "initial-pending")

            // Initial request fails: stays offline and aiReviewMode remains unavailable.
            held.shift().reject(replyObj.createObject(scene, {
                isError: true, error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" }
            }))
            tryVerify(() => !chat.pending && chat.phase === "offline", 2000)
            waitLayout(chat)
            verifyInert(chat, "initial-offline-error")

            // Keep transportEnabled=false offline simulated selector harness intact without sending bus calls.
            loader.setSource("")
            wait(0)
            loader.setSource("TrialChat.qml", { transportEnabled: false, sessionBus: localBus, availableHeight: 350 })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            waitLayout(loader.item)
            verifyNoRemovedScopeUi(loader.item, "transport-disabled", true)
            verifyNoIdleBlankRow(loader.item, "transport-disabled")
            const hr = findVisible(loader.item, "aiReviewMode")
            verify(hr !== null && hr.enabled && hr.width > 0, "transportEnabled=false must keep aiReviewMode available")
            compare(desktopReviewControls(loader.item), [hr], "transportEnabled=false must show only aiReviewMode")
            compare(held.length, 0, "transportEnabled=false must not send bus calls")
        }

        function test_desktop_effort_chip_gating_geometry_and_non_desktop() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            let chat = loadChat(544, 472, true, { CanRecord: true, Models: sampleModels, Efforts: sampleEfforts })
            let compBox = findVisible(chat, "aiComposer"), modelChip = findVisible(compBox, "aiModelChip")
            let effortChip = findVisible(compBox, "aiEffortChip")
            verify(effortChip !== null, "wide desktop with 2+ efforts must show aiEffortChip")
            verifyNoReviewControlOnDesktop(chat, "effort-wide-544", true)
            compare(findVisible(modelChip, "aiModelEffort"), null, "desktop model chip must not duplicate effort text")
            const wideLbl = collectVisibleTexts(effortChip, [], []).find(t => String(t.text).trim() === "Medium")
            verify(wideLbl && !wideLbl.truncated && String(effortChip.Accessible.name || "").indexOf("Medium") !== -1)
            verify(findVisible(effortChip, "aiEffortIcon") !== null, "wide aiEffortChip must show aiEffortIcon")

            // Hidden for 1 effort, choose/missing model, and 0 efforts; Tab skips hidden selector.
            for (const c of [
                { tag: "single-effort", world: { State: "ready", Models: sampleModels, Efforts: [{ Value: "medium", Name: "Medium", Current: true }] } },
                { tag: "choose-missing", world: { State: "choose", Model: "", ModelNotice: "missing",
                    Models: [{ Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: false }], Efforts: sampleEfforts } },
                { tag: "empty-efforts", world: { State: "ready", Models: sampleModels, Efforts: [] } }
            ]) {
                scene.world = Object.assign({ Desktop: true, Lazy: true, Unlimited: true, Source: "isolated", Locks: defaultLocks }, c.world)
                chat.pollNow(); tryVerify(() => !chat.pending, 1500); waitLayout(chat)
                compare(findVisible(chat, "aiEffortChip"), null, c.tag + ": aiEffortChip must hide")
            }
            findComposer(chat, []).text = "tab"; waitLayout(chat)
            findVisible(compBox, "aiAttach").forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab); tryCompare(Window.window, "activeFocusItem", modelChip, 500)
            keyClick(Qt.Key_Tab); tryCompare(Window.window, "activeFocusItem", findVisible(compBox, "aiQuickActionBtn"), 500)
            keyClick(Qt.Key_Tab); tryCompare(Window.window, "activeFocusItem", findVisible(compBox, "aiSend"), 500)

            // Normal (366+mic) and narrow (260+mic): icon-only when tight, mic & send stay ordered.
            chat = loadChat(366, 350, true, { CanRecord: true, Models: sampleModels, Efforts: sampleEfforts })
            verifyNoReviewControlOnDesktop(chat, "effort-normal-366-mic", true)
            effortChip = findVisible(chat, "aiEffortChip")
            verify(effortChip !== null && findVisible(effortChip, "aiEffortIcon") !== null)

            chat = loadChat(260, 300, true, { CanRecord: true, Models: sampleModels, Efforts: sampleEfforts })
            compBox = findVisible(chat, "aiComposer"); verifyNoRemovedScopeUi(chat, "effort-narrow-260-mic", false)
            compare(desktopReviewControls(chat).length, 0)
            effortChip = findVisible(compBox, "aiEffortChip")
            verify(effortChip !== null && effortChip.width > 0 && findVisible(effortChip, "aiEffortIcon") !== null)
            compare(collectVisibleTexts(effortChip, [], []).length, 0, "narrow aiEffortChip must collapse to icon-only")
            verify(String(effortChip.Accessible.name || "").indexOf("Medium") !== -1)
            const [rA, rMo, rEff, rQuick, rMic, rS] = ["aiAttach", "aiModelChip", "aiEffortChip", "aiQuickActionBtn", "aiMic", "aiSend"].map(n => rectIn(findVisible(compBox, n), compBox))
            verify(rA.r <= rMo.x + 0.5 && rMo.r <= rEff.x + 0.5 && rEff.r <= rQuick.x + 0.5 && rQuick.r <= rMic.x + 0.5 && rMic.r <= rS.x + 0.5 && rS.r <= compBox.width + 0.5)

            // Non-desktop demo preserved: no aiEffortChip, aiReviewMode intact, model chip keeps effort text.
            chat = loadChat(544, 472, true, { Desktop: false, Lazy: false, Unlimited: false, Source: undefined, Locks: undefined, Models: sampleModels, Efforts: sampleEfforts })
            compare(findVisible(chat, "aiEffortChip"), null)
            verify(findVisible(chat, "aiReviewMode") !== null && findVisible(findVisible(chat, "aiModelChip"), "aiModelEffort") !== null)
        }

        function test_desktop_lazy_model_icon_and_streaming_stop_beside_no_overlap() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // Real desktop lazy idle and known model before Models list arrives: Gemini icon visible, no fake effort chip, no overlap.
            for (const cfg of [
                { tag: "lazy-260-mic", w: 260, h: 300, state: "idle", model: "" },
                { tag: "known-366-mic", w: 366, h: 350, state: "ready", model: "gemini-4-hydrogen" }
            ]) {
                const chat = loadChat(cfg.w, cfg.h, true, { State: cfg.state, Model: cfg.model, CanRecord: true })
                const compBox = findVisible(chat, "aiComposer")
                const modelChip = findVisible(compBox, "aiModelChip")
                const icon = findVisible(modelChip, "aiModelIcon")
                const lbl = findVisible(modelChip, "aiModelName")
                verify(icon !== null && icon.width > 0 && icon.height > 0, cfg.tag + ": desktop chip must show aiModelIcon before Models populated")
                verify(lbl !== null && rectIn(icon, modelChip).r <= rectIn(lbl, modelChip).x + 0.5, cfg.tag + ": aiModelIcon must not overlap model name")
                compare(findVisible(compBox, "aiEffortChip"), null, cfg.tag + ": no fake effort chip before Efforts populated")
                const [rA, rMo, rMic, rS] = ["aiAttach", "aiModelChip", "aiMic", "aiSend"].map(n => rectIn(findVisible(compBox, n), compBox))
                verify(rA.r <= rMo.x + 0.5 && rMo.r <= rMic.x + 0.5 && rMic.r <= rS.x + 0.5 && rS.r <= compBox.width + 0.5, cfg.tag + ": controls must not overlap")
            }

            // Streaming with queued draft (Dừng beside Send) at 260px and 366px: model, effort, stop-beside, and send stay ordered without overlap.
            for (const w of [260, 366]) {
                const chat = loadChat(w, 320, true, {
                    State: "streaming", Chat: "c".repeat(32), Live: "c".repeat(32), Access: "open",
                    CanQueue: true, CanRecord: true, Turn: { Token: "t1", State: "sent" },
                    Models: sampleModels, Efforts: sampleEfforts
                })
                findComposer(chat, []).text = "Hàng đợi"
                waitLayout(chat)
                const compBox = findVisible(chat, "aiComposer")
                const [rA, rMo, rEff, rQuick, rStop, rS] = ["aiAttach", "aiModelChip", "aiEffortChip", "aiQuickActionBtn", "aiStopBeside", "aiSend"]
                    .map(n => rectIn(findVisible(compBox, n), compBox))
                verify(rA.r <= rMo.x + 0.5 && rMo.r <= rEff.x + 0.5 && rEff.r <= rQuick.x + 0.5
                    && rQuick.r <= rStop.x + 0.5 && rStop.r <= rS.x + 0.5 && rS.r <= compBox.width + 0.5,
                    "streaming stop-beside at " + w + "px must not overlap aiEffortChip or aiQuickActionBtn")
            }
        }
    }
}
