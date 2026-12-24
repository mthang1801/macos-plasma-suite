import QtQuick
import QtTest

// The filling-in with as much as Plasma holds: no step of it blocks the UI thread for longer than
// 8 ms. A 1 ms timer measures the gaps, as in tests/bench.
//
// Such a gap is also there when another program holds the machine up. A step that blocks does so at
// every filling-in, a busy machine does not hold up every one: so it is filled in until one round
// stays within 8 ms, at most ten times, and it fails when none did.
//
// The two cases are in a file each, tst_HistoryFillBlock and tst_HistoryFillBlockOpen: ten rounds of
// both would not end within the time of one file.
HistoryCase {
    id: testCase

    property double last: 0
    property var gaps: []

    Timer {
        id: probe
        interval: 1
        repeat: true
        // From the first turn with the filling-in under way: what switching the list costs is not
        // part of it.
        onTriggered: {
            if (testCase.ctrl === null || testCase.ctrl.filling !== true) {
                return;
            }
            const now = Date.now();
            if (testCase.last > 0) {
                testCase.gaps.push(now - testCase.last);
            }
            testCase.last = now;
        }
    }

    // `panelOpen`: with the panel open and scrolled, else closed.
    function noStepBlocks(panelOpen) {
        const tag = panelOpen ? "panel open and scrolled" : "panel closed";
        failOnWarning(ourWarnings);
        flood(1000, 4096);
        startAgent(panelOpen ? { days: 0, generate: { app: "Stored\n", count: 60 } } : { days: 0 });
        ctrl = createController();
        tryVerify(function() { return ctrl.historySource !== null && ctrl.historySource.ready; }, 5000);
        let view = null;
        if (panelOpen) {
            // Stored messages to read, and a view that does so, away from the top.
            updateAgent({ days: 7, data: control.data + 1 });
            tryVerify(function() { return ctrl.usesHistory; }, 3000);
            tryVerify(function() { return ctrl.filling === false; }, 30000);
            open(ctrl);
            ctrl.viewAtTop = false;
            view = function() { ctrl.readRows(); };
            ctrl.rowsChanged.connect(view);
            ctrl.historySource.setRetentionDays(0, function() {});
            tryVerify(function() { return ctrl.historySource.retentionDays === 0; }, 3000);
        }
        const longest = [];
        for (let round = 0; round < 10 && !(Math.min(...longest) <= 8); ++round) {
            if (round > 0) {
                // No days: the agent drops what it has, and all is missing again.
                ctrl.historySource.setRetentionDays(0, function() {});
                tryCompare(ctrl.historySource, "retentionDays", 0, 3000);
                tryCompare(ctrl.historySource, "messages", 0, 3000);
            }
            longest.push(fillIn(tag));
        }
        if (view) {
            ctrl.rowsChanged.disconnect(view);
        }
        verify(Math.min(...longest) <= 8, "every filling-in blocked the UI thread: " + longest.join() + " ms");
    }

    // Fills in all 1,000 and returns the longest gap.
    function fillIn(tag) {
        wait(1500);
        last = 0;
        gaps = [];
        probe.start();
        ctrl.historySource.setRetentionDays(7, function() {});
        // Not tryVerify: it sleeps 10 ms between turns of the event loop, and those would be measured.
        const began = Date.now();
        while (ctrl.historySource.retentionDays !== 7 || ctrl.filling !== false) {
            verify(Date.now() - began < 60000, "the filling-in does not end");
            wait(1);
        }
        probe.stop();
        tryCompare(ctrl.historySource, "messages", 1000, 3000);
        const worst = gaps.slice().sort(function(a, b) { return b - a; });
        console.warn("BLOCK", tag, "turns", gaps.length, "longest", worst.slice(0, 5).join(), "ms");
        verify(gaps.length > 20, "not measured");
        return worst[0];
    }
}
