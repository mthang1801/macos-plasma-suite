import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// The badge's count of the popups that are not read: at once after a quiet moment, else at most once
// per 200 ms, and always the exact number in the end.
HistoryCase {
    id: testCase
    name: "BadgeCount"

    property var counter: null
    property int sent: 0

    // Every limit in ms is one of an idle machine: see Machine.qml.
    Machine { id: machine }

    function init() {
        failOnWarning(ourWarnings);
        ctrl = createController();
        counter = ctrl.popupCounter;
        // Plasma keeps the time for all its models and tests.
        plasma.lastRead = new Date(Date.now() - 1000);
        quiet();
    }

    // A new application each time: Plasma refuses many alike in a short time.
    function post(replaces, app) {
        const name = app || "app " + (++sent);
        return { id: send(name, name + (replaces ? " again" : ""), replaces ? { replaces: replaces } : {}), app: name };
    }

    // Longer than the wait between two counts.
    function quiet() {
        wait(250);
    }

    function badge(number) {
        tryCompare(ctrl, "badgeCount", number, 3000);
    }

    function setRead(id) {
        plasma.setData(plasma.index(plasmaRow(id), 0), true, NotificationManager.Notifications.ReadRole);
    }

    // What the time since `start` allows: one at once, one at the end of every wait begun.
    function allowed(start) {
        return 1 + Math.ceil((Date.now() - start) / 200);
    }

    function test_the_first_change_is_counted_at_once() {
        const runs = counter.runs;
        counter.countChanged();
        wait(0);
        compare(counter.runs, runs + 1);
    }

    function test_the_first_message_shows_at_once() {
        post();
        tryCompare(ctrl, "badgeCount", 1, 100);
    }

    function test_50_changes_in_a_row_make_at_most_two_counts() {
        const runs = counter.runs;
        for (let i = 0; i < 50; ++i) {
            counter.countChanged();
        }
        wait(500);
        const made = counter.runs - runs;
        verify(made >= 1 && made <= 2, made + " counts");
    }

    function test_50_changes_one_after_another() {
        const runs = counter.runs;
        const start = Date.now();
        for (let i = 0; i < 50; ++i) {
            counter.countChanged();
            wait(1);
        }
        const most = allowed(start);
        wait(500);
        verify(counter.runs - runs <= most, (counter.runs - runs) + " counts, " + most + " allowed");
    }

    function test_a_burst_of_messages() {
        const runs = counter.runs;
        const start = Date.now();
        flood(100, 20);
        badge(100);
        const most = allowed(start);
        verify(counter.runs - runs <= most, (counter.runs - runs) + " counts, " + most + " allowed");
    }

    // A wait that runs is not started again, or a steady stream would never be counted.
    function test_a_steady_stream_gets_through() {
        const runs = counter.runs;
        const start = Date.now();
        while (Date.now() - start < 1000) {
            counter.countChanged();
            wait(20);
        }
        const made = counter.runs - runs;
        const most = allowed(start);
        verify(made >= 3 && made <= most, made + " counts, at most " + most);
    }

    function test_the_last_change_is_counted() {
        const id = post().id;
        badge(1);
        quiet();
        counter.countChanged();
        wait(0);
        setRead(id);                     // within the wait of that count
        tryCompare(ctrl, "badgeCount", 0, 400);
    }

    function test_a_read_message_and_closing_and_expiring() {
        const ids = [post().id, post().id, post().id, post().id];
        badge(4);
        // Expired and not read still counts, and only once. The oldest: Plasma relies on that order.
        plasma.expire(plasma.index(plasmaRow(ids[0]), 0));
        wait(500);
        compare(ctrl.badgeCount, 4);
        setRead(ids[1]);
        badge(3);
        plasma.close(plasma.index(plasmaRow(ids[2]), 0));
        badge(2);
        plasma.close(plasma.index(plasmaRow(ids[0]), 0));
        badge(1);
        plasma.close(plasma.index(plasmaRow(ids[3]), 0));
        badge(0);
    }

    // Plasma counts an expired popup at once; the badge must not have it twice until the next count.
    function test_a_popup_that_expires_during_a_wait_counts_once() {
        const oldest = post().id;
        post();
        badge(2);
        quiet();
        counter.countChanged();
        wait(0);
        plasma.expire(plasma.index(plasmaRow(oldest), 0));
        wait(20);
        compare(ctrl.badgeCount, 2);
        wait(300);
        compare(ctrl.badgeCount, 2);
    }

    function test_a_message_updated_after_it_was_read() {
        const first = post();
        badge(1);
        plasma.lastRead = new Date();
        badge(0);
        wait(20);
        post(first.id, first.app);
        badge(1);
    }

    function test_the_time_of_reading_moved_forward_and_back() {
        post();
        post();
        badge(2);
        const read = Date.now();
        plasma.lastRead = new Date(read);
        badge(0);
        plasma.lastRead = new Date(read - 60000);
        badge(2);
        // Both ways within one wait.
        plasma.lastRead = new Date();
        plasma.lastRead = new Date(read - 60000);
        quiet();
        badge(2);
    }

    // What 20 counts take now.
    function twenty() {
        return machine.cost(function() {
            for (let i = 0; i < 20; ++i) {
                counter.recount();
            }
        }, 15);
    }

    // The same reads without the counter, as the measure.
    function byHand(roles) {
        return machine.cost(function() {
            for (let i = 0; i < 20; ++i) {
                for (let row = 0; row < plasma.count; ++row) {
                    const idx = plasma.index(row, 0);
                    for (const role of roles) {
                        plasma.data(idx, role);
                    }
                }
            }
        }, 15);
    }

    // A count reads one date for each popup that is not read, and none for one that is.
    function test_what_a_count_of_300_popups_costs() {
        flood(300, 20);
        badge(300);
        const unread = twenty();
        compare(counter.unread, 300);
        for (let row = 0; row < plasma.count; ++row) {
            plasma.setData(plasma.index(row, 0), true, NotificationManager.Notifications.ReadRole);
        }
        badge(0);
        const read = twenty();
        compare(counter.unread, 0);
        // As much as the same reads by hand, in the same minute on the same machine: with two or three
        // dates for each popup it is twice that and more.
        const roles = NotificationManager.Notifications;
        const oneDate = byHand([roles.ReadRole, roles.UpdatedRole]);
        const noDate = byHand([roles.ReadRole]);
        const took = "20 counts of 300 popups: unread " + unread.toFixed(1) + " ms, by hand " + oneDate.toFixed(1)
            + ", read " + read.toFixed(1) + " ms, by hand " + noDate.toFixed(1);
        verify(unread < 1.35 * oneDate, took);
        verify(read < 1.35 * noDate, took);
    }
}
