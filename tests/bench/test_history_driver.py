#!/usr/bin/env python3
"""What the bench driver takes while scrolling, run offscreen against the real NotificationRows.qml
(no plasmashell). QMLTESTRUNNER names the runner when it is not on the PATH."""

import os
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
DRIVER = os.path.join(HERE, "drivers", "notifications.qml")
ROWS = os.path.join(REPO, "plasmoids", "notifications", "contents", "ui", "NotificationRows.qml")

HARNESS = r"""
import QtQuick
import QtTest
import "ui" as Ui

TestCase {
    id: root
    name: "HistoryDriver"
    width: 300
    height: 400
    visible: true
    when: windowShown

    property var compactInstance: null
    property var source: []

    function resolvePanelScreen() { return null; }
    function toggleDrawer(shortcut) {}

    QtObject {
        id: drawerWindow
        property var contentItem: stage
        property bool visible: true
        property bool animOpen: true
        signal frameSwapped()
        function closeDrawer() {}
    }

    QtObject {
        id: notificationController
        property bool usesHistory: true
        property string openGroup: "g:big"
        property int older: 0
        property int newer: 0
        property int badgeCount: 0
        property int reads: 0
        property int notifCount: 5000
        signal rowsReady()
        signal rowsChanged()
        function readRows() {
            reads += 1;
            return root.source.slice();
        }
    }

    Item {
        id: stage
        anchors.fill: parent

        Ui.NotificationRows {
            id: viewRows
            active: true
            read: function() { return root.source.slice(); }
        }

        ListView {
            id: list
            width: 300
            height: 400
            model: viewRows.rows
            delegate: Item { width: 10; height: 20 }
        }
    }

    Component {
        id: decoy
        ListView {
            width: 10
            height: 10
            model: 999
            delegate: Item { width: 1; height: 1 }
        }
    }

@DRIVER@

    // The header of the open group and `held` of its messages.
    function group(held) {
        const rows = [{ key: "g:big", isGroup: true, groupExpanded: true }];
        for (let i = 1; i <= held; ++i) {
            rows.push({ key: "h:" + i, isInGroup: true, groupExpanded: true });
        }
        return rows;
    }

    // What a page change does: the view reads, then the controller says so.
    function show(rows) {
        source = rows;
        try {
            viewRows.sync();
        } catch (e) {
            // NotificationRows cannot take a key twice; what it was given is checked all the same.
        }
        notificationController.rowsReady();
        notificationController.rowsChanged();
    }

    Component {
        id: card
        Item { property bool isGroupRow: false }
    }

    // A card that waits in the list's pool is hidden: it is not on screen.
    function test_cards_of_the_pool_are_not_counted() {
        const shown = card.createObject(stage);
        const pooled = card.createObject(stage, { visible: false });
        compare(benchDriver.snapshot().cards, 1);
        drawerWindow.visible = false;    // closed, everything that is built counts
        compare(benchDriver.snapshot().cards, 2);
        drawerWindow.visible = true;
        shown.destroy();
        pooled.destroy();
    }

    function expandWith(held) {
        benchDriver.timedOpen = { kind: "expand", t0: Date.now(), targetGroup: "g:big", prevCount: 2,
            sawReady: true, rowsMs: 0, frameMs: -1, done: false };
        show(group(held));
        benchDriver.checkTimedFrame();
        return benchDriver.timedOpen.done;
    }

    function test_a_group_that_opened_with_a_part_of_its_first_page_is_not_done() {
        show(group(1));
        compare(expandWith(2), false, "2 of 100 messages");
        compare(expandWith(99), false, "99 of 100 messages");
        compare(expandWith(100), true);
    }

    function record() {
        benchDriver.startScroll("down");
        return benchDriver.scrollState;
    }

    function init() {
        notificationController.older = 100;
        notificationController.newer = 0;
        viewRows.active = false;         // a planted fault must not stay in the view
        viewRows.active = true;
        show(group(100));
        notificationController.reads = 0;
    }

    function cleanup() {
        benchDriver.finishScroll("test");
    }

    function test_reads_no_rows_while_scrolling() {
        record();
        for (let i = 1; i <= 3; ++i) {
            notificationController.older = 100 - i;
            show(group(100 + i));
        }
        wait(100);                       // some steps of the scrolling
        benchDriver.finishScroll("stopped");
        compare(notificationController.reads, 0, "reads of all rows");
    }

    function test_150_held_is_no_fault() {
        const state = record();
        show(group(150));
        compare(state.maxHeld, 150);
        compare(state.duplicateKey, false);
        compare(state.maxListCount >= 101, true, "list count " + state.maxListCount);
    }

    function test_151_held_is_seen() {
        const state = record();
        show(group(151));
        show(group(100));
        compare(state.maxHeld, 151);
    }

    function test_held_counts_at_the_start() {
        show(group(120));
        compare(record().maxHeld, 120);
    }

    function test_a_key_twice_at_the_end_is_seen() {
        const state = record();
        const rows = group(100);
        rows.push(rows[100]);
        show(rows);
        compare(state.duplicateKey, true);
    }

    // The view moves such a row instead of holding it twice: only what it was given shows it.
    function test_a_key_twice_in_the_middle_is_seen() {
        const state = record();
        const rows = group(100);
        rows.splice(10, 0, rows[50]);
        show(rows);
        show(group(100));
        compare(state.duplicateKey, true);
    }

    // Checked as the view reads it, whatever the view makes of it afterwards.
    function test_what_the_view_reads_is_checked() {
        const state = record();
        source = group(151);
        source.push(source[5]);
        viewRows.read();
        compare(state.maxHeld, 152);
        compare(state.duplicateKey, true);
    }

    function test_pages_are_counted() {
        const state = record();
        notificationController.older = 50;
        show(group(150));
        notificationController.older = 0;
        notificationController.newer = 50;
        show(group(150));
        show(group(150));                // nothing moved
        compare(state.pageChanges, 2);
        compare(state.minOlder, 0);
        compare(state.maxNewer, 50);
    }

    function test_the_list_view_is_found_once() {
        const state = record();
        const other = decoy.createObject(stage);
        list.parent = root;              // back behind the other one, so a new search meets that first
        list.parent = stage;
        wait(100);
        show(group(100));
        benchDriver.finishScroll("stopped");
        other.destroy();
        compare(state.maxListCount, 101);
    }

    function test_the_view_reads_as_before_afterwards() {
        const read = viewRows.read;
        record();
        show(group(101));
        benchDriver.finishScroll("stopped");
        verify(viewRows.read === read, "the view's read was not given back");
        compare(list.count, 102);
    }
}
"""


