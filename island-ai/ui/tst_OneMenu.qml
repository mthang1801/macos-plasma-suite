import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft

// The menus of the tab as TrialChat has them: one open at a time, how each is
// closed, and where the keys go afterwards.
Item {
    id: scene
    width: 640
    height: 520

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
        }
    }

    // Nothing is answered: each test sets the state it needs.
    property var fakeBus: ({ asyncCall: function(msg, resolve, reject) {} })

    T.Control {
        id: host
        width: 368
        height: popupLayout.implicitHeight
        padding: 0
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader { id: loader; Layout.fillWidth: true }
        }
    }

    TestCase {
        name: "OneMenu"
        when: windowShown

        property var chat: null
        readonly property var all: ["gear", "attach", "model", "review", "folder", "mention"]

        function init() {
            AiDraft.clear()
            host.width = 368
            Window.window.requestActivate()
        }

        function cleanup() {
            loader.Layout.preferredHeight = -1
            loader.setSource("")
            chat = null
            AiDraft.clear()
        }

        function load(width, height) {
            // Off every row: a test that moves onto one has then moved.
            mouseMove(scene, scene.width - 2, scene.height - 2)
            host.width = width
            loader.Layout.preferredHeight = height === 350 ? -1 : height
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false, sessionBus: scene.fakeBus })
            tryVerify(() => loader.status === Loader.Ready, 2000)
            chat = loader.item
            chat.availableHeight = height
            chat.transportEnabled = true
            apply({ Items: [] })
            tryCompare(chat, "height", height)
        }

        function apply(more) {
            const state = Object.assign({
                State: "ready", Model: "gemini-4-hydrogen", Used: 0,
                Models: [{ Value: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Current: true },
                         { Value: "gemini-4-helium", Name: "Gemini 4 Helium", Current: false }],
                Efforts: [{ Value: "low", Name: "Low", Current: false },
                          { Value: "medium", Name: "Medium", Current: true }]
            }, more)
            const parsed = chat.parseReply(JSON.stringify(state), false)
            verify(parsed !== null, "the state must parse")
            chat.acceptPage(parsed, false)
            waitForPolish(popupLayout)
            wait(20)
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

        function composer() {
            const walk = (node, seen) => {
                if (!node || seen.indexOf(node) !== -1)
                    return null
                seen.push(node)
                if (node instanceof TextEdit && !node.readOnly)
                    return node
                const next = [node.contentItem].concat(Array.from(node.data || []), Array.from(node.children || []))
                for (const child of next) {
                    const hit = walk(child, seen)
                    if (hit)
                        return hit
                }
                return null
            }
            return walk(chat, [])
        }

        function button(of) {
            return find(chat, { gear: "aiHeaderSettings", attach: "aiAttach", model: "aiModelChip",
                                review: "aiReviewMode", folder: "aiAttach" }[of])
        }

        function menu(of) {
            if (of === "review")
                return find(chat, "aiReviewMode").popup
            return find(chat, { gear: "aiSettingsMenu", attach: "aiAttachMenu", model: "aiModelMenu",
                                folder: "aiFolderPopup", mention: "aiMention" }[of])
        }

        function covered(item, x, y) {
            const p = item.mapToItem(chat, x === undefined ? item.width / 2 : x, y === undefined ? item.height / 2 : y)
            return all.some(of => {
                const popup = menu(of)
                if (!popup.visible)
                    return false
                const at = popup.background.mapToItem(chat, 0, 0)
                return p.x >= at.x && p.x <= at.x + popup.background.width
                    && p.y >= at.y && p.y <= at.y + popup.background.height
            })
        }

        // A click where the button can be seen, else its key.
        function press(item) {
            if (!covered(item)) {
                mouseClick(item)
            } else {
                item.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Space)
            }
        }

        function settle(of) {
            const popup = menu(of)
            tryCompare(popup, "opened", true, 1000, of + " opens")
            waitForPolish(popupLayout)
            waitForRendering(popup.background)
        }

        function open(of) {
            if (of === "mention") {
                const text = composer()
                // As a user does: a click into the text, then typing.
                const x = [4, text.width - 24].find(x => !covered(text, x, 8))
                verify(x !== undefined, "a free end of the text")
                mouseClick(text, x, 8)
                tryCompare(text, "activeFocus", true, 500)
                tryVerify(() => openOnes().length === 0, 500)
                text.text = "@"
                text.cursorPosition = 1
            } else if (of === "folder") {
                press(button("attach"))
                if (menu("attach").visible) {
                    settle("attach")
                    mouseClick(find(menu("attach").contentItem, "aiAttachFoldersItem"))
                } else {
                    chat.foldersRequested()
                }
            } else {
                // The ＋ is the folder list's button too: the first click only closes the list.
                if (of === "attach" && menu("folder").visible) {
                    press(button("attach"))
                    tryCompare(menu("folder"), "visible", false, 500)
                    compare(openOnes(), [])
                }
                press(button(of))
            }
            settle(of)
        }

        function openOnes() {
            return all.filter(of => menu(of).visible)
        }

        function test_only_one_menu_is_open_data() {
            const rows = []
            for (const first of all) {
                for (const second of all) {
                    if (first !== second)
                        rows.push({ tag: first + "-then-" + second, first: first, second: second })
                }
            }
            return rows
        }
        function test_only_one_menu_is_open(d) {
            failOnWarning(/Binding loop/)
            load(600, 472)
            open(d.first)
            open(d.second)
            tryVerify(() => openOnes().join() === d.second, 500, "open: " + openOnes())
        }

        function test_a_press_outside_closes_data() {
            const rows = []
            for (const size of [[368, 350], [600, 472]]) {
                for (const of of ["gear", "attach", "model", "review", "folder"])
                    rows.push({ tag: of + "-" + size[0], of: of, w: size[0], h: size[1] })
            }
            return rows
        }
        // On the composer's text, at whichever end of it the menu leaves free.
        function test_a_press_outside_closes(d) {
            load(d.w, d.h)
            open(d.of)
            const text = composer()
            const y = 8
            const x = [4, text.width - 24].find(x => !covered(text, x, y))
            if (x === undefined) {
                verify(d.of === "model" && d.w === 368, "no free end of the text for " + d.of)
                skip("the model menu lies over the whole text of the small panel")
            }
            mouseClick(text, x, y)
            tryCompare(menu(d.of), "visible", false, 500)
            compare(text.activeFocus, true, "the focus stays where the press put it")
        }

        function test_a_press_on_the_panel_closes_data() {
            return all.map(of => ({ tag: of, of: of }))
        }
        function test_a_press_on_the_panel_closes(d) {
            load(600, 472)
            open(d.of)
            const transcript = find(chat, "transcript")
            const x = [4, transcript.width - 4].find(x => !covered(transcript, x, transcript.height / 2))
            verify(x !== undefined, "a free spot of the transcript")
            mouseClick(transcript, x, transcript.height / 2)
            tryCompare(menu(d.of), "visible", false, 500)
        }

        function test_a_second_click_on_its_button_closes_data() {
            return ["gear", "attach", "model", "review", "folder"].map(of => ({ tag: of, of: of }))
        }
        function test_a_second_click_on_its_button_closes(d) {
            load(600, 472)
            open(d.of)
            mouseClick(button(d.of))
            tryCompare(menu(d.of), "visible", false, 500)
            wait(60)
            compare(openOnes(), [], "nothing opens again")
        }

        function test_escape_returns_the_focus_to_the_button_data() {
            const rows = []
            for (const of of ["gear", "attach", "model", "review", "folder"]) {
                rows.push({ tag: of + "-mouse", of: of, key: false })
                if (of !== "folder")
                    rows.push({ tag: of + "-key", of: of, key: true })
            }
            return rows
        }
        function test_escape_returns_the_focus_to_the_button(d) {
            load(368, 350)
            composer().forceActiveFocus()
            if (d.key) {
                button(d.of).forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Space)
                settle(d.of)
            } else {
                open(d.of)
            }
            keyClick(Qt.Key_Escape)
            tryCompare(menu(d.of), "visible", false, 500)
            tryCompare(button(d.of), "activeFocus", true, 500)
            if (d.key)
                tryCompare(button(d.of), "visualFocus", true, 500, "the ring stays for the keys")
        }

        function test_a_space_in_the_review_menu_lets_the_button_go_data() {
            return [{ tag: "return", key: Qt.Key_Return }, { tag: "enter", key: Qt.Key_Enter },
                    { tag: "space", key: Qt.Key_Space }]
        }
        function test_a_space_in_the_review_menu_lets_the_button_go(d) {
            load(368, 350)
            const review = button("review")
            review.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            settle("review")
            keyClick(Qt.Key_Down)
            keyClick(d.key)
            tryCompare(menu("review"), "visible", false, 500)
            compare(review.currentIndex, 1)
            compare(review.down, false, "the button is not held down")
            compare(review.pressed, false)
        }

        function test_choice_focus_data() {
            return [{ tag: "auto", of: "review", name: "aiReviewAuto" },
                    { tag: "model", of: "model", name: "aiModelRow" },
                    { tag: "effort", of: "model", name: "aiEffortCell" },
                    { tag: "reset", of: "model", name: "aiModelReset" },
                    { tag: "review-key", of: "review" }, { tag: "model-key", of: "model" }]
        }

        function test_choice_focus(d) {
            load(368, 350)
            composer().forceActiveFocus()
            if (d.name) {
                open(d.of)
                mouseClick(row(d.of, d.name))
            } else {
                byKey(d.of)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
            }
            tryCompare(menu(d.of), "visible", false, 500)
            if (d.of === "review")
                compare(chat.autoDemo, true)
            compare((d.name ? composer() : button(d.of)).activeFocus, true)
        }

        function test_keys_go_on_from_the_row_under_the_pointer() {
            load(368, 350)
            const review = button("review")
            review.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            settle("review")
            const auto = find(menu("review").contentItem, "aiReviewAuto")
            mouseMove(auto, auto.width / 2, auto.height / 2)
            tryCompare(menu("review"), "current", 1, 500)
            compare(review.highlightedIndex, 1, "the ComboBox walks from the row that is shown")
            keyClick(Qt.Key_Up)
            compare(menu("review").current, 0)
            keyClick(Qt.Key_Return)
            tryCompare(menu("review"), "visible", false, 500)
            compare(review.currentIndex, 0)
        }

        function test_a_reopened_review_menu_starts_at_the_current_mode_data() {
            return [{ tag: "space", key: Qt.Key_Space }, { tag: "mouse", key: 0 }]
        }
        function test_a_reopened_review_menu_starts_at_the_current_mode(d) {
            load(368, 350)
            const review = button("review")
            review.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            settle("review")
            const auto = find(menu("review").contentItem, "aiReviewAuto")
            mouseMove(auto, auto.width / 2, auto.height / 2)
            tryCompare(menu("review"), "current", 1, 500)
            mouseMove(composer(), 4, 4)
            keyClick(Qt.Key_Escape)
            tryCompare(menu("review"), "visible", false, 500)
            compare(review.currentIndex, 0)
            if (d.key)
                keyClick(d.key)
            else
                mouseClick(review)
            settle("review")
            compare(menu("review").current, 0, "the row of the mode in use")
            compare(review.highlightedIndex, 0, "and the ComboBox walks from it")
            keyClick(Qt.Key_Return)
            tryCompare(menu("review"), "visible", false, 500)
            compare(review.currentIndex, 0)
            compare(chat.autoDemo, false)
        }

        function row(of, name) { return find(menu(of).contentItem, name) }

        function byKey(of) {
            button(of).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            settle(of)
            // A row under the pointer would have answered by now.
            wait(60)
        }

        function shut(of) {
            keyClick(Qt.Key_Escape)
            tryCompare(menu(of), "visible", false, 500)
        }

        // The pointer is left where the second row of the menu will appear.
        function restOnSecondRow(of, name) {
            mouseMove(scene, scene.width - 2, scene.height - 2)
            byKey(of)
            const at = row(of, name).mapToItem(scene, 24, row(of, name).height / 2)
            shut(of)
            mouseMove(scene, at.x, at.y)
            wait(30)
            return at
        }

        function test_a_resting_pointer_takes_no_highlight_data() {
            const rows = []
            for (const [of, first, second] of [["review", "aiReviewAsk", "aiReviewAuto"],
                                               ["attach", "aiAttachFilesItem", "aiAttachFoldersItem"]])
                for (const then of ["return", "move", "click"])
                    rows.push({ tag: of + "-" + then, of: of, first: first, second: second, then: then })
            return rows
        }
        function test_a_resting_pointer_takes_no_highlight(d) {
            load(368, 350)
            const at = restOnSecondRow(d.of, d.second)
            const taken = []
            menu(d.of).entries[0].triggered.connect(() => taken.push(0))
            menu(d.of).entries[1].triggered.connect(() => taken.push(1))
            byKey(d.of)
            compare(menu(d.of).current, 0, "the row that the keys show")
            compare(row(d.of, d.first).highlighted, true)
            compare(row(d.of, d.second).highlighted, false)
            if (d.then === "move") {
                mouseMove(scene, at.x + 3, at.y)
                tryCompare(menu(d.of), "current", 1, 500)
                compare(row(d.of, d.second).highlighted, true)
                return
            }
            if (d.then === "return")
                keyClick(Qt.Key_Return)
            else
                mouseClick(scene, at.x, at.y)
            tryCompare(menu(d.of), "visible", false, 500)
            // The ComboBox takes its row by itself when a key chooses it.
            if (d.of === "review")
                compare(chat.autoDemo, d.then === "click")
            else
                compare(taken, [d.then === "return" ? 0 : 1])
        }

        // Left on a row by closing with Esc, the pointer must not choose at the next opening.
        function test_reopening_under_the_pointer_that_chose_nothing_data() {
            return test_a_reopened_review_menu_starts_at_the_current_mode_data()
        }
        function test_reopening_under_the_pointer_that_chose_nothing(d) {
            load(368, 350)
            const review = button("review")
            byKey("review")
            const auto = row("review", "aiReviewAuto")
            mouseMove(auto, auto.width / 2, auto.height / 2)
            tryCompare(menu("review"), "current", 1, 500)
            shut("review")
            if (d.key) {
                review.forceActiveFocus(Qt.TabFocusReason)
                keyClick(d.key)
            } else {
                mouseClick(review)
            }
            settle("review")
            wait(60)
            compare(menu("review").current, 0)
            compare(review.highlightedIndex, 0)
            keyClick(Qt.Key_Return)
            tryCompare(menu("review"), "visible", false, 500)
            compare(chat.autoDemo, false)
        }

        function test_a_resting_pointer_fills_no_row_of_the_model_menu_data() {
            return [{ tag: "model", name: "aiModelRow", which: 1 },
                    { tag: "effort", name: "aiEffortCell", which: 0 },
                    { tag: "default", name: "aiModelReset", which: 0 }]
        }
        function test_a_resting_pointer_fills_no_row_of_the_model_menu(d) {
            load(368, 350)
            mouseMove(scene, scene.width - 2, scene.height - 2)
            const rows = () => named(menu("model").contentItem, d.name, [], [])
                .sort((a, b) => a.mapToItem(scene, 0, 0).y - b.mapToItem(scene, 0, 0).y)
            byKey("model")
            // The keys start on the first model, the one in use.
            const at = rows()[d.which].mapToItem(scene, 12, rows()[d.which].height / 2)
            const bare = String(rows()[d.which].color)
            shut("model")
            mouseMove(scene, at.x, at.y)
            wait(30)
            byKey("model")
            compare(String(rows()[d.which].color), bare, "nothing changes under a resting pointer")
            mouseMove(scene, at.x + 3, at.y)
            tryVerify(() => String(rows()[d.which].color) !== bare, 500, "a moved pointer fills the row")
        }

        function test_a_resting_pointer_fills_no_button_of_the_folder_list() {
            load(368, 350)
            chat.applyFolders([{ ID: "a", Name: "Tài liệu" }, { ID: "b", Name: "Ảnh" }])
            mouseMove(scene, scene.width - 2, scene.height - 2)
            const second = () => named(menu("folder").contentItem, "aiFolderRemove", [], [])
                .sort((a, b) => a.mapToItem(scene, 0, 0).y - b.mapToItem(scene, 0, 0).y)[1]
            chat.foldersRequested()
            settle("folder")
            wait(60)
            const at = second().mapToItem(scene, 12, 12)
            shut("folder")
            mouseMove(scene, at.x, at.y)
            wait(30)
            chat.foldersRequested()
            settle("folder")
            wait(60)
            compare(second().background.color.a, 0, "nothing changes under a resting pointer")
            mouseMove(scene, at.x + 2, at.y)
            tryVerify(() => second().background.color.a > 0, 500, "a moved pointer fills it")
        }

        function test_a_resting_pointer_takes_no_search_result() {
            load(368, 350)
            const found = [{ Folder: "a", Rel: "một.txt", Name: "một.txt" },
                           { Folder: "a", Rel: "hai.txt", Name: "hai.txt" },
                           { Folder: "a", Rel: "ba.txt", Name: "ba.txt" }]
            const popup = () => menu("mention")
            const rows = () => named(popup().contentItem, "aiMentionRow", [], [])
                .sort((a, b) => a.index - b.index)
            open("mention")
            popup().hasReply = true
            popup().matches = found
            tryVerify(() => rows().length === 3, 500)
            waitForRendering(popup().background)
            const at = rows()[1].mapToItem(scene, 24, rows()[1].height / 2)
            popup().matches = []
            tryVerify(() => rows().length === 0, 500)
            // The pointer comes to rest where the second result will be, and then the results come.
            mouseMove(scene, at.x, at.y)
            wait(30)
            popup().matches = found.slice()
            tryVerify(() => rows().length === 3, 500)
            wait(60)
            compare(popup().currentIndex, 0, "a result that appears under the pointer is not taken")
            mouseMove(scene, at.x + 3, at.y)
            tryCompare(popup(), "currentIndex", 1, 500)
        }

        function named(node, name, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (node.objectName === name && node.visible)
                out.push(node)
            const next = [node.contentItem].concat(Array.from(node.data || []), Array.from(node.children || []))
            for (const child of next)
                named(child, name, out, seen)
            return out
        }

        function test_watching_the_pointer_takes_no_hover_away() {
            load(368, 350)
            const attach = button("attach")
            attach.hoverEnabled = true
            mouseMove(attach, attach.width / 2, attach.height / 2)
            tryCompare(attach, "hovered", true, 500)
            const at = attach.mapToItem(scene, attach.width / 2, attach.height / 2)
            fuzzyCompare(chat.pointerWatch.at.x, at.x, 1)
        }

        function test_a_panel_grown_narrow_does_not_move_the_focus() {
            load(368, 350)
            composer().forceActiveFocus()
            open("gear")
            host.width = 260
            tryCompare(menu("gear"), "visible", false, 500)
            wait(30)
            compare(composer().activeFocus, false, "closing by itself puts the focus nowhere new")
        }

        function test_enter_takes_the_highlighted_review_row_data() {
            return [{ tag: "return", key: Qt.Key_Return }, { tag: "enter", key: Qt.Key_Enter },
                    { tag: "space", key: Qt.Key_Space }]
        }
        function test_enter_takes_the_highlighted_review_row(d) {
            load(368, 350)
            const box = button("review")
            open("review")
            const auto = find(menu("review").contentItem, "aiReviewAuto")
            mouseMove(auto, auto.width / 2, auto.height / 2)
            tryCompare(auto, "highlighted", true)
            keyClick(d.key)
            tryCompare(menu("review"), "visible", false, 500)
            wait(30)
            compare(menu("review").visible, false, "it stays closed")
            compare(box.currentIndex, 1)
            compare(chat.autoDemo, true)
            // Opened again, the chosen row is the highlighted one.
            keyClick(Qt.Key_Space)
            settle("review")
            compare(find(menu("review").contentItem, "aiReviewAuto").highlighted, true)
        }

        function marked(of) {
            return menu(of).entries.map((entry, i) => i)
                .filter(i => row(of, menu(of).entries[i].objectName).highlighted)
        }

        function test_a_menu_opened_by_the_pointer_marks_no_row_data() {
            return [{ tag: "gear", of: "gear", first: 1, last: 1 },
                    { tag: "attach", of: "attach", first: 0, last: 1 }]
        }
        function test_a_menu_opened_by_the_pointer_marks_no_row(d) {
            load(368, 350)
            open(d.of)
            wait(30)
            compare(menu(d.of).current, -1)
            compare(marked(d.of), [])
            keyClick(Qt.Key_Return)
            wait(30)
            compare(menu(d.of).visible, true, "Enter takes nothing")
            keyClick(Qt.Key_Down)
            compare(marked(d.of), [d.first])
            shut(d.of)
            open(d.of)
            compare(marked(d.of), [], "nothing is left over")
            keyClick(Qt.Key_Up)
            compare(marked(d.of), [d.last], "Up from none goes to the last row")
        }

        // Tab left the ring on the button, then the pointer opened the menu.
        function test_a_click_on_a_button_that_has_the_ring_marks_no_row_data() {
            return [{ tag: "gear", of: "gear" }, { tag: "attach", of: "attach" }]
        }
        function test_a_click_on_a_button_that_has_the_ring_marks_no_row(d) {
            load(368, 350)
            button(d.of).forceActiveFocus(Qt.TabFocusReason)
            compare(button(d.of).visualFocus, true)
            mouseClick(button(d.of))
            settle(d.of)
            compare(menu(d.of).current, -1)
            compare(marked(d.of), [])
        }

        function test_the_settings_menu_waits_for_an_arrow_data() {
            return [{ tag: "return", key: Qt.Key_Return, arrow: Qt.Key_Down },
                    { tag: "enter", key: Qt.Key_Enter, arrow: Qt.Key_Up },
                    { tag: "space", key: Qt.Key_Space, arrow: Qt.Key_Down },
                    { tag: "down", key: Qt.Key_Down, arrow: Qt.Key_Up }]
        }
        function test_the_settings_menu_waits_for_an_arrow(d) {
            load(368, 350)
            button("gear").forceActiveFocus(Qt.TabFocusReason)
            keyClick(d.key)
            settle("gear")
            compare(menu("gear").current, -1)
            compare(marked("gear"), [])
            const taken = []
            menu("gear").entries[1].triggered.connect(() => taken.push(1))
            keyClick(d.key === Qt.Key_Down ? Qt.Key_Return : d.key)
            wait(30)
            compare(menu("gear").visible, true, "one more press signs nobody out")
            compare(taken, [])
            keyClick(d.arrow)
            compare(marked("gear"), [1])
            keyClick(Qt.Key_Return)
            tryCompare(menu("gear"), "visible", false, 500)
            compare(taken, [1])
        }

        function test_the_attach_menu_opened_by_key_marks_the_first_row_data() {
            return [{ tag: "return", key: Qt.Key_Return }, { tag: "space", key: Qt.Key_Space },
                    { tag: "down", key: Qt.Key_Down }]
        }
        function test_the_attach_menu_opened_by_key_marks_the_first_row(d) {
            load(368, 350)
            button("attach").forceActiveFocus(Qt.TabFocusReason)
            keyClick(d.key)
            settle("attach")
            compare(marked("attach"), [0])
        }

        function test_the_marked_row_is_said_to_a_screen_reader() {
            load(368, 350)
            button("attach").forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            settle("attach")
            const list = menu("attach")
            const words = i => list.entries[i].text + ", " + (i + 1) + "/2"
            compare(list.said, words(0))
            keyClick(Qt.Key_Down)
            compare(list.said, words(1))
            const first = row("attach", "aiAttachFilesItem")
            mouseMove(first, 10, 10)
            mouseMove(first, 14, 12)
            tryCompare(list, "current", 0, 500)
            compare(list.said, words(1), "the pointer brings its own mark")
            shut("attach")

            // The line of state is not counted, and nothing is said before the first arrow.
            button("gear").forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            settle("gear")
            compare(menu("gear").said, "")
            keyClick(Qt.Key_Down)
            compare(menu("gear").said, menu("gear").entries[1].text + ", 1/1")
        }

        function test_closed_menus_ignore_the_panel() {
            load(368, 350)
            const watched = []
            const seen = []
            for (const of of all) {
                open(of)
                menu(of).close()
                tryCompare(menu(of), "visible", false, 500)
            }
            wait(30)
            for (const of of all) {
                const popup = menu(of)
                const names = ["x", "y", "width", "height", "anchorAt", "room"]
                if (of === "model")
                    names.push("effortLayout")
                for (const name of names) {
                    const note = () => seen.push(of + "." + name)
                    popup[name + "Changed"].connect(note)
                    watched.push([popup[name + "Changed"], note])
                }
            }
            for (const width of [600, 300, 368]) {
                host.width = width
                loader.Layout.preferredHeight = width === 600 ? 472 : -1
                chat.availableHeight = width === 600 ? 472 : 350
                waitForPolish(popupLayout)
                wait(20)
            }
            for (const [signal, note] of watched)
                signal.disconnect(note)
            compare(seen, [])
        }

        function test_model_menu_stays_in_a_very_small_panel() {
            load(261, 200)
            apply({ Items: [{ ID: "i1", Kind: "text", Name: "ghi-chu.txt", Bytes: 12, Warn: "", Thumb: "" }] })
            chat.showDockNotice(["Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi."], false)
            waitForPolish(popupLayout)
            wait(30)
            const chip = button("model")
            chip.forceActiveFocus()
            keyClick(Qt.Key_Space)
            settle("model")
            const face = menu("model").background
            const at = face.mapToItem(chat, 0, 0)
            verify(face.height >= 44, "height " + face.height)
            verify(at.y >= -0.5 && at.y + face.height <= chat.height + 0.5,
                   "from " + at.y + " to " + (at.y + face.height) + " in " + chat.height)
        }

        function test_desktop_effort_menu_one_popup_and_escape() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            load(600, 472); apply({ Desktop: true, Items: [] })
            const effortChip = find(chat, "aiEffortChip")
            verify(effortChip !== null && effortChip.visible, "desktop with 2+ efforts must show aiEffortChip")
            const effortMenu = find(chat, "aiEffortMenu")
                || (effortChip.popup && effortChip.popup.objectName === "aiEffortMenu" ? effortChip.popup : null)
            verify(effortMenu !== null, "desktop effort selector must provide aiEffortMenu")
            const openEffort = byKeys => {
                if (byKeys) { effortChip.forceActiveFocus(Qt.TabFocusReason); keyClick(Qt.Key_Space) } else { press(effortChip) }
                tryCompare(effortMenu, "opened", true, 1000); waitForPolish(popupLayout); waitForRendering(effortMenu.background)
            }
            for (const other of ["gear", "attach", "model", "folder", "mention"]) {
                open(other); openEffort(false)
                tryCompare(menu(other), "visible", false, 500, "opening effort must close " + other); compare(chat.anyPopupOpen, true)
                if (other === "mention") composer().text = ""
                open(other); tryCompare(effortMenu, "visible", false, 500, "opening " + other + " must close effort")
                menu(other).close(); tryCompare(menu(other), "visible", false, 500)
                if (other === "mention") composer().text = ""
            }
            openEffort(false); mouseClick(effortChip)
            tryCompare(effortMenu, "visible", false, 500); compare(chat.anyPopupOpen, false)
            openEffort(false); const transcript = find(chat, "transcript")
            mouseClick(transcript, 8, transcript.height / 2); tryCompare(effortMenu, "visible", false, 500)
            for (const byKeys of [false, true]) {
                composer().forceActiveFocus(); openEffort(byKeys); keyClick(Qt.Key_Escape)
                tryCompare(effortMenu, "visible", false, 500); tryCompare(effortChip, "activeFocus", true, 500)
                if (byKeys) tryCompare(effortChip, "visualFocus", true, 500)
            }
        }

        function test_desktop_effort_menu_closes_on_confirm_chat_switch_and_destroy() {
            failOnWarning(/Binding loop|TypeError|ReferenceError/)
            load(600, 472); apply({ Desktop: true, Lazy: true, Items: [] })
            const effortChip = find(chat, "aiEffortChip")
            const effortMenu = find(chat, "aiEffortMenu")
            verify(effortChip !== null && effortChip.visible && effortMenu !== null)
            const openEffort = () => {
                press(effortChip)
                tryCompare(effortMenu, "opened", true, 1000)
                waitForPolish(popupLayout); waitForRendering(effortMenu.background)
            }

            // Confirmations (consent & signout) must close effortMenu rather than leaving it over AiShareNotice.
            for (const c of [
                { mode: "consent", turn: { Text: "x", Items: [] } },
                { mode: "signout", turn: null }
            ]) {
                openEffort()
                chat.openShareNotice(c.mode, c.turn)
                tryCompare(effortMenu, "visible", false, 500, c.mode + " confirmation must close aiEffortMenu")
                chat.closeShareNotice(false)
                waitForPolish(popupLayout)
            }

            // Focusing composer, switching chat, hiding panel, and losing helper must all close effortMenu.
            openEffort(); composer().forceActiveFocus()
            tryCompare(effortMenu, "visible", false, 500, "composer focus must close aiEffortMenu")

            openEffort(); chat.newChat(false)
            tryCompare(effortMenu, "visible", false, 500, "newChat must close aiEffortMenu")

            openEffort(); chat.openChat("b".repeat(32))
            tryCompare(effortMenu, "visible", false, 500, "openChat must close aiEffortMenu")

            openEffort(); host.visible = false
            tryCompare(effortMenu, "visible", false, 500, "hiding panel must close aiEffortMenu")
            host.visible = true; waitForPolish(popupLayout)

            openEffort(); chat.helperLost()
            tryCompare(effortMenu, "visible", false, 500, "helperLost must close aiEffortMenu")

            // Destroying chat while effortMenu is open must leave no visible overlay leak or warning.
            chat.helperGone = false
            apply({ Desktop: true, Lazy: true, Items: [] })
            openEffort()
            const overlay = T.Overlay.overlay
            loader.setSource("")
            wait(50)
            if (overlay)
                compare(overlay.children.filter(c => c.visible).length, 0, "no visible overlay child may leak on destroy")
        }
    }
}
