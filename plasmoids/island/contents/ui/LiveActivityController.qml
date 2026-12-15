import QtQuick
import org.kde.notificationmanager as NotificationManager
import org.kde.bluezqt as BluezQt
import org.kde.plasma.private.battery as Battery

Item {
    id: liveCtrl

    visible: false

    property bool showBanners: true
    property bool settled: false
    property var connectedDevices: []
    readonly property int connectedDeviceCount: connectedDevices.length

    readonly property alias jobsModelRef: jobsModel
    readonly property int activeJobsCount: Math.max(0, Number(jobsModel.activeJobsCount || 0))
    readonly property int jobsPercentage: Math.max(0, Math.min(100, Number(jobsModel.jobsPercentage || 0)))
    readonly property bool hasActiveJobs: activeJobsCount > 0

    readonly property bool hasBattery: batteryModel.hasBatteries === true
    readonly property int batteryPercent: Math.max(0, Math.min(100, Number(batteryModel.percent || 0)))
    readonly property bool batteryPluggedIn: batteryModel.pluggedIn === true

    property bool hasBanner: false
    property string bannerIcon: "preferences-desktop-notification-symbolic"
    property string bannerTitle: ""
    property color bannerAccent: "#0A84FF"
    property int bannerPercent: -1

    property var lastConnectedAddresses: ({})
    property var lastPluggedIn: null
    property bool lowBatteryWarned: false

    NotificationManager.Notifications {
        id: jobsModel
        showJobs: true
        showNotifications: false
        showExpired: false
        showDismissed: false
    }

    Battery.BatteryControlModel {
        id: batteryModel

        onPluggedInChanged: {
            if (!liveCtrl.settled || !liveCtrl.showBanners || !liveCtrl.hasBattery) {
                liveCtrl.lastPluggedIn = batteryModel.pluggedIn;
                return;
            }
            if (liveCtrl.lastPluggedIn !== null && liveCtrl.lastPluggedIn !== batteryModel.pluggedIn) {
                const charging = batteryModel.pluggedIn === true;
                liveCtrl.showBanner(
                    charging ? "battery-charging-symbolic" : "battery-060-symbolic",
                    charging ? i18n("Charging") : i18n("On Battery"),
                    charging ? "#30D158" : "#FF9F0A",
                    liveCtrl.batteryPercent
                );
            }
            liveCtrl.lastPluggedIn = batteryModel.pluggedIn;
        }

        onPercentChanged: {
            if (!liveCtrl.hasBattery) {
                return;
            }
            if (liveCtrl.batteryPercent > 20 || liveCtrl.batteryPluggedIn) {
                liveCtrl.lowBatteryWarned = false;
                return;
            }
            if (liveCtrl.settled && liveCtrl.showBanners
                    && !liveCtrl.batteryPluggedIn
                    && liveCtrl.batteryPercent > 0
                    && liveCtrl.batteryPercent <= 15
                    && !liveCtrl.lowBatteryWarned) {
                liveCtrl.lowBatteryWarned = true;
                liveCtrl.showBanner(
                    "battery-low-symbolic",
                    i18n("Low Battery"),
                    "#FF453A",
                    liveCtrl.batteryPercent
                );
            }
        }
    }

    Connections {
        target: BluezQt.Manager
        ignoreUnknownSignals: true

        function onConnectedDevicesChanged() {
            liveCtrl.refreshBluetooth();
        }
        function onDeviceAdded() {
            liveCtrl.refreshBluetooth();
        }
        function onDeviceRemoved() {
            liveCtrl.refreshBluetooth();
        }
        function onDeviceChanged() {
            liveCtrl.refreshBluetooth();
        }
    }

    Timer {
        id: settleTimer
        interval: 2500
        repeat: false
        onTriggered: {
            liveCtrl.lastPluggedIn = liveCtrl.hasBattery ? liveCtrl.batteryPluggedIn : null;
            liveCtrl.refreshBluetooth();
            liveCtrl.settled = true;
        }
    }

    Timer {
        id: bannerTimer
        interval: 4500
        repeat: false
        onTriggered: liveCtrl.dismissBanner()
    }

    function showBanner(icon, title, accent, pct) {
        if (!showBanners || !title || title.length === 0) {
            return;
        }
        bannerIcon = String(icon || "dialog-information-symbolic");
        bannerTitle = String(title);
        bannerAccent = accent || "#0A84FF";
        bannerPercent = (pct !== undefined && pct !== null && Number(pct) >= 0) ? Math.round(Number(pct)) : -1;
        hasBanner = true;
        bannerTimer.restart();
    }

    function dismissBanner() {
        bannerTimer.stop();
        hasBanner = false;
        bannerTitle = "";
        bannerPercent = -1;
    }

    function refreshBluetooth() {
        const raw = BluezQt.Manager ? BluezQt.Manager.connectedDevices : null;
        const nextList = [];
        const nextMap = {};

        if (raw && raw.length !== undefined) {
            for (let i = 0; i < raw.length; ++i) {
                const dev = raw[i];
                if (!dev || !dev.connected) {
                    continue;
                }
                const addr = String(dev.address || ("dev_" + i));
                const name = String(dev.friendlyName || dev.name || addr).trim();
                const icon = String(dev.icon || "bluetooth-active-symbolic").trim();
                const hasBat = Boolean(dev.battery && Number(dev.battery.percentage) >= 0);
                const batPct = hasBat ? Math.max(0, Math.min(100, Number(dev.battery.percentage))) : -1;
                nextMap[addr] = true;
                nextList.push({
                    address: addr,
                    name: name,
                    icon: icon,
                    hasBattery: hasBat,
                    batteryPercent: batPct
                });

                if (settled && showBanners && !lastConnectedAddresses[addr]) {
                    showBanner(
                        icon,
                        name,
                        "#0A84FF",
                        batPct
                    );
                }
            }
        }

        lastConnectedAddresses = nextMap;
        connectedDevices = nextList;
    }

    function suspendJobAt(row) {
        const idx = jobsModel.index(row, 0);
        if (idx && idx.valid) {
            jobsModel.suspendJob(idx);
        }
    }

    function resumeJobAt(row) {
        const idx = jobsModel.index(row, 0);
        if (idx && idx.valid) {
            jobsModel.resumeJob(idx);
        }
    }

    function killJobAt(row) {
        const idx = jobsModel.index(row, 0);
        if (idx && idx.valid) {
            jobsModel.killJob(idx);
        }
    }

    Component.onCompleted: {
        refreshBluetooth();
        settleTimer.start();
    }
}