def find_runner():
    named = os.environ.get("QMLTESTRUNNER")
    for runner in (named, shutil.which("qmltestrunner"), shutil.which("qmltestrunner-qt6"),
                   "/usr/lib64/qt6/bin/qmltestrunner"):
        if runner and os.access(runner, os.X_OK):
            return runner
    return None


class HistoryDriverTest(unittest.TestCase):
    def test_driver_while_scrolling(self):
        runner = find_runner()
        if runner is None:
            self.skipTest("no qmltestrunner; set QMLTESTRUNNER")
        with tempfile.TemporaryDirectory() as tmp:
            os.mkdir(os.path.join(tmp, "ui"))
            shutil.copy(ROWS, os.path.join(tmp, "ui"))
            with open(DRIVER, encoding="utf-8") as f:
                driver = f.read().replace("@BENCH_DIR@", tmp)
            harness = os.path.join(tmp, "tst_HistoryDriver.qml")
            with open(harness, "w", encoding="utf-8") as f:
                f.write(HARNESS.replace("@DRIVER@", driver))
            env = {
                "PATH": os.environ.get("PATH", "/usr/bin"), "LANG": "C.UTF-8", "HOME": tmp,
                "QT_QPA_PLATFORM": "offscreen", "QT_QUICK_BACKEND": "software",
                "QML_DISABLE_DISK_CACHE": "1",
            }
            done = subprocess.run([runner, "-input", harness], env=env, capture_output=True,
                                  text=True, timeout=120)
            output = "\n".join(line for line in (done.stdout + done.stderr).splitlines()
                               if "BENCH-SCROLL" not in line)
            self.assertEqual(done.returncode, 0, output)


if __name__ == "__main__":
    unittest.main()
