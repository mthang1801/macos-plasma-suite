import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// What a read of the history's rows builds anew. A row that is not built anew is the same object.
HistoryCase {
    name: "HistoryRowCache"

    // How many rows of `after` are none of the objects of `before`.
    function anew(before, after) {
        const had = new Set(before);
        return after.filter(function(each) { return !had.has(each); }).length;
    }

    // 300 stored messages of one application; the two newest are also in Plasma.
    function openBigGroup() {
        startAgent();
        ctrl = historyController();
        const live = [send("Many", "live one", { icon: "mail-unread" }), send("Many", "live two", { icon: "mail-read" })];
        updateAgent({ data: control.data + 1, generate: { app: "Many\n", count: 300, timeMs: base - 1000000 },
            messages: [message(1, live[0], "Many"), message(2, live[1], "Many")] });
        open(ctrl);
        ctrl.toggleGroup("g:Many\n");
        tryVerify(function() { return rows().length === 101; }, 3000, keys().slice(0, 100));
        compare(row("h:2").notificationId, live[1]);
        return live;
    }

    function olderPage() {
        const last = rows()[rows().length - 1].key;
        ctrl.loadOlder();
        tryVerify(function() { return rows()[rows().length - 1].key !== last; }, 3000, "no page");
        return rows();
    }

    function test_a_read_without_a_change_builds_nothing() {
        failOnWarning(ourWarnings);
        openBigGroup();
        const before = rows();
        compare(anew(before, rows()), 0);
    }

    function test_a_page_change_builds_only_the_new_rows() {
        failOnWarning(ourWarnings);
        openBigGroup();
        const first = rows();
        const second = olderPage();
        compare(second.length, 151);
        compare(anew(first, second), 50, "150 held");
        const third = olderPage();
        compare(third.length, 151);
        compare(anew(second, third), 50, "50 go, 50 come");
    }

    // A page that is fetched again brings the same messages as new objects.
    function test_an_equal_page_builds_nothing() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const stored = [message(1, 0, "Chat"), message(2, 0, "Chat"), message(3, 0, "Chat")];
        store(stored);
        open(ctrl);
        ctrl.toggleGroup("g:Chat\n");
        tryVerify(function() { return rows().length === 4; }, 3000, keys());
        const before = rows();
        const asked = calls("ListMessages").length;
        store(stored);
        tryVerify(function() { return calls("ListMessages").length > asked; }, 3000, "not fetched again");
        wait(300);
        compare(anew(before, rows()), 0);
    }

    function test_what_changes_in_a_message_is_built_anew() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        store([message(1, 0, "Chat"), message(2, 0, "Chat"), message(3, 0, "Chat")]);
        open(ctrl);
        ctrl.toggleGroup("g:Chat\n");
        tryVerify(function() { return rows().length === 4; }, 3000, keys());
        let before = rows();
        store([message(1, 0, "Chat"), message(2, 0, "Chat", { summary: "changed" }), message(3, 0, "Chat")]);
        tryVerify(function() { return row("h:2").summary === "changed"; }, 3000, summaries());
        compare(anew(before, rows()), 1, "one new text");

        before = rows();
        store([message(1, 0, "Chat"), message(2, 0, "Chat", { summary: "changed" }), message(3, 0, "Chat"),
            message(4, 0, "Chat")]);
        tryVerify(function() { return rows().length === 5; }, 3000, keys());
        compare(row("g:Chat\n").groupCount, 4, "the header follows its count");
        compare(anew(before, rows()), 2, "the header and the new message");

        // An older message changes the header's count and nothing else of it.
        before = rows();
        store([message(1, 0, "Chat"), message(2, 0, "Chat", { summary: "changed" }), message(3, 0, "Chat"),
            message(4, 0, "Chat"), message(5, 0, "Chat", { timeMs: base + 500 })]);
        tryVerify(function() { return row("g:Chat\n").groupCount === 5; }, 3000, keys());
        compare(anew(before, rows()), 2, "the header and the older message");
    }

    function test_a_change_in_plasma_builds_one_row() {
        failOnWarning(ourWarnings);
        const live = openBigGroup();
        let before = rows();
        send("Many", "live one again", { icon: "mail-mark-important", replaces: live[0] });
        tryVerify(function() { return row("h:1").iconName === "mail-mark-important"; }, 3000, row("h:1").iconName);
        compare(anew(before, rows()), 1, "a new icon");

        // A message the history does not show changes no row.
        before = rows();
        send("Elsewhere", "not stored");
        tryVerify(function() { return plasma.count === 3; }, 3000);
        wait(100);
        compare(anew(before, rows()), 0, "another message");
    }

    function test_buttons_that_go_build_one_row() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const replying = send("Chat", "replying", { actions: [["default", "Open"], ["reply", "Reply"]] });
        const other = send("Chat", "other", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, replying, "Chat"), message(2, other, "Chat")]);
        open(ctrl);
        ctrl.toggleGroup("g:Chat\n");
        tryVerify(function() { return rows().length === 3 && row("h:1").hasDefaultAction; }, 3000, keys());
        const before = rows();
        sh("kill " + answers.get(replying).pid);
        tryVerify(function() { return row("h:1").actionsJson === "[]"; }, 5000, row("h:1").actionsJson);
        compare(row("h:1").hasDefaultAction, false);
        compare(anew(before, rows()), 1);
    }

    // Nothing in Plasma changes: the application is looked for again, and found.
    function test_an_application_installed_later_is_followed() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        let installed = false;
        let now = base;
        ctrl.hasApplication = function(entry) { return installed && entry === "com.example.late"; };
        ctrl.wallClock = function() { return now; };
        const number = send("Late", "before its application",
            { hints: { "desktop-entry": "com.example.late" }, actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Late", { app: "com.example.late\n", desktopEntry: "com.example.late" })]);
        open(ctrl);
        compare(row("h:1").notificationId, 0);
        compare(row("h:1").actionsJson, "[]");
        installed = true;
        now += 61000;
        compare(row("h:1").notificationId, number, "the buttons do not come");
        compare(row("h:1").actionsJson, '[{"name":"reply","label":"Reply"}]');
    }

    // Or every later read compares all of the message and the copy again, and holds the old ones too.
    function test_a_kept_row_remembers_what_was_read_last() {
        failOnWarning(ourWarnings);
        const live = openBigGroup();
        rows();
        const message = ctrl.historyMessage("h:2");
        const copy = ctrl.copyCache.get(live[1]);
        // The same page again: equal messages as new objects. And Plasma changes: equal copies anew.
        updateAgent({ data: control.data + 1 });
        send("Elsewhere", "not stored");
        tryVerify(function() { return ctrl.historyMessage("h:2") !== message; }, 3000, "not fetched again");
        tryVerify(function() { rows(); return ctrl.copyCache.get(live[1]) !== copy; }, 3000, "not copied again");
        compare(anew(rows(), rows()), 0);
        verify(ctrl.rowCache.get("h:2").message === ctrl.historyMessage("h:2"), "the old message is kept");
        verify(ctrl.rowCache.get("h:2").copy === ctrl.copyCache.get(live[1]), "the old copy is kept");
    }

    function test_the_caches_hold_no_more_than_the_held_rows() {
        failOnWarning(ourWarnings);
        openBigGroup();
        compare(ctrl.rowCache.size, 101);
        compare(ctrl.copyCache.size, 2, "one for each of Plasma's numbers");
        olderPage();
        olderPage();
        olderPage();
        compare(rows().length, 151);
        compare(ctrl.rowCache.size, 151);
        compare(ctrl.copyCache.size, 1, "only the header's message is still in Plasma");
        ctrl.toggleGroup("g:Many\n");
        compare(rows().length, 2);
        compare(ctrl.rowCache.size, 2);
        ctrl.panelOpen = false;
        compare(ctrl.rowCache.size, 0, "rows are kept while closed");
        compare(ctrl.copyCache.size, 0);
    }
}
