import QtQuick
import org.kde.notificationmanager as NotificationManager
import org.kde.taskmanager as TaskManager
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
    readonly property int notifCount: activeCount + expiredCount
    readonly property int activeCount: Math.max(0, Number(notifModel.activeNotificationsCount || 0))
    readonly property int unreadCount: Math.max(0, Number(notifModel.unreadNotificationsCount || 0))
    readonly property int badgeCount: unreadCount + activePopups.unread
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

    // Any change of the list the view shows.
    signal rowsChanged()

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
        // Keep the newest preview visible even in a two-item group.
        groupLimit: 1
        expandUnread: false
        sortMode: NotificationManager.Notifications.SortByDate
        sortOrder: Qt.DescendingOrder
        urgencies: NotificationManager.Notifications.LowUrgency
            | NotificationManager.Notifications.NormalUrgency
            | NotificationManager.Notifications.CriticalUrgency

        onRowsInserted: ctrl.rowsChanged()
        onRowsRemoved: ctrl.rowsChanged()
        onRowsMoved: ctrl.rowsChanged()
        onDataChanged: ctrl.rowsChanged()
        onLayoutChanged: ctrl.rowsChanged()
        onModelReset: ctrl.rowsChanged()
    }

    // Count unread popups even when their group is collapsed. Reading a popup
    // should clear the badge without expiring it or revoking its actions.
    NotificationManager.Notifications {
        id: activePopups
        showNotifications: true
        showJobs: false
        showExpired: false
        showDismissed: false
        groupMode: NotificationManager.Notifications.GroupDisabled
        urgencies: notifModel.urgencies

        property int unread: 0
        onCountChanged: Qt.callLater(recount)
        onLastReadChanged: Qt.callLater(recount)
        onDataChanged: Qt.callLater(recount)
        Component.onCompleted: Qt.callLater(recount)

        function recount() {
            let total = 0;
            for (let row = 0; row < count; ++row) {
                const idx = index(row, 0);
                const date = data(idx, NotificationManager.Notifications.UpdatedRole)
                    || data(idx, NotificationManager.Notifications.CreatedRole);
                if (date > lastRead && !data(idx, NotificationManager.Notifications.ReadRole)) {
                    ++total;
                }
            }
            unread = total;
        }
    }

    TaskManager.TasksModel {
        id: windows
        groupMode: TaskManager.TasksModel.GroupDisabled
        sortMode: TaskManager.TasksModel.SortLastActivated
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

    function cleanNotificationBody(raw) {
        let s = String(raw || "");
        if (s.length === 0) {
            return "";
        }
        s = s.replace(/<\?xml[\s\S]*?\?>/gi, "");
        s = s.replace(/<br\s*\/?>/gi, "\n");
        s = s.replace(/<\/(?:p|div|li|tr)>/gi, "\n");
        s = s.replace(/<[^>]*>/g, "");
        s = s.replace(/&amp;/g, "&")
             .replace(/&lt;/g, "<")
             .replace(/&gt;/g, ">")
             .replace(/&quot;/g, "\"")
             .replace(/&#39;|&apos;/g, "'")
             .replace(/&nbsp;/g, " ");
        s = s.replace(/\n{3,}/g, "\n\n").trim();
        return s;
    }

    function roleData(row, role) {
        return notifModel.data(notifModel.index(row, 0), role);
    }

    // 0 for a date Plasma does not know.
    function timeOf(date) {
        return date && !isNaN(date.getTime()) && date.getFullYear() > 1970 ? date.getTime() : 0;
    }

    // One key per row, kept while the message or group lives. Plasma groups by desktop entry or
    // application name, plus the origin; a group row's id is the one of its newest message.
    function rowKeys() {
        const used = new Set();
        for (let row = 0; row < notifModel.count; ++row) {
            const key = roleData(row, NotificationManager.Notifications.IsGroupRole)
                ? "g:" + (roleData(row, NotificationManager.Notifications.DesktopEntryRole)
                    || roleData(row, NotificationManager.Notifications.ApplicationNameRole) || "")
                    + "|" + (roleData(row, NotificationManager.Notifications.OriginNameRole) || "")
                : "n:" + roleData(row, NotificationManager.Notifications.IdRole);
            let own = key;
            for (let n = 2; used.has(own); ++n) {
                own = key + "#" + n;
            }
            used.add(own);
        }
        // A Set keeps the order of the rows.
        return Array.from(used);
    }

    function rowForKey(key) {
        return rowKeys().indexOf(key);
    }

    // What the cards show, newest state, in display order.
    function readRows() {
        const roles = NotificationManager.Notifications;
        return rowKeys().map(function(key, row) {
            const idx = notifModel.index(row, 0);
            const get = function(role) { return notifModel.data(idx, role); };
            const isGroup = get(roles.IsGroupRole) === true;
            const createdMs = timeOf(get(roles.CreatedRole));
            const names = isGroup ? [] : Array.from(get(roles.ActionNamesRole) || []);
            const labels = get(roles.ActionLabelsRole) || [];
            return {
                key: key,
                notificationId: Number(get(roles.IdRole) || 0),
                isGroup: isGroup,
                isInGroup: get(roles.IsInGroupRole) === true,
                groupExpanded: get(roles.IsGroupExpandedRole) === true,
                groupCount: Math.max(0, Number(get(roles.GroupChildrenCountRole) || 0)),
                appName: String(get(roles.ApplicationNameRole) || i18n("Notification")),
                summary: isGroup ? "" : String(get(roles.SummaryRole) || get(Qt.DisplayRole) || ""),
                body: isGroup ? "" : cleanNotificationBody(get(roles.BodyRole)),
                iconName: String(get(roles.IconNameRole) || "").trim()
                    || String(get(roles.ApplicationIconNameRole) || "").trim()
                    || "preferences-desktop-notification-bell",
                timeMs: timeOf(get(roles.UpdatedRole)) || createdMs,
                createdMs: createdMs,
                critical: get(roles.UrgencyRole) === roles.CriticalUrgency,
                closable: get(roles.ClosableRole) !== false,
                hasDefaultAction: !isGroup && get(roles.HasDefaultActionRole) === true,
                actionsJson: JSON.stringify(names.map(function(name, i) {
                    return { name: String(name || ""), label: String(labels[i] || name || "") };
                })),
                desktopEntry: String(get(roles.DesktopEntryRole) || "")
            };
        });
    }

    function closeRow(key) {
        const row = rowForKey(key);
        if (row >= 0) {
            notifModel.close(notifModel.index(row, 0));
        }
    }

    function toggleGroup(key) {
        const row = rowForKey(key);
        if (row >= 0) {
            const role = NotificationManager.Notifications.IsGroupExpandedRole;
            notifModel.setData(notifModel.index(row, 0), !roleData(row, role), role);
        }
    }

    function clearAll() {
        notifModel.clear(NotificationManager.Notifications.ClearExpired);
        // Closed rows leave the model a little later, so one pass from the end meets every row.
        for (let row = notifModel.count - 1; row >= 0; --row) {
            const idx = notifModel.index(row, 0);
            if (idx && idx.valid) {
                notifModel.close(idx);
            }
        }
    }

    function invokeAction(key, actionId, sourceWindow) {
        const row = rowForKey(key);
        if (row < 0 || roleData(row, NotificationManager.Notifications.IsGroupRole)) {
            return false;
        }
        const idx = notifModel.index(row, 0);

        // Plasma shares the source model. Supply the click's window for Wayland activation.
        const previousWindow = notifModel.window;
        if (previousWindow !== undefined) {
            notifModel.window = sourceWindow;
        }
        try {
            if (actionId === null) {
                notifModel.invokeDefaultAction(idx, NotificationManager.Notifications.Close);
            } else {
                notifModel.invokeAction(idx, actionId, NotificationManager.Notifications.Close);
            }
        } finally {
            if (previousWindow !== undefined) {
                notifModel.window = previousWindow;
            }
        }
        return true;
    }

    // History can outlive the sender's actions. Only focus a matching running app.
    function windowForEntry(desktopEntry) {
        if (!desktopEntry) return null;
        const appId = desktopEntry.replace(/\.desktop$/, "");
        for (let row = 0; row < windows.count; ++row) {
            const idx = windows.makeModelIndex(row);
            if (!windows.data(idx, TaskManager.AbstractTasksModel.IsWindow)) continue;
            const taskId = String(windows.data(idx, TaskManager.AbstractTasksModel.AppId) || "");
            if (taskId === appId || taskId === appId + ".desktop") {
                return idx;
            }
        }
        return null;
    }

    function focusApplication(desktopEntry) {
        const idx = windowForEntry(desktopEntry);
        if (!idx) return false;
        windows.requestActivate(idx);
        return true;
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
        // Expiring here sends NotificationClosed and can revoke the sender’s actions.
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
