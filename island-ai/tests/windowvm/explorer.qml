import QtQuick
import org.kde.plasma.plasmoid
import org.kde.plasma.private.shell

PlasmoidItem {
    id: root
    property bool foundControl: false
    property bool foundHidden: false
    WidgetExplorer { id: explorer; containment: Plasmoid.containment }
    Instantiator {
        id: entries
        model: explorer.widgetsModel
        delegate: QtObject {
            required property string pluginName
            Component.onCompleted: {
                if (pluginName === "org.example.islandvisible") root.foundControl = true
                if (pluginName === "org.example.islandprobe") root.foundHidden = true
            }
        }
    }
    Timer {
        running: true
        interval: 3000
        onTriggered: { console.warn("WINDOW_COUNT", entries.count); console.warn("WINDOW_CATALOG", root.foundControl, root.foundHidden) }
    }
}
