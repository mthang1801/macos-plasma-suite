import QtQuick
import org.kde.plasma.plasmoid

// The panel widget around Driver.qml.
PlasmoidItem {
    preferredRepresentation: fullRepresentation
    fullRepresentation: Item {
        implicitWidth: 2
        implicitHeight: 2
    }

    Driver {}
}
