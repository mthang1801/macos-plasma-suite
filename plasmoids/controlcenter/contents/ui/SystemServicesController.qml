import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: servicesCtrl

    visible: false

    property bool pollEnabled: true
    property int pollSeconds: 5
    property bool popupOpen: false

    property string dotCategory: "none"
    property string dotColor: "transparent"
    property string pillLabel: "System Services"
    property int activeCount: 0
    property var activeServices: []
    property var recentHistory: []

    property bool nightLightAvailable: false
    property bool nightLightEnabled: false
    property bool nightLightRunning: false
    property bool nightLightInhibited: false
    property int nightLightTemperature: 6500
    property bool loading: false

    // While macosglass-agent serves, its document replaces the Python probe.
    property Component agentSourceComponent: Qt.createComponent(
        Qt.resolvedUrl("AgentServicesSource.qml"), servicesCtrl)
    readonly property bool usingAgent: !!internal.agentDocument
    property var clock: function() { return new Date(); }

    QtObject {
        id: internal

        property string agentText: "" // the agent's document in use, as it arrived
        property var agentDocument: null // the same, parsed; null while the probe serves
        property bool agentRejected: false // broken or silent, until it registers again
        // True while the agent keeps the "active now" entries of recentHistory up to date: only
        // then is it known when one of them ended.
        property bool historyCurrent: false
        property bool hasValues: false // a document has been applied since the applet started
        readonly property bool wantsUpdates: servicesCtrl.popupOpen
            || (servicesCtrl.pollEnabled && servicesCtrl.pollSeconds > 0)

        onWantsUpdatesChanged: {
            if (wantsUpdates) {
                servicesCtrl.applyAgentDocument();
                return;
            }
            // The agent sends nothing while nothing changes, so its active entries are known to
            // be active until now. The probe has stamped them with each of its answers.
            if (historyCurrent) {
                servicesCtrl.stampActive();
            }
            historyCurrent = false;
        }
    }

    property int reqSeq: 0
    property int latestSeq: 0
    property var pendingCommands: new Map()

    readonly property string probePath: decodeURIComponent(
        Qt.resolvedUrl("../code/system_services_probe.py").toString().replace(/^file:\/\//, "")
    )

    // A Loader, so a Plasma without the D-Bus QML module keeps the probe.
    Loader {
        id: agentLoader
        sourceComponent: servicesCtrl.agentSourceComponent.status === Component.Ready
            ? servicesCtrl.agentSourceComponent : null
        onLoaded: servicesCtrl.followAgent()
    }

    Connections {
        target: agentLoader.item

        function onRegisteredChanged() {
            servicesCtrl.followAgent();
        }

        function onReadyChanged() {
            servicesCtrl.followAgent();
        }

        function onStateChanged() {
            servicesCtrl.followAgent();
        }

        function onLost() {
            servicesCtrl.rejectAgent();
        }
    }

    Plasma5Support.DataSource {
        id: probeEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const seq = servicesCtrl.pendingCommands.get(sourceName);
            if (seq !== undefined) {
                servicesCtrl.pendingCommands.delete(sourceName);
            }
            disconnectSource(sourceName);

            if (seq === undefined || seq < servicesCtrl.latestSeq) {
                return;
            }
            servicesCtrl.loading = false;

            const parsed = servicesCtrl.parseState(String(data.stdout || "").trim());
            if (parsed === null) {
                return;
            }
            servicesCtrl.applyProbeResult(parsed);
            internal.hasValues = true;
            internal.historyCurrent = false;
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    // The document of the probe or the agent, null if it cannot be used.
    function parseState(text) {
        try {
            const parsed = JSON.parse(text);
            return parsed && parsed.ok ? parsed : null;
        } catch (e) {
            return null;
        }
    }

    // Decides from the agent's source whether its document is used. usingAgent turns true only
    // with a valid document, so it changes once for each real change.
    function followAgent() {
        const source = agentLoader.item;
        if (!source.registered) {
            internal.agentRejected = false;
        }
        // "ready" may not have followed "registered" yet.
        if (!source.registered || !source.ready) {
            dropAgent();
            return;
        }
        const next = source.state;
        // Equal includes both empty: ready, but the document has not arrived yet.
        if (internal.agentRejected || next === internal.agentText) {
            return;
        }
        const parsed = parseState(next);
        if (parsed === null) {
            rejectAgent();
            return;
        }
        internal.agentText = next;
        internal.agentDocument = parsed;
        applyAgentDocument();
    }

    function dropAgent() {
        internal.agentText = "";
        internal.agentDocument = null;
    }

    function rejectAgent() {
        internal.agentRejected = true;
        dropAgent();
    }

    function applyAgentDocument() {
        // Without updates wanted, only the first document is applied: it overtook the probe of the
        // applet start, whose answer is ignored.
        if (!usingAgent || (!internal.wantsUpdates && internal.hasValues)) {
            return;
        }
        // The agent sends nothing while nothing changes, so an entry that was kept up to date and
        // is now gone ended just now.
        applyProbeResult(internal.agentDocument, internal.historyCurrent);
        internal.hasValues = true;
        internal.historyCurrent = internal.wantsUpdates;
    }

    // Sets "last active" of the active entries to now.
    function stampActive() {
        if (!recentHistory.some(function(entry) { return entry.activeNow; })) {
            return;
        }
        const stamp = formatNowTime();
        recentHistory = recentHistory.map(function(entry) {
            return entry.activeNow ? Object.assign({}, entry, { time: stamp }) : entry;
        });
    }

    function formatNowTime() {
        const d = clock();
        const hh = ("0" + d.getHours()).slice(-2);
        const mm = ("0" + d.getMinutes()).slice(-2);
        return hh + ":" + mm;
    }

    // endedNow: an entry that was active and is not in this document ended at this moment.
    function applyProbeResult(parsed, endedNow) {
        dotCategory = String(parsed.dotCategory || "none");
        dotColor = String(parsed.dotColor || "transparent");
        pillLabel = String(parsed.pillLabel || "System Services");
        activeCount = Number(parsed.activeCount || 0);

        const list = Array.isArray(parsed.services) ? parsed.services : [];
        activeServices = list;

        if (parsed.nightLight) {
            nightLightAvailable = parsed.nightLight.available === true;
            nightLightEnabled = parsed.nightLight.enabled === true;
            nightLightRunning = parsed.nightLight.running === true;
            nightLightInhibited = parsed.nightLight.inhibited === true;
            nightLightTemperature = Number(parsed.nightLight.temperature || 6500);
        }

        const stamp = formatNowTime();
        if (list.length > 0) {
            const activeIds = {};
            const nextHist = [];
            for (let i = 0; i < list.length; ++i) {
                const it = list[i];
                activeIds[it.id] = true;
                nextHist.push({
                    id: it.id,
                    category: it.category,
                    categoryLabel: it.categoryLabel,
                    appName: it.appName,
                    detail: it.detail,
                    color: it.color,
                    time: stamp,
                    activeNow: true
                });
            }
            for (let j = 0; j < recentHistory.length && nextHist.length < 12; ++j) {
                const prev = recentHistory[j];
                if (!activeIds[prev.id]) {
                    nextHist.push({
                        id: prev.id,
                        category: prev.category,
                        categoryLabel: prev.categoryLabel,
                        appName: prev.appName,
                        detail: prev.detail,
                        color: prev.color,
                        time: endedNow && prev.activeNow ? stamp : prev.time,
                        activeNow: false
                    });
                }
            }
            recentHistory = nextHist;
        } else if (recentHistory.length > 0) {
            const updated = [];
            for (let i = 0; i < recentHistory.length; ++i) {
                const prev = recentHistory[i];
                updated.push({
                    id: prev.id,
                    category: prev.category,
                    categoryLabel: prev.categoryLabel,
                    appName: prev.appName,
                    detail: prev.detail,
                    color: prev.color,
                    time: endedNow && prev.activeNow ? stamp : prev.time,
                    activeNow: false
                });
            }
            recentHistory = updated;
        }
    }

    function refreshNow() {
        if (usingAgent) {
            agentLoader.item.refresh();
            return;
        }
        const seq = ++reqSeq;
        latestSeq = seq;
        if (activeServices.length === 0) {
            loading = true;
        }
        const cmd = CommandSlots.acquire("python3 -B " + shQuote(probePath), "probe");
        pendingCommands.set(cmd, seq);
        probeEngine.connectSource(cmd);
    }

    Timer {
        id: backgroundTimer
        interval: Math.max(2000, Math.min(30000, servicesCtrl.pollSeconds * 1000))
        repeat: true
        running: !servicesCtrl.usingAgent && internal.wantsUpdates
        onTriggered: servicesCtrl.refreshNow()
    }

    onUsingAgentChanged: {
        if (usingAgent) {
            // A probe that is still running is now too late.
            latestSeq = ++reqSeq;
            loading = false;
            return;
        }
        if (internal.historyCurrent) {
            stampActive();
            internal.historyCurrent = false;
        }
        if (internal.wantsUpdates) {
            refreshNow();
        }
    }

    onPopupOpenChanged: {
        if (popupOpen) {
            refreshNow();
        }
    }

    Component.onCompleted: refreshNow()
}

