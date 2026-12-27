import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft

// Desktop scope bar ("Máy này · Project · Remote"): read-only capability explanations,
// inert desktop review mode, and safe fallback on legacy or unknown helper metadata.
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
        if (turns[req])
            world = Object.assign({}, world, turns[req])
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

        readonly property string machineTitle: "Chat cách ly"
        readonly property string machineBody: "AI chỉ đọc nội dung bạn gửi và tệp đính kèm. Agent đang tắt nên không thể sửa tệp hoặc chạy lệnh."
        readonly property string projectBody: "Chưa hỗ trợ chọn Project cho cuộc chat này."
        readonly property string remoteBody: "Chưa hỗ trợ kết nối riêng cho cuộc chat này."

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

        function findInTree(node, name, includeHidden, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (!includeHidden && node.visible === false)
                return null
            if (node.objectName === name)
                return node
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i) {
                    const hit = findInTree(list[i], name, includeHidden, seen)
                    if (hit)
                        return hit
                }
            }
            return null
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
            return findInTree(root, name, true, [])
        }

        function findVisible(root, name) {
            if (!root)
                return null
            const hit = findInTree(root, name, false, [])
            if (hit)
                return hit
            const direct = findChild(root, name)
            if (direct && isShownIn(direct, root))
                return direct
            return null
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

        function collectVisibleGlyphs(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1 || node.visible === false)
                return out
            seen.push(node)
            if (typeof node.name === "string" && (node.objectName === "aiGlyph" || (node.paths && typeof node.paths === "object")))
                out.push(node)
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i)
                    collectVisibleGlyphs(list[i], out, seen)
            }
            return out
        }

        function collectControls(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1 || node.visible === false)
                return out
            seen.push(node)
            if (node instanceof T.ComboBox || node instanceof T.Switch || node instanceof T.CheckBox
                    || node instanceof T.TextField || node instanceof T.TextArea || node instanceof T.AbstractButton)
                out.push(node)
            const lists = childLists(node)
            for (let l = 0; l < lists.length; ++l) {
                const list = lists[l]
                for (let i = 0; list && i < list.length; ++i)
                    collectControls(list[i], out, seen)
            }
            return out
        }

        function isPopupOpen(popup) {
            if (!popup)
                return false
            if ("opened" in popup)
                return Boolean(popup.opened || popup.visible)
            return Boolean(popup.visible)
        }

        function popupVisual(popup) {
            if (!popup)
                return null
            if ("background" in popup && popup.background)
                return popup.background
            if ("contentItem" in popup && popup.contentItem)
                return popup.contentItem
            return popup
        }

        function rectIn(item, ref) {
            const p = item.mapToItem(ref, 0, 0)
            return { x: p.x, y: p.y, w: item.width, h: item.height, r: p.x + item.width, b: p.y + item.height }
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

        function labelNodeFor(btn, expected) {
            const texts = collectVisibleTexts(btn, [], [])
            return texts.find(t => String(t.text).trim() === expected)
                || texts.find(t => String(t.text).indexOf(expected) !== -1)
                || null
        }

        function hasLockIndicator(btn) {
            const glyphs = collectVisibleGlyphs(btn, [], [])
            if (glyphs.some(g => g.name === "lock" && g.width > 0 && g.height > 0))
                return true
            const texts = collectVisibleTexts(btn, [], [])
            return texts.some(t => {
                const s = String(t.text)
                return s.indexOf("\uD83D\uDD12") !== -1
                    || s.indexOf("\uD83D\uDD10") !== -1
                    || s.indexOf("\uD83D\uDD0F") !== -1
            })
        }

        function hasIsolationIndicator(btn) {
            if (hasLockIndicator(btn))
                return true
            const glyphs = collectVisibleGlyphs(btn, [], [])
            return glyphs.some(g => (g.name === "shield" || g.name === "device") && g.width > 0 && g.height > 0)
        }

        function requireScopeItems(chat) {
            const bar = findVisible(chat, "aiScopeBar")
            verify(bar !== null, "Expected visible aiScopeBar on desktop")
            const machine = findVisible(bar, "aiScopeMachine")
            const project = findVisible(bar, "aiScopeProject")
            const remote = findVisible(bar, "aiScopeRemote")
            verify(machine !== null, "Expected visible aiScopeMachine inside aiScopeBar")
            verify(project !== null, "Expected visible aiScopeProject inside aiScopeBar")
            verify(remote !== null, "Expected visible aiScopeRemote inside aiScopeBar")
            return { bar: bar, machine: machine, project: project, remote: remote }
        }

        function verifyPopupFits(chat, popup, expl, tag) {
            const frame = popupVisual(popup)
            verify(frame !== null && frame.width > 0 && frame.height > 0, tag + ": popup must have visible geometry")
            const rp = rectIn(frame, chat)
            verify(rp.x >= -0.5 && rp.y >= -0.5 && rp.r <= chat.width + 0.5 && rp.b <= chat.height + 0.5,
                tag + ": aiScopePopup must fit inside chat (" + chat.width + "x" + chat.height + "), got x="
                + rp.x + " y=" + rp.y + " r=" + rp.r + " b=" + rp.b)
            verify(!expl.truncated, tag + ": aiScopeExplanation must not truncate")
            verify(expl.paintedWidth <= expl.width + 1, tag + ": aiScopeExplanation must fit horizontally")
            for (let p = expl.parent; p && p !== chat; p = p.parent) {
                if (!p.clip)
                    continue
                const rc = rectIn(expl, p)
                verify(rc.x >= -0.5 && rc.y >= -0.5 && rc.r <= p.width + 0.5 && rc.b <= p.height + 0.5,
                    tag + ": aiScopeExplanation must not be clipped by ancestor")
            }
            const rf = rectIn(expl, frame)
            verify(rf.x >= -0.5 && rf.y >= -0.5 && rf.r <= frame.width + 0.5 && rf.b <= frame.height + 0.5,
                tag + ": aiScopeExplanation must fit inside popup frame")
            const re = rectIn(expl, chat)
            verify(re.x >= -0.5 && re.y >= -0.5 && re.r <= chat.width + 0.5 && re.b <= chat.height + 0.5,
                tag + ": aiScopeExplanation must stay within chat bounds")
        }

        function verifyExactCopy(kind, popup, expl) {
            if (kind === "machine") {
                const all = collectVisibleTexts(popup, [], []).map(t => String(t.text)).join("\n")
                verify(all.indexOf(machineTitle) !== -1,
                    "Machine popup must show '" + machineTitle + "', got: " + all)
                verify(String(expl.text).indexOf(machineBody) !== -1,
                    "aiScopeExplanation must contain exact machine copy, got: " + expl.text)
            } else if (kind === "project") {
                compare(String(expl.text).trim(), projectBody, "Project explanation copy must match spec")
            } else {
                compare(String(expl.text).trim(), remoteBody, "Remote explanation copy must match spec")
            }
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

        function verifyNoUnlockAffordance(popup, tag) {
            const controls = collectControls(popup, [], [])
            for (let i = 0; i < controls.length; ++i) {
                const ctrl = controls[i]
                verify(!(ctrl instanceof T.ComboBox || ctrl instanceof T.Switch || ctrl instanceof T.CheckBox
                    || ctrl instanceof T.TextField || ctrl instanceof T.TextArea),
                    tag + ": explanation popup must not contain picker or toggle controls")
                const label = (ctrl.text ? String(ctrl.text) : "") + " "
                    + (ctrl.Accessible && ctrl.Accessible.name ? String(ctrl.Accessible.name) : "")
                verify(!/mở khóa|unlock|bật|enable|chọn|pick|kết nối|connect|remote|project|agent|auto/i.test(label),
                    tag + ": explanation popup must not offer unlock affordance: " + label)
            }
            const allText = collectVisibleTexts(popup, [], []).map(t => String(t.text)).join(" ")
            verify(!/mở khóa|unlock|bấm để bật/i.test(allText),
                tag + ": explanation copy must not imply an unlock affordance")
        }

        function desktopReviewControls(chat) {
            const compBox = findVisible(chat, "aiComposer")
            const modelChip = compBox ? findVisible(compBox, "aiModelChip") : null
            if (!modelChip || !modelChip.parent)
                return []
            const known = ["aiAttach", "aiModelChip", "aiMic", "aiStopBeside", "aiSend"]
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

        function verifyDesktopReviewLocked(chat, tag, checkContrast) {
            const compBox = findVisible(chat, "aiComposer")
            const attach = compBox ? findVisible(compBox, "aiAttach") : null
            const modelChip = compBox ? findVisible(compBox, "aiModelChip") : null
            const sendBtn = compBox ? findVisible(compBox, "aiSend") : null
            verify(compBox && attach && modelChip && sendBtn, tag + ": composer tools must be visible")

            const extras = desktopReviewControls(chat)
            compare(extras.length, 1, tag + ": desktop must show one locked Auto / Ask Review control beside aiModelChip")
            const ctrl = extras[0]

            compare(ctrl.enabled, false, tag + ": desktop review control must be disabled")
            compare(ctrl.activeFocusOnTab, false, tag + ": desktop review control must not take Tab focus")
            if ("focusPolicy" in ctrl)
                compare(ctrl.focusPolicy, Qt.NoFocus, tag + ": desktop review control must have Qt.NoFocus")
            if ("popup" in ctrl && ctrl.popup)
                verify(!ctrl.popup.opened && !ctrl.popup.visible, tag + ": desktop review control must keep menu closed")
            compare(chat.autoDemo, false, tag + ": desktop must never activate simulated Auto mode")

            verify(hasLockIndicator(ctrl), tag + ": desktop review control must show a visible lock indicator")
            const texts = collectVisibleTexts(ctrl, [], [])
            verify(texts.length > 0, tag + ": desktop review control must show a visible label")
            const combined = texts.map(t => String(t.text).trim()).filter(s => s.length > 0).join(" ")
            verify(combined !== "Auto" && combined !== "Ask Review",
                tag + ": desktop review control must not present a single active mode, got '" + combined + "'")
            if (chat.width >= 442) {
                verify(combined.indexOf("Auto") !== -1 && combined.indexOf("Ask Review") !== -1,
                    tag + ": desktop (" + chat.width + "px) must label both Auto and Ask Review, got '" + combined + "'")
            } else {
                verify(combined.indexOf("Auto") !== -1 && (combined.indexOf("Ask") !== -1 || combined.indexOf("Review") !== -1),
                    tag + ": compact desktop label must indicate both choices, got '" + combined + "'")
            }
            for (let i = 0; i < texts.length; ++i) {
                verify(!texts[i].truncated && texts[i].paintedWidth <= texts[i].width + 1,
                    tag + ": desktop review label must not truncate, got '" + texts[i].text + "'")
                if (checkContrast) {
                    const bg = effectiveBg(ctrl, chat.theme.panel)
                    const c = texts[i].color
                    const fg = Qt.rgba(c.r, c.g, c.b, (c.a !== undefined ? c.a : 1) * ctrl.opacity)
                    const ratio = contrast(fg, bg)
                    verify(ratio >= 4.5, tag + ": desktop review label contrast must be >= 4.5, got " + ratio.toFixed(2))
                }
            }

            verify(ctrl.Accessible && ctrl.Accessible.ignored !== true,
                tag + ": locked desktop review control must remain exposed to assistive tech")
            const a11yName = ctrl.Accessible && ctrl.Accessible.name ? String(ctrl.Accessible.name) : ""
            const a11yDesc = ctrl.Accessible && ctrl.Accessible.description ? String(ctrl.Accessible.description) : ""
            const a11yFull = (a11yName + " " + a11yDesc).trim()
            verify(a11yName.length > 0, tag + ": locked desktop review control needs non-empty Accessible.name")
            verify(a11yFull.indexOf("Auto") !== -1 && a11yFull.indexOf("Ask Review") !== -1
                    && /khóa|chưa hỗ trợ|không hỗ trợ|không khả dụng|cách ly|tắt/i.test(a11yFull),
                tag + ": accessible text must explain Auto, Ask Review, and unavailable state, got '" + a11yFull + "'")

            const rA = rectIn(attach, compBox)
            const rMo = rectIn(modelChip, compBox)
            const rRev = rectIn(ctrl, compBox)
            const rS = rectIn(sendBtn, compBox)
            const micBtn = findVisible(compBox, "aiMic")
            const stopBeside = findVisible(compBox, "aiStopBeside")
            const rRight = rectIn(stopBeside || micBtn || sendBtn, compBox)
            verify(rA.r <= rMo.x + 0.5 && rMo.r <= rRev.x + 0.5 && rRev.r <= rRight.x + 0.5 && rS.r <= compBox.width + 0.5,
                tag + ": attach, model chip, locked review and right buttons must stay ordered without overlap")
            verify(Math.abs((rRev.y + rRev.h / 2) - (rMo.y + rMo.h / 2)) <= 2 && rRev.y >= -0.5 && rRev.b <= compBox.height + 0.5,
                tag + ": locked review control must stay aligned inside composer tool row")

            const minModelW = chat.width >= 520 ? 140 : (chat.width >= 442 ? 110 : 76)
            verify(modelChip.width >= minModelW,
                tag + ": aiModelChip lost usable width at " + chat.width + "px (got " + modelChip.width + ")")
            const modelNameLbl = findVisible(modelChip, "aiModelName")
            verify(modelNameLbl !== null && modelNameLbl.width >= 40 && String(modelNameLbl.text).trim().length > 0,
                tag + ": aiModelName must keep usable text (>=40px), got w=" + (modelNameLbl ? modelNameLbl.width : -1))
            if (chat.width >= 544)
                verify(!modelNameLbl.truncated && modelNameLbl.paintedWidth <= modelNameLbl.width + 1,
                    tag + ": aiModelName must not truncate at " + chat.width + "px")

            const review = findObj(chat, "aiReviewMode")
            verify(review !== null, tag + ": expected aiReviewMode object")
            if (review !== ctrl) {
                compare(review.visible, false, tag + ": simulated aiReviewMode must stay hidden on desktop")
                compare(review.enabled, false, tag + ": simulated aiReviewMode must stay disabled on desktop")
                compare(review.width, 0, tag + ": simulated aiReviewMode must take zero width on desktop")
                compare(review.activeFocusOnTab, false, tag + ": simulated aiReviewMode must not take Tab focus")
                compare(review.focusPolicy, Qt.NoFocus, tag + ": simulated aiReviewMode focusPolicy must be Qt.NoFocus")
                verify(review.Accessible.ignored === true || review.Accessible.role === Accessible.NoRole,
                    tag + ": hidden aiReviewMode must have no interactive accessible role on desktop")
                verify(!review.popup.opened && !review.popup.visible, tag + ": simulated aiReviewMode popup must stay closed")
            }
            return { ctrl: ctrl, review: review }
        }

        function test_desktop_layout_labels_and_accessibility_data() {
            return [
                { tag: "366x350-light", w: 366, h: 350, dark: false, mic: false },
                { tag: "366x350-dark", w: 366, h: 350, dark: true, mic: true },
                { tag: "442x350-light", w: 442, h: 350, dark: false, mic: true },
                { tag: "544x472-dark", w: 544, h: 472, dark: true, mic: true },
                { tag: "600x800-light", w: 600, h: 800, dark: false, mic: false },
                { tag: "600x800-dark", w: 600, h: 800, dark: true, mic: true }
            ]
        }

        function test_desktop_layout_labels_and_accessibility(data) {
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

            const scope = requireScopeItems(chat)
            const header = findVisible(chat, "aiHeader")
            const compBox = findVisible(chat, "aiComposer")
            const composer = findComposer(chat, [])
            const attach = findVisible(compBox, "aiAttach")
            const modelChip = findVisible(compBox, "aiModelChip")
            const sendBtn = findVisible(compBox, "aiSend")
            verify(header && compBox && composer && attach && modelChip && sendBtn,
                data.tag + ": header and composer controls must remain visible")

            // Compact bar immediately above aiComposer inside chat bounds.
            const rHead = rectIn(header, chat)
            const rBar = rectIn(scope.bar, chat)
            const rComp = rectIn(compBox, chat)
            verify(rBar.w > 0 && rBar.h > 0 && rBar.h <= 40,
                data.tag + ": aiScopeBar must be a single compact row, got h=" + rBar.h)
            verify(rBar.x >= -0.5 && rBar.r <= chat.width + 0.5 && rBar.y >= rHead.b - 0.5,
                data.tag + ": aiScopeBar must stay inside chat below header")
            verify(rBar.b <= rComp.y + 1 && rComp.y - rBar.b <= 16,
                data.tag + ": aiScopeBar must sit immediately above aiComposer (bar.b=" + rBar.b + ", comp.y=" + rComp.y + ")")

            // Composer usable area, model chip, locked review control, mic and send stay intact.
            verify(rComp.b <= chat.height + 0.5, data.tag + ": aiComposer must stay inside chat")
            verify(composer.width >= 200 && composer.height >= 20,
                data.tag + ": composer must keep usable area, got " + composer.width + "x" + composer.height)
            verifyDesktopReviewLocked(chat, data.tag + "/review", true)

            // Three enabled, keyboard-focusable controls on one horizontal row, left-to-right.
            const items = [
                { btn: scope.machine, label: "Máy này", kind: "machine", a11yRe: /cách ly|khóa|tắt/i },
                { btn: scope.project, label: "Project", kind: "project", a11yRe: /khóa|chưa hỗ trợ/i },
                { btn: scope.remote, label: "Remote", kind: "remote", a11yRe: /khóa|chưa hỗ trợ/i }
            ]
            const rects = items.map(it => rectIn(it.btn, chat))
            const labels = []
            for (let i = 0; i < items.length; ++i) {
                const it = items[i]
                const r = rects[i]
                verify(it.btn.enabled === true, data.tag + ": " + it.label + " must be enabled (no disabled dummy)")
                verify(it.btn.activeFocusOnTab === true, data.tag + ": " + it.label + " must be reachable by Tab")
                verify(r.w > 0 && r.h > 0 && r.x >= rBar.x - 0.5 && r.r <= rBar.r + 0.5
                    && r.x >= -0.5 && r.r <= chat.width + 0.5,
                    data.tag + ": " + it.label + " must fit inside aiScopeBar and chat")
                const lbl = labelNodeFor(it.btn, it.label)
                verify(lbl !== null, data.tag + ": visible label '" + it.label + "' required")
                verify(!lbl.truncated && lbl.paintedWidth <= lbl.width + 1,
                    data.tag + ": label '" + it.label + "' must remain legible without truncation")
                const bg = effectiveBg(it.btn, chat.theme.panel)
                const ratio = contrast(lbl.color, bg)
                verify(ratio >= 4.5, data.tag + ": '" + it.label + "' contrast must be >= 4.5, got " + ratio.toFixed(2))
                labels.push(lbl)

                const a11y = it.btn.Accessible && it.btn.Accessible.name ? String(it.btn.Accessible.name) : ""
                verify(a11y.indexOf(it.label) !== -1 && it.a11yRe.test(a11y),
                    data.tag + ": explicit Accessible.name required for " + it.label + ", got '" + a11y + "'")
            }

            verify(rects[0].r <= rects[1].x + 0.5 && rects[1].r <= rects[2].x + 0.5,
                data.tag + ": items must appear left-to-right without overlap")
            const cy0 = rects[0].y + rects[0].h / 2
            const cy1 = rects[1].y + rects[1].h / 2
            const cy2 = rects[2].y + rects[2].h / 2
            verify(Math.abs(cy1 - cy0) <= 2 && Math.abs(cy2 - cy0) <= 2,
                data.tag + ": scope items must stay on one horizontal row")

            // Isolation icon on first item; explicit lock glyphs and muted treatment on Project & Remote.
            verify(hasIsolationIndicator(scope.machine), data.tag + ": Máy này must show an isolation indicator")
            verify(hasLockIndicator(scope.project), data.tag + ": Project must show a visible lock")
            verify(hasLockIndicator(scope.remote), data.tag + ": Remote must show a visible lock")
            verify(colorHex(labels[1].color) !== colorHex(labels[0].color) || scope.project.opacity < scope.machine.opacity,
                data.tag + ": Project must be visually muted relative to Máy này")
            verify(colorHex(labels[2].color) !== colorHex(labels[0].color) || scope.remote.opacity < scope.machine.opacity,
                data.tag + ": Remote must be visually muted relative to Máy này")

            // Explanation popup fits inside chat bounds without clipping for every item at this size.
            for (let i = 0; i < items.length; ++i) {
                mouseClick(items[i].btn)
                const popup = findScopePopup(chat)
                verify(popup !== null, data.tag + ": expected aiScopePopup for " + items[i].label)
                tryVerify(() => isPopupOpen(popup), 1000, data.tag + ": aiScopePopup must open for " + items[i].label)
                waitLayout(chat)
                const expl = findScopeExplanation(chat, popup)
                verify(expl !== null, data.tag + ": expected visible aiScopeExplanation")
                verifyPopupFits(chat, popup, expl, data.tag + "/" + items[i].label)
                keyClick(Qt.Key_Escape)
                tryVerify(() => !isPopupOpen(popup), 1000)
            }
        }

        function test_explanations_keyboard_and_no_unlock_actions() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(520, 500, true)
            const scope = requireScopeItems(chat)
            scene.sent = []

            const rawTokens = ["isolated", "unverified", "project-id-unsupported", "per-chat-unsupported", "CLIHistory", "ForkProject"]
            verifyNoRawMetadata([scope.bar], rawTokens, "bar")

            // 1. Click opens Máy này explanation.
            mouseClick(scope.machine)
            const popup = findScopePopup(chat)
            verify(popup !== null, "Expected aiScopePopup")
            tryVerify(() => isPopupOpen(popup), 1000)
            waitLayout(chat)
            let expl = findScopeExplanation(chat, popup)
            verify(expl !== null, "Expected visible aiScopeExplanation for Máy này")
            verifyExactCopy("machine", popup, expl)
            verifyNoRawMetadata([scope.bar, popup], rawTokens, "machine-click")
            verifyNoUnlockAffordance(popup, "machine")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            // 2. Space opens Project explanation.
            scope.project.forceActiveFocus(Qt.TabFocusReason)
            compare(scope.project.activeFocus, true)
            keyClick(Qt.Key_Space)
            tryVerify(() => isPopupOpen(popup), 1000, "Space must open Project explanation")
            waitLayout(chat)
            expl = findScopeExplanation(chat, popup)
            verify(expl !== null, "Expected visible aiScopeExplanation for Project")
            verifyExactCopy("project", popup, expl)
            verifyNoRawMetadata([scope.bar, popup], rawTokens, "project-space")
            verifyNoUnlockAffordance(popup, "project")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            // 3. Return opens Remote explanation.
            scope.remote.forceActiveFocus(Qt.TabFocusReason)
            compare(scope.remote.activeFocus, true)
            keyClick(Qt.Key_Return)
            tryVerify(() => isPopupOpen(popup), 1000, "Return must open Remote explanation")
            waitLayout(chat)
            expl = findScopeExplanation(chat, popup)
            verify(expl !== null, "Expected visible aiScopeExplanation for Remote")
            verifyExactCopy("remote", popup, expl)
            verifyNoRawMetadata([scope.bar, popup], rawTokens, "remote-return")
            verifyNoUnlockAffordance(popup, "remote")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            // 4. Keypad Enter also opens explanation without sending any D-Bus action.
            scope.machine.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Enter)
            tryVerify(() => isPopupOpen(popup), 1000, "Keypad Enter must open explanation")
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            compare(scene.sent, [], "Scope bar buttons must only open local explanations and send no D-Bus actions")
        }

        function test_legacy_and_unknown_locks_stay_safely_locked_data() {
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

        function test_legacy_and_unknown_locks_stay_safely_locked(data) {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const extra = Object.assign({}, data.world)
            if (extra.Source === undefined)
                delete extra.Source
            if (extra.Locks === undefined)
                delete extra.Locks
            scene.world = Object.assign({ State: "ready", Lazy: true, Unlimited: true }, extra)
            loader.width = 480
            loader.height = 420
            loader.setSource("TrialChat.qml", { sessionBus: scene.fakeBus, availableHeight: 420 })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const chat = loader.item
            tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
            chat.serviceOwned = true
            chat.warmedAt = Date.now()
            waitLayout(chat)

            compare(chat.phase, "ready", data.tag + ": helper metadata must not trigger protocol error")
            compare(chat.note, "", data.tag + ": no error note expected")
            compare(chat.desktop, true)

            const scope = requireScopeItems(chat)
            const lockedReview = verifyDesktopReviewLocked(chat, data.tag + "/review", false)
            scene.sent = []
            mouseClick(lockedReview.ctrl)
            wait(20)
            compare(chat.autoDemo, false, data.tag + ": clicking locked review control must stay inert")
            compare(chat.anyPopupOpen, false, data.tag + ": clicking locked review control must not open a menu")
            verifyNoRawMetadata([scope.bar, lockedReview.ctrl], data.forbidden, data.tag + "/review")

            const checks = [
                { btn: scope.machine, kind: "machine" },
                { btn: scope.project, kind: "project" },
                { btn: scope.remote, kind: "remote" }
            ]
            for (let i = 0; i < checks.length; ++i) {
                mouseClick(checks[i].btn)
                const popup = findScopePopup(chat)
                verify(popup !== null, data.tag + ": expected aiScopePopup")
                tryVerify(() => isPopupOpen(popup), 1000)
                waitLayout(chat)
                const expl = findScopeExplanation(chat, popup)
                verify(expl !== null, data.tag + ": expected visible aiScopeExplanation")
                verifyExactCopy(checks[i].kind, popup, expl)
                verifyNoRawMetadata([scope.bar, popup], data.forbidden, data.tag + "/" + checks[i].kind)
                verifyNoUnlockAffordance(popup, data.tag + "/" + checks[i].kind)
                keyClick(Qt.Key_Escape)
                tryVerify(() => !isPopupOpen(popup), 1000)
            }

            compare(scene.sent, [], data.tag + ": unknown or permissive flags must never unlock actions")
        }

        function test_desktop_review_mode_inert() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(544, 472, true, { Models: sampleModels, Efforts: sampleEfforts })
            const res = verifyDesktopReviewLocked(chat, "desktop-544", true)
            const ctrl = res.ctrl
            const review = res.review
            const compBox = findVisible(chat, "aiComposer")
            const modelChip = findVisible(compBox, "aiModelChip")
            const composer = findComposer(chat, [])
            const sendBtn = findVisible(compBox, "aiSend")
            verify(compBox && modelChip && composer && sendBtn)

            // Pointer click on locked review control never focuses, opens a menu, toggles Auto, or sends.
            scene.sent = []
            mouseClick(ctrl)
            wait(20)
            compare(ctrl.activeFocus, false, "clicking locked review control must not give focus")
            compare(chat.anyPopupOpen, false, "clicking locked review control must not open any menu")
            compare(chat.autoDemo, false, "clicking locked review control must not activate Auto")
            compare(scene.sent, [], "clicking locked review control must not send D-Bus actions")

            // Tabbing past modelChip skips locked review control and hidden aiReviewMode to aiSend (and Backtab returns).
            composer.text = "Kiểm tra Tab"
            waitLayout(chat)
            modelChip.forceActiveFocus(Qt.TabFocusReason)
            compare(modelChip.activeFocus, true)
            keyClick(Qt.Key_Tab)
            tryCompare(Window.window, "activeFocusItem", sendBtn, 500)
            verify(!ctrl.activeFocus && !review.activeFocus)
            keyClick(Qt.Key_Backtab)
            tryCompare(Window.window, "activeFocusItem", modelChip, 500)
            verify(!ctrl.activeFocus && !review.activeFocus)

            // Programmatic focus, popup open, click, and activation attempts stay inert on desktop.
            ctrl.forceActiveFocus(Qt.TabFocusReason)
            compare(ctrl.activeFocus, false, "disabled locked review control must refuse programmatic focus")
            review.popup.open()
            review.activated(1)
            if (ctrl !== review && "popup" in ctrl && ctrl.popup)
                ctrl.popup.open()
            if (ctrl !== review && typeof ctrl.clicked === "function")
                ctrl.clicked()
            wait(20)
            compare(chat.autoDemo, false, "Desktop review control and hidden selector must ignore Auto activation")
            compare(review.currentIndex, 0, "Hidden review selector index must remain reset on desktop")
            verify(!review.popup.opened && !review.popup.visible, "Review popup must stay closed on desktop")
            compare(chat.anyPopupOpen, false, "No popup may open from desktop review control")
            compare(scene.sent, [], "No D-Bus action may be sent from desktop review control")
        }

        function test_desktop_switch_resets_auto_and_toggles_scope_bar() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            // Start in non-desktop mode: old review selector works and scope bar stays hidden.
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
            compare(findVisible(chat, "aiScopeBar"), null, "Non-desktop mode must not show aiScopeBar")

            const review = findVisible(chat, "aiReviewMode")
            verify(review !== null, "Non-desktop harness must keep visible aiReviewMode")
            compare(desktopReviewControls(chat), [review], "Non-desktop must show only aiReviewMode beside model")
            compare(review.displayText, "Ask Review")
            review.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Down)
            wait(20)
            compare(review.currentIndex, 1)
            compare(chat.autoDemo, true)
            keyClick(Qt.Key_Space)
            tryCompare(review.popup, "opened", true, 1000)

            // Switch to desktop on the same View: resets pending Auto mode, closes review popup,
            // shows scope bar and clearly locked Auto / Ask Review control without stale Auto state.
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
            const switched = verifyDesktopReviewLocked(chat, "switch-to-desktop", true)
            mouseClick(switched.ctrl)
            review.activated(1)
            wait(20)
            compare(chat.autoDemo, false, "Stale non-desktop mode must not re-enable Auto on desktop")
            compare(chat.anyPopupOpen, false)
            const topNotice = findVisible(chat, "aiTopNoticeText")
            if (topNotice)
                verify(String(topNotice.text).indexOf("Auto") === -1, "Auto demo hint must clear on desktop")

            const scope = requireScopeItems(chat)
            mouseClick(scope.machine)
            const popup = findScopePopup(chat)
            verify(popup !== null)
            tryVerify(() => isPopupOpen(popup), 1000)

            // Switch back to non-desktop: closes scope popup, hides scope bar and locked control, restores selector.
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

            tryVerify(() => !isPopupOpen(popup), 1000, "aiScopePopup must close when desktop becomes false")
            compare(findVisible(chat, "aiScopeBar"), null, "aiScopeBar must hide when desktop becomes false")
            compare(review.visible, true, "Non-desktop review selector must return when desktop becomes false")
            compare(review.enabled, true)
            verify(review.width > 0)
            compare(review.displayText, "Ask Review")
            compare(desktopReviewControls(chat), [review], "Switching off desktop must hide locked review control")
        }

        function test_popup_close_triggers_and_menu_coordination() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(366, 350, false, { Models: sampleModels, Efforts: sampleEfforts })
            const scope = requireScopeItems(chat)

            // 1. Esc closes popup and returns keyboard focus to opener button.
            scope.machine.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            const popup = findScopePopup(chat)
            verify(popup !== null, "Expected aiScopePopup")
            tryVerify(() => isPopupOpen(popup), 1000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000, "Esc must close aiScopePopup")
            tryCompare(scope.machine, "activeFocus", true, 500)

            // 2. Outside click closes popup.
            mouseClick(scope.project)
            tryVerify(() => isPopupOpen(popup), 1000)
            waitLayout(chat)
            const frame = popupVisual(popup)
            const rp = rectIn(frame, chat)
            const rb = rectIn(scope.bar, chat)
            const candidates = [
                { x: 24, y: 72 },
                { x: chat.width - 24, y: 72 },
                { x: Math.round(chat.width / 2), y: 72 },
                { x: 24, y: 120 }
            ]
            const pt = candidates.find(p =>
                !(p.x >= rp.x && p.x <= rp.r && p.y >= rp.y && p.y <= rp.b)
                && !(p.x >= rb.x && p.x <= rb.r && p.y >= rb.y && p.y <= rb.b))
            verify(pt !== undefined, "Need an empty outside point inside chat")
            mouseClick(chat, pt.x, pt.y)
            tryVerify(() => !isPopupOpen(popup), 1000, "Outside click must close aiScopePopup")

            // 3. Tab hide closes popup and keeps it closed on re-show.
            mouseClick(scope.remote)
            tryVerify(() => isPopupOpen(popup), 1000)
            loader.visible = false
            tryVerify(() => !isPopupOpen(popup), 1000, "Tab hide must close aiScopePopup")
            loader.visible = true
            waitLayout(chat)
            verify(!isPopupOpen(popup), "aiScopePopup must stay closed after tab re-show")

            // 4. Coordinates with settings, attach, and model menus in both directions.
            const settingsBtn = findVisible(chat, "aiHeaderSettings")
            const settingsMenu = findObj(chat, "aiSettingsMenu")
            const attachBtn = findVisible(chat, "aiAttach")
            const attachMenu = findObj(chat, "aiAttachMenu")
            const modelChip = findVisible(chat, "aiModelChip")
            verify(settingsBtn && settingsMenu && attachBtn && attachMenu && modelChip)

            mouseClick(scope.machine)
            tryVerify(() => isPopupOpen(popup), 1000)
            settingsBtn.clicked()
            tryCompare(settingsMenu, "opened", true, 1000)
            tryVerify(() => !isPopupOpen(popup), 1000, "Opening settings menu must close aiScopePopup")

            scope.project.clicked()
            tryVerify(() => isPopupOpen(popup), 1000)
            tryCompare(settingsMenu, "opened", false, 1000)

            attachBtn.clicked()
            tryCompare(attachMenu, "opened", true, 1000)
            tryVerify(() => !isPopupOpen(popup), 1000, "Opening attach menu must close aiScopePopup")
            attachMenu.close()
            tryCompare(attachMenu, "opened", false, 1000)

            mouseClick(scope.remote)
            tryVerify(() => isPopupOpen(popup), 1000)
            modelChip.clicked()
            tryVerify(() => !isPopupOpen(popup), 1000, "Opening model menu must close aiScopePopup")
            keyClick(Qt.Key_Escape)
            wait(20)

            // 5. Hiding composer (sign-out confirmation) closes popup and hides scope bar.
            mouseClick(scope.machine)
            tryVerify(() => isPopupOpen(popup), 1000)
            chat.sessionEntry.triggered()
            tryCompare(chat, "shareNoticeOpen", true, 1000)
            tryVerify(() => findVisible(chat, "aiSignOutConfirm") !== null, 1000)
            tryVerify(() => !isPopupOpen(popup), 1000, "Opening share/sign-out notice must close aiScopePopup")
            compare(findVisible(chat, "aiScopeBar"), null, "aiScopeBar must hide when composer is hidden")
            keyClick(Qt.Key_Escape)
            tryCompare(chat, "shareNoticeOpen", false, 1000)
            verify(findVisible(chat, "aiScopeBar") !== null, "aiScopeBar must return with composer")
        }

        function test_draft_preservation_and_composer_enter_unaffected() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const chat = loadChat(520, 500, true)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            const draft = "Bản nháp giữ nguyên 123"
            composer.text = draft
            composer.cursorPosition = 8
            waitLayout(chat)

            const scope = requireScopeItems(chat)
            scene.sent = []

            // Open and dismiss all three scope explanations via click, Space and Return.
            mouseClick(scope.machine)
            const popup = findScopePopup(chat)
            verify(popup !== null)
            tryVerify(() => isPopupOpen(popup), 1000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            scope.project.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryVerify(() => isPopupOpen(popup), 1000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            scope.remote.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            tryVerify(() => isPopupOpen(popup), 1000)
            keyClick(Qt.Key_Escape)
            tryVerify(() => !isPopupOpen(popup), 1000)

            compare(composer.text, draft, "Interacting with scope bar must preserve composer draft")
            compare(AiDraft.get(chat.currentDraftKey()).text, draft, "Persisted draft must remain intact")
            compare(scene.sent, [], "No D-Bus action may be sent by scope bar interactions")

            // Composer retains Shift+Enter newline and Enter send without triggering scope popup.
            composer.forceActiveFocus()
            composer.cursorPosition = composer.text.length
            keyClick(Qt.Key_Return, Qt.ShiftModifier)
            wait(20)
            compare(composer.text, draft + "\n", "Shift+Enter must still insert newline")
            verify(!isPopupOpen(popup), "Shift+Enter in composer must not open aiScopePopup")
            compare(scene.sent, [], "Shift+Enter must not send")

            keyClick(Qt.Key_Return)
            tryVerify(() => scene.sent.some(r => r.indexOf("turn:") === 0), 2000)
            const turnReq = scene.sent.find(r => r.indexOf("turn:") === 0)
            compare(JSON.parse(turnReq.slice(5)).Text, draft, "Enter must still send the draft")
            verify(!isPopupOpen(popup), "Enter in composer must not open aiScopePopup")
        }

        function test_initial_pending_and_offline_hide_review_mode() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            const held = []
            const localBus = ({ asyncCall: (msg, resolve, reject) => { held.push({ resolve: resolve, reject: reject }) } })
            function verifyInert(chat, tag) {
                const review = findObj(chat, "aiReviewMode")
                verify(review !== null, tag + ": expected aiReviewMode")
                compare(review.visible, false, tag + ": aiReviewMode must stay hidden")
                compare(review.enabled, false, tag + ": aiReviewMode must stay disabled")
                compare(review.width, 0, tag + ": aiReviewMode must take zero width")
                compare(review.activeFocusOnTab, false, tag + ": aiReviewMode must not take Tab focus")
                compare(review.focusPolicy, Qt.NoFocus, tag + ": aiReviewMode must have Qt.NoFocus")
                verify(review.Accessible.ignored === true || review.Accessible.role === Accessible.NoRole,
                    tag + ": aiReviewMode must have no accessible role")
                compare(desktopReviewControls(chat).length, 0,
                    tag + ": offline/initial unknown page must hide desktop review control too")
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
            compare(chat.phase, "offline")
            verifyInert(chat, "initial-pending")

            // Initial request fails: stays offline and aiReviewMode remains unavailable.
            held.shift().reject(replyObj.createObject(scene, {
                isError: true, error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" }
            }))
            tryVerify(() => !chat.pending && chat.phase === "offline", 2000)
            verifyInert(chat, "initial-offline-error")

            // Keep transportEnabled=false harness intact without sending bus calls.
            loader.setSource("")
            wait(0)
            loader.setSource("TrialChat.qml", { transportEnabled: false, sessionBus: localBus, availableHeight: 350 })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            const hr = findVisible(loader.item, "aiReviewMode")
            verify(hr !== null && hr.enabled && hr.width > 0, "transportEnabled=false must keep aiReviewMode available")
            compare(desktopReviewControls(loader.item), [hr], "transportEnabled=false must show only aiReviewMode")
            compare(held.length, 0, "transportEnabled=false must not send bus calls")
        }
    }
}
