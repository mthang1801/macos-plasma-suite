import QtQuick
import QtTest

// TrashController.qml with a fake object of the agent.
DockCase {
    id: testCase
    name: "TrashController"

    property var ctrl: null
    property var agent: null

    SignalSpy {
        id: opened
        signalName: "targetOpened"
    }

    function make(properties) {
        ctrl = create("TrashController.qml", Object.assign({
            agentObjectUrl: Qt.resolvedUrl("FakeAgentObject.qml") }, properties || {}));
        agent = ctrl.agentObject;
        opened.target = ctrl;
        opened.clear();
        return ctrl;
    }

    function serving(count, properties) {
        make(properties);
        agent.say({ Ready: true, TrashCount: count, Program: program });
        compare(ctrl.usingAgent, true);
    }

    function test_no_python_with_agent() {
        serving(3, { pollMs: 100 });
        compare(ctrl.itemCount, 3);
        compare(ctrl.isEmpty, false);
        compare(ctrl.iconName, "user-trash-full");
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        compare(ctrl.defaultLaunchers.join(), "applications:a.desktop");
        wait(600);
        compare(log(), 'agent ["dock", "default-launchers"]');
    }

    function test_default_launchers_without_agent() {
        make();
        wait(100);
        compare(log(), "");
        agent.absent = true;
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        tryCompare(ctrl, "itemCount", 5, 3000);
        compare(linesOf("log").sort().join(), 'python ["--default-launchers"],python ["status"]');
    }

    function test_count_follows_the_agent() {
        serving(0);
        compare(ctrl.isEmpty, true);
        agent.say({ TrashCount: 1 });
        compare(ctrl.itemCount, 1);
        compare(ctrl.isEmpty, false);
        agent.say({ TrashCount: 0 });
        compare(ctrl.isEmpty, true);
        agent.say({ LastError: "x" });
        compare(ctrl.usingAgent, true);
    }

    function test_no_poll_with_agent() {
        make({ pollMs: 100 });
        agent.absent = true;
        tryVerify(function() { return linesOf("log").length > 4; }, 3000);
        agent.say({ Ready: true, TrashCount: 3, Program: program });
        wait(200);
        const before = linesOf("log").length;
        wait(500);
        compare(linesOf("log").length, before);
        compare(ctrl.itemCount, 3);
    }

    function test_polls_again_when_the_agent_goes() {
        serving(3, { pollMs: 200 });
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        agent.go();
        compare(ctrl.usingAgent, false);
        compare(ctrl.itemCount, 3, "until Python has counted");
        tryCompare(ctrl, "itemCount", 5, 3000);
        tryVerify(function() { return linesOf("log").length >= 4; }, 3000);
        verify(linesOf("log").slice(1).every(function(l) { return l === 'python ["status"]'; }), log());
        agent.say({ Ready: true, TrashCount: 2, Program: program });
        compare(ctrl.itemCount, 2);
    }

    function test_late_python_count_is_dropped() {
        put("hold", "");
        make();
        agent.absent = true;
        tryVerify(function() { return log().indexOf("status") !== -1; }, 3000);
        agent.say({ Ready: true, TrashCount: 1, Program: program });
        sh("rm " + quoted(controlDir + "/hold"));
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        wait(200);
        compare(ctrl.itemCount, 1);
        // Neither does the count after emptying: the agent has seen that itself.
        ctrl.emptyTrash();
        tryLog(log() + '\nagent ["dock", "empty"]');
        wait(300);
        compare(ctrl.itemCount, 1);
    }

    function test_commands_use_the_program() {
        serving(1);
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        ctrl.openTrash();
        tryCompare(opened, "count", 1, 3000);
        compare(Array.from(opened.signalArguments[0]).join(), "org.kde.dolphin,42,T,true");
        ctrl.openFolder("downloads");
        tryCompare(opened, "count", 2, 3000);
        ctrl.openFolder("music; rm");
        ctrl.emptyTrash();
        tryLog(['agent ["dock", "default-launchers"]', 'agent ["dock", "open"]',
            'agent ["dock", "open-folder", "downloads"]', 'agent ["dock", "empty"]'].join("\n"));
    }

    function test_program_is_gone() {
        serving(1);
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        sh("rm " + quoted(program));
        ctrl.openTrash();
        tryCompare(opened, "count", 1, 3000);
        compare(linesOf("log")[1], 'python ["--open"]');
    }

    // An older program than the widgets: it ends with 2 and has done nothing.
    function test_program_does_not_know_it() {
        serving(1);
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
        put("refuse", "");
        ctrl.openTrash();
        tryCompare(opened, "count", 1, 3000);
        compare(linesOf("log").slice(1).join("\n"), 'agent ["dock", "open"]\npython ["--open"]');
    }

    function test_python_without_agent() {
        make();
        agent.absent = true;
        tryCompare(ctrl, "itemCount", 5, 3000);
        ctrl.openTrash();
        tryCompare(opened, "count", 1, 3000);
        ctrl.openFolder("home");
        tryCompare(opened, "count", 2, 3000);
        ctrl.emptyTrash();
        tryCompare(ctrl, "isEmpty", true, 3000);
        compare(linesOf("log").slice(2).join("\n"),
            'python ["--open"]\npython ["--open-folder", "home"]\npython ["--empty"]');
    }

    function test_clicked_before_anybody_is_known() {
        make();
        ctrl.openTrash();
        tryCompare(opened, "count", 1, 3000);
        compare(linesOf("log")[0], 'python ["--open"]');
    }

    function test_an_agent_that_has_not_counted() {
        make();
        agent.say({ Ready: false, TrashCount: 0, Program: program });
        tryCompare(ctrl, "itemCount", 5, 3000);
        compare(ctrl.usingAgent, false);
        compare(linesOf("log").sort().join(), 'agent ["dock", "default-launchers"],agent ["dock", "status"]');
        agent.say({ Ready: true, TrashCount: 9 });
        compare(ctrl.itemCount, 9);
    }

    // ---- the real AgentObject.qml ----

    function test_older_agent() {
        startAgent({ audio: { Ready: true } });
        make({ agentObjectUrl: Qt.resolvedUrl(uiDir + "shared/AgentObject.qml") });
        tryCompare(ctrl, "itemCount", 5, 3000);
        compare(ctrl.usingAgent, false);
        killAgent();
        startAgent({ audio: {}, dock: { Ready: true, TrashCount: 8, Program: program } });
        tryCompare(ctrl, "itemCount", 8, 3000);
        updateAgent({ audio: {}, dock: { Ready: true, TrashCount: 0, Program: program } });
        tryCompare(ctrl, "isEmpty", true, 3000);
        killAgent();
        tryCompare(ctrl, "itemCount", 5, 3000);
    }

    function test_without_dbus_module() {
        make({ agentObjectUrl: Qt.resolvedUrl("fixture_NoDBusModule.qml") });
        tryCompare(ctrl, "itemCount", 5, 3000);
        tryCompare(ctrl, "defaultsLoaded", true, 3000);
    }
}
