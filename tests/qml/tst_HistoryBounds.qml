import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// What the Center remembers stays small, also over weeks and when the clock is set back, and a
// message from ahead of the clock is left out. The clock and the look for installed applications
// are the test's here.
HistoryCase {
    id: testCase
    name: "HistoryBounds"

    property double now: 5000000000
    property int lookups: 0
    property var installed: new Set()

    function make() {
        now = 5000000000;
        lookups = 0;
        installed = new Set();
        ctrl = createController({
            wallClock: function() { return testCase.now; },
            hasApplication: function(entry) {
                ++testCase.lookups;
                return testCase.installed.has(entry);
            }
        });
    }

    function test_at_most_256_names_of_entries_are_kept() {
        failOnWarning(ourWarnings);
        make();
        for (let i = 0; i < 300; ++i) {
            compare(ctrl.installedEntry("name" + i), "");
        }
        compare(ctrl.entryCache.size, 256);
        verify(!ctrl.entryCache.has("name0") && ctrl.entryCache.has("name299"));
        lookups = 0;
        compare(ctrl.installedEntry("x".repeat(256)), "");
        compare(lookups, 0, "no file can have such a name");
        verify(!ctrl.entryCache.has("x".repeat(256)));
        compare(ctrl.installedEntry("x".repeat(255)), "");
        verify(lookups > 0 && ctrl.entryCache.size === 256);
    }

    // An application can be installed later.
    function test_a_miss_is_looked_up_again_after_a_while() {
        failOnWarning(ourWarnings);
        make();
        compare(ctrl.installedEntry("Later"), "");
        const once = lookups;
        installed.add("later");
        for (let i = 0; i < 10; ++i) {
            now += 1000;
            compare(ctrl.installedEntry("Later"), "");
        }
        compare(lookups, once, "looked up again at once");
        now += 60000;
        compare(ctrl.installedEntry("Later"), "later");
        const found = lookups;
        now += 3600000;
        compare(ctrl.installedEntry("Later"), "later");
        compare(lookups, found, "what was found is looked up again");
        compare(ctrl.installedEntry("other"), "");
        installed.add("other");
        now -= 7200000;
        compare(ctrl.installedEntry("other"), "other", "a clock set back holds the miss");
    }

    function test_closed_numbers_when_the_clock_is_set_back() {
        failOnWarning(ourWarnings);
        make();
        ctrl.noteClosed(1);
        compare(ctrl.isHeldBack(1, 1000), true);
        now -= 3600000;
        compare(ctrl.isHeldBack(1, 1000), false);
        ctrl.noteClosed(2);
        compare(ctrl.closedNumbers.has(1), false);
        compare(ctrl.closedNumbers.size, 1);
    }

    function test_at_most_1000_closed_numbers() {
        failOnWarning(ourWarnings);
        make();
        for (let i = 1; i <= 1500; ++i) {
            ctrl.noteClosed(i);
        }
        compare(ctrl.closedNumbers.size, 1000);
        verify(ctrl.closedNumbers.has(1500) && ctrl.closedNumbers.has(501) && !ctrl.closedNumbers.has(500));
    }

    // Also a creation time: a message replaced after the clock was set back has only that ahead.
    // Plasma cannot be made to hold one, so HistoryFill.qml gets rows of the test.
    function test_a_creation_time_ahead_of_the_clock_is_left_out() {
        failOnWarning(ourWarnings);
        const clock = 1800000000000;
        const rows = [{ number: 1, created: clock - 9000, time: clock - 9000 },
            { number: 2, created: clock + 120000, time: clock - 1000 }];
        const asked = [];
        const added = [];
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "HistoryFill.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        const fill = createTemporaryObject(comp, testCase, {
            model: {
                count: 2,
                index: function(row) { return rows[row]; },
                data: function(row, role) {
                    return role === NotificationManager.Notifications.IdRole ? row.number
                        : role === NotificationManager.Notifications.CreatedRole ? new Date(row.created) : undefined;
                }
            },
            controller: {
                plasmaCopies: function() { return new Map(rows.map(function(row) { return [row.number, row]; })); },
                plasmaTime: function(row) { return row.time; },
                timeOf: function(date) { return date ? date.getTime() : 0; },
                isHeldBack: function() { return false; },
                hintOf: function() { return ""; },
                wallClock: function() { return clock; }
            },
            backend: {
                missing: function(held, cb) {
                    asked.push(held.map(function(each) { return each[0]; }));
                    cb(asked[asked.length - 1]);
                },
                add: function(messages, cb) {
                    added.push(messages.map(function(each) { return each.plasmaId; }));
                    cb(messages.length);
                }
            }
        });
        fill.start();
        tryVerify(function() { return !fill.running; }, 3000);
        compare(JSON.stringify([asked, added]), "[[[1]],[[1]]]");
    }
}
