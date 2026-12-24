import QtQuick
import QtCore as Core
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

    // Set by the applet: the drawer or the popup shows.
    property bool panelOpen: false

    // The list comes from the history of macosglass-agent, or else from Plasma's grouped model. It
    // changes from one to the other only while the panel is closed; a widget on the desktop, which
    // never is, changes while it shows. Badge, buttons and closing always stay with Plasma.
    readonly property bool usesHistory: history.used
    // What the history missed is being handed to the agent.
    readonly property bool filling: filler.running
    readonly property var historySource: historyLoader.item
    readonly property var plasmaRows: plasmaLoader.item
    // null while the history is in use.
    readonly property var notificationsModel: plasmaRows ? plasmaRows.model : null
    readonly property alias plasmaModel: allModel
    // Where the history's buttons are pressed. The tests put a recorder here: nothing tells which
    // window a press was given.
    property var actionModel: allModel
    // The clock, and whether an application of this name is installed. The tests put theirs here.
    property var wallClock: function() { return Date.now(); }
    property var hasApplication: function(entry) {
        return String(Core.StandardPaths.locate(Core.StandardPaths.ApplicationsLocation,
            entry + ".desktop")) !== "";
    }
    // How long an application that was not found is not looked for again.
    property int entryRetry: 60000
    // What is remembered; both are bounded.
    readonly property var entryCache: history.entries
    readonly property var closedNumbers: history.gone
    // Of the last read of the history's rows; neither holds more than the held rows.
    readonly property var rowCache: history.rows
    readonly property var copyCache: history.copies
    // What counts the popups for the badge.
    readonly property var popupCounter: activePopups
    property Component historySourceComponent: Qt.createComponent(Qt.resolvedUrl("HistorySource.qml"), ctrl)

    readonly property int notifCount: usesHistory ? historySource.messages : activeCount + expiredCount
    readonly property int activeCount: Math.max(0, Number(allModel.activeNotificationsCount || 0))
    readonly property int unreadCount: Math.max(0, Number(allModel.unreadNotificationsCount || 0))
    // Popups and expired ones, taken at the same moment.
    readonly property int badgeCount: activePopups.total
    readonly property int expiredCount: Math.max(0, Number(allModel.expiredNotificationsCount || 0))

    // What the view needs of the history; without it nothing loads and nothing is new.
    property alias viewAtTop: pager.viewAtTop
    // The view that shows the history, asked what is on screen.
    property alias reader: pager.reader
    readonly property bool loading: pager.loading
    readonly property bool following: !usesHistory || pager.following
    readonly property int newer: pager.newer
    readonly property int older: pager.older
    readonly property int newCount: pager.newCount
    readonly property string openGroup: pager.openApp === "" ? "" : "g:" + pager.openApp
    // "" while there is nothing to undo.
    property string undoText: ""
    property int undoDelay: 5000
    // How long a widget on the desktop keeps a history that cannot be used: longer than a restart
    // of the agent takes.
    property int lostDelay: 10000
    // Messages that are still to be closed in Plasma after a "Clear".
    property int closingLeft: 0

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
    // The answer to something the user did: show it now.
    signal rowsReady()
    // A page of the history did not come.
    signal failed()
    // What the user clicked will not come.
    signal clickFailed(bool newest)

    function shellQuote(arg) {
        return "'" + String(arg || "").replace(/'/g, "'\\''") + "'";
    }

    QtObject {
        id: history

        property bool used: false
        // A panel that was open when this was made and has not been closed since: a widget on the
        // desktop.
        property bool neverClosed: true
        // Of this opening: the first page has come, or has not and Plasma's list is shown instead.
        property bool shown: false
        property bool missed: false
        // Hint of a desktop entry -> { entry: the installed one, "" for none; at: when looked up }.
        property var entries: new Map()
        // The "Clear" that can still be undone.
        property var clear: null
        // Plasma's number of a message -> its time, still to be closed.
        property var closing: new Map()
        // What the agent no longer has, or is about to lose, while Plasma still shows it: none of
        // it may be handed back. Every "Clear" whose end is open; number -> time of what is being
        // deleted; number -> when it was closed, as Plasma's model drops it only a moment later.
        property var open: new Set()
        property var deleting: new Map()
        property var gone: new Map()
        // Key of a row -> what it was built from, and the row.
        property var rows: new Map()
        // Plasma's number -> what a card takes from that copy, null when Plasma has none. Emptied at
        // every change of Plasma's model.
        property var copies: new Map()

        function forgetRows() {
            rows = new Map();
            copies = new Map();
        }

        readonly property bool usable: ctrl.historySource !== null && ctrl.historySource.ready
            && ctrl.historySource.retentionDays > 0
        onUsableChanged: {
            ctrl.chooseList();
            if (usable) {
                filler.start();
            } else {
                filler.stop();
            }
        }
    }

    HistoryFill {
        id: filler
        controller: ctrl
        model: allModel
        backend: historyLoader.item
    }

    Loader {
        id: plasmaLoader
        active: !ctrl.usesHistory
        sourceComponent: PlasmaRows {
            controller: ctrl
            onChanged: ctrl.rowsChanged()
        }
    }

    // A Loader, so a Plasma without the D-Bus QML module keeps Plasma's list.
    Loader {
        id: historyLoader
        sourceComponent: ctrl.historySourceComponent.status === Component.Ready
            ? ctrl.historySourceComponent : null
    }

    Connections {
        target: historyLoader.item

        function onChanged() {
            pager.changed();
        }

        function onClosed(number) {
            ctrl.noteClosed(number);
        }
    }

    HistoryPager {
        id: pager
        backend: historyLoader.item
        active: history.used && ctrl.panelOpen

        onActiveChanged: {
            if (!active) {
                history.shown = false;
                history.forgetRows();
            }
        }
        onRowsReady: {
            history.shown = history.shown || !loading;
            // The change first: the answer is shown at once and takes the wait of the change with it.
            ctrl.rowsChanged();
            ctrl.rowsReady();
        }
        onRowsChanged: {
            history.shown = true;
            ctrl.rowsChanged();
        }
        onFailed: ctrl.pageFailed()
        onClickFailed: function(newest) { ctrl.clickFailed(newest); }
    }

    // Every message, expired ones too: the counts, the buttons of the history's rows and closing. It
    // also keeps Plasma's notification server running.
    NotificationManager.Notifications {
        id: allModel

        showNotifications: true
        showJobs: false
        showExpired: true
        showDismissed: false
        groupMode: NotificationManager.Notifications.GroupDisabled
        urgencies: NotificationManager.Notifications.LowUrgency
            | NotificationManager.Notifications.NormalUrgency
            | NotificationManager.Notifications.CriticalUrgency

        onRowsInserted: ctrl.plasmaChanged()
        onRowsRemoved: ctrl.plasmaChanged()
        onDataChanged: ctrl.plasmaChanged()
        onLayoutChanged: ctrl.plasmaChanged()
        onModelReset: ctrl.plasmaChanged()

        // As in PlasmaRows: an instance made after messages have arrived must filter again to
        // see them.
        Component.onCompleted: {
            showExpired = false;
            showExpired = true;
        }
    }

    Timer {
        id: lostTimer
        interval: ctrl.lostDelay
        onTriggered: {
            history.used = false;
            // Plasma's list, when it is empty, says nothing by itself.
            ctrl.rowsChanged();
        }
    }

    Timer {
        id: undoTimer
        onTriggered: ctrl.settleClear()
    }

    // One step per turn of the event loop, so that closing hundreds does not stall the desktop.
    Timer {
        id: closingTimer
        interval: 1
        repeat: true
        onTriggered: ctrl.closeStep()
    }

    Timer {
        id: countPause
        interval: 200
        onTriggered: {
            if (activePopups.stale) {
                activePopups.countNow();
            }
        }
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
        urgencies: allModel.urgencies

        property int unread: 0
        property int total: 0
        property int runs: 0
        // Plasma counts the expired ones that are not read, and at once.
        readonly property int expiredUnread: ctrl.unreadCount
        onExpiredUnreadChanged: changed()
        // A change that no count has seen.
        property bool stale: false
        onCountChanged: changed()
        onLastReadChanged: changed()
        onDataChanged: changed()
        Component.onCompleted: changed()

        // A burst changes the model hundreds of times a second: one count per wait, the first at
        // once. A wait that runs is not started again, so a stream is counted too.
        function changed() {
            stale = true;
            if (!countPause.running) {
                countNow();
            }
        }

        function countNow() {
            countPause.start();
            Qt.callLater(recount);
        }

        // Every date that comes to JavaScript costs a mktime and a look at /etc/localtime.
        function recount() {
            ++runs;
            stale = false;
            const read = lastRead;
            let popups = 0;
            for (let row = 0; row < count; ++row) {
                const idx = index(row, 0);
                if (!data(idx, NotificationManager.Notifications.ReadRole)
                        && (data(idx, NotificationManager.Notifications.UpdatedRole)
                            || data(idx, NotificationManager.Notifications.CreatedRole)) > read) {
                    ++popups;
                }
            }
            unread = popups;
            total = expiredUnread + popups;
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
        allModel.lastRead = new Date();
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

    // 0 for a date Plasma does not know.
    function timeOf(date) {
        return date && !isNaN(date.getTime()) && date.getFullYear() > 1970 ? date.getTime() : 0;
    }

    function iconOf(icon, applicationIcon) {
        return String(icon || "").trim() || String(applicationIcon || "").trim()
            || "preferences-desktop-notification-bell";
    }

    function actionsJsonOf(names, labels) {
        return JSON.stringify(names.map(function(name, i) {
            return { name: String(name || ""), label: String(labels[i] || name || "") };
        }));
    }

    // Invokes an action, or with actionId null the default one, of the message at `idx`.
    function invokeOn(model, idx, actionId, sourceWindow) {
        // Plasma shares the source model. Supply the click's window for Wayland activation.
        const previousWindow = model.window;
        if (previousWindow !== undefined) {
            model.window = sourceWindow;
        }
        try {
            if (actionId === null) {
                model.invokeDefaultAction(idx, NotificationManager.Notifications.Close);
            } else {
                model.invokeAction(idx, actionId, NotificationManager.Notifications.Close);
            }
        } finally {
            if (previousWindow !== undefined) {
                model.window = previousWindow;
            }
        }
    }

    // ---- which list ----

    function chooseList() {
        if (!panelOpen) {
            lostTimer.stop();
            history.used = history.usable && !history.missed;
        } else if (history.neverClosed) {
            if (history.usable) {
                lostTimer.stop();
                history.used = !history.missed;
            } else {
                // What comes back is tried again.
                history.missed = false;
                if (history.used) {
                    lostTimer.start();
                }
            }
        }
    }

    function pageFailed() {
        if (history.shown) {
            failed();
            return;
        }
        // Not even the first page: Plasma's list at once, not an empty panel.
        history.missed = true;
        history.used = false;
        rowsChanged();
        rowsReady();
    }

    function plasmaChanged() {
        history.copies = new Map();
        // The history's rows take their buttons from here.
        if (usesHistory) {
            rowsChanged();
        }
    }

    onPanelOpenChanged: {
        if (!panelOpen) {
            history.neverClosed = false;
            history.missed = false;
            chooseList();
        }
    }

    // ---- Plasma's copy of a message of the history ----

    // A part of the agent's key, cut and cleaned as the agent does it.
    function keyPart(text) {
        let value = String(text || "");
        if (value.length > 512) {
            const points = Array.from(value);
            if (points.length > 512) {
                value = points.slice(0, 511).join("") + "…";
            }
        }
        return value.replace(/[\u0000-\u001f\u007f-\u009f]/g, "");
    }

    // The "desktop-entry" hint as the sender gave it.
    function hintOf(idx) {
        const roles = NotificationManager.Notifications;
        const hints = allModel.data(idx, roles.HintsRole);
        const hint = hints ? hints["desktop-entry"] : undefined;
        return typeof hint === "string" ? hint : String(allModel.data(idx, roles.DesktopEntryRole) || "");
    }

    // The entry as the agent takes a hint: without ".desktop", and only of an installed application.
    // Plasma does not know one for every hint the agent takes.
    function entryOf(hint, known) {
        const name = hint.replace(/\.desktop$/, "");
        if (name === "" || name === known || name.indexOf("/") >= 0) {
            return name === known ? name : "";
        }
        return installedEntry(name);
    }

    // The entry of that name, "" when no such application is installed; in lower case too, as the
    // agent looks.
    function installedEntry(name) {
        // No file can have a longer name.
        if (name.length > 255) {
            return "";
        }
        const now = wallClock();
        const known = history.entries.get(name);
        // One that was missing may have been installed meanwhile.
        if (known && (known.entry !== "" || now >= known.at && now - known.at < entryRetry)) {
            return known.entry;
        }
        const entry = [name, name.toLowerCase()].find(hasApplication) || "";
        history.entries.delete(name);
        if (history.entries.size >= 256) {
            history.entries.delete(history.entries.keys().next().value);
        }
        history.entries.set(name, { entry: entry, at: now });
        return entry;
    }

    // What of a message in Plasma says whose it is.
    function senderOf(idx) {
        const roles = NotificationManager.Notifications;
        return { hint: hintOf(idx), entry: allModel.data(idx, roles.DesktopEntryRole),
            name: allModel.data(idx, roles.ApplicationNameRole),
            origin: allModel.data(idx, roles.OriginNameRole) };
    }

    // The agent keys a message like this.
    function keyOf(sender) {
        return keyPart(entryOf(sender.hint, sender.entry) || sender.name) + "\n" + keyPart(sender.origin);
    }

    function appKey(idx) {
        return keyOf(senderOf(idx));
    }

    // Number -> index, for those of `numbers` that Plasma has, in one pass.
    function plasmaCopies(numbers) {
        const found = new Map();
        for (let row = 0; row < allModel.count && found.size < numbers.size; ++row) {
            const idx = allModel.index(row, 0);
            const number = allModel.data(idx, NotificationManager.Notifications.IdRole);
            if (numbers.has(number)) {
                found.set(number, idx);
            }
        }
        return found;
    }

    // Plasma's numbers start at 1 again with plasmashell, so the app must be the same too.
    function sameMessage(copies, message) {
        const idx = copies.get(message.plasmaId);
        return idx && appKey(idx) === message.app ? idx : null;
    }

    function plasmaCopy(message) {
        return message.plasmaId > 0 ? sameMessage(plasmaCopies(new Set([message.plasmaId])), message) : null;
    }

    // Kept for longer than Plasma's model takes to drop the row, and not for good.
    function noteClosed(number) {
        const now = wallClock();
        for (const [each, when] of history.gone) {
            // A time ahead of the clock is from before it was set back.
            if (now >= when && now - when < 10000) {
                break;
            }
            history.gone.delete(each);
        }
        history.gone.delete(number);
        history.gone.set(number, now);
        if (history.gone.size > 1000) {
            history.gone.delete(history.gone.keys().next().value);
        }
    }

    // Whether this version of a message must not be handed to the agent.
    function isHeldBack(number, time) {
        const closed = history.gone.get(number);
        if (closed !== undefined && time <= closed) {
            const age = wallClock() - closed;
            if (age >= 0 && age < 10000) {
                return true;
            }
        }
        if (history.closing.get(number) === time || history.deleting.get(number) === time) {
            return true;
        }
        for (const clear of history.open) {
            if (clear.marks.get(number) === time) {
                clear.leftOut = true;
                return true;
            }
        }
        return false;
    }

    // ---- the rows ----

    // The message of a card of the history, null when it is no longer held.
    function historyMessage(key) {
        const entry = pager.entries().find(function(each) { return each.key === key; });
        return entry && !entry.isGroup ? entry.message : null;
    }

    // What a card takes from Plasma's copy of its message.
    function copyOf(idx) {
        const roles = NotificationManager.Notifications;
        const get = function(role) { return allModel.data(idx, role); };
        return {
            at: idx.row,
            sender: senderOf(idx),
            iconName: iconOf(get(roles.IconNameRole), get(roles.ApplicationIconNameRole)),
            actionsJson: actionsJsonOf(Array.from(get(roles.ActionNamesRole) || []), get(roles.ActionLabelsRole) || []),
            hasDefaultAction: get(roles.HasDefaultActionRole) === true
        };
    }

    // Number -> what of Plasma's copy of it, for the numbers of the held rows. Plasma is only asked
    // for those not seen since its model changed.
    function copiesOf(entries) {
        const numbers = new Set();
        for (const entry of entries) {
            if (entry.message.plasmaId > 0) {
                numbers.add(entry.message.plasmaId);
            }
        }
        const copies = history.copies;
        const unseen = new Set();
        for (const number of numbers) {
            if (!copies.has(number)) {
                unseen.add(number);
            }
        }
        if (unseen.size > 0) {
            const found = plasmaCopies(unseen);
            for (const number of unseen) {
                copies.set(number, found.has(number) ? copyOf(found.get(number)) : null);
            }
        }
        for (const number of copies.keys()) {
            if (!numbers.has(number)) {
                copies.delete(number);
            }
        }
        return copies;
    }

    // Two plain objects with the same values: a page that is fetched again brings its messages anew.
    function alike(one, other) {
        if (one === other) {
            return true;
        }
        const names = Object.keys(one);
        return names.length === Object.keys(other).length
            && names.every(function(name) { return one[name] === other[name]; });
    }

    // Whether the row built from `made` is still the one of `entry` with that copy.
    function stillIs(made, entry, copy) {
        return made.isGroup === entry.isGroup && made.isInGroup === entry.isInGroup
            && made.groupExpanded === entry.groupExpanded && made.groupCount === entry.groupCount
            && (made.copy === copy || made.copy !== null && copy !== null && made.copy.iconName === copy.iconName
                && made.copy.actionsJson === copy.actionsJson && made.copy.hasDefaultAction === copy.hasDefaultAction)
            && alike(made.message, entry.message);
    }

    // The time of the copy a row is made from, for the version a card shows. Not read with every
    // copy: each date costs a mktime, and the copies are taken at every change of Plasma's model.
    function markOf(copy, number) {
        let idx = allModel.index(copy.at, 0);
        if (allModel.data(idx, NotificationManager.Notifications.IdRole) !== number) {
            idx = plasmaCopies(new Set([number])).get(number);
        }
        return idx ? plasmaTime(idx) : 0;
    }

    function historyRow(entry, copy, mark) {
        const message = entry.message;
        const card = !entry.isGroup;
        return {
            key: entry.key,
            notificationId: copy ? message.plasmaId : 0,
            isGroup: entry.isGroup,
            isInGroup: entry.isInGroup,
            groupExpanded: entry.groupExpanded,
            groupCount: entry.groupCount,
            appName: String(message.appName || i18n("Notification")),
            summary: card ? String(message.summary || "") : "",
            body: card ? cleanNotificationBody(message.body) : "",
            iconName: copy ? copy.iconName : iconOf(message.icon, ""),
            timeMs: message.timeMs,
            createdMs: message.createdMs,
            critical: message.critical === true,
            closable: true,
            hasDefaultAction: card && copy !== null && copy.hasDefaultAction,
            actionsJson: card && copy ? copy.actionsJson : "[]",
            desktopEntry: String(message.desktopEntry || ""),
            linksJson: card ? String(message.linksJson || "") : "",
            mark: mark
        };
    }

    // A row whose message and copy did not change is the same object as at the last read.
    function historyRows() {
        const entries = pager.entries();
        const copies = copiesOf(entries);
        const kept = new Map();
        const rows = entries.map(function(entry) {
            const message = entry.message;
            const found = copies.get(message.plasmaId) || null;
            // Looked at each time: an application may be installed meanwhile.
            const copy = found && keyOf(found.sender) === message.app ? found : null;
            let made = history.rows.get(entry.key);
            if (!made || !stillIs(made, entry, copy)) {
                // The mark stays with this version of the message: a copy that changes while the
                // history still has the old one is a newer message.
                const mark = made && made.mark && alike(made.message, message) ? made.mark
                    : copy && !entry.isGroup ? markOf(copy, message.plasmaId) : 0;
                made = { message: message, copy: copy, mark: mark, isGroup: entry.isGroup, isInGroup: entry.isInGroup,
                    groupExpanded: entry.groupExpanded, groupCount: entry.groupCount,
                    row: historyRow(entry, copy, mark) };
            } else {
                // What was read last: the next read finds the same objects, and the old ones go.
                made.message = message;
                made.copy = copy;
            }
            kept.set(entry.key, made);
            return made.row;
        });
        history.rows = kept;
        return rows;
    }

    // What the cards show, newest state, in display order.
    function readRows() {
        // Plasma's list says that it changed while it is made, before it is there.
        return usesHistory ? historyRows() : plasmaRows ? plasmaRows.readRows() : [];
    }

    function rowForKey(key) {
        return usesHistory ? readRows().findIndex(function(row) { return row.key === key; })
            : plasmaRows.rowForKey(key);
    }

    function loadOlder() {
        pager.loadOlder();
    }

    function loadNewer() {
        pager.loadNewer();
    }

    function loadMoreGroups() {
        pager.loadMoreGroups();
    }

    function toNewest() {
        pager.toNewest();
    }

    function toggleGroup(key) {
        if (!usesHistory) {
            plasmaRows.toggleGroup(key);
        } else if (key.startsWith("g:")) {
            pager.toggle(key.slice(2));
        }
    }

    function collapseAllGroups() {
        if (!usesHistory) {
            plasmaRows.collapseAllGroups();
        } else if (pager.openApp !== "") {
            pager.toggle(pager.openApp);
        }
    }

    // ---- closing ----

    // Whether Plasma's copy is another version than the card with that mark shows.
    function isNewerCopy(idx, mark) {
        return mark !== undefined && plasmaTime(idx) !== mark;
    }

    function closeRow(key, mark) {
        if (!usesHistory) {
            plasmaRows.closeRow(key, mark);
            return;
        }
        if (key.startsWith("g:")) {
            const entry = pager.entries().find(function(each) { return each.key === key; });
            if (entry) {
                clearHistory(entry.app, key, i18n("%1 cleared", entry.name || i18n("Notification")));
            }
            return;
        }
        const message = historyMessage(key);
        if (!message) {
            return;
        }
        const copy = plasmaCopy(message);
        // What is there now was not on the card: neither it nor its row goes. A card made with a copy
        // (it has a mark) whose number is another application's now was replaced as well.
        if (copy ? isNewerCopy(copy, mark) : mark > 0 && plasmaCopies(new Set([message.plasmaId])).size > 0) {
            pager.reload();
            return;
        }
        const marks = copy ? new Map([[message.plasmaId, plasmaTime(copy)]]) : new Map();
        pager.drop(key);
        for (const [number, time] of marks) {
            history.deleting.set(number, time);
        }
        // Plasma's copy goes only afterwards: the agent deletes what Plasma reports as closed, so a
        // failed Delete could not bring the row back.
        historySource.deleteMessage(message.id, function(done) {
            if (done) {
                ctrl.closeInPlasma(marks);
            } else {
                pager.reload();
            }
            history.deleting.delete(message.plasmaId);
        });
    }

    function clearAll() {
        if (usesHistory) {
            clearHistory(null, "", i18n("Notifications cleared"));
        } else {
            plasmaRows.clearAll();
        }
    }

    function plasmaTime(idx) {
        return timeOf(allModel.data(idx, NotificationManager.Notifications.UpdatedRole))
            || timeOf(allModel.data(idx, NotificationManager.Notifications.CreatedRole));
    }

    // The agent hides the rows; Plasma's copies are closed only when Undo can no longer bring them
    // back, and only those that are here now and are not replaced until then.
    function clearHistory(app, key, text) {
        // Only one can be undone.
        settleClear();
        history.entries.clear();
        const marks = new Map();
        for (let row = 0; row < allModel.count; ++row) {
            const idx = allModel.index(row, 0);
            if (app === null || appKey(idx) === app) {
                marks.set(allModel.data(idx, NotificationManager.Notifications.IdRole), plasmaTime(idx));
            }
        }
        // leftOut: the stream to the agent skipped one of them.
        const clear = { token: 0, settled: false, marks: marks, text: text, began: Date.now(), leftOut: false };
        history.clear = clear;
        history.open.add(clear);
        pager.drop(key);
        historySource.hide(app, function(token) {
            ctrl.hidden(clear, token);
        });
    }

    function hidden(clear, token) {
        if (!(token > 0)) {
            // It failed, or there was nothing: show what there is, and close nothing.
            if (history.clear === clear) {
                history.clear = null;
            }
            history.open.delete(clear);
            // Nothing was hidden: what the filling-in left out for it is missing after all.
            if (clear.leftOut && history.usable) {
                filler.start();
            }
            pager.reload();
        } else if (clear.settled) {
            closeInPlasma(clear.marks);
            history.open.delete(clear);
        } else {
            clear.token = token;
            undoText = clear.text;
            undoTimer.interval = Math.max(0, Math.min(undoDelay, clear.began + undoDelay - Date.now()));
            undoTimer.restart();
        }
    }

    // The "Clear" in force, no longer to be undone; null when there is none.
    function takeClear() {
        const clear = history.clear;
        history.clear = null;
        undoTimer.stop();
        undoText = "";
        return clear;
    }

    function settleClear() {
        const clear = takeClear();
        if (clear === null) {
            return;
        }
        clear.settled = true;
        // Without a token yet, hidden() closes them when it comes.
        if (clear.token > 0) {
            closeInPlasma(clear.marks);
            history.open.delete(clear);
        }
    }

    function undo() {
        if (history.clear === null || history.clear.token === 0) {
            return;
        }
        const clear = takeClear();
        clear.undone = true;
        historySource.undo(clear.token, function(back) {
            // Too late: the agent has deleted them.
            if (back === false) {
                ctrl.closeInPlasma(clear.marks);
            }
            history.open.delete(clear);
            // What was skipped and is not among the hidden rows is still missing.
            if (back === true && clear.leftOut && history.usable) {
                filler.start();
            }
            pager.reload();
        });
    }

    // A Center that goes, with its screen or its widget, closes at once what it would have closed
    // later. The agent deletes those rows some seconds later whatever happens, and the next filling-in would
    // bring the copies back.
    function closeWhatWasCleared() {
        // Number -> time, in each source for itself: a message that was replaced has a later time in
        // one of them, and none may hide another.
        const sources = [history.closing, history.deleting];
        for (const clear of history.open) {
            if (!clear.undone) {
                sources.push(clear.marks);
            }
        }
        if (sources.every(function(marks) { return marks.size === 0; })) {
            return;
        }
        // Plasma's model drops the rows only later, so they stay where they are meanwhile.
        for (let row = allModel.count - 1; row >= 0; --row) {
            const idx = allModel.index(row, 0);
            const number = allModel.data(idx, NotificationManager.Notifications.IdRole);
            const time = plasmaTime(idx);
            if (sources.some(function(marks) { return marks.get(number) === time; })) {
                allModel.close(idx);
            }
        }
    }

    Component.onDestruction: closeWhatWasCleared()

    function closeInPlasma(marks) {
        // A message that was replaced has a later time: of two marks of a number the later one stays.
        for (const [number, time] of marks) {
            if (!(history.closing.get(number) > time)) {
                history.closing.set(number, time);
            }
        }
        closingLeft = history.closing.size;
        if (closingLeft > 0) {
            closingTimer.start();
        }
    }

    function closeStep() {
        const closing = history.closing;
        let closed = 0;
        let row = allModel.count - 1;
        for (; row >= 0 && closed < 50 && closing.size > 0; --row) {
            const idx = allModel.index(row, 0);
            const number = allModel.data(idx, NotificationManager.Notifications.IdRole);
            if (!closing.has(number)) {
                continue;
            }
            const unchanged = plasmaTime(idx) === closing.get(number);
            closing.delete(number);
            if (unchanged) {
                noteClosed(number);
                allModel.close(idx);
                ++closed;
            }
        }
        // Every row was looked at: what is left, Plasma no longer has.
        if (row < 0) {
            closing.clear();
        }
        closingLeft = closing.size;
        if (closingLeft === 0) {
            closingTimer.stop();
        }
    }

    function invokeAction(key, actionId, sourceWindow, mark) {
        if (!usesHistory) {
            return plasmaRows.invokeAction(key, actionId, sourceWindow, mark);
        }
        // Looked up at the click: the number may be gone, or another message's by now.
        const message = historyMessage(key);
        const copy = message ? plasmaCopy(message) : null;
        if (!copy) {
            return false;
        }
        if (isNewerCopy(copy, mark)) {
            pager.reload();
            return false;
        }
        invokeOn(actionModel, copy, actionId, sourceWindow);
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
        if (!panelOpen) {
            history.neverClosed = false;
        }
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
