import QtQuick
import QtTest

// Who holds org.kde.kappmenuview: MenuBridge.qml with the agent, without it and in between.
MenuCase {
    id: testCase
    name: "MenuView"

    readonly property string real: stageDir + "real/appmenu_bridge.py"

    function make(properties) {
        return create("MenuBridge.qml", Object.assign({ hold: true }, properties || {}));
    }

    function agent(more) {
        startAgent({ menu: {}, tools: { Program: program }, replies: more || {} });
    }

    function tokens(method) {
        return callsOf(method || "HoldView").map(function(call) { return call[1][0]; });
    }

    function tryHolders(count) {
        tryVerify(function() { return holders() === count; }, 8000, "holders: " + holders());
    }

    // The real bridge writes a file for each view it holds.
    function viewFiles() {
        return sh("ls /tmp/runtime-*/macosglass-appmenu-view 2>/dev/null || true").trim();
    }

    function test_holds_the_view() {
        agent();
        const bridge = make({ hold: false });
        wait(700);
        compare(tokens().length, 0);
        bridge.hold = true;
        tryVerify(function() { return tokens().length === 1; }, 3000);
        verify(/^[A-Za-z0-9._-]{1,64}$/.test(tokens()[0]), tokens()[0]);
        bridge.hold = false;
        tryVerify(function() { return tokens("ReleaseView").length === 1; }, 3000);
        compare(tokens("ReleaseView")[0], tokens()[0]);
        bridge.hold = true;
        tryVerify(function() { return tokens().length === 2; }, 3000);
        verify(tokens()[1] !== tokens()[0], "a token serves one hold");
        compare(log(), "");
    }

    function test_removed_bar_releases_the_view() {
        agent();
        const bridge = make();
        tryVerify(function() { return tokens().length === 1; }, 3000);
        bridge.destroy();
        tryVerify(function() { return tokens("ReleaseView").length === 1; }, 3000);
        compare(tokens("ReleaseView")[0], tokens()[0]);
    }

    function test_removed_bar_ends_python() {
        const bridge = make({ scriptPath: real });
        tryHolders(1);
        bridge.destroy();
        tryHolders(0);
    }

    function test_turned_off_ends_python() {
        const bridge = make({ scriptPath: real });
        tryHolders(1);
        tryVerify(function() { return bridge.port > 0; }, 5000);
        bridge.hold = false;
        tryHolders(0);
        tryVerify(function() { return viewFiles() === ""; }, 5000, viewFiles());
        compare(bridge.port, 0);
        bridge.hold = true;
        tryHolders(1);
        tryVerify(function() { return bridge.port > 0; }, 5000);
        // On and off at once: the late end of the first does not hit the second.
        bridge.hold = false;
        bridge.hold = true;
        wait(1500);
        tryHolders(1);
    }

    function test_two_bars_two_holds() {
        agent();
        const first = make(), second = make();
        tryVerify(function() { return tokens().length === 2; }, 3000);
        verify(tokens()[0] !== tokens()[1]);
        first.hold = false;
        tryVerify(function() { return tokens("ReleaseView").length === 1; }, 3000);
        wait(300);
        compare(tokens("ReleaseView").length, 1);
        compare(second.usingAgent, true);
    }

    function test_agent_comes_later_and_python_ends_data() {
        return [{ tag: "running", pause: 0 }, { tag: "still starting", pause: 510 }];
    }

    function test_agent_comes_later_and_python_ends(row) {
        const bars = [make({ scriptPath: real }), make({ scriptPath: real })];
        if (row.pause > 0) {
            wait(row.pause);
        } else {
            tryHolders(2);
            tryVerify(function() { return bars[0].port > 0 && bars[1].port > 0; }, 5000);
        }
        agent();
        tryVerify(function() { return tokens().length === 2; }, 5000);
        tryHolders(0);
        wait(1500);
        compare(holders(), 0);
        compare(viewFiles(), "");
        compare(tokens().length, 2);
        compare(tokens("ReleaseView").length, 0);
        compare(bars[0].port, 0);
    }

    // Python stays until the agent has said that it holds the view.
    function test_python_ends_only_after_the_answer() {
        const bridge = make();
        tryHolders(1);
        agent({ HoldView: { delay_ms: 900 } });
        tryVerify(function() { return tokens().length === 1; }, 3000);
        wait(300);
        compare(holders(), 1);
        tryHolders(0);
        compare(bridge.usingAgent, true);
    }

    function test_a_hold_that_fails() {
        agent({ HoldView: { error: "org.freedesktop.DBus.Error.Failed" } });
        const bridge = make({ doubtMs: 60000 });
        tryHolders(1);
        compare(bridge.usingAgent, false);
        compare(tokens().length, 1);
        killAgent();
        agent();
        tryHolders(0);
        compare(bridge.usingAgent, true);
    }

    // systemd starts it again after 2 s.
    function test_restart_of_the_agent() {
        agent();
        const bridge = make();
        tryVerify(function() { return tokens().length === 1; }, 3000);
        killAgent();
        tryCompare(bridge, "usingAgent", false, 3000);
        wait(2000);
        agent();
        tryVerify(function() { return tokens().length === 2; }, 3000);
        verify(tokens()[0] !== tokens()[1]);
        wait(4500);
        compare(tokens().length, 2);
        compare(log(), "");
    }

    function test_agent_stays_away_and_python_holds() {
        agent();
        const bridge = make({ awayMs: 800 });
        tryVerify(function() { return tokens().length === 1; }, 3000);
        killAgent();
        tryCompare(bridge, "usingAgent", false, 3000);
        wait(300);
        compare(holders(), 0);
        tryHolders(1);
    }
}
