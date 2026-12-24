import QtQuick
import QtTest

// AudioController.qml with a fake object of the agent (FakeAgentObject.qml) and the staged Python stub,
// which says volume 40, unmuted, unless a test tells it otherwise.
ObjectCase {
    id: testCase
    name: "AudioController"

    readonly property string stub: stageDir + "plasmoids/controlcenter/contents/code/audio_bridge.py"
    property var ctrl: null
    property var agent: null

    SignalSpy {
        id: nightLight
        signalName: "nightLightToggled"
    }

    function init() {
        failOnWarning(ourWarnings);
        watched = "audio_bridge.py' '";
        started = [];
    }

    function cleanup() {
        for (const command of ["status", "set-volume", "toggle-mute", "toggle-mic", "set-sink", "toggle-nightlight"]) {
            tell("answer " + command);
            tell("release " + command);
        }
        if (ctrl) {
            tryVerify(function() { return ctrl.pendingCommands.size === 0; }, 5000);
        }
    }

    function tell(request) {
        sh("python3 -B " + quoted(stub) + " " + request);
    }

    // The arguments of the helpers that started, in their order.
    function python() {
        return started.map(function(name) {
            return name.slice(name.indexOf(watched) + watched.length - 1).replace(/ #audio=\d+$/, "").replace(/'/g, "");
        }).join(", ");
    }

    function state(fields) {
        return JSON.stringify(Object.assign({ ok: true, volume: 30, muted: false, micAvailable: true, micMuted: false,
            defaultSink: "a", defaultSinkLabel: "A", sinks: [{ name: "a", label: "A", active: true }] }, fields || {}));
    }

    // Without a sink, as audio_bridge.py says it.
    function noSink(fields) {
        return state(Object.assign({ ok: false, volume: 0, defaultSink: "", defaultSinkLabel: "Audio Output",
            sinks: [] }, fields || {}));
    }

    function create(properties) {
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/controlcenter/contents/ui/AudioController.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        ctrl = createTemporaryObject(comp, testCase, Object.assign({
            agentObjectUrl: Qt.resolvedUrl("FakeAgentObject.qml") }, properties || {}));
        agent = ctrl.agentObject;
        nightLight.target = ctrl;
        nightLight.clear();
        return ctrl;
    }

    // The agent serves with volume 30.
    function serving(fields) {
        create();
        agent.say({ Ready: true, State: state(fields) });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 30);
    }

    // The agent publishes and then answers its oldest call.
    function answer(document) {
        const call = agent.calls.shift();
        verify(call !== undefined, "no call");
        if (agent.values.State !== document) {
            agent.say({ State: document });
        }
        call.done(document, "");
    }

    function refuse(error) {
        const call = agent.calls.shift();
        call.done(null, error);
        return call;
    }

    // Python serves and has said its 40.
    function pythonServes() {
        create();
        agent.absent = true;
        tryCompare(ctrl, "volume", 40, 3000);
        compare(ctrl.usingAgent, false);
    }

    function test_shows_the_agent_state() {
        serving({ muted: true, micMuted: true });
        compare(ctrl.available, true);
        compare(ctrl.muted, true);
        compare(ctrl.micAvailable, true);
        compare(ctrl.micMuted, true);
        compare(ctrl.defaultSink, "a");
        compare(ctrl.defaultSinkLabel, "A");
        compare(ctrl.sinks.length, 1);
        agent.say({ State: state({ volume: 120, micAvailable: false }) });
        compare(ctrl.volume, 100, "as with Python");
        compare(ctrl.micAvailable, false);
    }

    function test_no_python_with_agent() {
        create();
        wait(200);
        agent.say({ Ready: true, State: state() });
        ctrl.refresh();
        ctrl.setVolume(50);
        wait(120);
        answer(state());
        answer(state({ volume: 50 }));
        ctrl.toggleMute();
        answer(state({ volume: 50, muted: true }));
        wait(600);
        compare(python(), "");
        compare(ctrl.volume, 50);
        compare(ctrl.muted, true);
    }

    function test_python_without_agent() {
        create();
        compare(python(), "");
        tryCompare(ctrl, "volume", 40, 3000);
        compare(python(), "status");
        ctrl.toggleMicMute();
        tryVerify(function() { return python() === "status, toggle-mic"; }, 3000);
        ctrl.setVolume(12);
        ctrl.setSink("x y");
        ctrl.toggleNightLight();
        tryCompare(nightLight, "count", 1, 3000);
        tryVerify(function() { return started.length === 5; }, 3000);
        verify(python().indexOf("set-volume 12") !== -1 && python().indexOf("set-sink x y") !== -1);
    }

    function test_calls_carry_their_values() {
        serving();
        const expected = [];
        ctrl.setSink("b");
        answer(state({ defaultSink: "b" }));
        ctrl.setSink("");
        compare(agent.calls.length, 0);
        ctrl.toggleMicMute();
        ctrl.toggleMute();
        compare(agent.members(), "ToggleMicMute", "one at a time");
        verify(agent.calls[0].limit === 9000);
        answer(state());
        compare(agent.members(), "ToggleMute");
        answer(state());
        ctrl.setVolume(12.6);
        tryCompare(agent.calls, "length", 1, 500);
        compare(agent.members(), "SetVolume 13");
        answer(state({ volume: 13 }));
    }

    function test_drag_never_jumps_back() {
        serving();
        const seen = [];
        ctrl.volumeChanged.connect(function() { seen.push(ctrl.volume); });
        for (let step = 31; step <= 60; ++step) {
            ctrl.setVolume(step);
            // Older states: of an earlier step, and of somebody else.
            agent.say({ State: state({ volume: step - 5 }) });
            if (agent.calls.length > 0 && step % 3 === 0) {
                answer(state({ volume: Number(agent.calls[0].args[0]) }));
            }
            wait(15);
        }
        tryVerify(function() {
            if (agent.calls.length > 0) {
                answer(state({ volume: Number(agent.calls[0].args[0]) }));
            }
            return ctrl.pendingVolume < 0 && agent.calls.length === 0;
        }, 2000);
        compare(ctrl.volume, 60);
        for (let i = 1; i < seen.length; ++i) {
            verify(seen[i] > seen[i - 1], "jumped: " + seen.join());
        }
        // Now a change from outside is shown at once.
        agent.say({ State: state({ volume: 10 }) });
        compare(ctrl.volume, 10);
    }

    function test_a_waiting_volume_is_replaced() {
        serving();
        ctrl.toggleMute();
        ctrl.setVolume(40);
        wait(100);
        ctrl.setVolume(50);
        wait(100);
        ctrl.toggleMicMute();
        ctrl.setVolume(60);
        wait(100);
        const seen = [];
        while (agent.calls.length > 0) {
            seen.push(agent.members());
            answer(state());
        }
        compare(seen.join(", "), "ToggleMute, SetVolume 50, ToggleMicMute, SetVolume 60");
    }

    function test_a_volume_goes_before_what_comes_after_it() {
        serving();
        ctrl.setVolume(20);
        ctrl.toggleMute();
        compare(agent.members(), "SetVolume 20");
        answer(state({ volume: 20 }));
        compare(agent.members(), "ToggleMute");
        answer(state({ volume: 20, muted: true }));
        wait(100);
        compare(agent.calls.length, 0);
    }

    function test_change_of_the_microphone_during_a_drag() {
        serving();
        ctrl.setVolume(50);
        agent.say({ State: state({ micMuted: true }) });
        compare(ctrl.volume, 50);
        tryCompare(agent.calls, "length", 1, 500);
        // The volume was so already: the answer is no news on the bus.
        answer(state({ volume: 50, micMuted: true }));
        compare(ctrl.micMuted, true);
        compare(ctrl.volume, 50);
    }

    function test_toggle_is_shown_at_once() {
        serving();
        ctrl.toggleMute();
        compare(ctrl.muted, true);
        ctrl.toggleMicMute();
        compare(ctrl.micMuted, true);
        // The state after the first call knows nothing of the second yet.
        answer(state({ muted: true }));
        compare(ctrl.micMuted, true);
        answer(state({ muted: true, micMuted: true }));
        compare(ctrl.muted && ctrl.micMuted, true);
    }

    function test_failed_toggle_shows_the_truth() {
        serving();
        ctrl.toggleMicMute();
        compare(ctrl.micMuted, true);
        answer(state());
        compare(ctrl.micMuted, false);
        compare(agent.calls.length, 0, "not toggled twice");
        compare(python(), "");
    }

    function test_no_sink_keeps_the_agent() {
        serving();
        agent.say({ State: noSink({ micMuted: true }) });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 30);
        compare(ctrl.sinks.length, 1);
        compare(ctrl.available, true);
        compare(ctrl.micMuted, true, "does not depend on a sink");
        agent.say({ State: state({ volume: 35 }) });
        compare(ctrl.volume, 35);
        compare(python(), "");
    }

    function test_no_sink_from_the_start() {
        create();
        agent.say({ Ready: true, State: noSink() });
        compare(ctrl.usingAgent, true);
        compare(ctrl.available, false);
        ctrl.toggleMute();
        answer(noSink());
        compare(ctrl.muted, false);
        wait(600);
        compare(python(), "");
    }

    function test_no_sink_takes_back_a_mute() {
        serving();
        ctrl.toggleMute();
        compare(ctrl.muted, true);
        answer(noSink());
        compare(ctrl.muted, false);
        ctrl.setVolume(80);
        tryCompare(agent.calls, "length", 1, 500);
        answer(noSink());
        compare(ctrl.volume, 30);
    }

    function test_opening_asks_the_agent() {
        serving();
        ctrl.refresh();
        ctrl.refresh();
        ctrl.refresh();
        compare(agent.members(), "Status");
        answer(state({ volume: 31 }));
        compare(ctrl.volume, 31);
        compare(agent.members(), "Status", "one more, not two");
        answer(state({ volume: 32 }));
        compare(agent.calls.length, 0);
        compare(ctrl.volume, 32);
    }

    function test_refused_action_runs_in_python_once() {
        serving();
        ctrl.toggleMute();
        ctrl.toggleMicMute();
        refuse("org.freedesktop.DBus.Error.LimitsExceeded");
        tryVerify(function() { return python() === "toggle-mute"; }, 3000);
        compare(ctrl.usingAgent, true);
        tryCompare(agent.calls, "length", 1, 3000);
        compare(agent.members(), "ToggleMicMute", "goes on with the agent");
        answer(state({ muted: true, micMuted: true }));
        compare(ctrl.muted && ctrl.micMuted, true);
        wait(300);
        compare(python(), "toggle-mute");
    }

    function test_refused_action_shows_what_python_says() {
        serving();
        ctrl.setSink("b");
        refuse("org.freedesktop.DBus.Error.LimitsExceeded");
        tryCompare(ctrl, "defaultSink", "stub", 3000);
        compare(ctrl.usingAgent, true);
        ctrl.toggleNightLight();
        refuse("org.freedesktop.DBus.Error.LimitsExceeded");
        tryCompare(nightLight, "count", 1, 3000);
    }

    // The agent has given up its name, and the watcher does not know it yet.
    function test_an_action_at_the_moment_it_goes() {
        serving();
        ctrl.toggleMute();
        refuse("org.freedesktop.DBus.Error.ServiceUnknown");
        agent.go();
        tryVerify(function() { return python() === "toggle-mute, status"; }, 3000, "it has not run: " + python());
        compare(ctrl.usingAgent, false);
        wait(300);
        compare(python(), "toggle-mute, status", "once");
    }

    // An agent that has failed once and says the same as before gives no new State.
    function test_an_agent_that_is_well_again() {
        serving();
        ctrl.toggleMute();
        agent.say({ LastError: "wpctl: no answer" });
        refuse("org.freedesktop.DBus.Error.Failed");
        tryCompare(ctrl, "volume", 40, 3000);
        agent.say({ LastError: "pactl: no answer" });
        compare(ctrl.usingAgent, false, "still not well");
        agent.say({ LastError: "" });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 30);
        compare(agent.members(), "Status");
        answer(state({ volume: 38 }));
        compare(ctrl.volume, 38);
        compare(python(), "status");
    }

    function test_an_old_python_answer_is_not_shown_later() {
        serving();
        tell("hold status");
        ctrl.toggleMute();
        refuse("org.freedesktop.DBus.Error.Failed");
        tryVerify(function() { return python() === "status"; }, 3000);
        // The answer comes while a volume waits for its timer.
        const name = Array.from(ctrl.pendingCommands.keys())[0];
        const status = ctrl.pendingCommands.get(name);
        ctrl.pendingCommands.delete(name);
        tell("answer set-volume " + quoted(state({ volume: 80 })));
        ctrl.setVolume(80);
        ctrl.helperAnswered(status, JSON.parse(state({ volume: 41 })));
        compare(ctrl.volume, 80);
        tell("hold set-volume");
        tryVerify(function() { return python() === "status, set-volume 80"; }, 3000, python());
        agent.say({ LastError: "during the call" });
        compare(ctrl.volume, 80, "not the 41 during the call");
        tell("release set-volume");
        tryVerify(function() { return ctrl.pendingCommands.size === 0; }, 3000);
        compare(ctrl.volume, 80);
        agent.say({ LastError: "again" });
        compare(ctrl.volume, 80, "not the 41 from before");
    }

    function test_silent_agent_serves_again_data() {
        return [
            { tag: "timeout", error: "timeout" },
            { tag: "failed", error: "org.freedesktop.DBus.Error.Failed" },
            { tag: "no text", error: "" }
        ];
    }

    function test_silent_agent_serves_again(data) {
        serving();
        ctrl.toggleMute();
        if (data.error) {
            refuse(data.error);
        } else {
            agent.calls.shift().done("{\"ok\": tr", "");
        }
        compare(ctrl.usingAgent, false);
        // Python says what is so; the action may have run and is not repeated.
        tryCompare(ctrl, "volume", 40, 3000);
        compare(ctrl.muted, false);
        compare(python(), "status");
        agent.say({ State: state({ volume: 33 }) });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 33);
    }

    function test_late_answer_brings_the_agent_back() {
        serving();
        ctrl.toggleMute();
        const call = refuse("timeout");
        tryCompare(ctrl, "volume", 40, 3000);
        call.late(state({ volume: 34, muted: true }));
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 34);
        compare(ctrl.muted, true);
    }

    function test_waiting_calls_are_not_lost() {
        serving();
        ctrl.toggleMute();
        ctrl.toggleMicMute();
        ctrl.setSink("b");
        ctrl.setVolume(70);
        wait(100);
        agent.go();
        compare(ctrl.usingAgent, false);
        tryVerify(function() { return started.length === 4; }, 5000, python());
        compare(python(), "toggle-mic, set-sink b, set-volume 70, status", "in order, without the one under way");
        tryCompare(ctrl, "volume", 40, 3000);
    }

    function test_night_light_signal() {
        serving();
        ctrl.toggleNightLight();
        compare(agent.members(), "ToggleNightLight");
        agent.say({ State: state({ volume: 44 }) });
        compare(ctrl.volume, 30, "held during a call");
        agent.calls.shift().done("{\"ok\":true,\"action\":\"toggle-nightlight\",\"enabled\":true}", "");
        compare(nightLight.count, 1);
        compare(nightLight.signalArguments[0][0], true);
        compare(ctrl.volume, 44);
        ctrl.toggleNightLight();
        agent.calls.shift().done("{\"ok\":false}", "");
        compare(nightLight.count, 1);
        compare(ctrl.usingAgent, true);
    }

    function test_agent_goes_during_a_call() {
        serving();
        ctrl.toggleMicMute();
        const call = agent.calls.shift();
        agent.go();
        tryCompare(ctrl, "volume", 40, 3000);
        compare(ctrl.micMuted, false, "the truth");
        compare(python(), "status");
        call.done(null, "org.freedesktop.DBus.Error.NoReply");
        wait(200);
        compare(python(), "status");
        agent.say({ Ready: true, State: state({ volume: 36 }) });
        compare(ctrl.volume, 36);
        // The restarted agent answers.
        ctrl.toggleMute();
        answer(state({ muted: true }));
        compare(ctrl.muted, true);
    }

    function test_late_python_answer_is_dropped() {
        tell("hold status");
        create();
        agent.absent = true;
        tryVerify(function() { return python() === "status"; }, 3000);
        agent.say({ Ready: true, State: state() });
        compare(ctrl.volume, 30);
        tell("release status");
        tryVerify(function() { return ctrl.pendingCommands.size === 0; }, 3000);
        compare(ctrl.volume, 30);
        compare(ctrl.usingAgent, true);
    }

    function test_late_python_night_light_is_told() {
        pythonServes();
        tell("hold toggle-nightlight");
        ctrl.toggleNightLight();
        agent.say({ Ready: true, State: state() });
        tell("release toggle-nightlight");
        tryCompare(nightLight, "count", 1, 3000);
        compare(ctrl.volume, 30);
    }

    function test_broken_document_data() {
        return [{ tag: "empty", state: "" }, { tag: "cut", state: "{\"ok\":tr" }, { tag: "list", state: "[]" },
            { tag: "null", state: "null" }, { tag: "without ok", state: "{\"volume\":3}" }];
    }

    function test_broken_document(data) {
        serving();
        agent.say({ State: data.state });
        compare(ctrl.usingAgent, false);
        tryCompare(ctrl, "volume", 40, 3000);
        agent.say({ State: state({ volume: 37 }) });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 37);
    }

    function test_agent_not_ready() {
        create();
        agent.say({ Ready: false, State: "" });
        tryCompare(ctrl, "volume", 40, 3000);
        agent.say({ State: state() });
        compare(ctrl.usingAgent, false);
        agent.say({ Ready: true });
        compare(ctrl.usingAgent, true);
        compare(ctrl.volume, 30);
    }

    function test_actions_before_anybody_is_known() {
        create();
        ctrl.toggleMute();
        compare(ctrl.muted, true);
        tryVerify(function() { return python() === "toggle-mute"; }, 3000);
        ctrl.refresh();
        wait(100);
        agent.say({ Ready: true, State: state({ muted: true }) });
        compare(ctrl.muted, true);
        wait(600);
        compare(python(), "toggle-mute");
    }

    function test_goes_with_calls_waiting() {
        serving();
        ctrl.toggleMute();
        ctrl.toggleMicMute();
        ctrl.setVolume(5);
        const call = agent.calls[0];
        ctrl.destroy();
        ctrl = null;
        wait(150);
        // AgentObject.qml does not answer the gone; this fake does, and nothing may happen.
        verify(call !== undefined);
        compare(python(), "");
    }

    // ---- the real AgentObject.qml ----

    function test_without_dbus_module() {
        const ctrl = create({ agentObjectUrl: Qt.resolvedUrl("fixture_NoDBusModule.qml") });
        tryCompare(ctrl, "volume", 40, 3000);
        compare(python(), "status");
    }

    function test_the_real_object() {
        controlDir = "/tmp/macosglass-test-audio";
        sh("rm -rf " + quoted(controlDir) + " && mkdir " + quoted(controlDir));
        startAgent({ audio: { Ready: true, State: state() }, dock: {},
            replies: { SetVolume: { value: state({ volume: 55 }), delay_ms: 50 } } });
        const ctrl = create({ agentObjectUrl: Qt.resolvedUrl("plasmoids/controlcenter/contents/ui/shared/AgentObject.qml") });
        tryCompare(ctrl, "usingAgent", true, 3000);
        compare(ctrl.volume, 30);
        ctrl.setVolume(54);
        tryCompare(ctrl, "volume", 55, 3000);
        compare(python(), "");
        // It fails, and is well again with the State from before.
        const failing = { audio: { Ready: true, State: state(), LastError: "no answer" }, dock: {},
            replies: { ToggleMute: { error: "org.freedesktop.DBus.Error.Failed" }, Status: { value: state() } } };
        updateAgent(failing);
        ctrl.toggleMute();
        tryCompare(ctrl, "volume", 40, 3000);
        compare(ctrl.usingAgent, false);
        failing.audio.LastError = "";
        updateAgent(failing);
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryCompare(ctrl, "volume", 30, 3000);
        compare(python(), "status");
        started = [];
        killAgent();
        tryCompare(ctrl, "volume", 40, 3000);
        compare(python(), "status");
        // An older agent: without this object.
        startAgent({ dock: { Ready: true } });
        wait(300);
        compare(ctrl.usingAgent, false);
        killAgent();
        sh("rm -rf " + quoted(controlDir));
    }
}
