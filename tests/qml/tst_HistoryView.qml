import QtQuick
import QtTest

// The Notification Center with the history: the empty list, the pinned header, "new", Undo and
// what a click does.
HistoryViewCase {
    name: "HistoryView"

    function test_shown_at_once() {
        newStore().add("chat", 3);
        store.add("mail", 1);
        store.held = true;
        createHistory();
        settle();
        verify(textIn(content, "No New Notifications") === null, "the empty card shows before the first answer");
        store.release();
        compare(scroller().count, 3, "rows in the same event as rowsReady()");
        settle();
        verify(card("s4") !== null, "no card");
        verify(textIn(content, "No New Notifications") === null);
    }

    function test_an_empty_history_says_so_after_the_answer() {
        newStore().held = true;
        createHistory();
        settle();
        verify(textIn(content, "No New Notifications") === null, "the empty card shows before the first answer");
        store.held = false;
        store.release();
        idle();
        verify(textIn(content, "No New Notifications") !== null, "no empty card");
    }

    function test_pinned_header_data() {
        return [{ tag: "mouse" }, { tag: "Space", key: Qt.Key_Space }, { tag: "Return", key: Qt.Key_Return }];
    }

    function test_pinned_header(data) {
        newStore();
        for (let i = 0; i < 8; ++i) {
            store.add("app" + i);
        }
        store.add("big", 300);
        store.add("above", 3);
        createHistory();
        openGroup("big");
        verify(!shown("pinnedHeader"), "a pinned header while the header is on screen");
        show(indexOfKey("g:big"));
        verify(!shown("pinnedHeader"), "a pinned header at the header");
        show(12);
        verify(shown("pinnedHeader"), "no pinned header");
        const pinned = named("pinnedHeader");
        verify(pinned.isGroupRow === undefined, "the pinned header must not count as a card");
        compare(yOf(pinned), 0);
        verify(textIn(pinned, "Name big") !== null, "no name");
        verify(textIn(pinned, "300") !== null, "no count");
        verify(textIn(pinned, "Collapse") !== null, "no Collapse");
        // A window has drawn the list before anyone can click: the cards it prepares are there.
        wait(50);
        if (data.key) {
            tabTo("pinnedHeader");
            keyClick(data.key);
        } else {
            mouseClick(pinned);
        }
        settle();
        wait(120);
        compare(count("toggleGroup g:big"), 1);
        compare(fake.pager.openApp, "");
        verify(!shown("pinnedHeader"), "a pinned header without an open group");
        verify(cardOfKey("g:big") !== null && Math.abs(yOf(cardOfKey("g:big"))) <= 1,
            "the header is at " + (cardOfKey("g:big") ? yOf(cardOfKey("g:big")) : "?"));
        if (data.key) {
            verify(focusInContent(), "the keyboard is lost, Escape would not close the drawer");
        }
    }

    // Cards pass under what floats over the list, and none of them shows through it.
    function test_floating_controls_hide_what_is_under_them_data() {
        return [{ tag: "pinnedHeader", side: 16 }, { tag: "newButton", side: 12 }, { tag: "undoBar", side: 16 }];
    }

    function test_floating_controls_hide_what_is_under_them(data) {
        newStore().add("big", 300);
        createHistory();
        openGroup("big");
        show(12);
        if (data.tag === "newButton") {
            store.add("other", 5);
            fake.pager.changed();
            idle();
        } else if (data.tag === "undoBar") {
            fake.undoText = "Notifications cleared";
        }
        wait(50);
        verify(shown(data.tag), "not shown");
        const item = named(data.tag);
        // All of the content: grabbing the control alone would leave out what is behind it.
        const at = item.mapToItem(content, 0, 0);
        const before = grabImage(content);
        scroller().contentItem.opacity = 0;
        wait(50);
        const after = grabImage(content);
        scroller().contentItem.opacity = 1;
        let through = 0;
        // Inside the rounded ends.
        for (let x = data.side; x < item.width - data.side; x += 2) {
            for (let y = 2; y < item.height - 2; y += 2) {
                if (String(before.pixel(at.x + x, at.y + y)) !== String(after.pixel(at.x + x, at.y + y))) {
                    ++through;
                }
            }
        }
        compare(through, 0, "pixels of the cards under it that show");
    }

    function test_changing_groups_keeps_the_clicked_header_data() {
        return [
            { tag: "at once", latency: 1, y: 300, above: 10 },
            { tag: "late", latency: 100, y: 300, above: 10 },
            { tag: "two cards of the open group on screen, late", latency: 100, y: 200, above: 10 },
            { tag: "low in the view", latency: 100, y: 600, above: 10 },
            // Too little above B to keep it where it is: the list's beginning is reached.
            { tag: "the list's end", latency: 100, y: 600, above: 0 }
        ];
    }

    function test_changing_groups_keeps_the_clicked_header(data) {
        newStore();
        for (let i = 0; i < 12; ++i) {
            store.add("app" + i);
        }
        store.add("b", 30);
        store.add("a", 60);
        for (let i = 0; i < data.above; ++i) {
            store.add("top" + i);
        }
        createHistory();
        openGroup("a");
        const b = indexOfKey("g:b");
        show(b);
        for (let i = 0; i < 3; ++i) {
            scrollBy(yOf(cardOfKey("g:b")) - data.y);
        }
        verify(Math.abs(yOf(cardOfKey("g:b")) - data.y) <= 1, "B is at " + yOf(cardOfKey("g:b")));
        verify(readCard() !== null, "no card of A on screen");
        store.latency = data.latency;
        click(cardOfKey("g:b"));
        idle();
        tryVerify(function() { return fake.pager.openApp === "b"; }, 2000);
        idle();
        const item = cardOfKey("g:b");
        verify(item !== null, "B's header is out of view");
        verify(Math.abs(yOf(item) - data.y) <= 1 || (data.above === 0 && scroller().atYBeginning),
            "B's header moved from " + data.y + " to " + yOf(item));
    }

    // The answer to the click is not the next one: a page that was asked for before comes first.
    function test_a_page_on_its_way_does_not_take_the_click_data() {
        return [{ tag: "header" }, { tag: "new button" }];
    }

    function test_a_page_on_its_way_does_not_take_the_click(data) {
        newStore();
        for (let i = 0; i < 12; ++i) {
            store.add("app" + i);
        }
        store.add("b", 30);
        store.add("a", 500);
        for (let i = 0; i < 10; ++i) {
            store.add("top" + i);
        }
        createHistory();
        openGroup("a");
        const b = () => cardOfKey("g:b");
        if (data.tag === "header") {
            older(1);
            store.held = true;
            // B follows the held messages of a: at B, the next older ones are asked for.
            show(indexOfKey("g:b"));
            for (let i = 0; i < 3; ++i) {
                scrollBy(yOf(b()) - 300);
            }
            compare(store.pending.length, 1, "the older page is not on its way");
            click(b());
            for (let i = 0; i < 10 && fake.pager.openApp !== "b"; ++i) {
                verify(Math.abs(yOf(b()) - 300) <= 1, "while waiting: " + yOf(b()));
                store.release();
                settle();
            }
            store.held = false;
            idle();
            compare(fake.pager.openApp, "b");
            verify(Math.abs(yOf(b()) - 300) <= 1, "after the group: " + yOf(b()));
            return;
        }
        older(3);
        show(indexOfKey("g:a") + 60);
        store.add("top0", 5);
        fake.pager.changed();
        idle();
        store.held = true;
        show(indexOfKey("g:a") + 140);
        compare(store.pending.length, 1, "the older page is not on its way");
        // A window has drawn the list before anyone can click: the cards it prepares are there.
        wait(50);
        mouseClick(named("newButton"));
        store.held = false;
        idle();
        compare(scroller().atYBeginning, true, "not at the beginning");
    }

    // The second click takes the first back, and the pager answers it inside the call.
    function test_a_second_click_leaves_nothing_held() {
        newStore();
        for (let i = 0; i < 12; ++i) {
            store.add("app" + i);
        }
        store.add("a", 100);
        store.add("b", 3);
        createHistory();
        openGroup("a");
        store.held = true;
        click(cardOfKey("g:b"));
        click(cardOfKey("g:b"));
        store.held = false;
        idle();
        compare(fake.pager.openApp, "");
        compare(scroller().atYBeginning, true);
        // Nothing is held: at the beginning a new message shows at once.
        store.add("late");
        fake.pager.changed();
        idle();
        compare(scroller().atYBeginning, true, "something is still held");
        verify(firstVisibleCard() === card("s" + store.ids), "the new message is not at the top");
    }

    // "Collapse" of the pinned header while another group is on its way only takes that click back.
    function test_collapse_while_a_group_is_on_its_way_leaves_nothing_held() {
        newStore().add("b", 30);
        store.add("a", 60);
        createHistory();
        openGroup("a");
        show(indexOfKey("g:b"), ListView.End);
        verify(shown("pinnedHeader"), "no pinned header");
        store.held = true;
        click(cardOfKey("g:b"));
        mouseClick(named("pinnedHeader"));
        store.held = false;
        idle();
        show(30);
        const summary = readCard().summaryText;
        const place = yOf(card(summary));
        store.add("a");
        fake.pager.changed();
        idle();
        verify(card(summary) !== null && Math.abs(yOf(card(summary)) - place) <= 0.5,
            "the read card moved: " + (card(summary) ? yOf(card(summary)) - place : "gone"));
    }

    function test_new_button() {
        newStore().add("other", 1);
        store.add("big", 2000);
        createHistory();
        openGroup("big");
        verify(!shown("newButton"), "a button without new messages");
        for (const row of [10, 200]) {
            if (row > 100) {
                older(4);
            }
            show(row > 100 ? 140 : row);
            idle();
            const summary = readCard().summaryText;
            const place = yOf(card(summary));
            store.add("other", 5);
            fake.pager.changed();
            idle();
            verify(shown("newButton"), "no button, " + row + " rows down");
            const button = named("newButton");
            compare(button.text, "↑ 5 new");
            verify(Math.abs(yOf(card(summary)) - place) <= 0.5, "new messages moved the list");
            fake.calls = [];
            if (row > 100) {
                tabTo("newButton");
                keyClick(Qt.Key_Space);
            } else {
                mouseClick(button);
            }
            idle();
            compare(count("toNewest"), 1);
            compare(scroller().atYBeginning, true, "not at the beginning from " + row + " rows down");
            const title = textIn(content, "Notifications");
            verify(title !== null && yOf(title) >= 0 && yOf(title) < 30, "the title is not at the top");
            verify(!shown("newButton"), "the button stays");
            compare(fake.viewAtTop, true);
            if (row > 100) {
                verify(focusInContent(), "the keyboard is lost");
            }
        }
    }

    function test_failed_click_moves_nothing_data() {
        return [{ tag: "header" }, { tag: "new button" }];
    }

    function test_failed_click_moves_nothing(data) {
        newStore().add("big", 500);
        store.add("small", 3);
        createHistory();
        openGroup("big");
        if (data.tag === "new button") {
            show(30);
            store.add("big", 5);
            fake.pager.changed();
            idle();
            store.held = true;
            mouseClick(named("newButton"));
        } else {
            store.held = true;
            click(cardOfKey("g:small"));
        }
        compare(store.pending.length, 1);
        store.fail();
        store.held = false;
        idle();
        if (data.tag === "header") {
            // Nothing is held: at the very beginning a new message shows at once.
            store.add("late");
            fake.pager.changed();
            idle();
            compare(scroller().atYBeginning, true, "something is still held");
        } else {
            // At the top the list catches up: first with what is above the held messages.
            for (let i = 0; i < 2; ++i) {
                scroller().positionViewAtBeginning();
                settle();
                idle();
            }
            compare(fake.newCount, 0);
        }
        show(60);
        const summary = readCard().summaryText;
        const place = yOf(card(summary));
        const rows = heldCount();
        fake.pager.loadOlder();
        idle();
        verify(heldCount() > rows || fake.newer > 0, "no page");
        verify(card(summary) !== null && Math.abs(yOf(card(summary)) - place) <= 0.5,
            "the read card moved: " + (card(summary) ? yOf(card(summary)) - place : "gone"));
    }

    function test_undo_bar() {
        newStore();
        for (let i = 0; i < 20; ++i) {
            store.add("chat" + i, 2);
        }
        createHistory();
        verify(!shown("undoBar"), "a bar with nothing to undo");
        fake.undoText = "Notifications cleared";
        settle();
        verify(shown("undoBar"), "no bar");
        const bar = named("undoBar");
        verify(textIn(bar, "Notifications cleared") !== null, "no text");
        const button = named("undoButton");
        compare(button.text, "Undo");
        verify(yOf(bar) >= 0 && yOf(bar) + bar.height <= scroller().height, "the bar is out of the list's area");
        mouseClick(button);
        compare(count("undo"), 1);
        // A click on the bar does not reach the card under it.
        for (let i = 0; i < 20; ++i) {
            fake.calls = [];
            mouseClick(bar, 20 + i * 8, bar.height / 2);
            scrollBy(13);
            compare(fake.calls.join(), "", "a click went through the bar");
        }
        scroller().positionViewAtBeginning();
        settle();
        for (const key of [Qt.Key_Space, Qt.Key_Return, Qt.Key_Enter]) {
            fake.calls = [];
            tabTo("undoButton");
            keyClick(key);
            compare(count("undo"), 1, "key " + key);
        }
        // The bar goes by itself after 5 s: the keyboard must not go with it.
        tabTo("undoButton");
        fake.undoText = "";
        settle();
        verify(!shown("undoBar"));
        verify(focusInContent(), "the keyboard is lost");
    }

    // A widget on the desktop changes lists while it shows.
    function test_the_other_list_takes_nothing_over() {
        newStore().add("small", 3);
        store.add("big", 300);
        createHistory();
        openGroup("big");
        show(20);
        store.add("small", 2);
        fake.pager.changed();
        idle();
        verify(shown("pinnedHeader") && shown("newButton"));
        // A header is clicked, its page is on the way.
        store.held = true;
        show(indexOfKey("g:small"));
        click(cardOfKey("g:small"));
        fake.plain = messages(1, 40).map(function(m) { return entryOf(m, false); });
        fake.usesHistory = false;
        fake.rowsChanged();
        wait(150);
        settle();
        verify(!shown("pinnedHeader"), "a pinned header over Plasma's list");
        verify(!shown("newButton"), "\"new\" over Plasma's list");
        fake.calls = [];
        scrollTo("Summary 20", -20);
        compare(fake.calls.length, 0, "the history is asked with Plasma's list: " + fake.calls.join());
        const place = yOf(card("Summary 20"));
        fake.rowsReady();
        settle();
        verify(Math.abs(yOf(card("Summary 20")) - place) <= 1, "a header of the history is still held");
    }

    function test_closing_with_a_request_under_way() {
        failOnWarning(/TypeError|ReferenceError|Binding loop/);
        newStore().add("big", 500);
        createHistory();
        openGroup("big");
        store.held = true;
        show(90);
        compare(store.pending.length, 1);
        setPanel(false);
        store.release();
        store.held = false;
        settle();
        compare(cards().length, 0);
        verify(!shown("pinnedHeader"), "a pinned header in a closed panel");
        setPanel(true);
        idle();
        compare(scroller().atYBeginning, true);
        compare(fake.pager.openApp, "");
    }

    function test_older_messages_are_asked_for_only_while_there_are_some() {
        newStore().add("big", 100);
        createHistory();
        openGroup("big");
        compare(heldCount(), 100);
        show(100, ListView.End);
        idle();
        compare(count("loadOlder"), 0, "the group is held to its end");
        // A refresh fails, then older messages turn up, as when they are filled in.
        fake.failed();
        const list = store.apps.get("big");
        for (let i = 1; i <= 50; ++i) {
            list.unshift({ id: 1000 + i, app: "big", appName: "Name big", summary: "old" + i, body: "b",
                timeMs: 1797000000000 - i * 1000, createdMs: 1797000000000 - i * 1000 });
        }
        fake.pager.changed();
        tryVerify(function() { return count("loadOlder") === 1; }, 3000, "older ones are not asked for");
        idle();
        compare(heldCount(), 150);
    }

    function test_the_pinned_header_shows_a_name_as_written() {
        newStore().names.set("big", "<b>big</b>");
        store.add("big", 60);
        createHistory();
        openGroup("big");
        show(30);
        verify(shown("pinnedHeader"));
        const labels = all(named("pinnedHeader"), function(c) {
            return c.textFormat !== undefined && c.text === "<b>big</b>";
        });
        compare(labels.length, 1);
        compare(labels[0].textFormat, Text.PlainText);
    }

    // The request that fails is the one that was on its way before the click.
    function test_an_older_failure_does_not_take_the_click_data() {
        return [{ tag: "header" }, { tag: "new button" }];
    }

    function test_an_older_failure_does_not_take_the_click(data) {
        newStore();
        for (let i = 0; i < 12; ++i) {
            store.add("app" + i);
        }
        store.add("b", 30);
        store.add("a", 500);
        for (let i = 0; i < 10; ++i) {
            store.add("top" + i);
        }
        createHistory();
        openGroup("a");
        const b = () => cardOfKey("g:b");
        if (data.tag === "header") {
            older(1);
            store.held = true;
            show(indexOfKey("g:b"));
            for (let i = 0; i < 3; ++i) {
                scrollBy(yOf(b()) - 300);
            }
            compare(store.pending.length, 1, "the older page is not on its way");
            click(b());
            store.fail();
            settle();
            store.held = false;
            idle();
            compare(fake.pager.openApp, "b");
            verify(Math.abs(yOf(b()) - 300) <= 1, "after the group: " + yOf(b()));
            return;
        }
        older(3);
        show(indexOfKey("g:a") + 60);
        store.add("top0", 5);
        fake.pager.changed();
        idle();
        store.held = true;
        show(indexOfKey("g:a") + 140);
        compare(store.pending.length, 1, "the older page is not on its way");
        wait(50);
        mouseClick(named("newButton"));
        store.fail();
        settle();
        store.held = false;
        idle();
        compare(fake.newCount, 0);
        compare(scroller().atYBeginning, true, "not at the beginning");
    }
}
