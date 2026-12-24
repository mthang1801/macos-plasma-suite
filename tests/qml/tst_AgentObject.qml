import QtQuick
import QtTest

// shared/AgentObject.qml and AgentLink.qml against a fake agent on the private bus.
ObjectCase {
    id: testCase
    name: "AgentObject"

    readonly property string shared: "plasmoids/controlcenter/contents/ui/shared/"

    SignalSpy {
        id: updates
        signalName: "updated"
    }

    function initTestCase() {
        controlDir = "/tmp/macosglass-test-object";
        sh("rm -rf " + quoted(controlDir) + " && mkdir " + quoted(controlDir));
    }

    function cleanupTestCase() {
        sh("rm -rf " + quoted(controlDir));
    }

    function cleanup() {
        killAgent();
        sh("rm -f " + quoted(controlDir) + "/agent.log");
    }

    function create(file, properties) {
        const comp = Qt.createComponent(Qt.resolvedUrl(shared + file));
        verify(comp.status === Component.Ready, comp.errorString());
        const made = createTemporaryObject(comp, testCase, properties || {
            objectPath: "/org/macosglass/Agent/Dock", interfaceName: "org.macosglass.Agent.Dock1" });
        updates.target = made;
        updates.clear();
        return made;
    }

    function audio() {
        return create("AgentObject.qml", {
            objectPath: "/org/macosglass/Agent/Audio", interfaceName: "org.macosglass.Agent.Audio1" });
    }

    function test_follows_the_properties() {
        failOnWarning(ourWarnings);
        startAgent({ dock: { Ready: true, TrashCount: 3, Program: "/a b" }, audio: {} });
        const object = create("AgentObject.qml");
        tryCompare(object, "ready", true, 3000);
        compare(Number(object.values.TrashCount), 3);
        compare(String(object.values.Program), "/a b");
        updateAgent({ dock: { Ready: true, TrashCount: 4, Program: "/a b" }, audio: { Ready: true, State: "x" } });
        tryVerify(function() { return Number(object.values.TrashCount) === 4; }, 3000);
        compare(object.values.State, undefined, "the other object");
        const changed = updates.signalArguments[updates.count - 1][0];
        compare(Object.keys(changed).join(), "TrashCount");
        updateAgent({ dock: { Ready: false, TrashCount: 4, Program: "/a b" }, audio: {} });
        tryCompare(object, "ready", false, 3000);
    }

    function test_the_agent_comes_and_goes() {
        failOnWarning(ourWarnings);
        const object = create("AgentObject.qml");
        tryCompare(object, "absent", true, 400);
        startAgent({ dock: { Ready: true, TrashCount: 1 } });
        tryCompare(object, "ready", true, 3000);
        compare(object.absent, false);
        const before = updates.count;
        killAgent();
        tryCompare(object, "ready", false, 3000);
        verify(updates.count > before);
        compare(Object.keys(object.values).length, 0);
        startAgent({ dock: { Ready: true, TrashCount: 2 } });
        tryVerify(function() { return object.ready && Number(object.values.TrashCount) === 2; }, 3000);
    }

    function test_an_older_agent() {
        failOnWarning(ourWarnings);
        startAgent({ audio: { Ready: true } });
        const object = create("AgentObject.qml");
        tryCompare(object, "absent", true, 3000);
        compare(object.ready, false);
    }

    function test_calls_and_their_answers() {
        failOnWarning(ourWarnings);
        startAgent({ audio: { Ready: true }, replies: {
            Status: { value: "one" }, SetVolume: { value: "two" }, SetSink: { value: "three" },
            ToggleMute: { error: "org.freedesktop.DBus.Error.LimitsExceeded" }, ToggleMicMute: { hang: true } } });
        const object = audio();
        tryCompare(object, "ready", true, 3000);
        const seen = [];
        const note = function(value, error) { seen.push(value === null ? error : value); };
        object.call("Status", [], 1000, note);
        object.call("SetVolume", [55], 1000, note);
        object.call("SetSink", ["a 'b'"], 1000, note);
        object.call("ToggleMute", [], 1000, note);
        tryCompare(seen, "length", 4, 3000);
        compare(seen.slice().sort().join(), "one,org.freedesktop.DBus.Error.LimitsExceeded,three,two");
        object.call("ToggleMicMute", [], 200, note);
        tryCompare(seen, "length", 5, 3000);
        compare(seen[4], "timeout");
        const log = linesOf("agent.log").filter(function(l) { return l !== "getall"; });
        compare(log.join(" "), '["Status", []] ["SetVolume", [55]] ["SetSink", ["a \'b\'"]] ["ToggleMute", []] ["ToggleMicMute", []]');
    }

    function test_a_late_answer() {
        failOnWarning(ourWarnings);
        startAgent({ audio: { Ready: true }, replies: { Status: { value: "late", delay_ms: 400 } } });
        const object = audio();
        tryCompare(object, "ready", true, 3000);
        const seen = [];
        object.call("Status", [], 100, function(value, error) { seen.push(error); },
            function(value) { seen.push(value); });
        tryCompare(seen, "length", 2, 3000);
        compare(seen.join(), "timeout,late");
    }

    // At a loaded login the first answer may take longer than anybody waits for it.
    function test_late_properties() {
        failOnWarning(ourWarnings);
        startAgent({ get_delay_ms: 3000, dock: { Ready: true, TrashCount: 3 } });
        const object = create("AgentObject.qml");
        tryCompare(object, "absent", true, 2900);
        compare(object.ready, false);
        tryCompare(object, "ready", true, 2000);
        compare(object.absent, false);
        compare(Number(object.values.TrashCount), 3);
    }

    function test_the_agent_goes_during_a_call() {
        failOnWarning(ourWarnings);
        startAgent({ audio: { Ready: true }, replies: { Status: { hang: true } } });
        const object = audio();
        tryCompare(object, "ready", true, 3000);
        const seen = [];
        object.call("Status", [], 5000, function(value, error) { seen.push([value, error.length > 0]); });
        wait(100);
        killAgent();
        tryCompare(seen, "length", 1, 2000);
        compare(JSON.stringify(seen), "[[null,true]]");
        // Without anybody there the answer comes at the next turn, not at once.
        object.call("Status", [], 5000, function(value, error) { seen.push([value, error.length > 0]); });
        compare(seen.length, 1);
        tryCompare(seen, "length", 2, 1000);
    }

    function test_it_goes_during_a_call() {
        failOnWarning(ourWarnings);
        startAgent({ audio: { Ready: true }, replies: { Status: { value: "x", delay_ms: 200 } } });
        const object = audio();
        tryCompare(object, "ready", true, 3000);
        const seen = [];
        object.call("Status", [], 5000, function() { seen.push(1); });
        wait(50);
        object.destroy();
        wait(400);
        compare(seen.length, 0);
    }

    // ---- AgentLink.qml ----

    function test_link_waits_for_the_agent() {
        failOnWarning(ourWarnings);
        startAgent({ dock: { Ready: true, TrashCount: 7 } });
        const link = create("AgentLink.qml");
        compare(link.waiting, true);
        tryCompare(link, "waiting", false, 400);
        compare(link.ready, true);
        compare(Number(link.values.TrashCount), 7);
        verify(updates.count >= 1);
        killAgent();
        tryCompare(link, "ready", false, 3000);
        compare(link.waiting, false, "only at the start");
    }

    function test_link_does_not_wait_for_nothing() {
        failOnWarning(ourWarnings);
        const link = create("AgentLink.qml");
        compare(link.waiting, true);
        tryCompare(link, "waiting", false, 300);
        compare(link.ready, false);
    }

    function test_link_waits_500_ms_at_most() {
        startAgent({ dock: { Ready: false } });
        const link = create("AgentLink.qml");
        wait(250);
        compare(link.waiting, true);
        tryCompare(link, "waiting", false, 500);
        compare(link.ready, false);
    }

    function test_link_without_the_dbus_module() {
        failOnWarning(ourWarnings);
        const link = create("AgentLink.qml", { objectUrl: Qt.resolvedUrl("fixture_NoDBusModule.qml"),
            objectPath: "/x", interfaceName: "x.y" });
        compare(link.waiting, false);
        compare(link.ready, false);
        const seen = [];
        link.call("Status", [], 100, function(value, error) { seen.push([value, error.length > 0]); });
        tryCompare(seen, "length", 1, 1000);
        compare(JSON.stringify(seen), "[[null,true]]");
    }
}
