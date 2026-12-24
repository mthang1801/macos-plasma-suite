import QtQuick
import QtTest

// The filling-in beside what else goes on: a second screen, a "Clear" that fails, a clock that was
// ahead.
HistoryCase {
    id: testCase
    name: "HistoryFillScreens"

    // Both ask, and both hand over, before either has an answer.
    function test_two_screens_make_no_duplicate() {
        failOnWarning(ourWarnings);
        send("A", "a");
        send("B", "b");
        ctrl = createController();
        const other = createController();
        startAgent({ delay_ms: { Missing: 200, Add: 200 } });
        tryVerify(function() { return ctrl.usesHistory && other.usesHistory; }, 5000);
        filled();
        tryVerify(function() { return other.filling === false; }, 5000);
        const log = sh("cat " + quoted(controlDir + "/agent.log")).split("\n")
            .filter(function(line) { return /^(Missing|Add|Answered) /.test(line); })
            .map(function(line) { return line.startsWith("Answered") ? line : line.split(" ")[0]; });
        compare(log.join(), "Missing,Missing,Answered Missing,Answered Missing,Add,Add,Answered Add,Answered Add");
        compare(added()[0].join(), added()[1].join());
        compare(groups(), "A|=1,B|=1");
    }

    // The second screen knows nothing of the first one's "Clear": the agent has to.
    function test_what_one_screen_cleared_the_other_does_not_bring_back() {
        failOnWarning(ourWarnings);
        send("A", "a");
        send("B", "b");
        startAgent();
        ctrl = historyController({ undoDelay: 3000 });
        const other = historyController();
        filled();
        tryVerify(function() { return other.filling === false; }, 5000);
        open(ctrl);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.undoText !== ""; }, 3000);
        killAgent();
        // The new agent has dropped what was hidden.
        startAgent();
        tryVerify(function() { return asked().length > 0; }, 5000, "the other screen does not ask");
        filled();
        tryVerify(function() { return other.filling === false; }, 5000);
        compare(added().length, 0);
        compare(groups(), "");
        tryCompare(plasma, "count", 0, 5000);
        wait(200);
        compare(groups(), "");
    }

    // The agent refuses a call with a time more than a minute ahead: a clock that was fast and was
    // set right leaves such messages in Plasma.
    function test_a_message_ahead_of_the_clock_is_left_out() {
        failOnWarning(ourWarnings);
        // Names of their own: Plasma refuses notifications that are too alike in quick succession.
        send("Past", "past one");
        send("Passed", "past two");
        wait(60);
        const then = Date.now();
        wait(60);
        const ahead = send("Ahead", "ahead of the clock");
        startAgent({ clock_ms: then - 60000 });
        ctrl = historyController({ wallClock: function() { return then - 60000; } });
        filled();
        compare(groups(), "Passed|=1,Past|=1");
        compare([].concat(...asked()).indexOf(ahead), -1);
        compare([].concat(...added()).indexOf(ahead), -1);
    }

    function test_a_clear_that_fails_or_finds_nothing_starts_the_filling_again_data() {
        return [{ tag: "fails", fail: { DeleteGroup: "Busy" }, then: "Chat|=5" },
            { tag: "finds nothing", fail: {}, then: "Chat|=3" }];
    }

    function test_a_clear_that_fails_or_finds_nothing_starts_the_filling_again(data) {
        failOnWarning(ourWarnings);
        send("Chat", "one");
        send("Chat", "two");
        send("Chat", "three");
        startAgent({ messages: [message(1, 0, "Chat"), message(2, 0, "Chat")], fail: data.fail,
            delay_ms: { Missing: 600, DeleteGroup: 1500 } });
        ctrl = historyController();
        tryVerify(function() { return asked().length === 1; }, 5000);
        open(ctrl);
        ctrl.closeRow("g:Chat\n");
        if (data.tag === "finds nothing") {
            store([]);
        }
        // The filling-in has left the three out and is over before the answer comes.
        filled();
        compare(added().length, 0);
        tryVerify(function() { return added().length > 0; }, 5000, "not started again");
        filled();
        compare(groups(), data.then);
    }
}
