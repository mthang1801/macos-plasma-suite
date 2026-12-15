import QtQuick
import org.kde.notificationmanager as NotificationManager
import org.kde.bluezqt as BluezQt
import org.kde.plasma.private.battery as Battery
import org.kde.plasma.plasma5support as Plasma5Support

Item {
    id: ctrl

    visible: false

    property bool sandboxMode: false
    property bool showWeatherWidget: true
    property bool showDevicesWidget: true
    property bool showWorldClocksWidget: true
    property string weatherLocation: ""
    property string weatherUnit: "C"
    property string worldClockZones: "Ho Chi Minh=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"
    property var weatherData: null
    property var worldClockOffsets: null
    property var btDevices: []
    property var kdeConnectDevices: []
    property double lastWeatherFetchMs: 0

    readonly property alias notificationsModel: notifModel
    readonly property int notifCount: Math.max(0, Number(notifModel.count || 0))
    readonly property int activeCount: Math.max(0, Number(notifModel.activeNotificationsCount || 0))
    readonly property int unreadCount: Math.max(0, Number(notifModel.unreadNotificationsCount || 0))
    readonly property int badgeCount: unreadCount + activeCount
    readonly property int expiredCount: Math.max(0, Number(notifModel.expiredNotificationsCount || 0))

    readonly property bool hasBattery: batteryModel.hasBatteries === true
    readonly property int batteryPercent: Math.max(0, Math.min(100, Number(batteryModel.percent || 0)))
    readonly property bool batteryPluggedIn: batteryModel.pluggedIn === true

    readonly property bool dndActive: {
        const dt = notifSettings.notificationsInhibitedUntil;
        const untilActive = dt !== undefined
            && dt !== null
            && typeof dt.getTime === "function"
            && !isNaN(dt.getTime())
            && dt.getTime() > Date.now();
        return untilActive || notifSettings.notificationsInhibitedByApplication === true;
    }

    readonly property string helperPath: decodeURIComponent(
        Qt.resolvedUrl("../code/widgets_helper.py").toString().replace(/^file:\/\//, "")
    )

    function shellQuote(arg) {
        return "'" + String(arg || "").replace(/'/g, "'\\''") + "'";
    }

    NotificationManager.Notifications {
        id: notifModel
        showNotifications: true
        showJobs: false
        showExpired: true
        showDismissed: false
        groupMode: NotificationManager.Notifications.GroupApplicationsFlat
        groupLimit: 2
        expandUnread: true
        sortMode: NotificationManager.Notifications.SortByDate
        sortOrder: Qt.DescendingOrder
        urgencies: NotificationManager.Notifications.LowUrgency
            | NotificationManager.Notifications.NormalUrgency
            | NotificationManager.Notifications.CriticalUrgency
    }

    NotificationManager.Settings {
        id: notifSettings
        live: true
    }

    Battery.BatteryControlModel {
        id: batteryModel
    }

    Connections {
        target: BluezQt.Manager
        ignoreUnknownSignals: true

        function onConnectedDevicesChanged() { ctrl.refreshBluetooth(); }
        function onDeviceAdded() { ctrl.refreshBluetooth(); }
        function onDeviceRemoved() { ctrl.refreshBluetooth(); }
        function onDeviceChanged() { ctrl.refreshBluetooth(); }
    }

    Plasma5Support.DataSource {
        id: execSource
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            disconnectSource(sourceName);
            const raw = String(data.stdout || "").trim();
            if (raw.length === 0) {
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(raw);
            } catch (e) {
                return;
            }
            if (!parsed || typeof parsed !== "object") {
                return;
            }
            if (sourceName.indexOf(" weather ") !== -1) {
                parsed.loading = false;
                ctrl.weatherData = parsed;
                ctrl.lastWeatherFetchMs = Date.now();
            } else if (sourceName.indexOf(" kdeconnect") !== -1) {
                ctrl.kdeConnectDevices = Array.isArray(parsed.devices) ? parsed.devices : [];
            } else if (sourceName.indexOf(" tzoffsets ") !== -1) {
                if (parsed.offsets && typeof parsed.offsets === "object") {
                    ctrl.worldClockOffsets = parsed.offsets;
                }
            }
        }
    }

    Timer {
        id: weatherRefreshTimer
        interval: 20 * 60 * 1000
        running: ctrl.showWeatherWidget
        repeat: true
        onTriggered: ctrl.refreshWeather(false)
    }

    function markRead() {
        notifModel.lastRead = new Date();
    }

    function expireActive() {
        for (let r = notifModel.count - 1; r >= 0; --r) {
            const idx = notifModel.index(r, 0);
            if (!idx || !idx.valid) {
                continue;
            }
            const expired = notifModel.data(idx, NotificationManager.Notifications.ExpiredRole);
            const resident = notifModel.data(idx, NotificationManager.Notifications.ResidentRole);
            if (expired !== true && resident !== true) {
                notifModel.expire(idx);
            }
        }
    }

    function toggleDnd() {
        if (dndActive) {
            notifSettings.notificationsInhibitedUntil = undefined;
            if (notifSettings.notificationsInhibitedByApplication) {
                notifSettings.revokeApplicationInhibitions();
            }
        } else {
            const until = new Date();
            until.setFullYear(until.getFullYear() + 1);
            notifSettings.notificationsInhibitedUntil = until;
        }
        notifSettings.save();
    }

    function closeRow(row) {
        const idx = notifModel.index(row, 0);
        if (idx && idx.valid) {
            notifModel.close(idx);
        }
    }

    function clearAll() {
        notifModel.clear(NotificationManager.Notifications.ClearExpired);
        let guard = 0;
        let idxCursor = notifModel.count - 1;
        while (idxCursor >= 0 && guard < 200) {
            guard += 1;
            idxCursor = Math.min(idxCursor, notifModel.count - 1);
            if (idxCursor < 0) {
                break;
            }
            const idx = notifModel.index(idxCursor, 0);
            if (idx && idx.valid) {
                notifModel.close(idx);
            }
            idxCursor -= 1;
        }
    }

    function invokeDefault(row) {
        const idx = notifModel.index(row, 0);
        if (idx && idx.valid) {
            notifModel.invokeDefaultAction(idx, NotificationManager.Notifications.Close);
        }
    }

    function invokeAction(row, actionId) {
        const idx = notifModel.index(row, 0);
        if (idx && idx.valid) {
            notifModel.invokeAction(idx, String(actionId || ""), NotificationManager.Notifications.Close);
        }
    }

    function collapseAllGroups() {
        notifModel.collapseAllGroups();
    }

    function runCommand(cmd) {
        if (cmd && String(cmd).trim().length > 0) {
            execSource.connectSource(String(cmd));
        }
    }

    function refreshBluetooth() {
        const raw = BluezQt.Manager ? BluezQt.Manager.connectedDevices : null;
        const nextList = [];
        if (raw && raw.length !== undefined) {
            for (let i = 0; i < raw.length; ++i) {
                const dev = raw[i];
                if (!dev || !dev.connected) {
                    continue;
                }
                const addr = String(dev.address || ("bt_" + i));
                const name = String(dev.friendlyName || dev.name || addr).trim();
                const icon = String(dev.icon || "bluetooth-active-symbolic").trim();
                const hasBat = Boolean(dev.battery && Number(dev.battery.percentage) >= 0);
                const batPct = hasBat ? Math.max(0, Math.min(100, Math.round(Number(dev.battery.percentage)))) : -1;
                nextList.push({
                    address: addr,
                    name: name,
                    icon: icon,
                    hasBattery: hasBat,
                    batteryPercent: batPct
                });
            }
        }
        btDevices = nextList;
    }

    function refreshKdeConnect() {
        if (!showDevicesWidget || helperPath.length === 0) {
            return;
        }
        execSource.connectSource("python3 -B " + shellQuote(helperPath) + " kdeconnect");
    }

    function refreshWeather(force) {
        if (!showWeatherWidget || helperPath.length === 0) {
            return;
        }
        const loc = String(weatherLocation || "").trim();
        const unit = String(weatherUnit || "C").trim().toUpperCase() === "F" ? "F" : "C";
        const forceFlag = force === true ? " --force" : "";
        execSource.connectSource(
            "python3 -B " + shellQuote(helperPath)
            + " weather " + shellQuote(loc)
            + " " + shellQuote(unit)
            + forceFlag
        );
    }

    function refreshWorldClocks() {
        if (!showWorldClocksWidget || helperPath.length === 0) {
            return;
        }
        const zones = String(worldClockZones || "").trim();
        if (zones.length === 0) {
            worldClockOffsets = ({});
            return;
        }
        execSource.connectSource(
            "python3 -B " + shellQuote(helperPath)
            + " tzoffsets " + shellQuote(zones)
        );
    }

    function onDrawerOpened() {
        expireActive();
        markRead();
        if (showDevicesWidget) {
            refreshBluetooth();
            refreshKdeConnect();
        }
        if (showWorldClocksWidget) {
            refreshWorldClocks();
        }
        if (showWeatherWidget && ((Date.now() - lastWeatherFetchMs) > 600000 || !weatherData || weatherData.ok !== true)) {
            refreshWeather(false);
        }
    }

    onWeatherLocationChanged: if (showWeatherWidget) refreshWeather(false)
    onWeatherUnitChanged: if (showWeatherWidget) refreshWeather(false)
    onShowWeatherWidgetChanged: if (showWeatherWidget) refreshWeather(false)
    onWorldClockZonesChanged: if (showWorldClocksWidget) refreshWorldClocks()
    onShowWorldClocksWidgetChanged: if (showWorldClocksWidget) refreshWorldClocks()

    Component.onCompleted: {
        weatherData = {
            ok: false,
            loading: true,
            location: "",
            temp: 0,
            feelsLike: 0,
            high: 0,
            low: 0,
            humidity: 0,
            condition: i18n("Updating…"),
            icon: "weather-few-clouds",
            unit: "C"
        };
        worldClockOffsets = ({});
        refreshBluetooth();
        if (showWeatherWidget) {
            refreshWeather(false);
        }
        if (showDevicesWidget) {
            refreshKdeConnect();
        }
        if (showWorldClocksWidget) {
            refreshWorldClocks();
        }
    }
}
