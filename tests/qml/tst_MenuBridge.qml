import QtQuick
import QtTest

// MenuBridge.qml with the real AgentObject.qml and fake_agent.py.
MenuCase {
    id: testCase
    name: "MenuBridge"

    property var got: []
    readonly property var file: ["toplevel", [":1.5", "/a"]]
    readonly property string asked: 'python ["toplevel", ":1.5", "/a"]'

    function make(properties) {
        got = [];
        return create("MenuBridge.qml", properties || {});
    }

    function ask(bridge, kind, args) {
        bridge.ask(kind, args, function(answer) { got.push(answer); });
    }

    function tryAnswers(count) {
        tryVerify(function() { return got.length >= count; }, 6000, "answers: " + JSON.stringify(got));
        compare(got.length, count);
    }

    function agent(more, objects) {
        startAgent(Object.assign({ menu: {}, tools: { Program: program }, replies: replies(more) }, objects || {}));
    }

    // Until the bridge knows of the agent.
    function made(properties) {
        const bridge = make(properties);
        tryCompare(bridge, "usingAgent", true, 3000);
        return bridge;
    }

    function tokens() {
        return callsOf("HoldView").map(function(call) { return call[1][0]; });
    }

    // ---- questions ----

    function test_asked_at_once_no_python() {
        agent();
        const bridge = make({ hold: true });
        ask(bridge, "toplevel", [":1.5", "/a"]);
        ask(bridge, "submenu", [":1.5", "/a", 1]);
        ask(bridge, "search", [":1.5", "/a", "save", 12]);
        ask(bridge, "find-settings", [":1.5", "/a"]);
        ask(bridge, "recent", [10]);
        ask(bridge, "actions", ["x.desktop"]);
        ask(bridge, "trigger", [":1.5", "/a", 11]);
        tryAnswers(7);
        verify(got.every(function(answer) { return answer.ok === true; }), JSON.stringify(got));
        compare(JSON.stringify(callsOf("Search")), '[["Search",[":1.5","/a","save",12]]]');
        compare(JSON.stringify(callsOf("SubMenu")), '[["SubMenu",[":1.5","/a","1"]]]');
        wait(700);
        compare(linesOf("log").sort().join("\n"), 'agent ["menu", "actions", "x.desktop"]\nagent ["menu", "recent", "10"]');
        compare(tokens().length, 1);
    }

    function test_python_without_agent() {
        const bridge = make();
        ask(bridge, "toplevel", [":1.5", "/a"]);
        ask(bridge, "submenu", [":1.5", "/a", 1]);
        tryAnswers(2);
        compare(bridge.usingAgent, false);
        compare(linesOf("log").sort().join("\n"), 'python ["submenu", ":1.5", "/a", "1"]\n' + asked);
    }

    function test_an_answer_that_is_none() {
        put("python.json", "{");
        const bridge = make();
        ask(bridge, "toplevel", [":1.5", "/a"]);
        ask(bridge, "recent", [10]);
        tryAnswers(2);
        compare(got.join(), ",");
    }

    function test_a_refused_call_goes_to_python_once() {
        agent({ "TopLevel :1.5 /a": { error: "org.freedesktop.DBus.Error.LimitsExceeded" },
            "Trigger": { error: "org.freedesktop.DBus.Error.LimitsExceeded" } });
        const bridge = made();
        ask(bridge, "toplevel", [":1.5", "/a"]);
        ask(bridge, "trigger", [":1.5", "/a", 11]);
        tryAnswers(2);
        compare(bridge.usingAgent, true);
        compare(linesOf("log").sort().join("\n"), asked + '\npython ["trigger", ":1.5", "/a", "11"]');
    }

    function test_agent_goes_during_a_question() {
        agent({ "TopLevel :1.5 /a": { die: true } });
        const bridge = made();
        ask(bridge, "toplevel", [":1.5", "/a"]);
        tryAnswers(1);
        compare(got[0].items.length, 3);
        compare(log(), asked);
        compare(bridge.usingAgent, false);
    }

    function test_a_broken_agent_is_left_alone_data() {
        return [{ tag: "hangs", how: { hang: true } }, { tag: "talks nonsense", how: { value: "not JSON" } },
            { tag: "answers with a list", how: { value: "[1]" } }];
    }

    function test_a_broken_agent_is_left_alone(row) {
        agent({ "TopLevel :1.5 /a": row.how });
        const bridge = made({ questionLimit: 300, doubtMs: 1500, hold: true });
        tryVerify(function() { return tokens().length === 1; }, 3000);
        ask(bridge, "toplevel", [":1.5", "/a"]);
        tryAnswers(1);
        compare(got[0].items.length, 3);
        compare(bridge.usingAgent, false);
        ask(bridge, "submenu", [":1.5", "/a", 1]);
        tryAnswers(2);
        compare(callsOf("SubMenu").length, 0, "asked while in doubt");
        tryVerify(function() { return holders() === 1; }, 3000);
        compare(callsOf("ReleaseView")[0][1][0], tokens()[0]);
        // Then it is tried again.
        tryCompare(bridge, "usingAgent", true, 3000);
        ask(bridge, "submenu", [":1.5", "/a", 1]);
        tryAnswers(3);
        compare(callsOf("SubMenu").length, 1);
        tryVerify(function() { return tokens().length === 2 && holders() === 0; }, 3000);
        verify(tokens()[0] !== tokens()[1], "a token serves one hold");
    }

    function test_a_new_agent_ends_the_doubt() {
        agent({ "TopLevel :1.5 /a": { value: "" } });
        const bridge = made({ doubtMs: 60000 });
        ask(bridge, "toplevel", [":1.5", "/a"]);
        tryAnswers(1);
        compare(bridge.usingAgent, false);
        killAgent();
        agent();
        tryCompare(bridge, "usingAgent", true, 3000);
    }

    // ---- clicks ----

    function test_a_click_is_never_repeated_data() {
        return [{ tag: "agent dies", how: { die: true } }, { tag: "agent hangs", how: { hang: true } },
            { tag: "agent answers late", how: { delay_ms: 600 } }, { tag: "nonsense", how: { value: "x" } },
            { tag: "agent fails", how: { error: "org.freedesktop.DBus.Error.Failed" } }];
    }

    function test_a_click_is_never_repeated(row) {
        agent({ "Trigger :1.5 /a 11": row.how });
        const bridge = made({ questionLimit: 300 });
        ask(bridge, "trigger", [":1.5", "/a", 11]);
        tryAnswers(1);
        compare(got[0], null);
        wait(800);
        compare(got.length, 1);
        compare(callsOf("Trigger").length, 1);
        compare(log(), "");
    }

    // The bridge's own HTTP server, whose connection ends after the click.
    function test_a_click_is_never_repeated_by_python() {
        const bridge = make({ hold: true });
        tryVerify(function() { return holders() === 1; }, 5000);
        tryVerify(function() { return bridge.port > 0; }, 5000);
        put("break", "");
        ask(bridge, "trigger", [":1.5", "/a", 11]);
        ask(bridge, "open", ["/x"]);
        ask(bridge, "launch", ["/f.desktop", "new"]);
        tryAnswers(3);
        wait(300);
        compare(linesOf("log").filter(function(line) { return /trigger|open|launch/.test(line); }).sort().join("\n"),
            'python ["launch-action", "/f.desktop", "new"]\npython ["open-path", "/x"]\npython ["trigger", ":1.5", "/a", "11"]');
    }

    // ---- files and programs ----

    function test_files_use_the_program() {
        agent();
        const bridge = make();
        ask(bridge, "open", ["/a b/it's $HOME"]);
        ask(bridge, "launch", ["/f.desktop", "new"]);
        tryAnswers(2);
        compare(linesOf("log").sort().join("\n"),
            'agent ["menu", "launch", "/f.desktop", "new"]\nagent ["menu", "open", "/a b/it\'s $HOME"]');
    }

    function test_program_is_gone_data() {
        return [{ tag: "deleted", command: "rm " + quoted(program), before: "" },
            { tag: "older", command: "touch " + quoted(controlDir + "/refuse"), before: 'agent ["menu", "open", "/x"]\n' }];
    }

    function test_program_is_gone(row) {
        agent();
        const bridge = made();
        sh(row.command);
        ask(bridge, "open", ["/x"]);
        tryAnswers(1);
        compare(got[0].ok, true);
        compare(log(), row.before + 'python ["open-path", "/x"]');
    }

    function test_older_agent() {
        startAgent({ audio: { Ready: true }, dock: { Ready: true, Program: program } });
        const bridge = make({ hold: true });
        ask(bridge, "toplevel", [":1.5", "/a"]);
        ask(bridge, "open", ["/x"]);
        tryAnswers(2);
        compare(bridge.usingAgent, false);
        tryVerify(function() { return holders() === 1; }, 5000);
        compare(agentCalls().length, 0);
    }

    function test_without_dbus_module() {
        const bridge = make({ agentObjectUrl: Qt.resolvedUrl("fixture_NoDBusModule.qml"), hold: true });
        ask(bridge, "toplevel", [":1.5", "/a"]);
        tryAnswers(1);
        tryVerify(function() { return holders() === 1; }, 5000);
        tryVerify(function() { return bridge.port > 0; }, 5000);
        ask(bridge, "toplevel", [":1.5", "/a"]);
        tryAnswers(2);
        compare(linesOf("log").pop(), 'http ["toplevel", ":1.5", "/a"]');
    }
}
