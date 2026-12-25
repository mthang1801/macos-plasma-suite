import QtQuick
import QtQuick.Controls as C
import QtTest
import "drawing.js" as Drawing

// The header and the menu of the tab, each on its own.
Item {
    id: scene
    width: 640
    height: 520

    property var picked: []
    property int wheelsBelow: 0
    readonly property Item stage: panel

    AiTheme { id: colors; panelWidth: panel.width }

    Item {
        id: panel
        x: 20
        y: 20
        width: 366
        height: 350

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.NoButton
            onWheel: scene.wheelsBelow += 1
        }

        AiHeader {
            id: header
            x: colors.pad
            y: colors.pad
            width: panel.width - 2 * colors.pad
            theme: colors
        }

        C.Button {
            id: opener
            x: 52
            y: panel.height - 48
            width: 60
            height: 28
            text: "…"
            onClicked: menu.opened ? menu.close() : menu.openAt(opener)
        }

        AiMenu {
            id: menu
            theme: colors
            panel: panel
            anchorItem: opener
            above: true
            entries: [
                AiMenuEntry { objectName: "eStatus"; text: "1/5"; status: true; enabled: false },
                AiMenuEntry { objectName: "eFirst"; text: "Ghim"; icon: "pin"; onTriggered: scene.picked.push("first") },
                AiMenuEntry { objectName: "eOff"; text: "Lưu trữ"; icon: "archive"; enabled: false
                    onTriggered: scene.picked.push("off") },
                AiMenuEntry { objectName: "eRule"; separator: true },
                AiMenuEntry { objectName: "eLast"; text: "Xóa…"; icon: "trash"; danger: true
                    onTriggered: scene.picked.push("last") },
                AiMenuEntry { objectName: "eNote"; note: true; text: "Dừng câu trả lời trước." }
            ]
        }
    }

    Component { id: plainOpener; Item { width: 10; height: 10 } }

    // A menu as wide as its words.
    Component {
        id: autoMenu
        AiMenu {
            theme: colors
            panel: scene.stage
            anchorItem: opener
            menuWidth: widest + leftPadding + rightPadding
        }
    }
    Component {
        id: longEntry
        AiMenuEntry { text: "Thêm vào các cuộc đã ghim ở đầu danh sách"; icon: "pin" }
    }
    Component {
        id: noteEntry
        AiMenuEntry { note: true; text: "Dừng câu trả lời trước khi xóa cuộc này." }
    }
    Component {
        id: checkedEntry
        AiMenuEntry { text: "Tự động duyệt mọi yêu cầu đọc tệp"; checked: true }
    }
    Component { id: shortEntry; AiMenuEntry { text: "Ghim" } }

    // Rows that are scrolled, as the history will have.
    Component {
        id: rowList
        ListView {
            x: 12
            y: 60
            width: 300
            height: 200
            clip: true
            model: 30
            delegate: C.Button {
                required property int index
                width: 80
                height: 32
                text: index
            }
        }
    }
    Component {
        id: rowMenu
        AiMenu {
            theme: colors
            panel: scene.stage
            entries: [
                AiMenuEntry { text: "Ghim" },
                AiMenuEntry { text: "Lưu trữ" },
                AiMenuEntry { text: "Xóa…" }
            ]
        }
    }

    SignalSpy { id: historySpy; target: header; signalName: "historyClicked" }
    SignalSpy { id: newSpy; target: header; signalName: "newClicked" }

    TestCase {
        name: "HeaderMenu"
        when: windowShown

        function init() {
            panel.y = 20
            panel.width = 366
            panel.height = 350
            header.title = "Island AI"
            header.showsChat = false
            header.newEnabled = false
            header.settingsVisible = true
            scene.picked = []
            scene.wheelsBelow = 0
            historySpy.clear()
            newSpy.clear()
            Window.window.requestActivate()
        }

        function cleanup() {
            menu.close()
            tryCompare(menu, "visible", false)
        }

        function find(node, name, seen) {
            seen = seen || []
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node.objectName === name)
                return node
            const next = [node.contentItem].concat(Array.from(node.data || []), Array.from(node.children || []))
            for (const child of next) {
                const hit = find(child, name, seen)
                if (hit)
                    return hit
            }
            return null
        }

        function count(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return seen.length
            seen.push(node)
            for (const child of Array.from(node.data || []).concat(Array.from(node.children || []), [node.contentItem]))
                count(child, seen)
            return seen.length
        }

        function box(item) {
            const p = item.mapToItem(panel, 0, 0)
            return { x: p.x, y: p.y, r: p.x + item.width, b: p.y + item.height }
        }

        function open() {
            menu.openAt(opener)
            tryCompare(menu, "opened", true)
            waitForRendering(menu.background)
        }

        function test_menu_keys() {
            opener.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true)
            const row = name => find(menu.contentItem, name)
            const lit = () => ["eStatus", "eFirst", "eOff", "eRule", "eLast", "eNote"]
                .filter(name => row(name) && row(name).highlighted)
            compare(lit(), ["eFirst"], "the first entry that can be picked")
            keyClick(Qt.Key_Down)
            compare(lit(), ["eLast"], "Down skips the disabled entry and the rule")
            keyClick(Qt.Key_Down)
            compare(lit(), ["eLast"], "the note is no entry to pick")
            keyClick(Qt.Key_Up)
            compare(lit(), ["eFirst"])
            keyClick(Qt.Key_Up)
            compare(lit(), ["eFirst"], "the status line is no entry to pick")
            keyClick(Qt.Key_Return)
            tryCompare(menu, "visible", false)
            compare(scene.picked, ["first"])
            tryCompare(opener, "activeFocus", true)

            keyClick(Qt.Key_Space)
            tryCompare(menu, "opened", true)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false)
            compare(scene.picked, ["first"])
            tryCompare(opener, "activeFocus", true)
        }

        // The menu was not opened by a click on its button, so only the menu knows where to go back.
        function test_escape_goes_to_the_button_of_the_menu() {
            const history = find(header, "aiHeaderHistory")
            history.forceActiveFocus()
            open()
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false)
            tryCompare(opener, "activeFocus", true)
        }

        function test_escape_goes_to_an_opener_that_is_no_control() {
            failOnWarning(/TypeError|ReferenceError|Cannot assign/)
            const plain = createTemporaryObject(plainOpener, panel)
            menu.opener = plain
            open()
            keyClick(Qt.Key_Escape)
            tryCompare(menu, "visible", false)
            tryCompare(plain, "activeFocus", true)
            menu.opener = Qt.binding(() => menu.anchorItem)
        }

        function test_another_way_of_closing_leaves_the_focus() {
            const history = find(header, "aiHeaderHistory")
            history.forceActiveFocus()
            open()
            menu.close()
            tryCompare(menu, "visible", false)
            wait(30)
            compare(opener.activeFocus, false)
        }

        function textsOf(node, out) {
            if (node instanceof Text && node.visible)
                out.push(node)
            for (const child of Array.from(node.children || []))
                textsOf(child, out)
            return out
        }

        function test_menu_as_wide_as_its_words_data() {
            // What a row adds to its words: 8 px on each side of the row and of the menu,
            // and 24 for an icon or a check mark. A note has no padding of its own when narrow.
            return [
                { tag: "long-label", entry: longEntry, around: 16 + 16 + 24 },
                { tag: "note", entry: noteEntry, around: 16 },
                { tag: "checked", entry: checkedEntry, around: 16 + 16 + 24 }
            ]
        }
        function test_menu_as_wide_as_its_words(d) {
            const wide = createTemporaryObject(autoMenu, scene)
            wide.entries = [createTemporaryObject(shortEntry, scene), createTemporaryObject(d.entry, scene)]
            wide.openAt(opener)
            tryCompare(wide, "opened", true)
            waitForRendering(wide.background)
            const texts = textsOf(wide.contentItem, []).filter(t => t.text.length > 0)
            compare(texts.length, 2)
            const words = texts[1]
            verify(words.implicitWidth > 150, "a long text: " + words.implicitWidth)
            compare(words.truncated, false)
            compare(words.lineCount, 1)
            fuzzyCompare(wide.width, Math.ceil(words.implicitWidth) + d.around, 1)
            wide.close()
            tryCompare(wide, "visible", false)
        }

        function test_settings_menu_widens_for_a_long_row() {
            header.settingsMenu.panel = panel
            header.settingsMenu.entries = [createTemporaryObject(longEntry, scene)]
            const gear = find(header, "aiHeaderSettings")
            header.settingsMenu.openAt(gear)
            tryCompare(header.settingsMenu, "opened", true)
            waitForRendering(header.settingsMenu.background)
            const words = textsOf(header.settingsMenu.contentItem, [])[0]
            const width = header.settingsMenu.width, cut = words.truncated
            header.settingsMenu.close()
            tryCompare(header.settingsMenu, "visible", false)
            header.settingsMenu.entries = []
            compare(cut, false)
            verify(width > colors.settingsMenu, "width " + width)
        }

        function test_menu_of_a_row_belongs_to_the_panel() {
            const list = createTemporaryObject(rowList, panel)
            const of = createTemporaryObject(rowMenu, scene)
            waitForRendering(list)
            of.openAt(list.itemAtIndex(2))
            tryCompare(of, "opened", true)
            compare(of.parent, panel)
            of.close()
            tryCompare(of, "visible", false)
            compare(of.anchorItem, null, "the row is let go")
        }

        function test_a_closed_menu_ignores_scrolling_and_resizing_data() {
            return [{ tag: "row", row: true }, { tag: "button", row: false }]
        }
        function test_a_closed_menu_ignores_scrolling_and_resizing(d) {
            const list = createTemporaryObject(rowList, panel)
            const of = d.row ? createTemporaryObject(rowMenu, scene) : menu
            waitForRendering(list)
            of.openAt(d.row ? list.itemAtIndex(2) : opener)
            tryCompare(of, "opened", true)
            of.close()
            tryCompare(of, "visible", false)
            wait(30)
            const seen = []
            const watched = ["x", "y", "width", "height", "anchorAt", "room"].map(name => {
                const note = () => seen.push(name)
                of[name + "Changed"].connect(note)
                return [of[name + "Changed"], note]
            })
            list.contentY = 40
            list.x += 10
            opener.x += 10
            panel.width = 500
            panel.height = 420
            wait(30)
            opener.x = 52
            for (const [signal, note] of watched)
                signal.disconnect(note)
            compare(seen, [])
        }

        function test_menu_of_a_row_never_leaves_the_panel_data() {
            // The row's top edge in the panel, and the side the menu asks for.
            return [{ tag: "no-room-above", top: 2, above: true }, { tag: "no-room-below", top: 300, above: false },
                    { tag: "scrolled-out", top: -20, above: true }]
        }
        function test_menu_of_a_row_never_leaves_the_panel(d) {
            panel.height = d.above ? 350 : 340
            const list = createTemporaryObject(rowList, panel, { y: d.top, height: 340 })
            waitForRendering(list)
            const of = createTemporaryObject(rowMenu, scene, { above: d.above })
            of.openAt(list.itemAtIndex(0))
            tryCompare(of, "opened", true)
            waitForRendering(of.background)
            const m = box(of.background)
            verify(of.height >= 44, "height " + of.height)
            verify(m.y >= 0 && m.b <= panel.height, "from " + m.y + " to " + m.b)
            of.close()
            tryCompare(of, "visible", false)
        }

        function test_menu_closes_when_its_row_goes() {
            const list = createTemporaryObject(rowList, panel)
            const of = createTemporaryObject(rowMenu, scene)
            waitForRendering(list)
            of.openAt(list.itemAtIndex(2))
            tryCompare(of, "opened", true)
            list.model = 0
            tryCompare(of, "visible", false)
        }

        function test_a_disabled_entry_does_nothing() {
            open()
            mouseClick(find(menu.contentItem, "eOff"))
            find(menu.contentItem, "eOff").triggered()
            compare(scene.picked, [])
            compare(menu.opened, true)
        }

        function test_a_second_press_on_its_button_closes_it() {
            mouseClick(opener)
            tryCompare(menu, "opened", true)
            mouseClick(opener)
            tryCompare(menu, "visible", false)
            wait(30)
            compare(menu.visible, false, "it must not open again")
        }

        function test_menu_stays_in_a_small_panel_and_scrolls() {
            panel.width = 260
            panel.height = 120
            open()
            const m = box(menu.background), b = box(opener)
            verify(m.x >= 0 && m.r <= panel.width, "sideways " + m.x + " to " + m.r)
            verify(m.y >= 0, "over the top edge: " + m.y)
            compare(Math.round(b.y - m.b), 4, "4 px above its button, never over it")
            const body = menu.contentItem
            verify(body.contentHeight > body.height, "it must scroll")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            const last = find(menu.contentItem, "eLast")
            tryVerify(() => last.mapToItem(body, 0, 0).y >= -0.5
                && last.mapToItem(body, 0, last.height).y <= body.height + 0.5,
                500, "the highlighted entry is scrolled into view")
        }

        function test_menu_follows_its_button() {
            open()
            const before = box(menu.background)
            opener.y -= 40
            const after = box(menu.background)
            opener.y = Qt.binding(() => panel.height - 48)
            compare(Math.round(before.b - after.b), 40)
        }

        function test_a_hundred_openings_leave_no_objects() {
            open()
            menu.close()
            tryCompare(menu, "visible", false)
            const counted = () => count(panel, []) + count(menu.contentItem, []) + count(scene.Window.window.contentItem, [])
            const before = counted()
            for (let i = 0; i < 100; ++i) {
                menu.openAt(opener)
                menu.close()
            }
            tryCompare(menu, "visible", false)
            wait(30)
            compare(counted(), before)
        }

        function test_the_wheel_does_not_reach_what_is_below() {
            open()
            mouseWheel(menu.contentItem, menu.contentItem.width / 2, 20, 0, -120)
            mouseWheel(menu.contentItem, menu.contentItem.width / 2, 20, 0, 120)
            mouseWheel(menu.background, 4, 4, 0, -120)
            compare(scene.wheelsBelow, 0)
        }

        function test_a_cut_title_is_shown_whole_on_hover() {
            const brand = find(header, "aiHeaderBrand")
            const title = find(header, "aiHeaderTitle")
            header.showsChat = true
            header.title = "So sánh ba cách lập chỉ mục cho bảng đơn hàng của kho miền Bắc trong quý bốn"
            waitForPolish(panel)
            wait(20)
            compare(title.truncated, true)
            mouseMove(brand, 40, 10)
            wait(250)
            compare(brand.tip.visible, false)
            tryCompare(brand.tip, "visible", true, 600)
            compare(brand.tip.text, header.title)
            verify(brand.tip.y >= brand.height, "below the title")
            mouseMove(scene, scene.width - 2, scene.height - 2)
            tryCompare(brand.tip, "visible", false, 500)

            header.title = "Ngắn"
            waitForPolish(panel)
            mouseMove(brand, 30, 10)
            wait(600)
            compare(brand.tip.visible, false, "nothing to add to a whole title")
        }

        function test_a_title_written_from_the_right_stays_at_the_left() {
            header.title = "מסד הנתונים"
            waitForPolish(panel)
            compare(find(header, "aiHeaderTitle").horizontalAlignment, Text.AlignLeft)
        }

        function test_buttons_without_words_are_named_by_a_tip_data() {
            return [
                { tag: "settings", name: "aiHeaderSettings", words: "Cài đặt", narrow: false },
                { tag: "history", name: "aiHeaderHistory", words: "Lịch sử", narrow: true },
                { tag: "new", name: "aiHeaderNew", words: "Cuộc mới", narrow: true }
            ]
        }
        function test_buttons_without_words_are_named_by_a_tip(d) {
            header.newEnabled = true
            header.showsChat = d.narrow
            waitForPolish(panel)
            wait(20)
            const button = find(header, d.name)
            mouseMove(button, button.width / 2, button.height / 2)
            wait(250)
            compare(button.tip.visible, false)
            tryCompare(button.tip, "visible", true, 600)
            compare(button.tip.text, d.words)
            verify(button.tip.y >= button.height, "below the button")
            mouseMove(scene, scene.width - 2, scene.height - 2)
            tryCompare(button.tip, "visible", false, 500)
            button.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(button.tip, "visible", true, 100, "a key does not wait")
            mouseMove(scene, scene.width - 2, scene.height - 2)
        }

        // One tip at a time: that of the last input.
        function test_one_tip_and_the_last_input_has_it() {
            header.newEnabled = true
            header.showsChat = true
            waitForPolish(panel)
            wait(20)
            const gear = find(header, "aiHeaderSettings")
            const plus = find(header, "aiHeaderNew")
            const history = find(header, "aiHeaderHistory")
            // An earlier test may have left the focus on one of them.
            opener.forceActiveFocus()
            mouseMove(gear, gear.width / 2, gear.height / 2)
            tryCompare(gear.tip, "visible", true, 600)
            plus.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(plus.tip, "visible", true, 100)
            tryCompare(gear.tip, "visible", false, 100, "the keys came last")
            // The pointer moves again, on the button it was on.
            mouseMove(gear, gear.width / 2 + 2, gear.height / 2)
            tryCompare(plus.tip, "visible", false, 100)
            tryCompare(gear.tip, "visible", true, 600)
            // And onto another one.
            mouseMove(history, history.width / 2, history.height / 2)
            tryCompare(history.tip, "visible", true, 600)
            compare(gear.tip.visible, false)
            compare(plus.tip.visible, false)
            // It leaves: the focused button has its tip back.
            mouseMove(scene, scene.width - 2, scene.height - 2)
            tryCompare(plus.tip, "visible", true, 100)
            compare(history.tip.visible, false)
        }

        function away() {
            mouseMove(scene, scene.width - 2, scene.height - 2)
        }

        function reset() {
            header.historyOpen = false
            header.historyArchived = false
            header.historySelecting = false
            header.historySelectAllEnabled = false
        }

        // The header spans the card inside its padding: a tip stays within that.
        function test_a_tip_stays_inside_the_card_data() {
            const rows = []
            for (const width of [366, 600]) {
                rows.push({ tag: "gear-" + width, width: width, name: "aiHeaderSettings" })
                rows.push({ tag: "back-" + width, width: width, name: "aiHeaderBack", history: true })
                rows.push({ tag: "history-more-" + width, width: width, name: "aiHeaderMore", history: true })
                rows.push({ tag: "select-close-" + width, width: width, name: "aiHeaderSelectClose", history: true, selecting: true })
                rows.push({ tag: "title-" + width, width: width, name: "aiHeaderBrand", title: true })
            }
            rows.push({ tag: "history-366", width: 366, name: "aiHeaderHistory", chat: true })
            rows.push({ tag: "new-366", width: 366, name: "aiHeaderNew", chat: true })
            return rows
        }
        function test_a_tip_stays_inside_the_card(d) {
            panel.width = d.width
            reset()
            header.newEnabled = true
            header.showsChat = Boolean(d.chat || d.title)
            if (d.title)
                header.title = "So sánh ba cách lập chỉ mục cho bảng đơn hàng của kho miền Bắc trong quý bốn và cả năm sau đó"
            header.historyOpen = Boolean(d.history)
            header.historySelecting = Boolean(d.selecting)
            away()
            waitForPolish(panel)
            wait(20)
            const item = find(header, d.name)
            if (d.title) {
                mouseMove(item, 10, 10)
            } else {
                opener.forceActiveFocus()
                item.forceActiveFocus(Qt.TabFocusReason)
            }
            tryCompare(item.tip, "visible", true, 700)
            wait(30)
            const left = item.tip.background.mapToItem(header, 0, 0).x
            verify(left >= -0.5, "left of the card: " + left)
            verify(left + item.tip.width <= header.width + 0.5, "right of the card: " + (left + item.tip.width - header.width))
            reset()
            away()
            opener.forceActiveFocus()
        }

        // A card too low for the tip below the title: it goes above its item.
        function test_a_long_tip_does_not_pass_the_bottom_of_the_card() {
            panel.width = 366
            panel.height = 80
            // Room in the window above the card, as under the island's tabs.
            panel.y = 300
            header.showsChat = true
            header.title = "W".repeat(200)
            if ("card" in header)
                header.card = panel
            away()
            waitForPolish(panel)
            wait(20)
            const brand = find(header, "aiHeaderBrand")
            mouseMove(brand, 10, 10)
            tryCompare(brand.tip, "visible", true, 700)
            wait(30)
            const top = brand.tip.background.mapToItem(panel, 0, 0).y
            verify(brand.tip.y + brand.tip.height <= 0, "above the title: " + brand.tip.y)
            verify(top + brand.tip.height <= panel.height, "inside the bottom: " + top + " + " + brand.tip.height)
            away()
            if ("card" in header)
                header.card = null
            panel.y = 20
        }

        function test_a_pressed_button_keeps_its_tip_away_data() {
            return [ { tag: "mouse", key: false }, { tag: "return", key: true }, { tag: "space", key: true, space: true } ]
        }
        function test_a_pressed_button_keeps_its_tip_away(d) {
            header.settingsMenu.panel = panel
            opener.forceActiveFocus()
            away()
            waitForPolish(panel)
            wait(20)
            const gear = find(header, "aiHeaderSettings")
            const menuOfGear = header.settingsMenu
            mouseMove(gear, gear.width / 2, gear.height / 2)
            tryCompare(gear.tip, "visible", true, 700)
            if (d.key) {
                // The pointer rests on it while the keys press it.
                gear.forceActiveFocus(Qt.TabFocusReason)
                keyClick(d.space ? Qt.Key_Space : Qt.Key_Return)
            } else {
                mouseClick(gear)
            }
            tryCompare(menuOfGear, "opened", true)
            compare(gear.tip.visible, false)
            menuOfGear.close()
            tryCompare(menuOfGear, "visible", false)
            wait(600)
            compare(gear.tip.visible, false, "pressed, and the pointer has not left")
            mouseMove(gear, gear.width / 2 + 2, gear.height / 2)
            wait(600)
            compare(gear.tip.visible, false, "moving on it is not leaving it")
            away()
            wait(20)
            mouseMove(gear, gear.width / 2, gear.height / 2)
            tryCompare(gear.tip, "visible", true, 700, "it left and came back")
            away()
            // And for the keys, only Tab brings it back.
            opener.forceActiveFocus()
            gear.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(gear.tip, "visible", true, 100)
            keyClick(Qt.Key_Return)
            tryCompare(menuOfGear, "opened", true)
            keyClick(Qt.Key_Escape)
            tryCompare(menuOfGear, "visible", false)
            tryCompare(gear, "activeFocus", true)
            compare(gear.visualFocus, true, "the ring")
            wait(100)
            compare(gear.tip.visible, false, "no tip with the focus given back")
            // A key press with the pointer elsewhere takes nothing from the pointer later.
            mouseMove(gear, gear.width / 2, gear.height / 2)
            tryCompare(gear.tip, "visible", true, 700)
            away()
            opener.forceActiveFocus()
            gear.forceActiveFocus(Qt.BacktabFocusReason)
            tryCompare(gear.tip, "visible", true, 100)
            opener.forceActiveFocus()
        }

        function test_a_focus_given_back_shows_the_ring_and_no_tip_data() {
            return [ { tag: "shortcut", reason: Qt.ShortcutFocusReason }, { tag: "other", reason: Qt.OtherFocusReason } ]
        }
        function test_a_focus_given_back_shows_the_ring_and_no_tip(d) {
            away()
            waitForPolish(panel)
            const gear = find(header, "aiHeaderSettings")
            opener.forceActiveFocus()
            gear.forceActiveFocus(d.reason)
            compare(gear.activeFocus, true)
            wait(600)
            compare(gear.tip.visible, false)
            opener.forceActiveFocus()
        }

        // The pointer left while the button was gone: that counts as leaving it.
        function test_a_button_left_while_it_was_gone_names_itself_again() {
            header.showsChat = true
            opener.forceActiveFocus()
            away()
            waitForPolish(panel)
            wait(20)
            const history = find(header, "aiHeaderHistory")
            mouseMove(history, history.width / 2, history.height / 2)
            mouseClick(history)
            header.historyOpen = true
            waitForPolish(panel)
            wait(50)
            away()
            wait(20)
            header.historyOpen = false
            waitForPolish(panel)
            wait(50)
            mouseMove(history, history.width / 2, history.height / 2)
            tryCompare(history.tip, "visible", true, 700)
            away()
        }

        // The focus Escape gave back asks for no tip: the pointer waits as anywhere else.
        function test_a_focus_given_back_does_not_hurry_the_pointer_s_tip() {
            header.settingsMenu.panel = panel
            opener.forceActiveFocus()
            away()
            waitForPolish(panel)
            wait(20)
            const gear = find(header, "aiHeaderSettings")
            gear.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(gear.tip, "visible", true, 100, "a key does not wait")
            keyClick(Qt.Key_Return)
            tryCompare(header.settingsMenu, "opened", true)
            keyClick(Qt.Key_Escape)
            tryCompare(header.settingsMenu, "visible", false)
            compare(gear.visualFocus, true)
            mouseMove(gear, gear.width / 2, gear.height / 2)
            wait(200)
            compare(gear.tip.visible, false, "the pointer has not rested yet")
            tryCompare(gear.tip, "visible", true, 700)
            away()
            opener.forceActiveFocus()
        }

        // The button is gone while its page is shown, and comes back under the pointer.
        function test_a_pressed_button_that_comes_back_has_no_tip() {
            header.showsChat = true
            opener.forceActiveFocus()
            away()
            waitForPolish(panel)
            wait(20)
            const history = find(header, "aiHeaderHistory")
            mouseMove(history, history.width / 2, history.height / 2)
            mouseClick(history)
            header.historyOpen = true
            waitForPolish(panel)
            wait(50)
            header.historyOpen = false
            waitForPolish(panel)
            wait(600)
            compare(history.tip.visible, false)
            away()
            wait(20)
            mouseMove(history, history.width / 2, history.height / 2)
            tryCompare(history.tip, "visible", true, 700)
            away()
        }

        // When the whole page goes, the theme goes before the tip.
        function test_a_tip_that_outlives_its_theme_is_quiet() {
            failOnWarning(/TypeError/)
            const gear = find(header, "aiHeaderSettings")
            const theme = gear.tip.theme
            gear.tip.theme = null
            wait(0)
            gear.tip.theme = theme
        }

        function test_a_button_with_words_has_no_tip() {
            header.showsChat = false
            panel.width = 600
            waitForPolish(panel)
            wait(20)
            const button = find(header, "aiHeaderHistory")
            compare(header.iconsOnly, false)
            mouseMove(button, button.width / 2, button.height / 2)
            wait(600)
            compare(button.tip.visible, false)
            button.forceActiveFocus(Qt.TabFocusReason)
            wait(20)
            compare(button.tip.visible, false)
        }

        function test_history_button() {
            const history = find(header, "aiHeaderHistory")
            compare(history.Accessible.name, "Lịch sử")
            compare(history.enabled, true)
            history.forceActiveFocus(Qt.TabFocusReason)
            compare(history.activeFocus, true)
            keyClick(Qt.Key_Return)
            mouseClick(history)
            compare(historySpy.count, 2)
        }

        function test_new_uses_the_disabled_ink_when_it_cannot_be_used_data() {
            return [{ tag: "off", on: false, ink: "#647084" }, { tag: "on", on: true, ink: "#475569" }]
        }
        function test_new_uses_the_disabled_ink_when_it_cannot_be_used(d) {
            header.newEnabled = d.on
            // The row is laid out again after the tests that resize the panel.
            waitForRendering(header)
            const button = find(header, "aiHeaderNew")
            compare(button.Accessible.name, "Cuộc mới")
            compare(button.enabled, d.on)
            compare(String(find(button, "aiGlyph").color), d.ink)
            compare(String(find(button, "aiHeaderNewText").color), d.ink)
            mouseClick(button)
            compare(newSpy.count, d.on ? 1 : 0)
        }

        function test_title_and_shows_chat() {
            const title = find(header, "aiHeaderTitle")
            const historyText = find(header, "aiHeaderHistoryText")
            const newText = find(header, "aiHeaderNewText")
            waitForRendering(header)
            compare(title.text, "Island AI")
            compare(historyText.visible, true)
            compare(newText.visible, true)

            header.title = "Viết thư mời họp nhóm"
            header.showsChat = true
            compare(title.text, "Viết thư mời họp nhóm")
            compare(historyText.visible, false, "icons only beside a conversation title")
            compare(newText.visible, false)
            tryCompare(find(header, "aiHeaderHistory"), "width", 28)
            tryCompare(find(header, "aiHeaderNew"), "width", 28)

            panel.width = 600
            compare(historyText.visible, true, "from 520 px there is room for the words")
            compare(newText.visible, true)
        }

        function test_no_room_for_the_words_gives_icons() {
            panel.width = 260
            header.settingsVisible = false
            compare(find(header, "aiHeaderHistoryText").visible, false)
            compare(find(header, "aiHeaderNewText").visible, false)
            const title = find(header, "aiHeaderTitle")
            compare(find(header, "aiHeaderSettings").visible, false)
            tryCompare(title, "truncated", false)
        }
    }
}
