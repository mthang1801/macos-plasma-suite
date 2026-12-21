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

    property int reqSeq: 0
    property int latestSeq: 0
    property var pendingCommands: new Map()

    readonly property string probePath: decodeURIComponent(
        Qt.resolvedUrl("../code/system_services_probe.py").toString().replace(/^file:\/\//, "")
    )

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
            if (!parsed || !parsed.ok) {
                return;
            }
            servicesCtrl.applyProbeResult(parsed);
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    function formatNowTime() {
        const d = new Date();
        const hh = ("0" + d.getHours()).slice(-2);
        const mm = ("0" + d.getMinutes()).slice(-2);
        return hh + ":" + mm;
    }

    function applyProbeResult(parsed) {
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

        if (list.length > 0) {
            const stamp = formatNowTime();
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
                        time: prev.time,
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
                    time: prev.time,
                    activeNow: false
                });
            }
            recentHistory = updated;
        }
    }

    function refreshNow() {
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
        running: servicesCtrl.popupOpen || (servicesCtrl.pollEnabled && servicesCtrl.pollSeconds > 0)
        onTriggered: servicesCtrl.refreshNow()
    }

    onPopupOpenChanged: {
        if (popupOpen) {
            refreshNow();
        }
    }

    Component.onCompleted: refreshNow()
}

