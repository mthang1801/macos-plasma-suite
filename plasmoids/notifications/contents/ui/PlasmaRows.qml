import QtQuick
import org.kde.notificationmanager as NotificationManager
import "MessageLinks.js" as MessageLinks

// The list from Plasma's grouped model, and what can be done with its rows: what the Center shows
// without the history.
Item {
    id: rows

    visible: false

    required property var controller
    readonly property alias model: notifModel

    // The list is read anew at every refresh: the addresses of a message are searched once.
    // Plasma's number -> what they were found in, and json.
    property var linkCache: new Map()
    // More than Plasma keeps.
    readonly property int mostRemembered: 2000

    // Any change of the list.
    signal changed()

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

        onRowsInserted: rows.changed()
        onRowsRemoved: rows.changed()
        onRowsMoved: rows.changed()
        onDataChanged: rows.changed()
        onLayoutChanged: rows.changed()
        onModelReset: rows.changed()

        // Plasma keeps one list for all its models, but a model made after messages have arrived
        // shows none of them until it filters again.
        Component.onCompleted: {
            showExpired = false;
            showExpired = true;
        }
    }

    function roleData(row, role) {
        return notifModel.data(notifModel.index(row, 0), role);
    }

    // One key per row, kept while the message or group lives. Plasma groups by desktop entry,
    // application name and origin, all three; a group row's id is the one of its newest message.
    function rowKeys() {
        const roles = NotificationManager.Notifications;
        return Array.from({ length: notifModel.count }, function(unused, row) {
            return roleData(row, roles.IsGroupRole)
                ? "g:" + JSON.stringify([roles.DesktopEntryRole, roles.ApplicationNameRole, roles.OriginNameRole]
                    .map(function(role) { return roleData(row, role) || ""; }))
                : "n:" + roleData(row, roles.IdRole);
        });
    }

    function rowForKey(key) {
        return rowKeys().indexOf(key);
    }

    function linksOf(number, summary, body) {
        if (summary.indexOf("://") < 0 && body.indexOf("://") < 0) {
            return "";
        }
        // The texts themselves: a replaced message can have the same lengths, and the same time.
        const known = linkCache.get(number);
        if (known && known.summary === summary && known.body === body) {
            return known.json;
        }
        const json = MessageLinks.linksJson(summary, body);
        linkCache.delete(number);
        if (linkCache.size >= mostRemembered) {
            linkCache.delete(linkCache.keys().next().value);
        }
        linkCache.set(number, { summary: summary, body: body, json: json });
        return json;
    }

    // What the cards show, newest state, in display order.
    function readRows() {
        const roles = NotificationManager.Notifications;
        return rowKeys().map(function(key, row) {
            const idx = notifModel.index(row, 0);
            const get = function(role) { return notifModel.data(idx, role); };
            const isGroup = get(roles.IsGroupRole) === true;
            const createdMs = controller.timeOf(get(roles.CreatedRole));
            const names = isGroup ? [] : Array.from(get(roles.ActionNamesRole) || []);
            const labels = get(roles.ActionLabelsRole) || [];
            const number = Number(get(roles.IdRole) || 0);
            const appName = String(get(roles.ApplicationNameRole) || i18n("Notification"));
            const summary = isGroup ? "" : String(get(roles.SummaryRole) || get(Qt.DisplayRole) || "");
            const body = isGroup ? "" : String(get(roles.BodyRole) || "");
            const timeMs = controller.timeOf(get(roles.UpdatedRole)) || createdMs;
            return {
                key: key,
                notificationId: number,
                isGroup: isGroup,
                isInGroup: get(roles.IsInGroupRole) === true,
                groupExpanded: get(roles.IsGroupExpandedRole) === true,
                groupCount: Math.max(0, Number(get(roles.GroupChildrenCountRole) || 0)),
                appName: appName,
                summary: summary,
                body: controller.cleanNotificationBody(body),
                iconName: controller.iconOf(get(roles.IconNameRole), get(roles.ApplicationIconNameRole)),
                timeMs: timeMs,
                // Which version of the message this is; it comes back with a click.
                mark: timeMs,
                createdMs: createdMs,
                critical: get(roles.UrgencyRole) === roles.CriticalUrgency,
                closable: get(roles.ClosableRole) !== false,
                hasDefaultAction: !isGroup && get(roles.HasDefaultActionRole) === true,
                actionsJson: controller.actionsJsonOf(names, labels),
                desktopEntry: String(get(roles.DesktopEntryRole) || ""),
                linksJson: isGroup ? "" : linksOf(number, summary, body)
            };
        });
    }

    // Whether the message was replaced since the card with that mark was made: then nothing is done
    // to it, and the list is read again. A "Clear" of a group takes the whole group as it is.
    function replaced(row, mark) {
        const roles = NotificationManager.Notifications;
        if (mark === undefined || roleData(row, roles.IsGroupRole)) {
            return false;
        }
        const now = controller.timeOf(roleData(row, roles.UpdatedRole))
            || controller.timeOf(roleData(row, roles.CreatedRole));
        if (now === mark) {
            return false;
        }
        changed();
        return true;
    }

    function closeRow(key, mark) {
        const row = rowForKey(key);
        if (row >= 0 && !replaced(row, mark)) {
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

    function invokeAction(key, actionId, sourceWindow, mark) {
        const row = rowForKey(key);
        if (row < 0 || roleData(row, NotificationManager.Notifications.IsGroupRole) || replaced(row, mark)) {
            return false;
        }
        controller.invokeOn(notifModel, notifModel.index(row, 0), actionId, sourceWindow);
        return true;
    }

    function collapseAllGroups() {
        notifModel.collapseAllGroups();
    }
}
