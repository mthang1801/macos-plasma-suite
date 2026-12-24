import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus

// HistorySource.qml: every call gets one answer, whatever comes first of the reply and the deadline.
// The timer of a call is fired by hand, as it can be in the turn in which the reply comes: destroy()
// only takes it away later.
HistoryCase {
    id: testCase
    name: "HistorySource"

    property var source: null

    function start(fields) {
        startAgent(fields);
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "HistorySource.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        source = createTemporaryObject(comp, testCase);
        tryVerify(function() { return source.ready; }, 3000);
    }

    // The record of the one call that waits.
    function pending() {
        compare(source.waiting.size, 1);
        return source.waiting.values().next().value;
    }

    function test_the_deadline_right_after_the_reply() {
        failOnWarning(ourWarnings);
        start();
        const seen = [];
        let timer = null;
        source.countNewer(0, 0, function(number) {
            seen.push(number);
            if (seen.length === 1) {
                timer.triggered();
            }
        });
        timer = pending().timer;
        tryVerify(function() { return seen.length > 0; }, 3000);
        wait(100);
        compare(JSON.stringify(seen), "[0]");
    }

    function test_the_reply_after_the_deadline() {
        failOnWarning(ourWarnings);
        start({ delay_ms: { Delete: 300 } });
        const seen = [];
        const late = [];
        source.write("Delete", "(t)", [new DBus.uint64(1)], function(reply) {
            seen.push(reply !== null);
        }, function(reply) {
            late.push(reply !== null);
        });
        const timer = pending().timer;
        timer.triggered();
        timer.triggered();
        compare(JSON.stringify(seen), "[false]");
        tryVerify(function() { return late.length > 0; }, 3000, "no late reply");
        wait(100);
        compare(JSON.stringify([seen, late]), "[[false],[true]]");
        compare(source.waiting.size, 0);
    }

    function test_nothing_for_a_source_that_is_gone() {
        failOnWarning(ourWarnings);
        start({ delay_ms: { CountNewer: 200 } });
        const seen = [];
        source.countNewer(0, 0, function(number) { seen.push(number); });
        const record = pending();
        // What Component.onDestruction leaves behind.
        record.gone = true;
        record.timer.triggered();
        wait(400);
        compare(seen.length, 0);
    }
}
