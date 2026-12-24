import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// What Plasma holds and the history missed is handed to the agent when the history becomes usable.
HistoryCase {
    id: testCase
    name: "HistoryFill"

    function createdOf(number) {
        return plasmaData(plasmaRow(number), NotificationManager.Notifications.CreatedRole).getTime();
    }

    // The message as the agent holds it, had it heard it.
    function heard(id, number, app) {
        const time = createdOf(number);
        return message(id, number, app, { timeMs: time, createdMs: time });
    }

    function lengths() {
        return calls("Add").map(function(line) { return JSON.parse(line.slice(4))[1]; });
    }

    // Every message of the history, by Plasma's number.
    function stored() {
        let answer = null;
        ctrl.historySource.listGroups(500, function(found) { answer = found; });
        tryVerify(function() { return answer !== null; }, 3000, "no groups");
        const all = [];
        let waiting = answer.groups.length;
        for (const group of answer.groups) {
            ctrl.historySource.listMessages(group.app, 0, 0, false, false, 150, function(found) {
                all.push(...found.messages);
                --waiting;
            });
        }
        tryVerify(function() { return waiting === 0; }, 3000, "no messages");
        return all.sort(function(a, b) { return a.plasmaId - b.plasmaId; });
    }

    function numbered(count) {
        flood(count, 4);
        const numbers = [];
        for (let row = 0; row < plasma.count; ++row) {
            numbers.push(plasmaData(row, NotificationManager.Notifications.IdRole));
        }
        return numbers.sort(function(a, b) { return b - a; });
    }

    // The history's state changes without the agent going.
    function usableAgain() {
        updateAgent({ ready: false });
        tryVerify(function() { return !ctrl.historySource.ready; }, 3000);
        updateAgent({ ready: true });
        tryVerify(function() { return ctrl.historySource.ready; }, 3000);
    }

    function test_what_is_cleared_and_can_be_undone_is_not_handed_over() {
        failOnWarning(ourWarnings);
        send("A", "a");
        send("B", "b");
        startAgent();
        ctrl = historyController({ undoDelay: 2000 });
        filled();
        compare(groups(), "A|=1,B|=1");
        open(ctrl);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        killAgent();
        const later = send("C", "later");
        // The new agent has dropped what was hidden.
        startAgent();
        tryVerify(function() { return added().length > 0; }, 5000, "nothing is handed over");
        filled();
        compare(added().join(), String(later));
        compare(plasmaSummaries(), "a,b,later", "Undo was still possible");
        tryVerify(function() { return plasmaSummaries() === "later"; }, 4000, plasmaSummaries());
        wait(200);
        compare(added().join(), String(later));
        compare(groups(), "C|=1");
    }

    function test_what_is_being_deleted_is_not_handed_over() {
        failOnWarning(ourWarnings);
        const a = send("A", "a");
        const b = send("B", "b");
        startAgent();
        ctrl = historyController();
        filled();
        open(ctrl);
        const row = rows().find(function(each) { return each.summary === "a"; });
        updateAgent({ delay_ms: { Delete: 1500 } });
        ctrl.closeRow(row.key);
        // The store is emptied and opened again: everything Plasma holds is missing.
        ctrl.historySource.setRetentionDays(0, function() {});
        tryVerify(function() { return ctrl.historySource.retentionDays === 0; }, 3000);
        const before = added().length;
        ctrl.historySource.setRetentionDays(7, function() {});
        tryVerify(function() { return added().length > before; }, 3000);
        filled();
        compare(added().pop().join(), String(b));
        tryVerify(function() { return plasmaSummaries() === "b"; }, 4000, plasmaSummaries());
    }

    function test_exactly_what_the_agent_missed_is_handed_over() {
        failOnWarning(ourWarnings);
        const numbers = [1, 2, 3, 4, 5].map(function(n) { return send("App" + n, "m" + n); });
        tryCompare(plasma, "count", 5, 3000);
        startAgent({ messages: [heard(1, numbers[0], "App1"), heard(2, numbers[2], "App3")] });
        ctrl = historyController();
        filled();
        compare(JSON.stringify(asked()), JSON.stringify([numbers.slice().reverse()]));
        compare(JSON.stringify(added()), JSON.stringify([[numbers[4], numbers[3], numbers[1]]]));
        compare(groups(), "App1|=1,App2|=1,App3|=1,App4|=1,App5|=1");
    }

    function test_nothing_missing_nothing_added() {
        failOnWarning(ourWarnings);
        const numbers = [send("A", "a"), send("B", "b")];
        tryCompare(plasma, "count", 2, 3000);
        startAgent({ messages: [heard(1, numbers[0], "A"), heard(2, numbers[1], "B")] });
        ctrl = historyController();
        filled();
        compare(asked().length, 1);
        compare(added().length, 0);
    }

    function test_steps_of_50_newest_first_one_at_a_time() {
        failOnWarning(ourWarnings);
        const numbers = numbered(120);
        startAgent({ delay_ms: { Missing: 50, Add: 100 } });
        ctrl = historyController();
        filled();
        const exchange = calls("Missing").length + calls("Add").length;
        compare(exchange, 6);
        const log = sh("cat " + quoted(controlDir + "/agent.log")).split("\n")
            .filter(function(line) { return /^(Missing|Add|Answered) /.test(line); })
            .map(function(line) {
                return line.startsWith("Answered") ? line : line.startsWith("Add ")
                    ? "Add " + JSON.parse(line.slice(4))[0].length : "Missing " + JSON.parse(line.slice(8)).length;
            });
        const step = function(n) { return ["Missing " + n, "Answered Missing", "Add " + n, "Answered Add"]; };
        compare(log.join(), [].concat(step(50), step(50), step(20)).join());
        compare([].concat(...added()).join(), numbers.join());
        tryCompare(ctrl.historySource, "messages", 120, 3000);
    }

    function test_the_agent_goes_between_two_steps() {
        failOnWarning(ourWarnings);
        const numbers = numbered(120);
        startAgent({ delay_ms: { Missing: 300 } });
        ctrl = historyController();
        tryVerify(function() { return calls("Missing").length === 2; }, 5000, "no second step");
        const first = added();
        compare(first.join(), numbers.slice(0, 50).join());
        killAgent();
        filled();
        // What it had stored.
        const kept = first[0].map(function(number, i) {
            const app = String(plasmaData(plasmaRow(number), NotificationManager.Notifications.ApplicationNameRole));
            return heard(i + 1, number, app);
        });
        startAgent({ messages: kept });
        tryVerify(function() { return added().length === 2; }, 5000, "the rest is not handed over");
        filled();
        compare([].concat(...added()).join(), numbers.slice(50).join());
    }

    // ---- a step that fails ----

    // HistoryFill alone, over numbers 1 to 120, with a backend that answers at once. `answers` takes
    // the answer of each call in turn: null is a failure, false an agent without the method.
    Component {
        id: aloneComponent

        QtObject {
            id: alone

            property var numbers: []
            property var answers: []
            property var log: []
            property var stored: []

            property QtObject model: QtObject {
                property int count: alone.numbers.length
                function index(row) { return { number: alone.numbers[row] }; }
                function data(idx, role) {
                    return role === NotificationManager.Notifications.IdRole ? idx.number : undefined;
                }
            }

            property QtObject controller: QtObject {
                function plasmaCopies(wanted) {
                    return new Map(Array.from(wanted).map(function(number) { return [number, { number: number }]; }));
                }
                function wallClock() { return 1000000; }
                function plasmaTime(idx) { return idx.number; }
                function timeOf(date) { return 0; }
                function isHeldBack(number, time) { return false; }
                function hintOf(idx) { return ""; }
            }

            property QtObject backend: QtObject {
                function missing(held, cb) {
                    const numbers = held.map(function(each) { return each[0]; });
                    alone.log.push("missing " + numbers[0]);
                    const answer = alone.answers.shift();
                    cb(answer === undefined ? numbers : answer);
                }
                function add(messages, cb) {
                    alone.log.push("add " + messages[0].plasmaId);
                    const answer = alone.answers.shift();
                    if (answer === undefined) {
                        alone.stored.push(...messages.map(function(each) { return each.plasmaId; }));
                    }
                    cb(answer === undefined ? messages.length : answer);
                }
            }
        }
    }

    function alone(answers) {
        const world = createTemporaryObject(aloneComponent, testCase, { answers: answers });
        world.numbers = Array.from({ length: 120 }, function(each, i) { return i + 1; });
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "HistoryFill.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        const fill = createTemporaryObject(comp, testCase, { controller: world.controller, model: world.model,
            backend: world.backend });
        fill.start();
        fill.pause.stop();
        return { world: world, fill: fill };
    }

    // The next step, without its wait.
    function next(made) {
        made.fill.pause.stop();
        made.fill.step();
    }

    function test_the_same_step_is_tried_again_and_each_message_arrives_once() {
        // The first ask passes, the first add fails twice, then the second ask fails once.
        const made = alone([undefined, null, null, undefined, null]);
        for (let i = 0; i < 40 && made.fill.running; ++i) {
            next(made);
            compare(made.fill.pause.running, made.fill.running, "no next step");
        }
        verify(!made.fill.running, "it does not end");
        compare(made.world.log.join(), "missing 120,add 120,add 120,add 120,missing 70,missing 70,add 70,"
            + "missing 20,add 20");
        compare(made.world.stored.slice().sort(function(a, b) { return a - b; }).join(), made.world.numbers.join());
    }

    function test_the_wait_doubles_to_a_minute_and_starts_over_after_an_answer() {
        const made = alone([null, null, null, null, null, null, null, null, undefined, null]);
        next(made);                                                       // the numbers are noted
        const waits = [];
        for (let i = 0; i < 8; ++i) {
            next(made);
            waits.push(made.fill.pause.interval);
        }
        compare(waits.join(), "1000,2000,4000,8000,16000,32000,60000,60000");
        next(made);                                                       // the ask passes
        verify(made.fill.pause.interval < 100, "the next step waits " + made.fill.pause.interval);
        next(made);                                                       // the add fails
        compare(made.fill.pause.interval, 1000);
    }

    function test_an_agent_without_the_method_is_not_asked_again_data() {
        return [{ tag: "Missing", answers: [false] }, { tag: "Add", answers: [undefined, false] }];
    }

    function test_an_agent_without_the_method_is_not_asked_again(data) {
        const made = alone(data.answers.slice());
        for (let i = 0; i < 10 && made.fill.running; ++i) {
            next(made);
        }
        verify(!made.fill.running);
        verify(!made.fill.pause.running);
        compare(made.world.log.length, data.answers.length);
    }

    function test_an_agent_that_was_busy_gets_everything_data() {
        return [{ tag: "Missing", sent: 0 }, { tag: "Add", sent: 1 }];
    }

    // Without the history becoming unusable meanwhile.
    function test_an_agent_that_was_busy_gets_everything(data) {
        failOnWarning(ourWarnings);
        const numbers = numbered(60);
        const fail = {};
        fail[data.tag] = "Busy";
        startAgent({ fail: fail });
        ctrl = historyController();
        tryVerify(function() { return calls(data.tag).length === 1; }, 5000);
        updateAgent({ fail: {} });
        tryVerify(function() { return added().length === data.sent + 2; }, 5000, "not tried again");
        filled();
        tryCompare(ctrl.historySource, "messages", 60, 3000);
        compare([].concat(...added().slice(data.sent)).join(), numbers.join());
    }

    function test_it_stops_trying_when_the_history_is_no_longer_usable() {
        failOnWarning(ourWarnings);
        send("A", "a");
        startAgent({ fail: { Missing: "Busy" } });
        ctrl = historyController();
        tryVerify(function() { return calls("Missing").length === 1; }, 5000);
        updateAgent({ ready: false });
        tryVerify(function() { return !ctrl.historySource.ready; }, 3000);
        filled();
        const before = calls("Missing").length;
        wait(2500);
        compare(calls("Missing").length, before);
    }

    function test_an_older_agent() {
        failOnWarning(ourWarnings);
        send("A", "a");
        startAgent({ old: true });
        ctrl = historyController();
        filled();
        wait(1500);
        compare(asked().length, 1);
        compare(added().length, 0);
        compare(ctrl.usesHistory, true);
        usableAgain();
        tryVerify(function() { return asked().length === 2; }, 3000);
        filled();
    }

    function test_days_from_none_to_seven() {
        failOnWarning(ourWarnings);
        send("A", "a");
        send("B", "b");
        startAgent({ days: 0 });
        ctrl = createController();
        tryVerify(function() { return ctrl.historySource !== null && ctrl.historySource.ready; }, 5000);
        wait(200);
        compare(asked().length, 0);
        ctrl.historySource.setRetentionDays(7, function() {});
        tryVerify(function() { return ctrl.usesHistory; }, 3000);
        filled();
        compare(groups(), "A|=1,B|=1");
    }

    function test_a_message_is_handed_over_as_it_was_heard() {
        failOnWarning(ourWarnings);
        const suffixed = sendSuffixed("suffix");
        const script = Number(sh("notify-send -p -t 0 -u critical -i some-icon -a Script"
            + " -h string:desktop-entry:com.example.nothing unknown 'a <b>bold</b> word'"));
        const origin = Number(sh("notify-send -p -t 0 -a App -h string:x-kde-origin-name:web.example origin"));
        sh("notify-send -e -t 0 -a Gone transient body");
        tryCompare(plasma, "count", 4, 3000);
        startAgent();
        ctrl = historyController();
        filled();
        const found = stored();
        compare(found.map(function(each) { return each.plasmaId; }).join(), [suffixed, script, origin].join());
        compare(found.map(function(each) { return each.app.replace("\n", "|"); }).join(),
            "org.kde.dolphin|,Script|,App|web.example");
        compare(found[0].desktopEntry, "org.kde.dolphin");
        compare(found[1].body, "a <b>bold</b> word");
        compare(found[1].summary, "unknown");
        compare(found[1].icon, "some-icon");
        compare(found[1].critical, true);
        compare(found[0].critical, false);
        compare(found[2].body, "");
        compare(found[1].timeMs, createdOf(script));
        compare(found[1].createdMs, createdOf(script));
    }

    // When Plasma's cleaning leaves nothing of a body, only its empty wrapper is left.
    function test_a_body_that_is_only_dropped_markup_is_empty() {
        failOnWarning(ourWarnings);
        const number = Number(sh("notify-send -p -t 0 -a Markup dropped '<p></p>'"));
        tryCompare(plasma, "count", 1, 3000);
        const given = String(plasmaData(plasmaRow(number), NotificationManager.Notifications.BodyRole));
        verify(/<html\s*\/>/.test(given), "Plasma gives another form, this test shows nothing: " + given);
        startAgent();
        ctrl = historyController();
        filled();
        compare(stored()[0].body, "");
    }

    // Every field is there and of its type, also when the message says nothing.
    function test_an_empty_message() {
        failOnWarning(ourWarnings);
        sh("gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications"
            + " --method org.freedesktop.Notifications.Notify \"''\" 0 \"''\" \"''\" \"''\" '@as []' '@a{sv} {}' 0");
        tryCompare(plasma, "count", 1, 3000);
        startAgent();
        ctrl = historyController();
        filled();
        compare(added().length, 1);
        tryCompare(ctrl.historySource, "messages", 1, 3000);
    }

    function test_a_message_closed_between_two_steps_is_left_out() {
        failOnWarning(ourWarnings);
        const numbers = numbered(120);
        startAgent({ delay_ms: { Missing: 300 } });
        ctrl = historyController();
        tryVerify(function() { return asked().length === 1; }, 5000);
        // One whose step is being asked about, and one of a later step.
        plasma.close(plasma.index(plasmaRow(numbers[0]), 0));
        plasma.close(plasma.index(plasmaRow(numbers[119]), 0));
        filled();
        const sent = [].concat(...added());
        compare(sent.length, 118);
        compare(sent.indexOf(numbers[0]), -1);
        compare([].concat(...asked()).indexOf(numbers[119]), -1);
        tryCompare(ctrl.historySource, "messages", 118, 3000);
    }

    // Plasma's model drops a closed message a moment later: the Center hears of the close before that.
    function test_a_close_is_known_at_once() {
        failOnWarning(ourWarnings);
        const number = send("A", "a");
        tryCompare(plasma, "count", 1, 3000);
        const time = createdOf(number);
        startAgent();
        ctrl = historyController();
        filled();
        compare(ctrl.isHeldBack(number, time), false);
        plasma.close(plasma.index(plasmaRow(number), 0));
        tryCompare(plasma, "count", 0, 3000);
        compare(ctrl.isHeldBack(number, time), true);
        // A newer message under that number is one of its own.
        compare(ctrl.isHeldBack(number, Date.now() + 1000), false);
    }

    function test_cleared_while_a_step_runs() {
        failOnWarning(ourWarnings);
        numbered(120);
        // "Clear All" is offered when the history holds something.
        startAgent({ messages: [message(1, 0, "Old")], delay_ms: { Missing: 300 } });
        ctrl = historyController({ undoDelay: 2000 });
        tryVerify(function() { return asked().length === 1; }, 5000);
        compare(ctrl.notifCount, 1);
        ctrl.clearAll();
        filled();
        compare(added().length, 0);
        tryVerify(function() { return plasma.count === 0; }, 8000);
        compare(ctrl.historySource.messages, 0);
    }

    // What the stream left out for a "Clear" is missing from the history: Undo hands it over.
    function test_undo_hands_over_what_was_left_out() {
        failOnWarning(ourWarnings);
        send("A", "a");
        send("B", "b");
        tryCompare(plasma, "count", 2, 3000);
        startAgent({ messages: [message(1, 0, "Old")], delay_ms: { Missing: 500 } });
        ctrl = historyController({ undoDelay: 10000 });
        tryVerify(function() { return asked().length === 1; }, 5000);
        compare(ctrl.notifCount, 1);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        filled();
        compare(added().length, 0, "what is cleared was handed over");
        ctrl.undo();
        tryVerify(function() { return added().length > 0; }, 3000, "what was left out is not handed over");
        filled();
        compare(groups(), "A|=1,B|=1,Old|=1");
        compare(plasma.count, 2);
    }

    function test_undo_starts_no_stream_when_nothing_was_left_out() {
        failOnWarning(ourWarnings);
        send("A", "a");
        tryCompare(plasma, "count", 1, 3000);
        startAgent();
        ctrl = historyController({ undoDelay: 10000 });
        filled();
        compare(asked().length, 1);
        open(ctrl);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        ctrl.undo();
        tryVerify(function() { return ctrl.historySource.messages === 1; }, 3000);
        wait(300);
        compare(ctrl.filling, false);
        compare(asked().length, 1, "the stream was started again");
    }

    function test_the_panel_opens_meanwhile_and_what_is_added_comes_in() {
        failOnWarning(ourWarnings);
        const a = send("A", "a");
        const b = send("B", "b");
        tryCompare(plasma, "count", 2, 3000);
        startAgent({ messages: [heard(1, a, "A")], delay_ms: { Add: 800 } });
        ctrl = historyController();
        open(ctrl);
        compare(ctrl.filling, true);
        compare(summaries(), "stored 1");
        tryVerify(function() { return rows()[0].summary === "b"; }, 3000, summaries());
        compare(rows()[0].notificationId, b);
    }

    function test_long_bodies_are_cut_and_go_in_smaller_calls() {
        failOnWarning(ourWarnings);
        flood(9, 100000);
        startAgent();
        ctrl = historyController();
        filled();
        verify(added().length > 1, "all in one call");
        compare([].concat(...added()).length, 9);
        verify(Math.max(...lengths()) <= 300000, lengths().join());
        const bodies = stored().map(function(each) { return each.body.length; });
        compare(bodies.length, 9);
        verify(Math.min(...bodies) > 65536 && Math.max(...bodies) <= 65540, bodies.join());
    }
}
