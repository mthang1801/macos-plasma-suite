import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.workspace.dbus as DBus

PlasmoidItem {
    id: root
    preferredRepresentation: fullRepresentation
    fullRepresentation: Rectangle {
        id: parentWindow
        Layout.preferredWidth: 640
        Layout.preferredHeight: 480
        color: "#24272d"
        Text {
            anchors.centerIn: parent
            color: "white"
            text: "Island AI   ·   Offline window probe"
        }

        // The only return path for the challenge is a targeted method reply.
        // Do not print or persist the response or its arguments.
        property string owner: ""
        function request(member, args, next) {
            const pending = DBus.SessionBus.asyncCall({
                service: parentWindow.owner,
                path: "/Probe",
                iface: "org.example.IslandProbe",
                member: member,
                signature: args.length ? "(s)" : "",
                arguments: args.length ? [String(args[0])] : []
            })
            function receive() {
                if (!pending.isError) next(String(pending.value))
                else console.warn("WINDOW_DBUS_ERROR", pending.error.name)
            }
            if (pending.isFinished) receive()
            else pending.finished.connect(receive)
        }

        Timer {
            interval: 600
            running: parent.visible && parent.Window.window !== null && parent.Window.window.visible
            onTriggered: {
                const pending = DBus.SessionBus.asyncCall({
                    service: "org.freedesktop.DBus",
                    path: "/org/freedesktop/DBus",
                    iface: "org.freedesktop.DBus",
                    member: "GetNameOwner",
                    arguments: ["org.example.IslandProbe"]
                })
                function resolved() {
                    if (pending.isError || !String(pending.value).startsWith(":")) return
                    parentWindow.owner = String(pending.value)
                    parentWindow.checkProof()
                }
                if (pending.isFinished) resolved()
                else pending.finished.connect(resolved)
            }
        }
        function checkProof() {
            request("Challenge", [], function(token) {
                if (!token.length) return
                parentWindow.request("Prove", ["forged"], function() {
                    parentWindow.request("Prove", [token], function() {
                        parentWindow.request("Prove", [token], function() {})
                    })
                })
            })
        }
    }
}
