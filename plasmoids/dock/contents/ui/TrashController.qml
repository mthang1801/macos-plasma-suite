import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support

Item {
    id: trashCtrl

    visible: false

    property int itemCount: 0
    property bool isEmpty: true
    readonly property string iconName: isEmpty ? "user-trash" : "user-trash-full"
    property var defaultLaunchers: []
    property bool defaultsLoaded: false

    readonly property string helperPath: decodeURIComponent(
        Qt.resolvedUrl("../code/trash_helper.py").toString().replace(/^file:\/\//, "")
    )

    function shellQuote(arg) {
        return "'" + String(arg || "").replace(/'/g, "'\\''") + "'";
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
                const cnt = Number(parsed.count || 0);
                trashCtrl.itemCount = isNaN(cnt) ? 0 : Math.max(0, cnt);
                trashCtrl.isEmpty = (parsed.empty === true) || (trashCtrl.itemCount === 0);
            } else if (parsed.action === "default-launchers" && Array.isArray(parsed.launchers)) {
                trashCtrl.defaultLaunchers = parsed.launchers;
                trashCtrl.defaultsLoaded = true;
            }
        }
    }

    function runHelper(argStr) {
        if (helperPath.length === 0) {
            return;
        }
        execSource.connectSource("python3 -B " + shellQuote(helperPath) + " " + argStr);
    }

    function refresh() {
        runHelper("status");
    }

    function openTrash() {
        runHelper("--open");
    }

    function emptyTrash() {
        runHelper("--empty");
    }

    function openFolder(kind) {
        if (kind === "downloads" || kind === "home" || kind === "documents") {
            runHelper("--open-folder " + kind);
        }
    }

    function fetchDefaultLaunchers() {
        runHelper("--default-launchers");
    }

    Timer {
        id: pollTimer
        interval: 15000
        repeat: true
        running: true
        onTriggered: trashCtrl.refresh()
    }

    Component.onCompleted: {
        refresh();
        fetchDefaultLaunchers();
    }
}

