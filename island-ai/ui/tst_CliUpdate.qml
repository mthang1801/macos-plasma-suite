import QtQuick
import QtQuick.Templates as T
import QtQuick.Window
import QtTest
import org.kde.kquickcontrolsaddons as KAddons
import "AiDraft.js" as AiDraft

// Desktop CLI update indicator on Cài đặt, version display, and literal "agy update" copy.
Item {
    id: scene
    width: 560
    height: 520

    property var sent: []
    property var world: ({})

    Loader {
        id: host
        width: 520
        height: 472
    }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    Component { id: boardComponent; KAddons.Clipboard {} }

    function reply(req) {
        const state = Object.assign({
            State: "ready", Used: 0, Model: "", View: 1, Rev: 0,
            Run: "a".repeat(32), Lazy: true, Unlimited: true, Desktop: true, Items: []
        }, world)
        if (req.indexOf("poll:") === 0) {
            state.Next = "0:0"
            state.More = false
            state.Blocks = []
        }
        return JSON.stringify(state)
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve) {
            const req = String(msg.arguments[0])
            scene.sent.push(req)
            Qt.callLater(() => {
                const call = replyObj.createObject(scene, { value: scene.reply(req) })
                resolve(call)
            })
        }
    })

    TestCase {
        name: "CliUpdate"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.sent = []
            scene.world = ({})
            host.width = 520
            host.height = 472
            Window.window.requestActivate()
        }

        function cleanup() {
            host.source = ""
            wait(0)
            AiDraft.clear()
        }

        function loadChat(w, h) {
            host.width = w
            host.height = h
            host.setSource("TrialChat.qml", { sessionBus: scene.fakeBus })
            tryVerify(() => host.status === Loader.Ready, 2000)
            const chat = host.item
            chat.availableHeight = h
            tryVerify(() => chat.phase !== "offline" && !chat.pending, 2000)
            chat.serviceOwned = true
            if (scene.world.Desktop !== false)
                tryVerify(() => scene.sent.indexOf("seen:1") !== -1, 1000, "desktop tab must send seen:1")
            waitForPolish(host)
            wait(20)
            return chat
        }

        function findAll(root, pred, out, seen) {
            out = out || []
            seen = seen || []
            if (!root || seen.indexOf(root) !== -1)
                return out
            seen.push(root)
            if (pred(root))
                out.push(root)
            const next = [root.contentItem, root.item]
                .concat(Array.from(root.children || []), Array.from(root.data || []))
            for (const child of next)
                findAll(child, pred, out, seen)
            return out
        }

        function find(root, name) {
            const hits = findAll(root, n => n.objectName === name)
            return hits.length > 0 ? hits[0] : null
        }

        function visibleTexts(root) {
            return findAll(root, n => n instanceof Text && n.visible && n.text.length > 0)
        }

        // Actionable menu rows added for CLI updates, excluding built-in session/retry/style actions.
        function updateActions(menu) {
            const standard = ["aiStatusMenuItem", "aiLogoutMenuItem", "aiConnectMenuItem", "aiRetryMenuItem", "aiReplyStyleMenuItem"]
            return findAll(menu.contentItem, n => n instanceof T.ItemDelegate && n.visible && n.enabled
                && n.Accessible.role === Accessible.MenuItem && standard.indexOf(n.objectName) === -1)
        }

        function openSettings(chat, viaKey) {
            const gear = find(chat, "aiHeaderSettings")
            const menu = find(chat, "aiSettingsMenu")
            verify(gear !== null && gear.visible, "aiHeaderSettings must be visible")
            verify(menu !== null, "aiSettingsMenu must exist")
            if (viaKey) {
                gear.forceActiveFocus(Qt.TabFocusReason)
                keyClick(viaKey)
            } else {
                mouseClick(gear)
            }
            tryCompare(menu, "opened", true, 1000)
            waitForPolish(host)
            waitForRendering(menu.background)
            return { gear: gear, menu: menu }
        }

        function setClipboard(text) {
            const board = boardComponent.createObject(scene)
            board.content = text
            board.destroy()
        }

        function clipboard() {
            const board = boardComponent.createObject(scene)
            const text = String(board.content)
            board.destroy()
            return text
        }

        function exactText(actual, expected, label) {
            compare(Array.from(actual, c => c.codePointAt(0)).join(" "),
                Array.from(expected, c => c.codePointAt(0)).join(" "), label)
        }

        function test_desktop_update_dot_rendered_on_settings_button() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
            // Numeric X.Y.Z order: 1.10.0 is newer than 1.9.9 even though lexicographically smaller.
            scene.world = ({ Desktop: true, CLIInstalled: "1.9.9", CLILatest: "1.10.0" })
            const chat = loadChat(366, 350)
            tryVerify(() => scene.sent.indexOf("seen:1") !== -1, 1000, "desktop tab must send seen:1")

            const gear = find(chat, "aiHeaderSettings")
            verify(gear !== null && gear.visible, "aiHeaderSettings must be visible")
            waitForRendering(gear)
            const dot = find(gear, "aiCliUpdateDot")
            verify(dot !== null, "aiCliUpdateDot must exist on aiHeaderSettings when a newer CLI exists")
            verify(dot.visible && dot.opacity > 0, "aiCliUpdateDot must be visibly rendered")
            verify(dot.width >= 4 && dot.width <= 12 && dot.height >= 4 && dot.height <= 12,
                "aiCliUpdateDot must be a small dot: " + dot.width + "x" + dot.height)
            verify(Math.abs(dot.width - dot.height) <= 1, "aiCliUpdateDot must be round/square")
            const p = dot.mapToItem(gear, 0, 0)
            verify(p.x >= -1 && p.y >= -1 && p.x + dot.width <= gear.width + 1 && p.y + dot.height <= gear.height + 1,
                "aiCliUpdateDot must stay inside aiHeaderSettings")

            // Once installed catches up to latest, the dot disappears on the next page.
            scene.world = ({ Desktop: true, CLIInstalled: "1.10.0", CLILatest: "1.10.0", View: 2 })
            chat.pollNow()
            tryVerify(() => {
                const cur = find(gear, "aiCliUpdateDot")
                return cur === null || !cur.visible
            }, 1000, "aiCliUpdateDot must hide once installed reaches latest")
        }

        function test_settings_menu_shows_both_versions_and_copies_literal_command() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
            scene.world = ({ Desktop: true, CLIInstalled: "1.6.4", CLILatest: "1.7.2" })
            const chat = loadChat(366, 350)
            setClipboard("untouched")

            const s = openSettings(chat, 0)
            const texts = visibleTexts(s.menu.contentItem)
            const joined = texts.map(t => t.text).join("\n")
            verify(joined.indexOf("1.6.4") !== -1 && joined.indexOf("1.7.2") !== -1,
                "Cài đặt must show both installed (1.6.4) and latest (1.7.2) versions, got:\n" + joined)
            for (const t of texts)
                compare(t.truncated, false, "menu text must not truncate: " + t.text)
            verify(s.menu.width <= chat.width, "menu must fit inside panel width")

            const logout = find(s.menu.contentItem, "aiLogoutMenuItem")
            verify(logout !== null && logout.visible && logout.enabled, "existing disconnect entry must remain")

            const actions = updateActions(s.menu)
            compare(actions.length, 1, "Cài đặt must offer one copy action for the CLI update")

            const sentBefore = scene.sent.length
            mouseClick(actions[0])
            tryCompare(s.menu, "visible", false, 1000)
            exactText(clipboard(), "agy update", "clipboard must hold exact literal command")
            compare(scene.sent.length, sentBefore, "copy action must never send bus requests or run commands")
            const boardLoader = find(chat, "aiClipboard")
            verify(boardLoader !== null, "aiClipboard loader must exist")
            compare(boardLoader.item, null, "clipboard loader must deactivate after one-shot write")
        }

        function test_settings_menu_keyboard_navigation_and_copy() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
            scene.world = ({ Desktop: true, CLIInstalled: "1.9.9", CLILatest: "1.10.0" })
            const chat = loadChat(520, 472)
            setClipboard("untouched")

            // Down on focused gear opens Cài đặt with marksFirst=false preserved.
            const s = openSettings(chat, Qt.Key_Down)
            compare(s.menu.current, -1, "marksFirst=false must leave no row marked on open")
            keyClick(Qt.Key_Return)
            compare(s.menu.opened, true, "Return with no marked row must not trigger any action")
            compare(clipboard(), "untouched")

            // Escape closes and returns focus to aiHeaderSettings.
            keyClick(Qt.Key_Escape)
            tryCompare(s.menu, "visible", false, 1000)
            tryCompare(s.gear, "activeFocus", true, 500)

            // Reopen with Return, walk actionable items via Down/Up, and activate copy via Return.
            keyClick(Qt.Key_Return)
            tryCompare(s.menu, "opened", true, 1000)
            waitForRendering(s.menu.background)
            compare(s.menu.current, -1)

            const actions = updateActions(s.menu)
            compare(actions.length, 1, "update copy action must exist")
            const copyRow = actions[0]
            const logoutRow = find(s.menu.contentItem, "aiLogoutMenuItem")
            const statusRow = find(s.menu.contentItem, "aiStatusMenuItem")
            verify(logoutRow !== null, "aiLogoutMenuItem must exist")

            let sawCopy = false
            let sawLogout = false
            for (let i = 0; i < s.menu.entries.length + 2; ++i) {
                keyClick(Qt.Key_Down)
                compare(statusRow.highlighted, false, "status line must never highlight")
                if (copyRow.highlighted)
                    sawCopy = true
                if (logoutRow.highlighted)
                    sawLogout = true
            }
            verify(sawCopy, "Down must reach the update copy action")
            verify(sawLogout, "Down must still reach Ngắt kết nối")

            // Step back with Up until the copy action is highlighted, then press Return.
            for (let i = 0; i < s.menu.entries.length + 2 && !copyRow.highlighted; ++i)
                keyClick(Qt.Key_Up)
            compare(copyRow.highlighted, true, "Up must reach the update copy action")

            const sentBefore = scene.sent.length
            keyClick(Qt.Key_Return)
            tryCompare(s.menu, "visible", false, 1000)
            exactText(clipboard(), "agy update", "keyboard activation must copy literal command")
            compare(scene.sent.length, sentBefore, "keyboard copy must never execute or call broker")
            tryCompare(s.gear, "activeFocus", true, 500)
        }

        function test_trouble_version_preserved_alongside_cli_update() {
            failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
            scene.world = ({
                State: "idle", Desktop: true,
                Trouble: "check", Version: "9.9.9", Says: "agy 9.9.9 chưa dùng được với Island.",
                CLIInstalled: "1.6.4", CLILatest: "1.10.0"
            })
            const chat = loadChat(480, 440)
            compare(chat.troubleVersion, "9.9.9")
            const title = find(chat, "aiEmptyTitle")
            verify(title !== null && title.text === "agy 9.9.9 chưa dùng được với Island",
                "trouble Version must stay intact: " + (title ? title.text : "missing"))

            const gear = find(chat, "aiHeaderSettings")
            const dot = find(gear, "aiCliUpdateDot")
            verify(dot !== null && dot.visible, "aiCliUpdateDot must still render when update is newer")
            const s = openSettings(chat, 0)
            const joined = visibleTexts(s.menu.contentItem).map(t => t.text).join("\n")
            verify(joined.indexOf("1.6.4") !== -1 && joined.indexOf("1.10.0") !== -1,
                "Cài đặt must show CLIInstalled and CLILatest, not trouble Version")
            compare(joined.indexOf("9.9.9"), -1, "trouble Version must not bleed into update menu")
        }

        function test_no_dot_and_no_action_when_not_newer_invalid_or_non_desktop_data() {
            return [
                { tag: "missing", world: { Desktop: true } },
                { tag: "equal", world: { Desktop: true, CLIInstalled: "1.6.4", CLILatest: "1.6.4" } },
                { tag: "older-numeric", world: { Desktop: true, CLIInstalled: "1.10.0", CLILatest: "1.9.9" } },
                { tag: "unknown-installed", world: { Desktop: true, CLIInstalled: "", CLILatest: "1.10.0" } },
                { tag: "missing-installed", world: { Desktop: true, CLILatest: "1.10.0" } },
                { tag: "missing-latest", world: { Desktop: true, CLIInstalled: "1.6.4" } },
                { tag: "invalid-prefix", world: { Desktop: true, CLIInstalled: "1.6.4", CLILatest: "v1.10.0" } },
                { tag: "invalid-prerelease", world: { Desktop: true, CLIInstalled: "1.6.4", CLILatest: "1.10.0-beta" } },
                { tag: "invalid-installed", world: { Desktop: true, CLIInstalled: "v1.6.4", CLILatest: "1.10.0" } },
                { tag: "invalid-two-part", world: { Desktop: true, CLIInstalled: "1.6.4", CLILatest: "1.10" } },
                { tag: "invalid-command", world: { Desktop: true, CLIInstalled: "1.6.4", CLILatest: "1.10.0; id" } },
                { tag: "non-desktop", world: { Desktop: false, CLIInstalled: "1.6.4", CLILatest: "1.10.0" } }
            ]
        }
        function test_no_dot_and_no_action_when_not_newer_invalid_or_non_desktop(d) {
            failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
            scene.world = d.world
            const chat = loadChat(480, 440)
            compare(chat.phase, "ready")

            const gear = find(chat, "aiHeaderSettings")
            const dot = find(gear, "aiCliUpdateDot")
            verify(dot === null || !dot.visible, d.tag + ": aiCliUpdateDot must stay hidden")

            const s = openSettings(chat, 0)
            compare(updateActions(s.menu).length, 0, d.tag + ": must not show an update action")
            const joined = visibleTexts(s.menu.contentItem).map(t => t.text).join("\n")
            compare(joined.indexOf("agy update"), -1, d.tag + ": must not show copy command")
            const logout = find(s.menu.contentItem, "aiLogoutMenuItem")
            verify(logout !== null && logout.visible && logout.enabled, d.tag + ": session menu item stays intact")
        }
    }
}
