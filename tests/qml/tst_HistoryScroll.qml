import QtQuick
import QtTest

// The Notification Center with the history: what is loaded while scrolling, and that what is
// being read stays where it is.
HistoryViewCase {
    name: "HistoryScroll"

    // The page was asked for near one end of the held messages, and the reader went back to the
    // other one before it came: it would push out what is being read.
    function test_a_late_page_does_not_push_out_what_is_read_data() {
        return [{ tag: "older", pages: 1, edge: 140, mode: ListView.End, back: 10, newer: 0, moves: 50 },
            { tag: "newer", pages: 2, edge: 10, mode: ListView.Beginning, back: 140, newer: 50, moves: -50 }];
    }

    function test_a_late_page_does_not_push_out_what_is_read(data) {
        newStore().add("big", 2000);
        createHistory();
        openGroup("big");
        older(data.pages);
        compare(heldCount(), 150);
        compare(fake.newer, data.newer);
        const header = indexOfKey("g:big");
        store.held = true;
        show(header + data.edge, data.mode);
        compare(store.pending.length, 1, "no request");
        show(header + data.back);
        const read = readCard();
        const summary = read.summaryText;
        const place = yOf(read);
        const first = fake.pager.entries()[1].message.id;
        store.release();
        settle();
        compare(fake.pager.entries()[1].message.id, first, "the page was used");
        verify(card(summary) !== null, summary + " is gone");
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, "moved by " + (yOf(card(summary)) - place));
        store.held = false;
        idle();
        verify(card(summary) !== null && Math.abs(yOf(card(summary)) - place) <= 0.5, "moved later");
        // Asked for again when it is needed, and then used.
        const newer = fake.newer;
        show(header + data.edge, data.mode);
        idle();
        compare(fake.newer, newer + data.moves, "the page was not asked for again");
    }

    function test_a_page_change_is_read_once() {
        newStore().add("big", 1000);
        createHistory();
        openGroup("big");
        older(2);
        wait(200);
        store.held = true;
        const header = indexOfKey("g:big");
        show(header + 140, ListView.End);
        compare(store.pending.length, 1, "no request");
        wait(200);
        const before = fake.reads;
        store.release();
        wait(300);
        compare(fake.reads - before, 1, "reads for one page");
    }

    function test_loads_before_the_edge() {
        newStore().add("big", 1000);
        createHistory();
        openGroup("big");
        compare(heldCount(), 100);
        store.held = true;
        // Row 0 is the header, the held messages are rows 1 to 100.
        show(70, ListView.End);
        compare(count("loadOlder"), 0, "30 rows before the end");
        show(82, ListView.End);
        compare(count("loadOlder"), 1, "18 rows before the end");
        show(86, ListView.End);
        show(83, ListView.End);
        compare(count("loadOlder"), 1, "once per edge");
        store.held = false;
        store.release();
        idle();
        compare(heldCount(), 150);
        compare(count("loadOlder"), 1);

        older(2);
        compare(fake.newer, 100);
        fake.calls = [];
        store.held = true;
        show(35);
        compare(count("loadNewer"), 0, "34 rows below the first held one");
        show(18);
        compare(count("loadNewer"), 1, "17 rows below the first held one");
        show(14);
        show(19);
        compare(count("loadNewer"), 1, "once per edge");
    }

    // A message that comes while the first held ones are on screen is above them, and is fetched.
    function test_a_new_message_above_the_first_held_one_is_loaded() {
        newStore().add("big", 400);
        createHistory();
        openGroup("big");
        show(6);
        compare(fake.viewAtTop, false);
        fake.calls = [];
        const read = readCard();
        const summary = read.summaryText;
        const place = yOf(read);
        store.add("big");
        fake.pager.changed();
        idle();
        verify(count("loadNewer") >= 1, "not asked for");
        verify(fake.pager.entries().some(function(e) { return e.message.id === store.ids && e.isInGroup; }),
            "the new message is not held");
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, "moved by " + (yOf(card(summary)) - place));
    }

    function pageAndCompare(edge, mode, what) {
        store.held = true;
        show(edge, mode);
        compare(store.pending.length, 1, "no request " + what);
        const read = readCard();
        verify(read !== null, "no message on screen " + what);
        const summary = read.summaryText;
        const place = yOf(read);
        const first = fake.pager.entries()[1].message.id;
        store.release();
        verify(fake.pager.entries()[1].message.id !== first, "no page change " + what);
        verify(card(summary) !== null, summary + " is gone " + what);
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, what + ": moved by " + (yOf(card(summary)) - place));
        settle();
        wait(120);
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, what + ", later: moved by " + (yOf(card(summary)) - place));
        store.held = false;
    }

    function test_page_change_keeps_the_card() {
        newStore().add("above", 2);
        store.add("big", 2000);
        createHistory();
        openGroup("big");
        older(2);
        compare(heldCount(), 150);
        const header = indexOfKey("g:big");
        for (let i = 0; i < 10; ++i) {
            pageAndCompare(header + 140, ListView.End, "down " + i);
        }
        for (let i = 0; i < 10; ++i) {
            pageAndCompare(header + 10, ListView.Beginning, "up " + i);
        }
        compare(fake.newer, 50);
    }

    // Flicks until the view has asked (and `until` holds), then hands over the answer while the list
    // still moves.
    function flickAndPage(velocity, what, until) {
        store.held = true;
        const before = store.log.length;
        scroller().flick(0, velocity);
        tryVerify(function() { return store.log.length > before; }, 2000, "no request " + what);
        waitForRendering(content, 100);
        if (until) {
            tryVerify(until, 3000, "not reached " + what);
        }
        verify(scroller().flicking, "the flick ended before the answer " + what);
        const read = readCard();
        verify(read !== null, "no message on screen " + what);
        const summary = read.summaryText;
        const place = yOf(read);
        const at = scroller().contentY;
        store.release();
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, what + ": moved by " + (yOf(card(summary)) - place));
        verify(scroller().flicking, "the flick was stopped " + what);
        const after = scroller().contentY;
        tryVerify(function() { return (scroller().contentY - after) * (velocity < 0 ? 1 : -1) > 20; }, 1000,
            "the list does not move on " + what + ": " + at + " " + after + " " + scroller().contentY);
        scroller().cancelFlick();
        store.held = false;
        idle();
    }

    function test_page_change_keeps_the_flick_data() {
        return [
            { tag: "down", start: 115, mode: ListView.End, velocity: -2500, pages: 2 },
            // Far from the header of the group, and with the header just built above the view.
            { tag: "up", start: 30, mode: ListView.Beginning, velocity: 2500, pages: 4 },
            { tag: "up, near the header", start: 22, mode: ListView.Beginning, velocity: 2500, pages: 4 },
            // The answer comes when the header is there: the read card is pushed far down by it.
            { tag: "up, at the header", start: 22, mode: ListView.Beginning, velocity: 2500, pages: 4, atHeader: true }
        ];
    }

    function test_page_change_keeps_the_flick(data) {
        newStore().add("big", 2000);
        createHistory();
        openGroup("big");
        older(data.pages);
        show(data.start, data.mode);
        compare(store.pending.length, 0);
        flickAndPage(data.velocity, data.tag, data.atHeader
            ? function() {
                const header = cardOfKey("g:big");
                return header !== null && yOf(header) + header.height > 0;
            } : null);
    }

    function test_flick_to_the_header_data() {
        return [
            { tag: "newer pages wait", pages: 5, newer: 200, above: false },
            { tag: "the last page", pages: 2, newer: 50, above: false },
            { tag: "another group above on screen", pages: 5, newer: 200, above: true },
            { tag: "the last page, another group above", pages: 2, newer: 50, above: true },
            // The answer comes when the list is at its very beginning: newer messages were missing
            // there, so it is not the newest one, and the message stays.
            { tag: "at the very beginning", pages: 5, newer: 200, above: false, top: true },
            { tag: "the last page, at the very beginning", pages: 2, newer: 50, above: false, top: true }
        ];
    }

    function test_flick_to_the_header(data) {
        newStore().add("big", 600);
        store.add("above", 3);
        createHistory();
        openGroup("big");
        older(data.pages);
        compare(fake.newer, data.newer);
        show(40);
        store.held = true;
        fake.calls = [];
        const header = indexOfKey("g:big");
        // Up to the header of the open group.
        for (let i = 0; i < 200; ++i) {
            const item = cardOfKey("g:big");
            if (data.top ? scroller().atYBeginning : item && yOf(item) >= (data.above ? 120 : 0)) {
                break;
            }
            scrollBy(-60);
        }
        if (data.top) {
            compare(scroller().atYBeginning, true, "the beginning was not reached");
        }
        verify(cardOfKey("g:big") !== null && yOf(cardOfKey("g:big")) >= 0, "the header was not reached");
        if (data.above) {
            verify(card("s603") !== null && yOf(card("s603")) + card("s603").height > 0, "no other group on screen");
        }
        compare(count("loadNewer"), 1, "one request");
        compare(store.pending.length, 1);
        const read = readCard();
        const summary = read.summaryText;
        const place = yOf(read);
        store.release();
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, "moved by " + (yOf(card(summary)) - place));
        settle();
        wait(120);
        verify(Math.abs(yOf(card(summary)) - place) <= 0.5, "later: moved by " + (yOf(card(summary)) - place));
        compare(fake.newer, data.newer - 50);
        verify(shown("pinnedHeader"), "the header is not pinned");
        compare(count("loadNewer"), 1, "one request");
    }

    // The scroll bar dragged to the end, again and again.
    function test_drag_to_the_end() {
        failOnWarning(/TypeError|ReferenceError|Binding loop/);
        newStore().add("big", 5000);
        createHistory();
        openGroup("big");
        let most = 0;
        let rounds = 0;
        for (; rounds < 130 && card("s1") === null; ++rounds) {
            show(scroller().count - 1, ListView.End);
            tryVerify(function() { return store.pending.length === 0; }, 3000);
            settle();
            most = Math.max(most, heldCount(), scroller().count - 1);
        }
        verify(card("s1") !== null, "message 5,000 is not reached after " + rounds + " rounds, "
            + fake.pager.entries().length + " rows");
        compare(most, 150, "messages held at most");
    }

    function test_other_groups_load_nothing() {
        newStore();
        for (let i = 0; i < 12; ++i) {
            store.add("app" + i, i % 3 === 0 ? 4 : 1);
        }
        store.add("big", 400);
        createHistory({ showCalendarWidget: true });
        openGroup("big");
        fake.calls = [];
        const next = indexOfKey("g:big") + 101;
        show(next);
        compare(count("loadOlder"), 0, "at the next groups");
        verify(!shown("pinnedHeader"), "a pinned header over the next groups");
        scroller().positionViewAtEnd();
        settle();
        verify(textIn(content, "Widgets") !== null);
        compare(count("loadOlder") + count("loadNewer"), 0, "at the widgets");
        verify(!shown("pinnedHeader"), "a pinned header over the widgets");
    }

    function test_loads_more_groups() {
        newStore();
        for (let i = 0; i < 120; ++i) {
            store.add("app" + i);
        }
        createHistory();
        compare(scroller().count, 50);
        store.held = true;
        show(25, ListView.End);
        compare(count("loadMoreGroups"), 0, "24 rows before the last group");
        show(32, ListView.End);
        compare(count("loadMoreGroups"), 1, "17 rows before the last group");
        show(40, ListView.End);
        compare(count("loadMoreGroups"), 1, "once");
        store.held = false;
        store.release();
        idle();
        compare(scroller().count, 100);
    }

    function test_view_at_top() {
        newStore().add("chat", 3);
        store.add("mail", 1);
        store.add("term", 2);
        createHistory({ height: 260, showCalendarWidget: true });
        compare(fake.viewAtTop, true);
        scrollBy(1);
        compare(fake.viewAtTop, false);
        scrollBy(-1);
        compare(fake.viewAtTop, true);
        scroller().positionViewAtEnd();
        settle();
        compare(fake.viewAtTop, false);
        setPanel(false);
        settle();
        setPanel(true);
        idle();
        compare(scroller().atYBeginning, true, "not at the beginning after opening");
        compare(fake.viewAtTop, true);
        verify(card("s4") !== null, "no rows");
        // A view whose panel is closed says nothing: the other instance may be the one that is open.
        setPanel(false);
        fake.viewAtTop = false;
        fake.calls = [];
        fake.rowsReady();
        fake.rowsChanged();
        wait(120);
        compare(fake.viewAtTop, false);
        compare(fake.calls.length, 0, "a closed view asks");
    }

    // A burst, or messages being filled in: many refreshes while the older page is on its way.
    function test_a_refresh_sends_no_second_request() {
        newStore().add("big", 1000);
        createHistory();
        openGroup("big");
        store.held = true;
        show(82, ListView.End);
        compare(asked("older"), 1, "no request");
        for (let i = 0; i < 5; ++i) {
            fake.pager.changed();
            fake.rowsChanged();
            wait(120);
            show(i % 2 ? 84 : 83, ListView.End);
        }
        compare(asked("older"), 1, "asked again while on its way");
        compare(store.pending.length, 1, "one request at a time");
        store.held = false;
        store.release();
        idle();
        compare(asked("older"), 1);
        compare(heldCount(), 150);
    }

    // The older page fails: the refreshes that follow do not ask for it again and again. Coming back
    // to the edge does, and so does an answer to the user.
    function test_a_failed_page_waits_for_the_user() {
        newStore().add("big", 1000);
        createHistory();
        openGroup("big");
        store.held = true;
        show(82, ListView.End);
        store.fail();
        store.held = false;
        for (let i = 0; i < 5; ++i) {
            store.add("other");
            fake.pager.changed();
            idle();
        }
        compare(asked("older"), 1, "asked again at a refresh");
        compare(heldCount(), 100);
        store.held = true;
        show(40);
        show(indexOfKey("g:big") + 82, ListView.End);
        compare(asked("older"), 2, "not asked when the view comes back to the edge");
        store.fail();
        fake.pager.reload();
        store.held = false;
        idle();
        compare(asked("older"), 3, "not asked after an answer to the user");
        compare(heldCount(), 150);
    }

    // A failure near the top must not keep a message that comes afterwards from being loaded.
    function test_a_new_message_is_loaded_after_a_failure() {
        newStore().add("big", 400);
        createHistory();
        openGroup("big");
        show(6);
        store.held = true;
        fake.pager.changed();
        store.fail();
        store.held = false;
        idle();
        store.add("big");
        fake.pager.changed();
        idle();
        verify(fake.pager.entries().some(function(e) { return e.message.id === store.ids && e.isInGroup; }),
            "the new message is not held");
    }

    // Messages filled in afterwards are older than all that is held: the view, sitting at an end that
    // had nothing more, asks again.
    function test_older_messages_filled_in_are_loaded_at_the_end() {
        newStore().add("big", 100);
        createHistory();
        openGroup("big");
        scroller().positionViewAtIndex(100, ListView.End);
        settle();
        idle();
        compare(asked("older"), 0);
        const stored = store.apps.get("big");
        const first = stored[0];
        for (let i = 1; i <= 50; ++i) {
            stored.unshift(Object.assign({}, first, { id: 1000 + i, summary: "old " + i,
                timeMs: first.timeMs - i * 1000, createdMs: first.timeMs - i * 1000 }));
        }
        fake.pager.changed();
        idle();
        compare(heldCount(), 150);
    }
}
