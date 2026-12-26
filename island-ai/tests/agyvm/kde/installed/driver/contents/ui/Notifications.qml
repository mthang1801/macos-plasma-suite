import QtQuick
import org.kde.notificationmanager as NotificationManager

// Takes "Mở" of the helper's notification as a click on it does, and switches
// Do Not Disturb. In a file of its own: without the module the rest still runs.
QtObject {
    id: root

    property var model: NotificationManager.Notifications {
        showExpired: true
        showDismissed: true
        showJobs: false
    }
    property var settings: NotificationManager.Settings {}

    function open() {
        for (let row = 0; row < model.count; ++row) {
            const index = model.index(row, 0)
            if (model.data(index, NotificationManager.Notifications.ApplicationNameRole) !== "Island AI")
                continue
            model.invokeDefaultAction(index)
            return { summary: String(model.data(index, NotificationManager.Notifications.SummaryRole)) }
        }
        return { error: "no-notification" }
    }

    function status() {
        return { on: settings.notificationsInhibitedUntil > new Date(),
            inhibited: NotificationManager.Server.inhibited }
    }

    function quiet(on) {
        settings.notificationsInhibitedUntil = on ? new Date(Date.now() + 3600000) : new Date(Date.now() - 1000)
        settings.save()
        return {}
    }
}
