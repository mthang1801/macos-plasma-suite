import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support

// What the tests of the agent's Audio1 and Dock1 objects share: a shell, and every command the
// executable engine really starts.
TestCase {
    id: testCase

    readonly property string stageDir: decodeURIComponent(Qt.resolvedUrl(".").toString().replace(/^file:\/\//, ""))
    readonly property var ourWarnings:
        /plasmoids\/|AgentObject|AgentLink|TypeError|ReferenceError|Unable to assign|Binding loop|macosglass|No signal handler for/
    property string controlDir: ""
    property int agentSeq: 0
    // The commands that contain `watched`, in the order they started.
    property string watched: ""
    property var started: []

    Plasma5Support.DataSource {
        id: observer
        engine: "executable"
        connectedSources: []
        property var live: new Set()
        onSourceAdded: function(sourceName) {
            if (testCase.watched.length > 0 && sourceName.indexOf(testCase.watched) !== -1 && !live.has(sourceName)) {
                live.add(sourceName);
                testCase.started.push(sourceName);
            }
        }
        onSourceRemoved: function(sourceName) { live.delete(sourceName); }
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

    function linesOf(file) {
        const text = sh("cat " + quoted(controlDir + "/" + file) + " 2>/dev/null; true").trim();
        return text.length > 0 ? text.split("\n") : [];
    }

    // ---- fake_agent.py --objects ----

    function startAgent(control) {
        control.seq = ++agentSeq;
        put("agent.json", JSON.stringify(control));
        const d = quoted(controlDir);
        sh("rm -f " + d + "/agent.pid; python3 -B " + quoted(stageDir + "fake_agent.py") + " --objects " + d
            + " > " + d + "/agent.out 2>&1 & i=0; while [ ! -s " + d + "/agent.pid ]; do i=$((i+1));"
            + " if [ $i -gt 100 ]; then cat " + d + "/agent.out; exit 1; fi; sleep 0.05; done");
    }

    function updateAgent(control) {
        control.seq = ++agentSeq;
        put("agent.json", JSON.stringify(control));
        const d = quoted(controlDir);
        sh("kill -HUP $(cat " + d + "/agent.pid); i=0; while [ \"$(cat " + d + "/agent.seq)\" != " + agentSeq
            + " ]; do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.05; done");
    }

    function killAgent() {
        const d = quoted(controlDir);
        sh("if [ -s " + d + "/agent.pid ]; then kill -KILL $(cat " + d + "/agent.pid) 2>/dev/null;"
            + " rm -f " + d + "/agent.pid; fi; true");
    }
}
