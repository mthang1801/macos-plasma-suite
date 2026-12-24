import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared/AgentCommand.js" as AgentCommand

Item {
    id: appGridCtrl

    visible: false

    property var allApps: []
    property var categories: ["All", "Utilities", "Internet", "Productivity", "Development", "Media", "System"]
    property var filteredApps: []
    property string searchQuery: ""
    property string selectedCategory: "All"
    property bool loading: false
    property bool loaded: false
    property double lastLoadedMs: 0
    // The path of the agent's program, "" without an agent that says it.
    property string program: ""

    signal appLaunched(var appEntry)

    readonly property string scannerPath: decodeURIComponent(
        Qt.resolvedUrl("../code/apps_scanner.py").toString().replace(/^file:\/\//, "")
    )

    onSearchQueryChanged: recomputeFilter()
    onSelectedCategoryChanged: recomputeFilter()

    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const rawOut = String(data.stdout || "").trim();
            if (rawOut.length === 0) {
                if (sourceName.indexOf(" list") !== -1) {
                    appGridCtrl.loading = false;
                }
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(rawOut);
            } catch (e) {
                if (sourceName.indexOf(" list") !== -1) {
                    appGridCtrl.loading = false;
                }
                return;
            }
            if (!parsed || typeof parsed !== "object") {
                return;
            }
            if (parsed.action === "list") {
                appGridCtrl.loading = false;
                if (Array.isArray(parsed.categories) && parsed.categories.length > 0) {
                    appGridCtrl.categories = parsed.categories;
                }
                if (Array.isArray(parsed.apps)) {
                    appGridCtrl.allApps = parsed.apps;
                    appGridCtrl.loaded = true;
                    appGridCtrl.lastLoadedMs = Date.now();
                    appGridCtrl.recomputeFilter();
                }
            }
        }
    }

    function loadApps(forceRefresh) {
        if (scannerPath.length === 0) {
            return;
        }
        loading = true;
        const flag = forceRefresh === true ? " --refresh" : "";
        execSource.connectSource(AgentCommand.build(program, "apps list" + flag, scannerPath, "list" + flag));
    }

    function ensureFresh() {
        if (!loaded || (Date.now() - lastLoadedMs) > 60000) {
            loadApps(false);
        }
    }

    function resetFilters() {
        searchQuery = "";
        selectedCategory = "All";
    }

    function recomputeFilter() {
        const list = allApps || [];
        const cat = selectedCategory || "All";
        const q = String(searchQuery || "").trim().toLowerCase();
        const tokens = q.length > 0 ? q.split(/\s+/) : [];

        const prefixMatches = [];
        const wordMatches = [];
        const otherMatches = [];

        for (let i = 0; i < list.length; ++i) {
            const app = list[i];
            if (!app) {
                continue;
            }
            if (cat !== "All" && app.category !== cat) {
                continue;
            }
            if (tokens.length === 0) {
                otherMatches.push(app);
                continue;
            }
            const haystack = String(app.searchText || app.name || "").toLowerCase();
            let matched = true;
            for (let t = 0; t < tokens.length; ++t) {
                if (tokens[t].length > 0 && haystack.indexOf(tokens[t]) === -1) {
                    matched = false;
                    break;
                }
            }
            if (!matched) {
                continue;
            }
            const lowerName = String(app.name || "").toLowerCase();
            if (lowerName.indexOf(q) === 0) {
                prefixMatches.push(app);
            } else if (lowerName.indexOf(tokens[0]) !== -1) {
                wordMatches.push(app);
            } else {
                otherMatches.push(app);
            }
        }

        filteredApps = prefixMatches.concat(wordMatches, otherMatches);
    }

    function launchApp(appEntry) {
        if (!appEntry) {
            return;
        }
        const target = String(appEntry.desktopPath || appEntry.launcherUrl || appEntry.id || "").trim();
        if (target.length === 0 || scannerPath.length === 0) {
            return;
        }
        const file = AgentCommand.quote(target);
        execSource.connectSource(AgentCommand.build(program, "apps launch " + file, scannerPath, "launch " + file));
        appLaunched(appEntry);
    }

    Timer {
        id: warmupTimer
        interval: 1400
        repeat: false
        onTriggered: appGridCtrl.loadApps(false)
    }

    Component.onCompleted: warmupTimer.start()
}
