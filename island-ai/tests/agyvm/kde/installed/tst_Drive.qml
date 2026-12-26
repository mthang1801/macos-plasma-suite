import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus
import "driver" as Trial
import "tab" as Tab

// What stands for plasmashell in rehearse.sh: an Island of the shape the driver
// looks for, holding the real tab, and the driver itself.
Item {
    id: shell
    width: 800
    height: 700

    Component.onCompleted: {
        // The helper takes requests from the owner of this name only.
        DBus.SessionBus.asyncCall({ service: "org.freedesktop.DBus", path: "/org/freedesktop/DBus", iface: "org.freedesktop.DBus",
            member: "RequestName", signature: "(su)", arguments: [new DBus.string("org.kde.plasmashell"), new DBus.uint32(0)] },
            () => {}, () => {})
    }

    Item {
        id: island
        property string activeTab: "media"
        property bool expanded: false
        function openTab(id) {
            activeTab = id
            window.isExpanded = true
            window.visible = true
        }

        // As overlay-ui.sh puts it into the Island's main.qml.
        Tab.AiOpener {
            shown: island.activeTab === "ai" && window.isExpanded
            onOpenRequested: island.openTab("ai")
        }

        data: [
            Window {
                id: window
                width: 420
                height: 520
                visible: false
                property bool isExpanded: false
                function collapse() {
                    isExpanded = false
                    visible = false
                }

                Loader {
                    objectName: "aiTrialLoader"
                    anchors.fill: parent
                    active: island.activeTab === "ai"
                    source: "tab/TrialChat.qml"
                }
            }
        ]
    }

    Trial.Driver {}

    TestCase {
        name: "Drive"
        when: windowShown
        // Ends with the sandbox; rehearse.sh only needs the event loop.
        function test_serve() {
            wait(590000)
        }
    }
}
