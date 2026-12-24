import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// A Center that goes, with its screen or its widget, leaves no copy in Plasma of what was cleared:
// the next filling-in would bring it back.
HistoryCase {
    id: testCase
    name: "HistoryGoes"

    // The last test leaves its Center and its notifications to the end of the process.
    property bool ending: false

    function cleanup() {
        killAgent();
        if (!ending) {
            sh("rm -f " + quoted(controlDir + "/hidden.json"));
            ctrl = null;
            closeAll();
        }
    }

    function three(fields, props) {
        send("A", "a");
        send("B", "b");
        send("C", "c");
        startAgent(fields);
        ctrl = historyController(props);
        tryVerify(function() { return ctrl.filling === false; }, 5000);
        open(ctrl);
        compare(summaries(), "a,b,c");
    }

    function go() {
        ctrl.destroy();
        ctrl = null;
    }

    function test_with_a_clear_that_can_be_undone() {
        failOnWarning(ourWarnings);
        three();
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        compare(plasma.count, 3);
        go();
        tryCompare(plasma, "count", 0, 2000);
    }

    function test_with_a_clear_that_has_no_answer_yet() {
        failOnWarning(ourWarnings);
        three({ delay_ms: { DeleteAll: 2000 } });
        ctrl.clearAll();
        go();
        tryCompare(plasma, "count", 0, 1500);
    }

    function test_with_copies_still_being_closed() {
        failOnWarning(ourWarnings);
        flood(120, 4);
        startAgent();
        ctrl = historyController({ undoDelay: 50 });
        tryVerify(function() { return ctrl.filling === false; }, 10000);
        const left = [];
        ctrl.closingLeftChanged.connect(function() {
            left.push(ctrl.closingLeft);
            if (ctrl !== null && left.length === 2) {
                go();                              // after the first 50
            }
        });
        ctrl.clearAll();
        tryCompare(plasma, "count", 0, 3000);
        compare(left.slice(0, 2).join(), "120,70");
    }

    function test_with_a_delete_on_its_way() {
        failOnWarning(ourWarnings);
        three({ delay_ms: { Delete: 2000 } });
        ctrl.closeRow(rows().find(function(each) { return each.summary === "b"; }).key);
        go();
        tryVerify(function() { return plasmaSummaries() === "a,c"; }, 1500, plasmaSummaries());
    }

    // A message is replaced while a "Clear" or a deletion of it is still open: the same number, two
    // times. What was cleared or deleted later must be closed all the same.
    function twice(fields, props) {
        startAgent(fields);
        ctrl = historyController(props);
        const one = send("A", "one");
        const two = send("A", "two");
        store([message(1, one, "A"), message(2, two, "A")]);
        open(ctrl);
        return two;
    }

    function replace(number) {
        send("A", "two, replaced", { replaces: number });
        tryVerify(function() { return plasmaSummaries() === "one,two, replaced"; }, 3000, plasmaSummaries());
    }

    function test_with_a_delete_on_its_way_and_a_later_clear() {
        failOnWarning(ourWarnings);
        const two = twice({ delay_ms: { Delete: 2000 } });
        ctrl.closeRow("h:2");
        replace(two);
        ctrl.clearAll();
        go();
        tryVerify(function() { return plasma.count === 0; }, 1500, "left in Plasma: " + plasmaSummaries());
    }

    function test_with_a_clear_and_a_later_delete_being_closed() {
        failOnWarning(ourWarnings);
        const two = twice({}, { undoDelay: 60000 });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        replace(two);
        store([message(3, two, "A")]);
        tryVerify(function() { return keys().indexOf("h:3") >= 0; }, 3000, keys());
        let gone = false;
        ctrl.closingLeftChanged.connect(function() {
            if (!gone) {
                gone = true;
                go();                              // before the first step
            }
        });
        ctrl.closeRow("h:3");
        tryVerify(function() { return plasma.count === 0; }, 1500, "left in Plasma: " + plasmaSummaries());
    }

    function test_with_a_replacement_that_was_not_cleared() {
        failOnWarning(ourWarnings);
        const two = twice({}, { undoDelay: 60000 });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        replace(two);
        go();
        wait(300);
        compare(plasmaSummaries(), "two, replaced");
    }

    // The same while the Center stays: of two times of a number the later one waits to be closed.
    function test_an_older_clear_that_settles_keeps_the_later_mark() {
        failOnWarning(ourWarnings);
        const two = twice({}, { undoDelay: 60000 });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        replace(two);
        store([message(3, two, "A")]);
        tryVerify(function() { return keys().indexOf("h:3") >= 0; }, 3000, keys());
        let settled = false;
        ctrl.closingLeftChanged.connect(function() {
            if (!settled) {
                settled = true;
                ctrl.settleClear();                // as at the end of Undo, before the first step
            }
        });
        ctrl.closeRow("h:3");
        tryVerify(function() { return plasma.count === 0; }, 1500, "left in Plasma: " + plasmaSummaries());
        compare(settled, true);
    }

    function test_a_later_mark_replaces_an_older_one_that_waits() {
        failOnWarning(ourWarnings);
        const two = twice({}, { undoDelay: 60000 });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        replace(two);
        ctrl.settleClear();                        // the older times wait now
        const row = plasmaRow(two);
        const later = ctrl.timeOf(plasmaData(row, NotificationManager.Notifications.UpdatedRole));
        verify(later > 0);
        ctrl.closeInPlasma(new Map([[two, later]]));
        tryVerify(function() { return plasma.count === 0; }, 1500, "left in Plasma: " + plasmaSummaries());
    }

    function test_with_an_undo_on_its_way() {
        failOnWarning(ourWarnings);
        three({ delay_ms: { Undo: 500 } });
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        ctrl.undo();
        go();
        wait(700);
        compare(plasmaSummaries(), "a,b,c", "what is being brought back was closed");
    }

    function test_with_nothing_cleared() {
        failOnWarning(ourWarnings);
        three();
        go();
        wait(300);
        compare(plasmaSummaries(), "a,b,c");
    }

    // Last by its name: the Center is still there, with a "Clear" that can be undone, when the
    // process ends, as when plasmashell does. The runner must end well, without a warning.
    function test_z_the_process_ends_with_a_clear_pending() {
        failOnWarning(ourWarnings);
        ending = true;
        send("A", "a");
        send("B", "b");
        startAgent();
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationsController.qml"));
        ctrl = comp.createObject(testCase.Window.window.contentItem, { showWeatherWidget: false,
            showDevicesWidget: false, showWorldClocksWidget: false, undoDelay: 60000 });
        tryVerify(function() { return ctrl.usesHistory && ctrl.filling === false; }, 5000);
        open(ctrl);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
    }
}
