import QtQuick
import QtQuick.Controls
import QtTest

// The list uses its cards again (ListView.reuseItems). A card that waits in the pool, or that now
// shows another message, brings nothing of the old one along.
PlainCardCase {
    id: testCase
    name: "CardReuse"

    // Cards that did not exist at the last call.
    function newCards() {
        const found = allCards().filter(function(c) { return !known.has(c); });
        found.forEach(function(c) { known.add(c); });
        return found.length;
    }

    // The first and last row on screen, asked of the list itself.
    function onScreen() {
        const list = view();
        let first = -1;
        let last = -1;
        for (let i = 0; i < list.count; ++i) {
            const item = list.itemAtIndex(i);
            if (!item || item.y + item.height <= list.contentY || item.y >= list.contentY + list.height) {
                continue;
            }
            first = first < 0 ? i : first;
            last = i;
        }
        return first < 0 ? null : { first: first, last: last };
    }

    // All that can be seen of a card: every visible item, where it is and what it says.
    function look(slot) {
        const parts = [Math.round(slot.width) + "x" + Math.round(slot.height)];
        walk(slot, function(item) {
            if (!item.visible || !(item.width > 0 && item.height > 0)) {
                return;
            }
            const at = item.mapToItem(slot, 0, 0);
            const said = typeof item.text === "string" ? item.text : item.source !== undefined ? String(item.source) : "";
            parts.push([Math.round(at.x), Math.round(at.y), Math.round(item.width), Math.round(item.height), said].join(","));
        });
        return parts.join(";");
    }

    // The first item in which two looks differ.
    function difference(seen, wanted) {
        const a = seen.split(";");
        const b = wanted.split(";");
        let i = 0;
        while (i < a.length && a[i] === b[i]) {
            ++i;
        }
        return "[" + a[i] + "] not [" + b[i] + "]";
    }

    function mixed(id) {
        const extra = { body: "Some words here. ".repeat((id * 7) % 11 + 1) };
        if (id % 3 === 0) extra.summary = "A summary long enough to take a second line of the card " + id;
        if (id % 4 === 0) extra.actions = [["reply", "Reply " + id]];
        if (id % 8 === 0) extra.actions = [1, 2, 3, 4, 5, 6].map(function(n) { return ["a" + n, "A long action " + n]; });
        if (id % 5 === 0) {
            extra.links = [["https://example.org/" + id, "example.org"], ["https://a-much-longer-host-name.example/" + id,
                "a-much-longer-host-name.example"]].slice(0, id % 10 === 0 ? 2 : 1);
        }
        if (id % 7 === 1) extra.app = "iPhone · WhatsApp";
        return extra;
    }

    function mixedRows() {
        const list = rows(1, 60, mixed);
        for (let i = 0; i < list.length; ++i) {
            const row = list[i];
            if (i % 11 === 5) {
                Object.assign(row, { key: "g:" + i, isGroup: true, groupExpanded: true, groupCount: 3, summary: "", body: "",
                    actionsJson: "", linksJson: "" });
            } else if (i % 11 === 6 || i % 11 === 7) {
                Object.assign(row, { isInGroup: true, groupExpanded: true, groupCount: 3 });
            }
            row.critical = i % 9 === 4;
        }
        return list;
    }

    // ---- cards are used again ----

    function test_new_rows_at_the_top_make_no_new_card() {
        createPlain(rows(1000, 1060));
        let first = 1000;
        for (let i = 0; i < 4; ++i) {
            first -= 8;
            change(rows(first, 1060));
        }
        newCards();
        const made = [];
        for (let i = 0; i < 4; ++i) {
            first -= 8;
            change(rows(first, 1060));
            compare(view().atYBeginning, true);
            verify(card("Summary " + first) !== null, "the new rows are not shown");
            made.push(newCards());
        }
        compare(made.join(), "0,0,0,0", "cards made at each sync of 8 new rows");
    }

    function test_a_long_scroll_makes_no_new_card() {
        createPlain(rows(1, 300));
        for (let i = 0; i < 20; ++i) {
            scrollBy(300);
        }
        newCards();
        for (let i = 0; i < 60; ++i) {
            scrollBy(i < 30 ? 300 : -300);
        }
        compare(newCards(), 0);
    }

    // ---- a card in the pool is not on screen ----

    function test_a_pooled_card_is_not_on_screen() {
        failOnWarning(/TypeError|ReferenceError/);
        createPlain(rows(1, 200, mixed));
        const wrong = [];
        const check = function(what) {
            const seen = JSON.stringify(view().visibleRows());
            const truth = JSON.stringify(onScreen());
            if (seen !== truth) {
                wrong.push(what + ": " + seen + ", not " + truth);
            }
        };
        let seed = 7;
        const next = function(n) { seed = (seed * 75 + 74) % 65537; return seed % n; };
        let list = rows(1, 200, mixed);
        for (let i = 0; i < 80; ++i) {
            view().contentY = view().originY + next(Math.max(1, Math.round(view().contentHeight - view().height)));
            view().returnToBounds();
            view().forceLayout();
            check("step " + i);
            if (i % 8 === 7) {
                const from = 1 + next(120);
                change(rows(from, from + 20 + next(60), mixed));
                check("list at step " + i);
            }
        }
        compare(wrong.length, 0, wrong.slice(0, 5).join("; "));
    }

    // ---- a reused card looks as a fresh one ----

    function test_a_reused_card_looks_like_a_fresh_one() {
        const list = mixedRows();
        const fresh = createPlain(list, { x: testCase.width });
        const freshView = scroller();
        freshView.reuseItems = false;
        const reused = createPlain(list);
        const reusedView = scroller();
        const open = [0, 7, 14, 21, 28, 35, 42, 49];
        for (const each of [freshView, reusedView]) {
            for (const i of open) {
                each.model.setProperty(i, "detailsExpanded", true);
            }
            each.forceLayout();
        }
        settle();
        // Down, up and in jumps, so that each card shows many different rows.
        const order = [];
        for (let i = 0; i < 60; i += 2) order.push(i);
        for (let i = 59; i >= 0; i -= 3) order.push(i);
        for (let i = 0; i < 40; ++i) order.push((i * 23 + 5) % 60);
        const wrong = [];
        for (const i of order) {
            freshView.positionViewAtIndex(i, ListView.Beginning);
            reusedView.positionViewAtIndex(i, ListView.Beginning);
            freshView.forceLayout();
            reusedView.forceLayout();
            // The size and place at once: the list puts the cards by them. What is inside a card is
            // laid out before the next frame is drawn.
            const size = function(slot) {
                const c = slot.children[0];
                return [slot.width, slot.height, c.x, c.width, c.height].join();
            };
            const a = size(freshView.itemAtIndex(i));
            const b = size(reusedView.itemAtIndex(i));
            if (a !== b) {
                wrong.push("row " + i + " at once: " + b + " not " + a);
            }
            settle();
            const seen = look(reusedView.itemAtIndex(i));
            const wanted = look(freshView.itemAtIndex(i));
            if (seen !== wanted) {
                wrong.push("row " + i + " later: " + difference(seen, wanted));
            }
        }
        compare(wrong.length, 0, wrong.length + " differ: " + wrong.slice(0, 4).join(" | "));
    }

    function test_reused_cards_do_not_jump_while_scrolling_up() {
        createPlain(mixedRows());
        const jumps = [];
        for (const step of [40, -40, 130, -130]) {
            for (let i = 0; i < 400 && !(step > 0 ? view().atYEnd : view().atYBeginning); ++i) {
                const reference = firstVisibleCard();
                const y = yOf(reference);
                const from = view().contentY;
                view().contentY += step;
                view().returnToBounds();
                const asked = view().contentY - from;
                settle();
                // A card that left the list says nothing about a jump.
                if (reference.visible && Math.abs(y - yOf(reference) - asked) > 1) {
                    jumps.push(Math.round(y - yOf(reference) - asked) + " px at step " + i + " by " + step);
                }
            }
        }
        compare(jumps.length, 0, jumps.slice(0, 8).join(", "));
    }

    // ---- a press acts on the message it began on, or not at all ----

    function done() {
        const open = [];
        for (let i = 0; i < view().count; ++i) {
            if (view().model.get(i).detailsExpanded) {
                open.push(view().model.get(i).key);
            }
        }
        return JSON.stringify({ calls: fake.calls, opened: opened, closes: closeRequests, open: open });
    }

    function test_a_press_does_not_act_on_another_message_data() {
        const found = [];
        for (const kind of ["body", "close", "action", "link", "web", "details", "expand"]) {
            for (const how of ["replaced", "scrolled", "removed"]) {
                found.push({ tag: kind + ", " + how, kind: kind, how: how });
            }
        }
        return found;
    }

    function test_a_press_does_not_act_on_another_message(data) {
        createPlain(pressRows(data.kind, 1000));
        const all100 = [];
        for (let i = 0; i < 100; ++i) all100.push(i);
        if (data.kind === "web") {
            expand(all100);
        }
        view().positionViewAtIndex(2, ListView.Beginning);
        settle();
        const pressed = cardAt(3);
        verify(pressed !== null);
        const key = pressed.rowKey;
        const target = targetIn(data.kind, pressed);
        verify(target !== null && target !== undefined && target.visible, "nothing to press");
        const at = target.mapToItem(testCase, target.width / 2, target.height / 2);
        mouseMove(testCase, at.x, at.y);
        mousePress(testCase, at.x, at.y);
        if (data.how === "replaced") {
            change(pressRows(data.kind, 2000));
        } else if (data.how === "removed") {
            const list = fake.list.filter(function(row) { return row.key !== key; });
            change(list);
        } else {
            view().contentY += 2500;
            view().forceLayout();
            settle();
        }
        if (data.kind === "web") {
            const now = [];
            for (let i = 0; i < view().count; ++i) now.push(i);
            expand(now);
        }
        verify(!pressed.visible || pressed.rowKey !== key, "the pressed card still shows its message");
        const before = done();
        mouseRelease(testCase, at.x, at.y);
        wait(20);
        compare(done(), before, "the release did something");
        compare(fake.calls.length, 0, fake.calls.join());
        compare(opened.length, 0, opened.join());
        compare(closeRequests, 0);
    }

    // A press that nothing comes between still does its work, on a reused card too.
    function test_a_reused_card_still_answers() {
        createPlain(pressRows("action", 1000));
        change(pressRows("action", 2000));
        view().contentY += 900;
        view().forceLayout();
        settle();
        const found = firstVisibleCard();
        const whole = yOf(found) < 0 ? cardAt(onScreen().first + 1) : found;
        mouseClick(textIn(whole, "Reply").parent);
        compare(fake.calls.join(), "invoke " + whole.rowKey + " reply");
    }

    // Every item in a card that still says it has the keyboard, shown or not.
    function focusLeftInCards() {
        const found = [];
        for (const card of allCards()) {
            walk(card, function(item) {
                if (item !== card && item.focus) {
                    found.push((item.objectName || String(item)) + " of " + card.rowKey);
                }
            });
        }
        return found.join();
    }

    // Tab to a button, then its card goes to another message: Return and Space do nothing there, also
    // when another window was the active one meanwhile.
    function test_a_key_does_not_act_on_another_message_data() {
        const rows = [];
        for (const away of [false, true]) {
            for (const kind of ["link", "web"]) {
                for (const key of [["return", Qt.Key_Return, false], ["space held", Qt.Key_Space, true]]) {
                    for (const how of ["replaced", "scrolled"]) {
                        rows.push({ tag: key[0] + ", " + kind + ", " + how + (away ? ", window left" : ""),
                            key: key[1], held: key[2], kind: kind, how: how, away: away });
                    }
                }
            }
        }
        return rows;
    }

    function test_a_key_does_not_act_on_another_message(data) {
        createPlain(pressRows(data.kind, 1000));
        const window = testCase.Window.window;
        activate(window);
        if (data.kind === "web") {
            expandAll();
        }
        content.forceActiveFocus();
        let button = null;
        for (let i = 0; i < 60 && !button; ++i) {
            keyClick(Qt.Key_Tab);
            const item = window.activeFocusItem;
            if (item && item.objectName === data.kind + "Button") {
                button = item;
            }
        }
        verify(button !== null, "no " + data.kind + " button can be reached with Tab");
        const pressed = cardOf(button);
        const key = pressed.rowKey;
        if (data.held) {
            keyPress(data.key);
        }
        let other = null;
        if (data.away) {
            other = createTemporaryObject(otherWindow, testCase);
            activate(other);
            verify(!window.active && !button.activeFocus, "the window kept the keyboard: active " + window.active
                + ", button " + button.activeFocus + ", other " + other.active);
        }
        if (data.how === "replaced") {
            change(pressRows(data.kind, 2000));
        } else {
            view().contentY += 2500;
            view().forceLayout();
            settle();
        }
        if (data.kind === "web") {
            expandAll();
        }
        // Down the list until the pool gives that very card out again.
        for (let i = 0; i < 60 && !(pressed.visible && pressed.rowKey !== key); ++i) {
            view().contentY += 200;
            view().forceLayout();
            settle();
        }
        // Or this shows nothing: the very card is in use again, with its button.
        verify(pressed.visible && pressed.rowKey !== key && button.visible, "the card was not used again: shown "
            + pressed.visible + ", still " + (pressed.rowKey === key) + ", button " + button.visible);
        const left = focusLeftInCards();
        if (data.away) {
            activate(window);
        }
        if (data.held) {
            keyRelease(data.key);
        } else {
            keyClick(data.key);
        }
        compare(opened.length, 0, opened.join());
        compare(closeRequests, 0);
        compare(left, "", "a pooled card kept the focus");
        // The keyboard stays in the panel: Escape and Tab work on.
        verify(focusInContent(), "the focus left the panel");
        // And not with the list, where an arrow would jump back to the top of it.
        const place = view().contentY;
        keyClick(Qt.Key_Down);
        wait(300);
        compare(view().contentY, place, "an arrow moved the list");
    }

    // Something else that takes the keyboard.
    Component {
        id: elsewhere

        Item {}
    }

    // A card can still hold the list's focus after the keyboard has gone elsewhere.
    function test_a_pooled_card_does_not_take_the_keyboard_from_outside_the_list() {
        createPlain(pressRows("link", 1000));
        const window = testCase.Window.window;
        activate(window);
        content.forceActiveFocus();
        for (let i = 0; i < 60 && !(window.activeFocusItem && window.activeFocusItem.objectName === "linkButton"); ++i) {
            keyClick(Qt.Key_Tab);
        }
        compare(window.activeFocusItem.objectName, "linkButton");
        const outside = createTemporaryObject(elsewhere, testCase);
        outside.forceActiveFocus();
        verify(outside.activeFocus);
        view().contentY += 2500;
        view().forceLayout();
        settle();
        compare(focusLeftInCards(), "");
        verify(outside.activeFocus, "the keyboard was taken");
    }

    // ---- hover and tooltip ----

    function hovering() {
        return cards().filter(function(c) {
            return all(c, function(item) { return item.containsMouse === true || item.hovered === true; }).length > 0;
        });
    }

    function tooltipOf(cardItem) {
        const area = all(cardItem, function(c) { return c.containsMouse !== undefined; })[0];
        return area.ToolTip.toolTip;
    }

    function test_hover_and_tooltip_stay_with_the_pointer_data() {
        return [
            { tag: "scrolled", how: "scrolled" },
            { tag: "replaced", how: "replaced" }
        ];
    }

    function test_hover_and_tooltip_stay_with_the_pointer(data) {
        createPlain(rows(1000, 1099, function() { return { desktopEntry: "focus.me" }; }));
        const hovered = cardAt(2);
        verify(hovered.canFocusApp);
        mouseMove(hovered, hovered.width / 2, hovered.height / 2);
        const tip = tooltipOf(hovered);
        tryVerify(function() { return tip.visible; }, 2000, "no tooltip");
        const at = hovered.mapToItem(testCase, hovered.width / 2, hovered.height / 2);
        if (data.how === "scrolled") {
            view().contentY += 2500;
            view().forceLayout();
            settle();
            // Nothing is under the pointer but cards that cannot be switched to.
        }
        change(rows(2000, 2099));
        tryVerify(function() { return !tip.visible; }, 1000, "the tooltip stayed: " + tip.text);
        wait(700);
        compare(tip.visible, false, "a tooltip for " + tip.text);
        for (const each of hovering()) {
            const p = each.mapFromItem(testCase, at.x, at.y);
            verify(each.contains(p), each.rowKey + " is lit without the pointer on it");
        }
    }

    // ---- what belongs to the message ----

    function test_a_reused_card_belongs_to_the_new_message() {
        const make = function(id) {
            const extra = { createdMs: startTime.getTime() - (id % 50 + 2) * 60000 };
            if (id % 2 === 0) extra.app = "iPhone · " + (id % 4 === 0 ? "Zalo" : "WhatsApp");
            if (id % 3 === 0) extra.desktopEntry = "focus.me";
            return extra;
        };
        const list = rows(1, 120, make);
        list.forEach(function(row, i) { row.critical = i % 5 === 1; });
        createPlain(list);
        expand([0, 1, 2, 3, 4, 5]);
        const wrong = [];
        for (let step = 0; step < 40; ++step) {
            view().contentY = view().originY + (step % 2 === 0 ? 600 + step * 170 : (step % 7) * 90);
            view().returnToBounds();
            view().forceLayout();
            settle();
            for (let i = onScreen().first; i <= onScreen().last; ++i) {
                const c = cardAt(i);
                const row = view().model.get(i);
                const iPhone = row.appName.startsWith("iPhone · ");
                const bar = all(c, function(item) { return item.width === 3 && item.radius === 2; })[0];
                const webButton = all(c, function(item) { return item.objectName === "webButton"; })[0];
                const expected = [row.detailsExpanded, !iPhone && row.desktopEntry === "focus.me", iPhone && row.detailsExpanded,
                    content.formatRelativeTime(row.timeMs, startTime), row.critical];
                const found = [textIn(c, "Show less") !== null || !iPhone && c.detailsExpanded, c.canFocusApp,
                    webButton.visible, textIn(c, content.formatRelativeTime(row.timeMs, startTime)) !== null ? c.timeText : "", bar.visible];
                if (JSON.stringify(found) !== JSON.stringify(expected)) {
                    wrong.push("row " + i + " at step " + step + ": " + JSON.stringify(found) + " not " + JSON.stringify(expected));
                }
                if (c.web !== null && webButton.text !== "Open " + c.web.name) {
                    wrong.push("row " + i + " names " + webButton.text);
                }
            }
        }
        compare(wrong.length, 0, wrong.slice(0, 4).join("; "));
    }

    // ---- the pool ----

    function test_the_pool_is_bounded_and_given_back() {
        failOnWarning(/TypeError|ReferenceError|Unable to assign|Cannot read property/);
        createPlain(rows(1, 400, mixed));
        let most = 0;
        for (let i = 0; i < 150; ++i) {
            view().contentY += i < 100 ? 350 : -700;
            view().returnToBounds();
            view().forceLayout();
            most = Math.max(most, allCards().length);
            if (i % 30 === 29) {
                content.nowDate = new Date(startTime.getTime() + i * 60000);
                change(rows(1 + i, 1 + i + (i % 60 === 29 ? 3 : 300), mixed));
            }
        }
        verify(most > 0 && most <= 40, most + " cards");
        change([]);
        content.nowDate = new Date(startTime.getTime() + 5000 * 60000);
        settle();
        change(rows(1, 100, mixed));
        content.panelOpen = false;
        tryVerify(function() { return allCards().length === 0; }, 1000, allCards().length + " cards after closing");
        content.panelOpen = true;
        settle();
        verify(cards().length > 0, "no cards after opening again");
        verify(view().reuseItems, "cards are not used again after opening again");
    }

    // ---- the card without messages ----

    function emptyShown() {
        return textIn(content, "No New Notifications") !== null;
    }

    function test_the_empty_card_and_the_messages_do_not_mix() {
        failOnWarning(/TypeError|ReferenceError|Unable to assign/);
        createPlain([]);
        verify(emptyShown(), "no card for an empty list");
        for (let i = 0; i < 4; ++i) {
            change(rows(100 * i, 100 * i + 30));
            verify(!emptyShown(), "the empty card among messages, turn " + i);
            compare(view().itemAtIndex(0).rowIndex, 0);
            verify(cardAt(0) !== null && textIn(cardAt(0), "Summary " + 100 * i) !== null, "turn " + i);
            change([]);
            verify(emptyShown(), "no empty card again, turn " + i);
            compare(cards().length, 0, "message cards beside the empty one, turn " + i);
            compare(view().itemAtIndex(0).visible, true);
            verify(view().itemAtIndex(0).height > 50);
        }
    }
}
