import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared"
import "shared/AgentCommand.js" as AgentCommand

// The number of files in the trash, and what opens and empties it. While macosglass-agent is ready it says
// the number the moment it changes; otherwise a helper counts every 15 s. The commands are those of the
// agent's program when there is one, else those of the Python helper.
Item {
    id: trashCtrl

    visible: false

    property int itemCount: 0
    property bool isEmpty: true
    readonly property string iconName: isEmpty ? "user-trash" : "user-trash-full"
    property var defaultLaunchers: []
    property bool defaultsLoaded: false

    property int pollMs: 15000
    property bool usingAgent: false
    // The path of the agent's program, "" without an agent that says it.
    property string program: ""
    property alias agentObjectUrl: link.objectUrl
    readonly property alias agentObject: link.object

    signal targetOpened(string appId, int pid, string windowTitle, bool openedInExisting)

    readonly property string helperPath: decodeURIComponent(
        Qt.resolvedUrl("../code/trash_helper.py").toString().replace(/^file:\/\//, "")
    )

    AgentLink {
        id: link

        objectPath: "/org/macosglass/Agent/Dock"
        interfaceName: "org.macosglass.Agent.Dock1"

        onUpdated: function(changedValues) {
            trashCtrl.program = String(values.Program || "");
            if (ready) {
                trashCtrl.show(Number(values.TrashCount || 0));
            }
            if (trashCtrl.usingAgent !== ready) {
                trashCtrl.usingAgent = ready;
                if (!ready) {
                    trashCtrl.refresh();
                }
            }
        }
        onWaitingChanged: {
            if (!waiting) {
                if (!trashCtrl.usingAgent) {
                    trashCtrl.refresh();
                }
                trashCtrl.fetchDefaultLaunchers();
            }
        }
    }

    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const rawOut = String(data.stdout || "").trim();
            if (rawOut.length === 0) {
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(rawOut);
            } catch (e) {
                return;
            }
            if (!parsed || typeof parsed !== "object") {
                return;
            }
            if (parsed.action === "status" || parsed.action === "empty") {
                // The agent sees every change itself, and this may be older.
                if (!trashCtrl.usingAgent) {
                    trashCtrl.show(parsed.empty === true ? 0 : Number(parsed.count || 0));
                }
            } else if (parsed.action === "default-launchers" && Array.isArray(parsed.launchers)) {
                trashCtrl.defaultLaunchers = parsed.launchers;
                trashCtrl.defaultsLoaded = true;
            } else if ((parsed.action === "open" || parsed.action === "open-folder") && parsed.ok === true) {
                const pid = Number(parsed.pid || 0);
                trashCtrl.targetOpened(
                    String(parsed.appId || ""),
                    isNaN(pid) ? 0 : pid,
                    String(parsed.windowTitle || ""),
                    parsed.openedInExisting === true
                );
            }
        }
    }

    function show(count) {
        itemCount = isNaN(count) ? 0 : Math.max(0, count);
        isEmpty = itemCount === 0;
    }

    function run(programArgs, helperArgs) {
        execSource.connectSource(AgentCommand.build(program, "dock " + programArgs, helperPath, helperArgs));
    }

    function refresh() {
        run("status", "status");
    }

    function openTrash() {
        run("open", "--open");
    }

    function emptyTrash() {
        run("empty", "--empty");
    }

    function openFolder(kind) {
        if (kind === "downloads" || kind === "home" || kind === "documents") {
            run("open-folder " + kind, "--open-folder " + kind);
        }
    }

    function fetchDefaultLaunchers() {
        run("default-launchers", "--default-launchers");
    }

    Timer {
        id: pollTimer
        interval: trashCtrl.pollMs
        repeat: true
        running: !trashCtrl.usingAgent && !link.waiting
        onTriggered: trashCtrl.refresh()
    }
}

