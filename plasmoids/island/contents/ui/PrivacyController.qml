import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: privacyCtrl

    visible: false

    property bool pollEnabled: true
    property int pollSeconds: 4
    property bool popupOpen: false

    property string primaryCategory: "none"
    property string primaryColor: "transparent"
    property string summary: i18n("All Clear")
    property int activeCount: 0
    property var activeServices: []
    property var recentHistory: []
    property bool loading: false

    property int reqSeq: 0
    property int latestSeq: 0
    property var pendingCommands: new Map()
    property double lastProbeMs: 0
    property string lastServicesSig: ""
    property string lastHistorySig: ""

    readonly property string probePath: decodeURIComponent(
        Qt.resolvedUrl("../code/privacy_probe.py").toString().replace(/^file:\/\//, "")
    )

    Plasma5Support.DataSource {
        id: probeEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const seq = privacyCtrl.pendingCommands.get(sourceName);
            if (seq !== undefined) {
                privacyCtrl.pendingCommands.delete(sourceName);
            }
            disconnectSource(sourceName);

            if (seq === undefined || seq < privacyCtrl.latestSeq) {
                return;
            }
            privacyCtrl.loading = false;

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
            privacyCtrl.applyProbeResult(parsed);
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
        if (!parsed) {
            return;
        }
        lastProbeMs = Date.now();
        const nextCat = String(parsed.primaryCategory || "none");
        const nextCol = String(parsed.primaryColor || "transparent");
        const nextSum = String(parsed.summary || i18n("All Clear"));
        const nextCnt = Number(parsed.activeCount || 0);
        if (primaryCategory !== nextCat) primaryCategory = nextCat;
        if (primaryColor !== nextCol) primaryColor = nextCol;
        if (summary !== nextSum) summary = nextSum;
        if (activeCount !== nextCnt) activeCount = nextCnt;

        const list = Array.isArray(parsed.services) ? parsed.services : [];
        const svcSig = JSON.stringify(list);
        if (svcSig !== lastServicesSig) {
            lastServicesSig = svcSig;
            activeServices = list;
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
            for (let j = 0; j < recentHistory.length && nextHist.length < 8; ++j) {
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
            const histSig = JSON.stringify(nextHist);
            if (histSig !== lastHistorySig) {
                lastHistorySig = histSig;
                recentHistory = nextHist;
            }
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
            const histSig = JSON.stringify(updated);
            if (histSig !== lastHistorySig) {
                lastHistorySig = histSig;
                recentHistory = updated;
            }
        }
    }

    function clearLiveServices() {
        applyProbeResult({
            ok: true,
            primaryCategory: "none",
            primaryColor: "transparent",
            summary: i18n("All Clear"),
            activeCount: 0,
            services: []
        });
    }

    function refreshNow() {
        if (!pollEnabled) {
            clearLiveServices();
            loading = false;
            return;
        }
        const seq = ++reqSeq;
        latestSeq = seq;
        if (activeServices.length === 0) {
            loading = true;
        }
        const cmd = CommandSlots.acquire("python3 -B " + shQuote(probePath), "priv");
        pendingCommands.set(cmd, seq);
        probeEngine.connectSource(cmd);
    }

    Timer {
        id: pollTimer
        interval: Math.max(2000, Math.min(30000, privacyCtrl.pollSeconds * 1000))
        repeat: true
        running: privacyCtrl.pollEnabled && (privacyCtrl.popupOpen || privacyCtrl.pollSeconds > 0)
        onTriggered: privacyCtrl.refreshNow()
    }

    onPollEnabledChanged: refreshNow()
    onPopupOpenChanged: {
        if (popupOpen && pollEnabled && (Date.now() - lastProbeMs) >= 2500) {
            refreshNow();
        }
    }

    Component.onCompleted: {
        if (pollEnabled) {
            refreshNow();
        }
    }
}

