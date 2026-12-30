import QtQuick
import org.kde.plasma.workspace.dbus as DBus
import "AiBus.js" as Bus
import "AiOpen.js" as AiOpen

// Asks the Island to open at the AI tab when the owner takes "Mở" on a
// notification of the helper. Every Island of the shell has one, and one of them
// answers. Listening starts no helper.
QtObject {
    id: opener

    // The Island shows the AI tab.
    property bool shown: false
    // Whether the helper reports an active turn delivered to the worker.
    property bool busy: false
    signal openRequested()

    onShownChanged: if (shown) AiOpen.used(opener)
    Component.onCompleted: {
        AiOpen.add(opener)
        if (shown)
            AiOpen.used(opener)
    }
    Component.onDestruction: AiOpen.remove(opener)

    // Clear busy when the service leaves the bus without activating it.
    property DBus.DBusServiceWatcher serviceWatcher: DBus.DBusServiceWatcher {
        watchedService: Bus.name
        onRegisteredChanged: {
            if (!registered)
                opener.busy = false
        }
    }

    property DBus.SignalWatcher watcher: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: Bus.name
        path: "/Chat"
        iface: Bus.name
        function dbusOpenRequested() {
            if (AiOpen.chosen(opener))
                opener.openRequested()
        }
        function dbusCompactBusyChanged(value) {
            if (arguments.length === 1 && typeof value === "boolean")
                opener.busy = value
        }
    }
}
