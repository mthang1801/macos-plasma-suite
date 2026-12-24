import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared"
import "shared/AgentCommand.js" as AgentCommand
import "shared/CommandSlots.js" as CommandSlots

// Asks about the menus of applications, and tells KDE that there is a menu bar (`hold`). macosglass-agent
// does both; without it, or while it does not answer as it should, the Python bridge does.
//
// ask(kind, args, done): done comes once, later, with the answer or null.
//   toplevel, find-settings [service, path]     submenu [service, path, id]
//   search [service, path, text, limit]         trigger [service, path, id]
//   recent [limit]   actions [application]      launch [desktop file, action]   open [path]
Item {
    id: bridge

    visible: false

    property bool hold: false
    readonly property bool usingAgent: menuLink.ready && !doubted

    property url agentObjectUrl: Qt.resolvedUrl("shared/AgentObject.qml")
    property string scriptPath: decodeURIComponent(
        Qt.resolvedUrl("../code/appmenu_bridge.py").toString().replace(/^file:\/\//, "")
    )
    // The agent answers within 3.5 s, however slow the application is.
    property int questionLimit: 4000
    property int doubtMs: 30000
    // systemd starts the agent again after 2 s; no Python for so short a time.
    property int awayMs: 6000

    // The agent answered nothing, or nonsense: left alone for a while, or until there is a new one.
    property bool doubted: false
    property int owners: 0
    property string token: ""            // of the hold that the agent was asked for
    property int tokenCount: 0
    readonly property string holderToken: "tb-" + Date.now() + "-" + Math.floor(Math.random() * 1000000)

    // The Python process that holds the view, and the address of its HTTP server.
    property bool pythonHolds: false
    property bool releasing: false       // the end of the last one still runs, and knows only its token
    property int restarts: 0
    property int endpointTries: 0
    property int port: 0
    property string secret: ""

    property var early: []               // asked before it is known whether there is an agent
    property var running: new Map()      // command -> what to do with its output

    readonly property var questions: ({
        "toplevel": { member: "TopLevel", names: ["service", "path"] },
        "submenu": { member: "SubMenu", names: ["service", "path", "parentId"] },
        "search": { member: "Search", names: ["service", "path", "query", "limit"] },
        "find-settings": { member: "FindSettings", names: ["service", "path"] }
    })
    // `names`: this one only reads, so Python's server may be asked.
    readonly property var files: ({
        "recent": { command: "recent-items", names: ["limit"] },
        "actions": { command: "desktop-actions", names: ["ref"] },
        "launch": { command: "launch-action" },
        "open": { command: "open-path" }
    })
    // Errors that say that the call reached nobody or was turned away.
    readonly property var untouched: /\.(LimitsExceeded|ServiceUnknown|UnknownObject|UnknownMethod)$/

    function ask(kind, args, done) {
        if (early !== null) {
            early.push([kind, args, done]);
        } else if (questions[kind]) {
            question(kind, args, done);
        } else if (kind === "trigger") {
            click(args, done);
        } else {
            file(files[kind], kind, args, done);
        }
    }

    function question(kind, args, done) {
        const how = questions[kind];
        if (!usingAgent) {
            read(kind, how.names, args, done);
            return;
        }
        const owner = owners;
        const wrapped = args.map(function(arg, i) { return how.names[i] === "limit" ? Number(arg) : String(arg); });
        menuLink.call(how.member, wrapped, questionLimit, function(text, error) {
            const answer = parse(text);
            if (answer !== null) {
                done(answer);
                return;
            }
            if (text !== null || error === "timeout") {
                doubt(owner);
            }
            read(kind, how.names, args, done);
        });
    }

    // Sent once, whatever happens to it.
    function click(args, done) {
        if (!usingAgent) {
            script("trigger", args, done);
            return;
        }
        const owner = owners;
        menuLink.call("Trigger", args.map(String), questionLimit, function(text, error) {
            if (text === null && untouched.test(error)) {
                script("trigger", args, done);
                return;
            }
            const answer = parse(text);
            if (answer === null && (text !== null || error === "timeout")) {
                doubt(owner);
            }
            done(answer);
        });
    }

    function file(how, kind, args, done) {
        const program = String(toolsLink.values.Program || "");
        if (program.length > 0) {
            const words = quoted(args);
            run(AgentCommand.build(program, "menu " + kind + " " + words, scriptPath, how.command + " " + words), done);
        } else if (how.names) {
            read(how.command, how.names, args, done);
        } else {
            script(how.command, args, done);
        }
    }

    function parse(text) {
        try {
            const answer = JSON.parse(text);
            return answer && typeof answer === "object" && !Array.isArray(answer) ? answer : null;
        } catch (e) {
            return null;
        }
    }

    // ---- Python ----

    function quoted(args) {
        return args.map(AgentCommand.quote).join(" ");
    }

    // What changes nothing may be asked twice: of the server, and when that fails of the script.
    function read(command, names, args, done) {
        if (port === 0) {
            script(command, args, done);
            return;
        }
        const payload = {};
        names.forEach(function(name, i) { payload[name] = args[i]; });
        const request = new XMLHttpRequest();
        const limit = deadline.createObject(bridge);
        let open = true;
        const finish = function(answer) {
            if (!open) {
                return;
            }
            open = false;
            limit.stop();
            limit.destroy();
            if (answer !== null) {
                done(answer);
                return;
            }
            port = 0;
            endpointTries = 0;
            if (pythonHolds) {
                endpointTimer.restart();
            }
            script(command, args, done);
        };
        limit.triggered.connect(function() {
            finish(null);
            request.abort();
        });
        limit.interval = questionLimit;
        limit.start();
        request.onreadystatechange = function() {
            if (request.readyState === XMLHttpRequest.DONE) {
                finish(request.status === 200 ? parse(request.responseText) : null);
            }
        };
        request.open("POST", "http://127.0.0.1:" + port + "/" + command, true);
        request.setRequestHeader("Content-Type", "application/json");
        request.setRequestHeader("X-Bridge-Token", secret);
        request.send(JSON.stringify(payload));
    }

    function script(command, args, done) {
        run(AgentCommand.build("", "", scriptPath, command + " " + quoted(args)), done);
    }

    function run(command, done) {
        const name = CommandSlots.acquire(command, "req");
        running.set(name, done);
        engine.connectSource(name);
    }

    // ---- who holds the view ----

    function settle() {
        // Not usingAgent: in the handler of `ready` it can still have its last value.
        if (hold && menuLink.ready && !doubted) {
            if (token.length === 0) {
                takeWithAgent();
            }
            return;
        }
        letGo();
        if (!hold) {
            stopPython();
        } else if (early === null && !pythonHolds && !releasing && !awayTimer.running && !restartTimer.running) {
            startPython();
        }
    }

    // A new token each time: the agent never takes one again that was given back.
    function takeWithAgent() {
        tokenCount += 1;
        token = holderToken + "-" + tokenCount;
        const mine = token, owner = owners;
        menuLink.call("HoldView", [mine], questionLimit, function(text) {
            if (mine !== token) {
                return;
            }
            if (text === null) {
                doubt(owner);
            } else {
                stopPython();
            }
        });
    }

    function letGo() {
        if (token.length > 0 && menuLink.ready) {
            menuLink.call("ReleaseView", [token], questionLimit, function() {});
        }
        token = "";
    }

    function doubt(owner) {
        if (owner === owners && menuLink.ready) {
            doubted = true;
            doubtTimer.restart();
            settle();
        }
    }

    function startPython() {
        pythonHolds = true;
        endpointTries = 0;
        holder.connectSource(holder.command);
        endpointTimer.restart();
    }

    function stopPython() {
        restartTimer.stop();
        endpointTimer.stop();
        restarts = 0;
        port = 0;
        if (pythonHolds) {
            pythonHolds = false;
            holder.disconnectSource(holder.command);      // ends the process
            releasing = true;
            script("release-view", [holderToken], function() {
                releasing = false;
                settle();
            });
        }
    }

    function findPort() {
        script("bridge-endpoint", [holderToken], function(answer) {
            if (!pythonHolds) {
                return;
            }
            if (answer && answer.ok && answer.port > 0 && answer.token) {
                port = Number(answer.port);
                secret = String(answer.token);
            } else if (endpointTries < 8) {
                endpointTries += 1;
                endpointTimer.restart();
            }
        });
    }

    // ---- the agent ----

    function begin() {
        if (early !== null && !menuLink.waiting && !toolsLink.waiting) {
            const asked = early;
            early = null;
            settle();
            asked.forEach(function(one) { ask(one[0], one[1], one[2]); });
        }
    }

    AgentLink {
        id: menuLink

        objectPath: "/org/macosglass/Agent/Menu"
        interfaceName: "org.macosglass.Agent.Menu1"
        objectUrl: bridge.agentObjectUrl

        onReadyChanged: {
            bridge.owners += 1;
            bridge.doubted = false;
            bridge.token = "";
            doubtTimer.stop();
            if (ready) {
                awayTimer.stop();
            } else {
                awayTimer.restart();
            }
            bridge.settle();
        }
        onWaitingChanged: bridge.begin()
    }

    AgentLink {
        id: toolsLink

        objectPath: "/org/macosglass/Agent/Tools"
        interfaceName: "org.macosglass.Agent.Tools1"
        objectUrl: bridge.agentObjectUrl

        onWaitingChanged: bridge.begin()
    }

    Timer {
        id: awayTimer
        interval: bridge.awayMs
        onTriggered: bridge.settle()
    }

    Timer {
        id: doubtTimer
        interval: bridge.doubtMs
        onTriggered: {
            bridge.doubted = false;
            bridge.settle();
        }
    }

    Timer {
        id: restartTimer
        interval: 2000
        onTriggered: bridge.settle()
    }

    Timer {
        id: endpointTimer
        interval: 160
        onTriggered: bridge.findPort()
    }

    Component {
        id: deadline
        Timer {}
    }

    Plasma5Support.DataSource {
        id: engine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const done = bridge.running.get(sourceName);
            bridge.running.delete(sourceName);
            disconnectSource(sourceName);
            if (done) {
                done(bridge.parse(String(data.stdout || "")));
            }
        }
        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    Plasma5Support.DataSource {
        id: holder
        engine: "executable"
        connectedSources: []

        readonly property string command: "exec python3 " + AgentCommand.quote(bridge.scriptPath) + " hold-view "
            + AgentCommand.quote(bridge.holderToken)

        // It ended by itself.
        onNewData: function(sourceName) {
            disconnectSource(sourceName);
            if (bridge.pythonHolds) {
                bridge.pythonHolds = false;
                bridge.port = 0;
                endpointTimer.stop();
                if (bridge.restarts < 5) {
                    bridge.restarts += 1;
                    restartTimer.restart();
                }
            }
        }
    }

    onHoldChanged: settle()

    Component.onCompleted: begin()
    // The Python process ends with its command.
    Component.onDestruction: letGo()
}
