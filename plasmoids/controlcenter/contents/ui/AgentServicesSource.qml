import QtQml
import QtQml.Models
import org.kde.plasma.workspace.dbus as DBus

// What macosglass-agent says about the system services. SystemServicesController loads this file
// through a Loader, because it is the only one that needs Plasma's D-Bus module.
// The root is a QtObject: an Item already has a "state".
QtObject {
    id: source

    readonly property bool registered: watcher.registered // the service name has an owner
    readonly property bool ready: registered && reader !== null && reader.fresh
        && String(reader.properties.Ready) === "true"
    readonly property string state: ready ? String(reader.properties.State || "") : ""
    // Refresh() got no answer, or an error. Not sent when the service goes away.
    signal lost()

    // A call that is still waiting says nothing about the agent any more.
    onReadyChanged: {
        if (!ready) {
            settle();
        }
    }

    readonly property string busName: "org.macosglass.Agent"
    readonly property string objectPath: "/org/macosglass/Agent/Services"
    readonly property string serviceInterface: "org.macosglass.Agent.Services1"
    readonly property var reader: holder.object
    property var waiting: null // the Refresh() that has no answer yet

    function refresh() {
        if (!ready || waiting !== null) {
            return;
        }
        // The callbacks can run after this object is destroyed, so they look at "call" first.
        const call = { open: true };
        waiting = call;
        deadline.start();
        DBus.SessionBus.asyncCall({
            service: busName,
            path: objectPath,
            iface: serviceInterface,
            member: "Refresh",
            arguments: []
        }, function() {
            if (call.open) {
                source.settle();
            }
        }, function() {
            // An error reply counts like no reply.
            if (call.open) {
                source.giveUp();
            }
        });
    }

    function settle() {
        if (waiting !== null) {
            waiting.open = false;
            waiting = null;
        }
        deadline.stop();
    }

    function giveUp() {
        settle();
        lost();
    }

    property Timer deadline: Timer {
        interval: 2500
        onTriggered: source.giveUp()
    }

    property var watcher: DBus.DBusServiceWatcher {
        busType: DBus.BusType.Session
        watchedService: source.busName
    }

    // A new reader for each registration. It reads all values when it is made, so nothing of an
    // earlier agent survives, and nothing is asked of an absent service (that would log an error).
    property var holder: Instantiator {
        active: source.watcher.registered
        delegate: DBus.Properties {
            property bool fresh: false
            busType: DBus.BusType.Session
            service: source.busName
            path: source.objectPath
            iface: source.serviceInterface
            onRefreshed: fresh = true
        }
    }

    Component.onDestruction: settle()
}
