import QtQuick
import QtTest

// AppearanceController.qml: the theme switch and the glass level, with and without the agent.
HelperCase {
    id: testCase
    name: "AppearanceController"

    uiDir: "plasmoids/controlcenter/contents/ui/"
    controlDir: "/tmp/macosglass-test-theme"
    answers: ({ toggle: { ok: true, mode: "dark" }, apply: { ok: true } })

    function make() {
        return create("AppearanceController.qml", {});
    }

    // Knows of the agent.
    function made() {
        startAgent({ tools: { Program: program } });
        const ctrl = make();
        wait(600);
        return ctrl;
    }

    function hold(what) {
        put("hold-" + what, "");
    }

    function release(what) {
        sh("rm " + quoted(controlDir + "/hold-" + what));
    }

    function cleanup() {
        sh("rm -f " + quoted(controlDir) + "/hold-*");
        wait(200);
        killAgent();
    }

    function test_toggle_uses_the_program() {
        startAgent({ tools: { Program: program }, get_delay_ms: 200 });
        make().toggle();
        tryLog('agent ["theme", "toggle"]');
    }

    function test_glass_uses_the_program() {
        made().applyGlass(40, 2);
        tryLog('agent ["glass", "apply", "40", "2"]');
    }

    function test_python_without_agent() {
        const ctrl = make();
        ctrl.toggle();
        tryLog('python ["toggle"]');
        tryVerify(function() { return !ctrl.isBusy(); }, 3000);
        ctrl.applyGlass(40, 2);
        tryLog('python ["toggle"]\npython ["apply", "40", "2"]');
    }

    function test_older_program_uses_python() {
        put("refuse", "");
        const ctrl = made();
        ctrl.toggle();
        ctrl.applyGlass(1, 0);
        tryLog('agent ["theme", "toggle"]\npython ["toggle"]\nagent ["glass", "apply", "1", "0"]\npython ["apply", "1", "0"]');
    }

    function test_level_and_tint_are_cleaned_data() {
        return [{ tag: "high", level: 140.2, tint: 1.4, expected: '"100", "1"' }, { tag: "low", level: -3, expected: '"0", "-1"' },
            { tag: "text", level: "59.6", tint: "3", expected: '"60", "3"' },
            { tag: "none", level: undefined, tint: null, expected: '"0", "-1"' },
            { tag: "nonsense", level: 7, tint: "x; rm", expected: '"7", "-1"' }];
    }

    function test_level_and_tint_are_cleaned(row) {
        make().applyGlass(row.level, row.tint);
        tryLog('python ["apply", ' + row.expected + "]");
    }

    function test_two_clicks_during_a_switch_run_it_once() {
        hold("toggle");
        const first = make(), second = make();
        first.toggle();
        first.toggle();
        tryLog('python ["toggle"]');
        startAgent({ tools: { Program: program } });
        wait(600);
        second.toggle();
        first.toggle();
        wait(300);
        release("toggle");
        tryVerify(function() { return !first.isBusy(); }, 3000);
        wait(500);
        compare(log(), 'python ["toggle"]');
        second.toggle();
        tryLog('python ["toggle"]\nagent ["theme", "toggle"]');
    }

    function test_the_newest_glass_level_wins() {
        hold("apply");
        const first = make(), second = make();
        first.applyGlass(10, 1);
        tryLog('python ["apply", "10", "1"]');
        first.applyGlass(20, 1);
        second.applyGlass(30, 1);
        first.applyGlass(40, 1);
        wait(300);
        release("apply");
        tryLog('python ["apply", "10", "1"]\npython ["apply", "40", "1"]');
        wait(400);
        compare(linesOf("log").length, 2);
    }

    // Plasma still has the command of the first when the second starts.
    function test_the_same_level_twice_frees_the_guard() {
        hold("apply");
        const first = make(), second = make();
        first.applyGlass(10, 1);
        tryLog('python ["apply", "10", "1"]');
        second.applyGlass(10, 1);
        verify(second.isBusy());
        release("apply");
        tryVerify(function() { return !first.isBusy() && !second.isBusy(); }, 3000);
        first.applyGlass(20, 1);
        tryVerify(function() { return linesOf("log").pop() === 'python ["apply", "20", "1"]'; }, 3000);
    }

    // Both write the tint: one after the other, none is lost.
    function test_theme_and_glass_wait_for_each_other() {
        hold("apply");
        const ctrl = make();
        ctrl.applyGlass(10, 1);
        tryLog('python ["apply", "10", "1"]');
        ctrl.toggle();
        ctrl.toggle();
        ctrl.applyGlass(20, 1);
        wait(300);
        compare(linesOf("log").length, 1);
        release("apply");
        tryLog('python ["apply", "10", "1"]\npython ["toggle"]\npython ["apply", "20", "1"]');
        tryVerify(function() { return !ctrl.isBusy(); }, 3000);
        compare(linesOf("log").length, 3);
    }

    function test_a_removed_widget_frees_the_guard() {
        hold("toggle");
        const first = make(), second = make();
        first.toggle();
        tryLog('python ["toggle"]');
        first.applyGlass(10, 1);
        second.applyGlass(20, 1);
        first.applyGlass(30, 1);
        first.destroy();
        wait(100);
        release("toggle");
        second.applyGlass(50, 2);
        tryVerify(function() { return linesOf("log").pop() === 'python ["apply", "50", "2"]'; }, 3000);
        verify(log().indexOf('"30"') === -1, log());
    }

    function test_an_answer_that_is_none() {
        put("python.json", "{");
        const ctrl = make();
        ctrl.toggle();
        tryLog('python ["toggle"]');
        tryVerify(function() { return !ctrl.isBusy(); }, 3000);
        ctrl.toggle();
        tryLog('python ["toggle"]\npython ["toggle"]');
    }
}
