import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// Closing the history's rows: one message, Clear and Undo.
HistoryCase {
    id: testCase
    name: "HistoryClear"

    // ---- closing one ----

    function test_a_desktop_suffix_is_cleared_with_its_group() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController({ undoDelay: 500 });
        const one = sendSuffixed("one");
        const two = sendSuffixed("two");
        const plain = send("Dolphin", "with a good entry", { hints: { "desktop-entry": "org.kde.dolphin" } });
        const chat = send("Chat", "another app");
        const web = send("Dolphin", "another origin",
            { hints: { "desktop-entry": "org.kde.dolphin.desktop", "x-kde-origin-name": "web.example" } });
        store([dolphin(1, one), dolphin(2, two), dolphin(3, plain), message(4, chat, "Chat"),
            dolphin(5, web, "web.example")]);
        open(ctrl);
        // The group is closed: most of its messages are not loaded.
        ctrl.closeRow("g:org.kde.dolphin\n");
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        compare(plasmaSummaries(), "another app,another origin,one,two,with a good entry");
        tryVerify(function() { return plasmaSummaries() === "another app,another origin"; }, 3000,
            plasmaSummaries());
        wait(150);
        compare(plasmaSummaries(), "another app,another origin");
    }

    // The agent deletes what Plasma reports as closed: a "Clear" that reaches another group in
    // Plasma loses that group's messages.
    function test_a_clear_does_not_reach_a_group_of_the_same_name_data() {
        return [
            { tag: "the group of the entry", clear: "g:org.kde.dolphin\n", history: "Dolphin|=2",
                plasma: "plain one,plain two" },
            { tag: "the group of the name", clear: "g:Dolphin\n", history: "org.kde.dolphin|=2",
                plasma: "suffix one,suffix two" }
        ];
    }

    function test_a_clear_does_not_reach_a_group_of_the_same_name(data) {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController({ undoDelay: 400 });
        const one = sendSuffixed("suffix one");
        const two = sendSuffixed("suffix two");
        const three = send("Dolphin", "plain one");
        const four = send("Dolphin", "plain two");
        store([dolphin(1, one), dolphin(2, two), message(3, three, "Dolphin"), message(4, four, "Dolphin")]);
        open(ctrl);
        ctrl.closeRow(data.clear);
        tryVerify(function() { return plasma.count === 2; }, 3000, plasmaSummaries());
        wait(300);
        compare(plasmaSummaries(), data.plasma);
        compare(groups(), data.history);
    }

    function test_close_one() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const a = send("A", "a");
        const b = send("B", "b");
        const messages = [message(1, a, "A"), message(2, b, "B")];
        store(messages);
        open(ctrl);
        ctrl.closeRow("h:1");
        compare(keys(), "h:2", "the row is still there");
        compare(ctrl.undoText, "");
        tryVerify(function() { return plasmaSummaries() === "b"; }, 3000, plasmaSummaries());
        tryVerify(function() { return calls("Delete").join() === "Delete 1"; }, 3000);

        updateAgent({ fail: { Delete: "Failed" }, delay_ms: { Delete: 300 } });
        ctrl.closeRow("h:2");
        compare(rows().length, 0);
        tryVerify(function() { return keys() === "h:2"; }, 3000, "the row does not come back: " + keys());
        wait(150);
        compare(plasmaSummaries(), "b", "closed in Plasma though the agent did not delete it");
    }

    // Calls reach the agent as they were made, also the one without arguments.
    function test_calls_keep_their_order() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "A")] });
        ctrl = historyController();
        const done = [];
        const source = ctrl.historySource;
        source.listGroups(5, function(result) { done.push("groups " + result.total); });
        source.deleteMessage(1797977474539, function(ok) { done.push("delete " + ok); });
        source.hide(null, function(token) { done.push("hide " + token); });
        source.undo(1, function(back) { done.push("undo " + back); });
        source.countNewer(1797977474539, 7, function(count) { done.push("count " + count); });
        tryVerify(function() { return done.length === 5; }, 3000, done.join());
        compare(done.join(), "groups 1,delete true,hide 1,undo true,count 1");
        compare(sh("grep -v getall " + quoted(controlDir + "/agent.log")).trim(), "ListGroups 5\n"
            + "Delete 1797977474539\nDeleteAll\nUndo 1\nCountNewer 1797977474539 7");
    }

    // ---- Clear, and Undo ----

    // "a1", "a2" of app A, "b1" of app B, all in the history, and one of them expired in Plasma.
    function three(props) {
        startAgent();
        ctrl = historyController(props);
        const a1 = send("A", "a1");
        const a2 = send("A", "a2");
        const b1 = send("B", "b1");
        plasma.expire(plasma.index(plasmaRow(a1), 0));
        tryVerify(function() { return plasma.expiredNotificationsCount === 1; }, 3000);
        const messages = [message(1, a1, "A"), message(2, a2, "A"), message(3, b1, "B")];
        store(messages);
        open(ctrl);
        tryCompare(ctrl, "notifCount", 3, 3000);
        return messages;
    }

    function test_clear_and_undo() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 700 });
        ctrl.clearAll();
        compare(rows().length, 0, "the rows are still there");
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000, "no bar");
        ctrl.undo();
        compare(ctrl.undoText, "");
        tryVerify(function() { return keys() === "h:3,g:A\n,h:2"; }, 3000, "the rows are not back: " + keys());
        wait(900);
        compare(plasmaSummaries(), "a1,a2,b1", "closed after Undo");
        compare(calls("Undo").join(), "Undo 1");

        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        ctrl.panelOpen = false;
        send("A", "after the click");
        compare(plasmaSummaries(), "a1,a2,after the click,b1", "closed before the end of Undo");
        tryVerify(function() { return plasmaSummaries() === "after the click"; }, 3000, plasmaSummaries());
        compare(ctrl.undoText, "");
        compare(calls("Undo").length, 1);
    }

    function test_clear_a_group() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 700 });
        ctrl.closeRow("g:A\n");
        compare(keys(), "h:3");
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        compare(calls("DeleteGroup").join(), 'DeleteGroup "A\\n"');
        tryVerify(function() { return plasmaSummaries() === "b1"; }, 3000, "only the group's: " + plasmaSummaries());
        wait(150);
        compare(plasmaSummaries(), "b1");
    }

    // A popup times out while "Undo" is offered: that is no new message, and it is closed.
    function test_expired_during_undo_is_closed() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController({ undoDelay: 700 });
        const id = send("A", "popup");
        store([message(1, id, "A")]);
        open(ctrl);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        plasma.expire(plasma.index(plasmaRow(id), 0));
        tryVerify(function() { return plasma.expiredNotificationsCount === 1; }, 500);
        compare(plasmaSummaries(), "popup", "closed before the end of Undo");
        tryVerify(function() { return plasmaSummaries() === ""; }, 3000, plasmaSummaries());
    }

    function test_a_second_clear_settles_the_first() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 60000 });
        ctrl.closeRow("g:A\n");
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        ctrl.clearAll();
        tryVerify(function() { return plasmaSummaries() === "b1"; }, 3000, plasmaSummaries());
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000, "the second one has its own bar");
        ctrl.undo();
        tryVerify(function() { return keys() === "h:3"; }, 3000, keys());
        compare(calls("Undo").join(), "Undo 2");
        compare(plasmaSummaries(), "b1");
    }

    function test_undo_that_comes_too_late() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 60000 });
        updateAgent({ undo: false });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        ctrl.undo();
        tryVerify(function() { return plasma.count === 0; }, 3000, "they are not closed: " + plasmaSummaries());
    }

    function test_nothing_to_clear() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 100 });
        store([]);
        ctrl.clearAll();
        tryVerify(function() { return calls("DeleteAll").length === 1; }, 3000);
        wait(400);
        compare(ctrl.undoText, "", "a bar for token 0");
        compare(plasmaSummaries(), "a1,a2,b1");
    }

    function test_a_clear_that_fails_brings_the_rows_back() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 100 });
        updateAgent({ fail: { DeleteAll: "Busy" } });
        ctrl.clearAll();
        tryVerify(function() { return keys() === "h:3,g:A\n,h:2"; }, 3000, keys());
        wait(400);
        compare(ctrl.undoText, "");
        compare(plasmaSummaries(), "a1,a2,b1");
    }

    function test_a_late_token_is_undone() {
        failOnWarning(ourWarnings);
        three({ undoDelay: 100 });
        ctrl.historySource.writeLimit = 400;
        updateAgent({ delay_ms: { DeleteAll: 900 } });
        ctrl.clearAll();
        tryVerify(function() { return calls("Undo").join() === "Undo 1"; }, 3000, "no Undo for the late token");
        tryVerify(function() { return keys() === "h:3,g:A\n,h:2"; }, 3000, keys());
        compare(ctrl.undoText, "");
        compare(plasmaSummaries(), "a1,a2,b1");
    }

    function test_replaced_during_undo_stays() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const one = send("A", "one");
        const two = send("A", "two");
        store([message(1, one, "A"), message(2, two, "A")]);
        open(ctrl);
        const began = Date.now();
        ctrl.clearAll();
        wait(2000);
        send("A", "one, replaced", { replaces: one });
        compare(plasma.count, 2, "closed before the end of Undo");
        tryVerify(function() { return plasma.count < 2; }, 5000, "nothing was closed");
        verify(Date.now() - began >= 4700, "closed after " + (Date.now() - began) + " ms, not 5 s");
        wait(200);
        compare(plasmaSummaries(), "one, replaced");
    }

    function test_closing_goes_in_steps() {
        failOnWarning(ourWarnings);
        startAgent({ generate: { app: "Many\n", count: 3 } });
        ctrl = historyController({ undoDelay: 50 });
        sh("i=0; while [ $i -lt 120 ]; do i=$((i+1)); notify-send -t 0 -a app$i s$i || exit 1; done", 30000);
        tryCompare(plasma, "count", 120, 5000);
        const left = [];
        ctrl.closingLeftChanged.connect(function() { left.push(ctrl.closingLeft); });
        ctrl.clearAll();
        tryCompare(plasma, "count", 0, 5000);
        compare(left.join(), "120,70,20,0");
    }

    function test_count_and_clear_after_a_restart() {
        failOnWarning(ourWarnings);
        startAgent({ generate: { app: "Many\n", count: 5000 } });
        ctrl = historyController();
        compare(plasma.count, 0);
        tryCompare(ctrl, "notifCount", 5000, 3000);
        open(ctrl);
        compare(keys(), "g:Many\n,h:5999");
        ctrl.panelOpen = false;
        compare(ctrl.notifCount, 5000);
        ctrl.clearAll();
        tryCompare(ctrl, "notifCount", 0, 3000);
    }
}
