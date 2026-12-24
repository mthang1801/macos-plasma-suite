import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager
import org.kde.plasma.plasma5support as Plasma5Support

// NotificationsController.qml with Plasma's real model, fed by real notifications on the private bus
// of the test runner, and the history served there by fake_agent.py --history. This is what the
// files about it share; each has to stay well under a minute.
TestCase {
    id: testCase
    when: windowShown

    readonly property string uiDir: "plasmoids/notifications/contents/ui/"
    readonly property string stageDir: decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, ""))
    readonly property double base: 1797977474000
    // Warnings that must not happen: of our files or from a script. The sandbox's own, about UPower
    // and rfkill, may.
    readonly property var ourWarnings:
        /plasmoids\/notifications|HistorySource|HistoryPager|PlasmaRows|TypeError|ReferenceError|Unable to assign|Binding loop|macosglass|No signal handler for/

    property string controlDir: ""
    property var control: ({})
    property var ctrl: null
    property QtObject plasma: null
    property var answers: new Map()      // notification id -> { log, pid }

    readonly property Component signalSpy: Component {
        SignalSpy {}
    }

    function i18n(text, a) { return String(text).replace("%1", a); }
    function i18np(singular, plural, count) { return String(count === 1 ? singular : plural).replace("%1", count); }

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

    // Sees what Plasma holds, apart from what the controller does with it.
    Component {
        id: plasmaComponent

        NotificationManager.Notifications {
            showNotifications: true
            showJobs: false
            showExpired: true
            showDismissed: false
            groupMode: NotificationManager.Notifications.GroupDisabled
            urgencies: NotificationManager.Notifications.LowUrgency
                | NotificationManager.Notifications.NormalUrgency
                | NotificationManager.Notifications.CriticalUrgency
        }
    }

    // ---- shell ----

    function quoted(text) {
        return "'" + String(text).replace(/'/g, "'\\''") + "'";
    }

    function sh(command, timeout) {
        const name = command + " #sh=" + (++shell.count);
        shell.connectSource(name);
        tryVerify(function() { return shell.results.has(name); }, timeout || 10000, "shell command did not finish: " + command);
        const result = shell.results.get(name);
        shell.results.delete(name);
        compare(result.code, 0, command + "\n" + result.out + result.err);
        return result.out;
    }

    function owned(name) {
        return sh("gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus"
            + " --method org.freedesktop.DBus.NameHasOwner " + name).indexOf("true") !== -1;
    }

    // ---- notifications ----

    // Returns the id. With actions, notify-send stays connected and writes the chosen one to a file.
    function send(app, summary, options) {
        const o = options || {};
        let command = "notify-send -p -t 0 -a " + quoted(app);
        if (o.replaces) command += " -r " + o.replaces;
        if (o.icon) command += " -i " + quoted(o.icon) + " -n " + quoted(o.icon);
        for (const hint in o.hints || {}) {
            command += " -h " + quoted("string:" + hint + ":" + o.hints[hint]);
        }
        for (const action of o.actions || []) {
            command += " -A " + quoted(action[0] + "=" + action[1]);
        }
        command += " " + quoted(summary) + " body";
        if (!o.actions) {
            return Number(sh(command));
        }
        const log = sh("mktemp").trim();
        const out = sh(command + " > " + quoted(log) + " 2>&1 < /dev/null & pid=$!; i=0; while [ ! -s " + quoted(log)
            + " ]; do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.05; done; head -n 1 " + quoted(log) + "; echo $pid")
            .trim().split("\n");
        answers.set(Number(out[0]), { log: log, pid: Number(out[1]) });
        return Number(out[0]);
    }

    function answer(id) {
        return sh("sed -n 2p " + quoted(answers.get(id).log)).trim();
    }

    function tryAnswer(id, expected) {
        for (let i = 0; i < 40 && answer(id) !== expected; ++i) {
            wait(50);
        }
        compare(answer(id), expected, "action heard by the sender of " + id);
    }

    // `count` notifications of as many applications, each with a body of `length` characters.
    function flood(count, length) {
        const script = [
            "import sys",
            "from gi.repository import Gio, GLib",
            "bus = Gio.bus_get_sync(Gio.BusType.SESSION)",
            "name = 'org.freedesktop.Notifications'",
            "for n in range(int(sys.argv[1])):",
            "    body = (('%d ' % n) + 'x' * int(sys.argv[2]))[:int(sys.argv[2])]",
            "    args = ('app%d' % n, 0, '', 's%d' % n, body, [], {}, 0)",
            "    bus.call_sync(name, '/org/freedesktop/Notifications', name, 'Notify',",
            "                  GLib.Variant('(susssasa{sv}i)', args), None, Gio.DBusCallFlags.NONE, 5000, None)"
        ].join("\n");
        sh("python3 -B -c " + quoted(script) + " " + count + " " + length, 60000);
        tryVerify(function() { return plasma.count === count; }, 30000, "Plasma holds " + plasma.count);
    }

    function plasmaData(row, role) {
        return plasma.data(plasma.index(row, 0), role);
    }

    function plasmaSummaries() {
        const found = [];
        for (let row = 0; row < plasma.count; ++row) {
            found.push(String(plasmaData(row, NotificationManager.Notifications.SummaryRole)));
        }
        return found.sort().join();
    }

    function plasmaRow(id) {
        for (let row = 0; row < plasma.count; ++row) {
            if (plasmaData(row, NotificationManager.Notifications.IdRole) === id) {
                return row;
            }
        }
        return -1;
    }

    function closeAll() {
        for (let row = plasma.count - 1; row >= 0; --row) {
            plasma.close(plasma.index(row, 0));
        }
        tryVerify(function() { return plasma.count === 0; }, 5000, "notifications left over from a test");
    }

    // ---- the fake agent ----

    function writeControl(fields) {
        control = Object.assign({}, control, fields, { seq: (control.seq || 0) + 1 });
        const path = quoted(controlDir + "/agent.json");
        sh("printf '%s' " + quoted(JSON.stringify(control)) + " > " + path + ".new && mv " + path + ".new " + path);
    }

    function startAgent(fields) {
        control = { seq: control.seq || 0, data: control.data || 0 };
        writeControl(Object.assign({ data: control.data + 1 }, fields || {}));
        const d = quoted(controlDir);
        sh("rm -f " + d + "/agent.pid " + d + "/agent.log; python3 -B " + quoted(stageDir + "fake_agent.py")
            + " --history " + d + " > " + d + "/agent.out 2>&1 & i=0; while [ ! -s " + d + "/agent.pid ]; do i=$((i+1));"
            + " if [ $i -gt 100 ]; then cat " + d + "/agent.out; exit 1; fi; sleep 0.05; done");
    }

    function updateAgent(fields) {
        writeControl(fields);
        const d = quoted(controlDir);
        sh("kill -HUP $(cat " + d + "/agent.pid); i=0; while [ \"$(cat " + d + "/agent.seq)\" != " + control.seq
            + " ]; do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.05; done");
    }

    // The agent's history now holds these.
    function store(messages) {
        updateAgent({ data: control.data + 1, messages: messages });
    }

    function killAgent() {
        const d = quoted(controlDir);
        sh("if [ -s " + d + "/agent.pid ]; then kill $(cat " + d + "/agent.pid) 2>/dev/null; rm -f " + d
            + "/agent.pid; i=0; while gdbus call --session --dest org.freedesktop.DBus --object-path"
            + " /org/freedesktop/DBus --method org.freedesktop.DBus.NameHasOwner org.macosglass.Agent | grep -q true;"
            + " do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.02; done; fi; true");
    }

    function calls(member) {
        return sh("cat " + quoted(controlDir + "/agent.log") + " 2>/dev/null; true").split("\n")
            .filter(function(line) { return line === member || line.startsWith(member + " "); });
    }

    // A message of the history; `number` is Plasma's, 0 when Plasma does not have it.
    function message(id, number, app, extra) {
        return Object.assign({ id: id, plasmaId: number, app: app + "\n", appName: app, desktopEntry: "",
            icon: "agent-icon", summary: "stored " + id, body: "text " + id, critical: false,
            timeMs: base + id * 1000, createdMs: base + id * 1000 }, extra || {});
    }

    // ---- the controller ----

    function createController(props) {
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationsController.qml"));
        verify(comp.status === Component.Ready, "controller does not load: " + comp.errorString());
        const made = createTemporaryObject(comp, testCase, Object.assign(
            { showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false }, props || {}));
        verify(made !== null, "controller was not created");
        verify(made.usesHistory !== undefined, "NotificationsController has no usesHistory: the history is missing");
        return made;
    }

    // With the history in use and the panel closed.
    function historyController(props) {
        const made = createController(props);
        tryVerify(function() { return made.usesHistory; }, 5000, "the history is not used");
        return made;
    }

    function open(made) {
        made.panelOpen = true;
        tryVerify(function() { return !made.loading; }, 5000, "no answer");
    }

    function rows() {
        return ctrl.readRows();
    }

    function row(key) {
        return rows().find(function(each) { return each.key === key; });
    }

    function keys() {
        return rows().map(function(each) { return each.key; }).join();
    }

    function summaries() {
        return rows().filter(function(each) { return !each.isGroup; })
            .map(function(each) { return each.summary; }).sort().join();
    }

    // Plasma knows no desktop entry for a sender that gives one ending in ".desktop"; the agent takes
    // the ending off, and keys the message by the entry. The Center builds the same key from the hint.
    function sendSuffixed(summary, actions) {
        const options = { hints: { "desktop-entry": "org.kde.dolphin.desktop" } };
        if (actions) {
            options.actions = [["default", "Open"], ["reply", "Reply"]];
        }
        const id = send("Dolphin", summary, options);
        compare(String(plasmaData(plasmaRow(id), NotificationManager.Notifications.DesktopEntryRole) || ""), "",
            "Plasma knows the entry: this test shows nothing");
        return id;
    }

    function dolphin(id, number, origin) {
        return message(id, number, "Dolphin",
            { app: "org.kde.dolphin\n" + (origin || ""), desktopEntry: "org.kde.dolphin" });
    }

    // The history's groups as the agent has them now: "app|origin=count".
    function groups() {
        let found = null;
        ctrl.historySource.listGroups(500, function(answer) { found = answer; });
        tryVerify(function() { return found !== null; }, 3000, "no groups");
        return found.groups.map(function(group) { return group.app.replace("\n", "|") + "=" + group.count; })
            .sort().join();
    }

    // ---- the filling-in ----

    // The numbers of each "Missing" and "Add" the agent got.
    function asked() {
        return calls("Missing").map(function(line) { return JSON.parse(line.slice(8)); });
    }

    function added() {
        return calls("Add").map(function(line) { return JSON.parse(line.slice(4))[0]; });
    }

    function filled() {
        tryVerify(function() { return ctrl.filling === false; }, 10000, "the filling-in does not end");
    }

    function initTestCase() {
        verify(!owned("org.macosglass.Agent"), "an agent is on this bus: run these tests on a private bus");
        verify(!owned("org.freedesktop.Notifications"),
            "another process serves notifications on this bus: run these tests on a private bus");
        controlDir = sh("mktemp -d /tmp/macosglass-test-history.XXXXXX").trim();
        verify(controlDir.startsWith("/tmp/macosglass-test-history."));
        plasma = plasmaComponent.createObject(testCase);
    }

    function cleanup() {
        killAgent();
        // What the fake remembers over a restart.
        sh("rm -f " + quoted(controlDir + "/hidden.json"));
        ctrl = null;
        closeAll();
        for (const sender of answers.values()) {
            sh("rm -f " + quoted(sender.log));
        }
        answers.clear();
    }

    function cleanupTestCase() {
        if (controlDir !== "") {
            sh("rm -r -- " + quoted(controlDir));
        }
    }
}
