import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support
// stage.sh: a copy of the widget whose Python probe is stub_system_services_probe.py.
import "probe_stub/contents/ui/shared/CommandSlots.js" as CommandSlots

// What the controller must offer to these tests, besides what it offers today:
//   property Component agentSourceComponent  what its Loader loads (default: AgentServicesSource.qml)
//   readonly property bool usingAgent
//   property var clock                       function returning the current Date
TestCase {
    id: testCase
    name: "SystemServicesController"

    readonly property string stageDir: decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, ""))
    readonly property string uiDir: stageDir + "probe_stub/contents/ui"
    readonly property string controlDir: "/tmp/macosglass-test-services"

    property QtObject fake: null
    property int fakesAlive: 0
    property var fakeNow: new Date(2026, 11, 22, 10, 0)
    property var controllers: []
    property int agentSeq: 0
    property bool realSourceFound: false

    // Stands in for AgentServicesSource.qml.
    Component {
        id: fakeSource

        QtObject {
            property bool registered: true
            property bool ready: false
            property string state: ""
            property int refreshCount: 0
            signal lost()
            function refresh() { refreshCount += 1; }
            Component.onCompleted: {
                testCase.fake = this;
                testCase.fakesAlive += 1;
            }
            Component.onDestruction: testCase.fakesAlive -= 1
        }
    }

    // Sees every command the engine really starts, whoever asked for it. The signals arrive on the next
    // turn of the event loop, and sourceAdded comes twice for one start.
    Plasma5Support.DataSource {
        id: observer
        engine: "executable"
        connectedSources: []
        property int probeStarts: 0
        property var liveProbes: new Set()
        onSourceAdded: function(sourceName) {
            if (sourceName.indexOf("system_services_probe.py") !== -1 && !liveProbes.has(sourceName)) {
                probeStarts += 1;
                liveProbes.add(sourceName);
            }
        }
        onSourceRemoved: function(sourceName) { liveProbes.delete(sourceName); }
    }

    Plasma5Support.DataSource {
        id: shell
        engine: "executable"
        connectedSources: []
        property var results: new Map()
        property int count: 0
        onNewData: function(sourceName, data) {
            results.set(sourceName, { code: data["exit code"], out: String(data.stdout), err: String(data.stderr) });
            disconnectSource(sourceName);
        }
    }

    // ---- shell, probe stub and fake service ----

    function quoted(text) {
        return "'" + String(text).replace(/'/g, "'\\''") + "'";
    }

    function sh(command) {
        const name = command + " #sh=" + (++shell.count);
        shell.connectSource(name);
        tryVerify(function() { return shell.results.has(name); }, 10000, "shell command did not finish: " + command);
        const result = shell.results.get(name);
        shell.results.delete(name);
        compare(result.code, 0, command + "\n" + result.out + result.err);
        return result.out;
    }

    function put(file, text) {
        const path = quoted(controlDir + "/" + file);
        sh("printf '%s' " + quoted(text) + " > " + path + ".new && mv " + path + ".new " + path);
    }

    function lineCount(file, line) {
        const text = sh("cat " + quoted(controlDir + "/" + file) + " 2>/dev/null; true");
        return text.split("\n").filter(function(l) { return l === line; }).length;
    }

    function writeAgentControl(control) {
        control.seq = ++agentSeq;
        put("agent.json", JSON.stringify(control));
    }

    function startAgent(control) {
        writeAgentControl(control);
        const d = quoted(controlDir);
        sh("rm -f " + d + "/agent.pid; python3 -B " + quoted(stageDir + "fake_agent.py") + " " + d
            + " > " + d + "/agent.out 2>&1 & i=0; while [ ! -s " + d + "/agent.pid ]; do i=$((i+1));"
            + " if [ $i -gt 100 ]; then cat " + d + "/agent.out; exit 1; fi; sleep 0.05; done");
    }

    function updateAgent(control) {
        writeAgentControl(control);
        const d = quoted(controlDir);
        sh("kill -HUP $(cat " + d + "/agent.pid); i=0; while [ \"$(cat " + d + "/agent.seq)\" != " + agentSeq
            + " ]; do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.05; done");
    }

    function killAgent() {
        const d = quoted(controlDir);
        sh("if [ -s " + d + "/agent.pid ]; then kill -KILL $(cat " + d + "/agent.pid) 2>/dev/null;"
            + " rm -f " + d + "/agent.pid; fi; true");
    }

    function matchRules() {
        return Number(sh("python3 -B " + quoted(stageDir + "fake_agent.py") + " --match-rules"));
    }

    // ---- documents, as system_services_probe.py prints them ----

    function service(category, app) {
        const labels = { camera: "Camera", microphone: "Microphone", inhibition: "Preventing Sleep" };
        const colors = { camera: "#30D158", microphone: "#FF9F0A", inhibition: "#0A84FF" };
        return {
            id: "pw:" + category + ":" + app, category: category, categoryLabel: labels[category],
            appName: app, detail: app + " detail", color: colors[category], active: true
        };
    }

    function document(services, nightLight) {
        const first = services.length > 0 ? services[0] : null;
        return JSON.stringify({
            ok: true,
            dotCategory: first ? first.category : "none",
            dotColor: first ? first.color : "transparent",
            pillLabel: services.length === 1 ? first.appName + " · " + first.categoryLabel
                : (services.length > 1 ? "System Services (" + services.length + ")" : "System Services"),
            activeCount: services.length,
            nightLight: nightLight || { available: false, enabled: false, running: false, inhibited: false, temperature: 6500 },
            services: services
        });
    }

    function idle() { return document([]); }
    function mic(app) { return document([service("microphone", app)]); }
    function camera(app) { return document([service("camera", app)]); }

    function appNames(ctrl) {
        return ctrl.activeServices.map(function(s) { return s.appName; }).join(",");
    }

    function recentOf(ctrl) {
        return ctrl.recentHistory.map(function(e) {
            return e.appName + " " + e.time + (e.activeNow ? " now" : "");
        }).sort().join(", ");
    }

    function at(hour) {
        fakeNow = new Date(2026, 11, 22, hour, 0);
    }

    // Every change of usingAgent from here on.
    function changesOf(ctrl) {
        const changes = [];
        ctrl.usingAgentChanged.connect(function() { changes.push(ctrl.usingAgent); });
        return changes;
    }

    // ---- controllers ----

    function createController(props) {
        const comp = Qt.createComponent(Qt.resolvedUrl("probe_stub/contents/ui/SystemServicesController.qml"));
        verify(comp.status === Component.Ready, "controller failed to load: " + comp.errorString());
        const ctrl = comp.createObject(testCase, props);
        verify(ctrl !== null, "controller failed to instantiate");
        controllers.push(ctrl);
        verify(ctrl.usingAgent !== undefined, "SystemServicesController has no usingAgent property: the agent path is missing");
        return ctrl;
    }

    // With the fake source, and returns once the probe of the applet start is over.
    function startController(extra) {
        const props = Object.assign({
            agentSourceComponent: fakeSource, pollEnabled: true, pollSeconds: 30,
            clock: function() { return testCase.fakeNow; }
        }, extra || {});
        const starts = observer.probeStarts;
        const ctrl = createController(props);
        settle();
        compare(observer.probeStarts - starts, 1, "the single probe at applet start");
        return ctrl;
    }

    // With the real AgentServicesSource.qml.
    function createRealController(extra) {
        if (!realSourceFound) {
            sh("test -f " + quoted(uiDir + "/AgentServicesSource.qml")
                + " || { echo AgentServicesSource.qml does not exist yet; exit 1; }");
            realSourceFound = true;
        }
        return createController(Object.assign({ pollEnabled: true, pollSeconds: 30 }, extra || {}));
    }

    function settle() {
        tryVerify(function() { return CommandSlots.trackedCount() === 0; }, 5000, "probe did not finish");
    }

    // One probe starts now, and no second one for a second notification.
    function verifyOneProbeSince(starts) {
        tryVerify(function() { return observer.probeStarts > starts; }, 500, "no probe at once");
        wait(100);
        compare(observer.probeStarts, starts + 1, "one probe, not one per notification");
    }

    function agentUp(state) {
        fake.registered = true;
        fake.state = state;
        fake.ready = true;
    }

    // The service name goes away.
    function agentGone() {
        fake.registered = false;
        fake.ready = false;
        fake.state = "";
    }

    function destroyControllers() {
        for (let i = 0; i < controllers.length; ++i) {
            if (controllers[i]) {
                controllers[i].destroy();
            }
        }
        controllers = [];
        wait(0);
    }

    function initTestCase() {
        sh("mkdir -p " + quoted(controlDir));
    }

    function init() {
        sh("cd " + quoted(controlDir) + " && rm -f probe.json probe.hold probe.log agent.log");
        fakeNow = new Date(2026, 11, 22, 10, 0);
        fake = null;
    }

    function cleanup() {
        sh("rm -f " + quoted(controlDir + "/probe.hold"));
        for (let i = 0; i < 250 && CommandSlots.trackedCount() > 0; ++i) {
            wait(20);
        }
        destroyControllers();
        killAgent();
    }

    // ---- with a fake source ----

    function test_agent_ready_starts_no_command() {
        const ctrl = startController({ pollSeconds: 1 });
        compare(ctrl.usingAgent, false);
        agentUp(idle());
        tryCompare(ctrl, "usingAgent", true, 1000);

        const starts = observer.probeStarts;
        const runs = lineCount("probe.log", "run");
        const refreshes = fake.refreshCount;
        ctrl.refreshNow();
        compare(fake.refreshCount, refreshes + 1, "refreshNow() calls refresh()");
        ctrl.popupOpen = true;
        verify(fake.refreshCount > refreshes + 1, "opening the popup refreshes through the agent");
        const asked = fake.refreshCount;
        // Longer than the 2 s timer interval: a window to prove that nothing starts.
        wait(2300);
        compare(fake.refreshCount, asked, "the background timer is still on");
        compare(observer.probeStarts, starts);
        compare(CommandSlots.trackedCount(), 0);
        compare(lineCount("probe.log", "run"), runs);
    }

    function test_agent_state_is_applied() {
        const services = [service("camera", "Cheese"), service("microphone", "Zoom"), service("inhibition", "Vlc")];
        const fixture = document(services, { available: true, enabled: true, running: true, inhibited: true, temperature: 4200 });
        const names = ["dotCategory", "dotColor", "pillLabel", "activeCount", "activeServices",
            "nightLightAvailable", "nightLightEnabled", "nightLightRunning", "nightLightInhibited",
            "nightLightTemperature", "recentHistory", "loading"];

        put("probe.json", fixture);
        const viaPython = startController();
        compare(viaPython.activeCount, 3, "the Python path read the fixture");

        sh("rm " + quoted(controlDir + "/probe.json"));
        const viaAgent = startController();
        compare(viaAgent.activeCount, 0);
        agentUp(fixture);
        tryCompare(viaAgent, "activeCount", 3, 1000);
        for (let i = 0; i < names.length; ++i) {
            compare(JSON.stringify(viaAgent[names[i]]), JSON.stringify(viaPython[names[i]]), names[i]);
        }

        fake.state = mic("Next");
        tryCompare(viaAgent, "pillLabel", "Next · Microphone", 1000);
    }

    function test_agent_lost() {
        const ctrl = startController({ pollSeconds: 1 });
        agentUp(camera("Cheese"));
        tryCompare(ctrl, "dotCategory", "camera", 1000);

        const starts = observer.probeStarts;
        agentGone();
        tryCompare(ctrl, "usingAgent", false, 500);
        verifyOneProbeSince(starts);
        tryCompare(ctrl, "dotCategory", "none", 3000, "stale 'camera in use'");
        compare(ctrl.activeCount, 0);
        tryVerify(function() { return observer.probeStarts >= starts + 2; }, 4000, "the timer does not run again");
    }

    function test_agent_returns() {
        const ctrl = startController({ pollSeconds: 1 });
        agentUp(mic("First"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        agentGone();
        tryCompare(ctrl, "usingAgent", false, 500);
        settle();

        agentUp(mic("Second"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "Second");
        settle();

        // lost() while the service is still registered: stay away until it registers again.
        let starts = observer.probeStarts;
        fake.lost();
        tryCompare(ctrl, "usingAgent", false, 500);
        verifyOneProbeSince(starts);
        settle();
        fake.state = mic("Ignored");
        wait(100);
        compare(ctrl.usingAgent, false);
        verify(appNames(ctrl) !== "Ignored");

        agentGone();
        agentUp(mic("Third"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "Third");
        settle();
        starts = observer.probeStarts;
        const asked = fake.refreshCount;
        wait(2300);
        compare(observer.probeStarts, starts, "the timer is off again");
        compare(fake.refreshCount, asked, "the timer is off again");
    }

    function test_no_dbus_module() {
        const broken = Qt.createComponent(Qt.resolvedUrl("fixture_NoDBusModule.qml"));
        compare(broken.status, Component.Error, "the fixture must not load");
        put("probe.json", mic("FromPython"));
        const starts = observer.probeStarts;
        const ctrl = createController({ agentSourceComponent: broken, pollEnabled: true, pollSeconds: 1 });
        tryVerify(function() { return appNames(ctrl) === "FromPython"; }, 3000);
        compare(ctrl.usingAgent, false);
        tryVerify(function() { return observer.probeStarts >= starts + 2; }, 4000, "the timer does not run");
        settle();
        const before = observer.probeStarts;
        ctrl.refreshNow();
        tryCompare(observer, "probeStarts", before + 1, 500);

        const importers = sh("grep -rl org.kde.plasma.workspace.dbus " + quoted(uiDir) + " | sort; true").trim();
        compare(importers, uiDir + "/AgentServicesSource.qml\n" + uiDir + "/shared/AgentObject.qml",
            "the only files that import the D-Bus module, both loaded so that they may fail");
    }

    function test_broken_state_falls_back_data() {
        return [
            { tag: "not JSON", state: "{\"ok\": tru" },
            { tag: "ok false", state: "{\"ok\":false,\"services\":[],\"activeCount\":0}" },
            { tag: "empty", state: "" }
        ];
    }

    function test_broken_state_falls_back(data) {
        const ctrl = startController();
        agentUp(mic("Good"));
        tryCompare(ctrl, "usingAgent", true, 1000);

        const starts = observer.probeStarts;
        fake.state = data.state;
        tryCompare(ctrl, "usingAgent", false, 500);
        verifyOneProbeSince(starts);
        settle();
        fake.state = mic("StillAway");
        wait(100);
        compare(ctrl.usingAgent, false, "only a new registration brings the agent back");
        verify(appNames(ctrl) !== "StillAway");

        agentGone();
        agentUp(mic("Again"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "Again");
    }

    function test_late_probe_answer_ignored_after_switch() {
        put("probe.json", camera("LatePython"));
        put("probe.hold", "");
        const ctrl = createController({ agentSourceComponent: fakeSource, pollEnabled: true, pollSeconds: 30 });
        compare(CommandSlots.trackedCount(), 1, "the start probe is waiting");
        agentUp(mic("Agent"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "Agent");

        sh("rm " + quoted(controlDir + "/probe.hold"));
        settle();
        compare(lineCount("probe.log", "answered"), 1, "the probe did answer");
        compare(observer.liveProbes.size, 0, "the late source is disconnected");
        compare(appNames(ctrl), "Agent");
        compare(ctrl.dotCategory, "microphone");
        compare(ctrl.loading, false);
    }

    function test_poll_disabled_keeps_quiet_data() {
        return [
            { tag: "pollEnabled false", props: { pollEnabled: false, pollSeconds: 1 } },
            { tag: "pollSeconds 0", props: { pollEnabled: true, pollSeconds: 0 } }
        ];
    }

    function test_poll_disabled_keeps_quiet(data) {
        const ctrl = startController(data.props);
        const starts = observer.probeStarts;
        agentUp(mic("Quiet"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        fake.state = camera("Quiet");
        wait(100);
        compare(ctrl.activeCount, 0, "not applied while nobody wants updates");
        compare(ctrl.dotCategory, "none");

        agentGone();
        tryCompare(ctrl, "usingAgent", false, 500);
        wait(200);
        compare(observer.probeStarts, starts, "losing the agent starts no probe");
        compare(CommandSlots.trackedCount(), 0);
    }

    function test_reopen_applies_current_state() {
        const ctrl = startController({ pollEnabled: false });
        const starts = observer.probeStarts;
        agentUp(mic("A"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "");

        ctrl.popupOpen = true;
        compare(appNames(ctrl), "A", "applied when the popup opens");
        ctrl.popupOpen = false;
        fake.state = mic("B");
        wait(100);
        compare(appNames(ctrl), "A");
        ctrl.popupOpen = true;
        compare(appNames(ctrl), "B", "the agent sends nothing again, so the controller must apply it");

        ctrl.popupOpen = false;
        fake.state = mic("C");
        ctrl.pollEnabled = true;
        compare(appNames(ctrl), "C", "applied when background updates are switched on");
        wait(100);
        compare(observer.probeStarts, starts);
    }

    function test_loading_cleared_on_takeover() {
        put("probe.hold", "");
        const ctrl = createController({ agentSourceComponent: fakeSource, pollEnabled: true, pollSeconds: 30 });
        compare(ctrl.loading, true);
        agentUp(idle());
        tryCompare(ctrl, "loading", false, 1000);
        compare(CommandSlots.trackedCount(), 1, "cleared by the takeover, not by the probe");
    }

    // "Popup open only": the agent answers before the probe of the applet start does, and that
    // probe's answer is then ignored. The first document has to take its place.
    function test_start_values_when_agent_beats_the_probe_data() {
        return [
            { tag: "pollSeconds 0", props: { pollEnabled: true, pollSeconds: 0 } },
            { tag: "pollEnabled false", props: { pollEnabled: false, pollSeconds: 30 } }
        ];
    }

    function test_start_values_when_agent_beats_the_probe(data) {
        put("probe.hold", "");
        put("probe.json", mic("LatePython"));
        const ctrl = createController(Object.assign({ agentSourceComponent: fakeSource }, data.props));
        agentUp(camera("AtStart"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "AtStart");
        compare(ctrl.dotCategory, "camera");
        compare(ctrl.loading, false);

        fake.state = mic("Later");
        wait(100);
        compare(appNames(ctrl), "AtStart", "only the one document that stands in for the start probe");

        sh("rm " + quoted(controlDir + "/probe.hold"));
        settle();
        compare(appNames(ctrl), "AtStart");
    }

    function test_recent_time_survives_a_new_agent() {
        const ctrl = startController({ pollSeconds: 30 });
        agentUp(document([service("microphone", "A")]));
        tryCompare(ctrl, "activeCount", 1, 1000);
        fakeNow = new Date(2026, 11, 22, 10, 5);
        agentGone();
        tryCompare(ctrl, "usingAgent", false, 500);
        compare(ctrl.recentHistory[0].time, "10:05");

        // A ended while nobody watched: when the agent is back, that is not "just now".
        fakeNow = new Date(2026, 11, 22, 11, 0);
        agentUp(idle());
        tryCompare(ctrl, "activeCount", 0, 1000);
        compare(ctrl.recentHistory[0].time, "10:05");
        compare(ctrl.recentHistory[0].activeNow, false);
    }

    function test_recent_time_is_the_end() {
        const ctrl = startController();
        function recent() {
            return ctrl.recentHistory.map(function(e) {
                return e.appName + " " + e.time + (e.activeNow ? " now" : "");
            }).sort().join(", ");
        }

        agentUp(document([service("microphone", "A"), service("camera", "B")]));
        tryCompare(ctrl, "activeCount", 2, 1000);
        compare(recent(), "A 10:00 now, B 10:00 now");

        fakeNow = new Date(2026, 11, 22, 11, 0);
        fake.state = document([service("camera", "B")]);
        tryCompare(ctrl, "activeCount", 1, 1000);
        compare(recent(), "A 11:00, B 11:00 now");

        fakeNow = new Date(2026, 11, 22, 12, 0);
        fake.state = idle();
        tryCompare(ctrl, "activeCount", 0, 1000);
        compare(recent(), "A 11:00, B 12:00");
    }

    function test_loss_stamps_active_entries_data() {
        return [
            { tag: "service gone", lose: function() { agentGone(); } },
            { tag: "no answer", lose: function() { fake.lost(); } },
            { tag: "broken state", lose: function() { fake.state = "{"; } }
        ];
    }

    function test_loss_stamps_active_entries(data) {
        const ctrl = startController();
        agentUp(mic("A"));
        tryCompare(ctrl, "activeCount", 1, 1000);
        at(11);
        data.lose();
        tryVerify(function() { return recentOf(ctrl) === "A 11:00"; }, 3000, recentOf(ctrl));
    }

    function test_reopen_does_not_stamp() {
        const ctrl = startController({ pollEnabled: false });
        agentUp(mic("A"));
        ctrl.popupOpen = true;
        tryVerify(function() { return recentOf(ctrl) === "A 10:00 now"; }, 1000);
        ctrl.popupOpen = false;
        fake.state = idle();
        at(11);
        ctrl.popupOpen = true;
        compare(recentOf(ctrl), "A 10:00", "nobody knows when A ended");
        fake.state = mic("B");
        compare(recentOf(ctrl), "A 10:00, B 11:00 now");
        at(12);
        fake.state = idle();
        compare(recentOf(ctrl), "A 10:00, B 12:00", "updates are applied again, so the end is known");

        fake.state = mic("C");
        ctrl.popupOpen = false;
        at(13);
        agentGone();
        compare(recentOf(ctrl), "A 10:00, B 12:00, C 12:00 now", "lost while nobody watched");
    }

    function test_takeover_after_a_gap_does_not_stamp() {
        put("probe.json", mic("P"));
        const ctrl = startController({ pollEnabled: false });
        compare(recentOf(ctrl), "P 10:00 now", "the probe at applet start");
        at(11);
        agentUp(idle());
        ctrl.popupOpen = true;
        tryVerify(function() { return recentOf(ctrl) === "P 10:00"; }, 1000, recentOf(ctrl));
    }

    function test_never_flickers_at_takeover_data() {
        return [
            { tag: "ready before its state", first: "", becomes: [true] },
            { tag: "ready with a broken state", first: "{", becomes: [] }
        ];
    }

    function test_never_flickers_at_takeover(data) {
        const ctrl = startController();
        const changes = changesOf(ctrl);
        const starts = observer.probeStarts;
        fake.state = data.first;
        fake.ready = true;
        wait(100);
        compare(ctrl.usingAgent, false);
        fake.state = mic("Then");
        wait(100);
        compare(JSON.stringify(changes), JSON.stringify(data.becomes));
        compare(observer.probeStarts, starts, "nothing was taken over, so nothing is lost");
    }

    function test_closing_stamps_active_entries() {
        const ctrl = startController({ pollEnabled: false });
        agentUp(mic("A"));
        ctrl.popupOpen = true;
        compare(recentOf(ctrl), "A 10:00 now");
        fakeNow = new Date(2026, 11, 22, 10, 30);
        ctrl.popupOpen = false;
        fakeNow = new Date(2026, 11, 22, 10, 35);
        fake.state = idle();
        at(11);
        ctrl.popupOpen = true;
        compare(recentOf(ctrl), "A 10:30", "A was last known active when the popup closed");
    }

    function test_rejection_lasts_until_registered_again_data() {
        return [
            { tag: "no answer", lose: function() { fake.lost(); } },
            { tag: "broken state", lose: function() { fake.state = "{"; } }
        ];
    }

    function test_rejection_lasts_until_registered_again(data) {
        const ctrl = startController();
        agentUp(mic("A"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        data.lose();
        tryCompare(ctrl, "usingAgent", false, 500);
        settle();

        fake.ready = false;
        fake.state = "";
        fake.state = mic("Toggled");
        fake.ready = true;
        wait(100);
        compare(ctrl.usingAgent, false, "Ready toggled while the name stayed registered");

        agentGone();
        agentUp(mic("Back"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        compare(appNames(ctrl), "Back");
    }

    // The source's properties do not change at one moment: "ready" may still be true.
    function test_unregistered_source_is_not_used() {
        const ctrl = startController();
        agentUp(mic("A"));
        tryCompare(ctrl, "usingAgent", true, 1000);
        fake.lost();
        tryCompare(ctrl, "usingAgent", false, 500);
        settle();
        const changes = changesOf(ctrl);
        fake.registered = false;
        wait(100);
        compare(JSON.stringify(changes), "[]", "a rejected agent was taken again while it was leaving");
    }

    function test_one_history_change_per_document() {
        const ctrl = startController({ pollEnabled: false });
        ctrl.popupOpen = true;
        settle();
        let changes = 0;
        ctrl.recentHistoryChanged.connect(function() { changes += 1; });

        agentUp(mic("A"));
        compare(changes, 1);
        fake.state = camera("B"); // A ends here
        compare(changes, 2, "one assignment per document");
        fake.state = idle();
        compare(changes, 3);
        ctrl.popupOpen = false;
        compare(changes, 3, "nothing is active, so there is nothing to stamp");
    }

    function test_loss_without_active_entries_changes_no_history() {
        const ctrl = startController();
        agentUp(mic("A"));
        fake.state = idle();
        compare(ctrl.activeCount, 0);
        let changes = 0;
        ctrl.recentHistoryChanged.connect(function() { changes += 1; });
        put("probe.hold", ""); // so that only the loss itself is seen
        agentGone();
        wait(100);
        compare(ctrl.usingAgent, false);
        compare(changes, 0);
    }

    // Reopening applies the document the controller already has; it does not read it again.
    function test_document_is_parsed_once() {
        const ctrl = startController({ pollEnabled: false });
        ctrl.popupOpen = true;
        agentUp(mic("A"));
        const list = ctrl.activeServices;
        compare(list.length, 1);
        ctrl.popupOpen = false;
        ctrl.popupOpen = true;
        verify(ctrl.activeServices === list, "the same document was parsed again");
    }

    // What the controller offers: what it offered before the agent, and three additions.
    function test_public_properties() {
        const plain = Qt.createQmlObject("import QtQuick; Item {}", testCase);
        const ctrl = startController();
        const inherited = {};
        for (const name in plain) {
            inherited[name] = true;
        }
        const own = [];
        for (const name in ctrl) {
            if (!inherited[name] && typeof ctrl[name] !== "function") {
                own.push(name);
            }
        }
        plain.destroy();
        const before = ["activeCount", "activeServices", "dotCategory", "dotColor", "latestSeq", "loading",
            "nightLightAvailable", "nightLightEnabled", "nightLightInhibited", "nightLightRunning",
            "nightLightTemperature", "pendingCommands", "pillLabel", "pollEnabled", "pollSeconds",
            "popupOpen", "probePath", "recentHistory", "reqSeq"];
        compare(own.sort().join(" "), before.concat(["agentSourceComponent", "usingAgent"]).sort().join(" "));
        compare(typeof ctrl.clock, "function");
    }

    // ---- with the real AgentServicesSource.qml and a service on the private bus ----

    // A var holds a strong reference, so garbage collection cannot make this pass: only being a
    // child of the controller destroys the component.
    property var keptComponent: null

    function test_source_component_belongs_to_the_controller() {
        const ctrl = createRealController({ pollEnabled: false });
        keptComponent = ctrl.agentSourceComponent;
        compare(keptComponent.status, Component.Ready);
        // The Loader takes what it shows down with it, parent or not, so it is given something else.
        ctrl.agentSourceComponent = fakeSource;
        settle();
        destroyControllers();
        gc();
        tryVerify(function() { return !keptComponent || keptComponent.status === undefined; }, 1000,
                  "the component outlives its controller");
    }

    function createSource() {
        const comp = Qt.createComponent(Qt.resolvedUrl("probe_stub/contents/ui/AgentServicesSource.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        return comp.createObject(testCase);
    }

    function test_unregistration_is_not_a_lost_answer() {
        startAgent({ ready: true, state: mic("A"), refresh: "hang" });
        const source = createSource();
        tryCompare(source, "ready", true, 3000);
        let lost = 0;
        source.lost.connect(function() { lost += 1; });
        source.refresh();
        tryVerify(function() { return lineCount("agent.log", "refresh") === 1; }, 2000);
        killAgent();
        tryCompare(source, "ready", false, 3000);
        // Longer than the 2.5 s limit of the call that will never be answered.
        wait(2700);
        compare(lost, 0, "the service going away was reported as a missing answer");
        compare(source.registered, false);
        source.destroy();
    }

    function test_rejected_agent_dies_quietly() {
        startAgent({ ready: true, state: mic("Mute"), refresh: "error" });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        ctrl.refreshNow();
        tryCompare(ctrl, "usingAgent", false, 1500);
        settle();
        const changes = changesOf(ctrl);
        killAgent();
        wait(300);
        compare(JSON.stringify(changes), "[]", "a rejected agent came back while it was leaving");
        startAgent({ ready: true, state: mic("Fresh") });
        tryCompare(ctrl, "usingAgent", true, 3000);
    }

    function test_waiting_refresh_ends_with_ready() {
        startAgent({ ready: true, state: mic("A"), refresh: "hang" });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        const changes = changesOf(ctrl);
        ctrl.refreshNow();
        tryVerify(function() { return lineCount("agent.log", "refresh") === 1; }, 2000);
        updateAgent({ ready: false, state: mic("A"), refresh: "hang" });
        tryCompare(ctrl, "usingAgent", false, 2000);
        updateAgent({ ready: true, state: mic("A"), refresh: "hang" });
        tryCompare(ctrl, "usingAgent", true, 2000);
        wait(2700);
        compare(JSON.stringify(changes), "[false,true]", "the limit of the old call rejected a healthy agent");
        ctrl.refreshNow();
        tryVerify(function() { return lineCount("agent.log", "refresh") === 2; }, 2000, "no new Refresh()");
    }

    function test_agent_starts_after_applet() {
        // No service yet: the applet must not log a D-Bus error for that (0 QWARN).
        failOnWarning(/ServiceUnknown/);
        const starts = observer.probeStarts;
        const ctrl = createRealController({ pollSeconds: 1 });
        settle();
        verify(observer.probeStarts > starts);
        compare(ctrl.usingAgent, false);

        startAgent({ ready: true, state: camera("Late") });
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryVerify(function() { return appNames(ctrl) === "Late"; }, 1000, "values were not read: " + appNames(ctrl));
        settle();
        const quiet = observer.probeStarts;
        ctrl.refreshNow();
        tryVerify(function() { return lineCount("agent.log", "refresh") === 1; }, 2000, "Refresh() did not reach the service");
        // Longer than the 2 s timer and than the 2.5 s limit of an answered Refresh().
        wait(2700);
        compare(observer.probeStarts, quiet, "no command while the agent serves");
        compare(ctrl.usingAgent, true, "an answered Refresh() counted as a timeout");
        compare(lineCount("agent.log", "refresh"), 1, "the background timer is still on");

        updateAgent({ ready: true, state: mic("Changed") });
        tryVerify(function() { return appNames(ctrl) === "Changed"; }, 2000, "the change signal was not followed");
    }

    function test_old_values_after_loss() {
        startAgent({ ready: true, state: mic("Old") });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryVerify(function() { return appNames(ctrl) === "Old"; }, 1000);
        settle();

        let seen = [];
        ctrl.activeServicesChanged.connect(function() { seen.push(appNames(ctrl)); });
        killAgent();
        tryCompare(ctrl, "usingAgent", false, 3000);
        tryVerify(function() { return ctrl.activeCount === 0; }, 3000, "stale values after the loss");
        settle();

        // Registered again but not ready: the cached Ready=true of the old service does not count.
        startAgent({ ready: false, state: mic("Second") });
        wait(400);
        compare(ctrl.usingAgent, false);
        updateAgent({ ready: true, state: mic("Second") });
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryVerify(function() { return appNames(ctrl) === "Second"; }, 1000);
        verify(seen.indexOf("Old") === -1, "the old value came back: " + seen.join(" | "));

        killAgent();
        tryCompare(ctrl, "usingAgent", false, 3000);
        tryVerify(function() { return ctrl.activeCount === 0; }, 3000);
        settle();
        seen = [];
        // The new values are slow to arrive: nothing cached may be used before they do.
        startAgent({ ready: true, state: mic("Third"), get_delay_ms: 1200 });
        wait(500);
        compare(ctrl.usingAgent, false, "used the agent before its values were read");
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryVerify(function() { return appNames(ctrl) === "Third"; }, 1000);
        verify(seen.indexOf("Second") === -1 && seen.indexOf("Old") === -1, "stale values: " + seen.join(" | "));
    }

    function test_refresh_timeout_falls_back() {
        // test_agent_starts_after_applet covers the answered Refresh().
        startAgent({ ready: true, state: mic("Hangs"), refresh: "hang" });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        const starts = observer.probeStarts;
        const changes = changesOf(ctrl);
        const began = Date.now();
        // main.qml asks twice when the popup opens; asking again must not move the limit.
        ctrl.refreshNow();
        ctrl.refreshNow();
        wait(1200);
        ctrl.refreshNow();
        tryCompare(ctrl, "usingAgent", false, 3000, "an unanswered Refresh() is ignored");
        const took = Date.now() - began;
        verify(took >= 2200 && took <= 3300, "gave up after " + took + " ms, not after 2.5 s");
        verifyOneProbeSince(starts);
        compare(JSON.stringify(changes), "[false]");
        compare(lineCount("agent.log", "refresh"), 1);
        settle();

        killAgent();
        wait(200);
        startAgent({ ready: true, state: mic("Back") });
        tryCompare(ctrl, "usingAgent", true, 3000);
        tryVerify(function() { return appNames(ctrl) === "Back"; }, 1000);
    }

    function test_refresh_error_falls_back() {
        startAgent({ ready: true, state: mic("Errs"), refresh: "error" });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        const starts = observer.probeStarts;
        ctrl.refreshNow();
        tryCompare(ctrl, "usingAgent", false, 1500, "an error reply is ignored");
        verifyOneProbeSince(starts);
    }

    function test_late_answer_is_ignored() {
        startAgent({ ready: true, state: mic("Slow"), refresh: "error", refresh_delay_ms: 7000 });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        ctrl.refreshNow();
        tryCompare(ctrl, "usingAgent", false, 3400);
        // The name is registered again, so the controller accepts the agent; the answer to the old
        // call is still on its way.
        updateAgent({ ready: true, state: mic("Slow"), registration: 1 });
        tryCompare(ctrl, "usingAgent", true, 2000);
        compare(lineCount("agent.log", "replied"), 0, "the old answer came too early for this test");
        tryVerify(function() { return lineCount("agent.log", "replied") === 1; }, 8000);
        wait(100);
        compare(ctrl.usingAgent, true, "a late answer counted");
    }

    function test_answer_after_destruction_is_ignored_data() {
        return [{ tag: "reply", how: "reply" }, { tag: "error", how: "error" }];
    }

    function test_answer_after_destruction_is_ignored(data) {
        failOnWarning(/.+/);
        startAgent({ ready: true, state: mic("Gone"), refresh: data.how, refresh_delay_ms: 400 });
        const ctrl = createRealController();
        tryCompare(ctrl, "usingAgent", true, 3000);
        settle();
        ctrl.refreshNow();
        const starts = observer.probeStarts;
        destroyControllers();
        tryVerify(function() { return lineCount("agent.log", "replied") === 1; }, 2000);
        wait(100);
        compare(observer.probeStarts, starts);
    }

    // Two screens have one controller each. Nothing may be logged while the service is absent,
    // appears, dies or restarts, and usingAgent changes once per real change.
    function test_two_screens_and_agent_restarts() {
        failOnWarning(/.+/);
        const screens = [createRealController(), createRealController()];
        settle();
        const changes = screens.map(changesOf);
        function both(test) { return function() { return screens.every(test); }; }

        startAgent({ ready: true, state: mic("One") });
        tryVerify(both(function(c) { return appNames(c) === "One"; }), 3000);
        settle();
        const starts = observer.probeStarts;
        // Nothing was asked, so no 2.5 s limit may be running.
        wait(2700);
        verify(screens[0].usingAgent && screens[1].usingAgent, "gave up on an agent it asked nothing");
        compare(observer.probeStarts, starts);

        killAgent();
        startAgent({ ready: true, state: mic("Two"), refresh: "hang" });
        tryVerify(both(function(c) { return appNames(c) === "Two"; }), 3000);
        compare(JSON.stringify(changes), "[[true,false,true],[true,false,true]]");
        settle();

        // Dies with a Refresh() unanswered, then again while its values are being read.
        screens[0].refreshNow();
        screens[1].refreshNow();
        tryVerify(function() { return lineCount("agent.log", "refresh") === 2; }, 2000);
        killAgent();
        tryVerify(both(function(c) { return !c.usingAgent; }), 3000);
        settle();
        put("agent.log", "");
        startAgent({ ready: true, state: mic("Never"), get_delay_ms: 1000 });
        tryVerify(function() { return lineCount("agent.log", "getall") === 2; }, 2000);
        killAgent();
        wait(300);
        compare(JSON.stringify(changes), "[[true,false,true,false],[true,false,true,false]]");
    }

    // ---- leaks ----

    function test_create_destroy_200() {
        startAgent({ ready: true, state: mic("Real") });
        // Half with the fake source (its objects can be counted), half with the real one (its
        // connections to the bus can be counted). Each controller runs the start probe.
        function cycle(fakes, reals) {
            for (let j = 0; j < fakes; ++j) {
                createController({ agentSourceComponent: fakeSource, pollEnabled: true, pollSeconds: 30 });
                if (j % 2 === 0) {
                    agentUp(mic("M"));
                }
            }
            const made = [];
            for (let j = 0; j < reals; ++j) {
                made.push(createRealController());
            }
            tryVerify(function() {
                return made.every(function(c) { return c.usingAgent; });
            }, 5000, "not every controller reached the agent");
            settle();
            compare(fakesAlive, fakes);
        }
        function destroyAll() {
            destroyControllers();
            tryCompare(testCase, "fakesAlive", 0, 1000, "source objects left");
        }
        cycle(0, 1);
        destroyAll();
        wait(100);
        const baseline = matchRules();
        cycle(10, 10);
        verify(matchRules() > baseline, "the counter does not see the controllers' subscriptions");
        destroyAll();
        for (let i = 1; i < 10; ++i) {
            cycle(10, 10);
            destroyAll();
        }
        let rules = matchRules();
        for (let t = 0; t < 40 && rules !== baseline; ++t) {
            wait(50);
            rules = matchRules();
        }
        compare(rules, baseline, "match rules left on the bus");
        compare(CommandSlots.trackedCount(), 0);
        compare(observer.liveProbes.size, 0);
    }
}
