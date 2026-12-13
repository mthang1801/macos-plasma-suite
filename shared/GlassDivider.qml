import QtQuick
import QtQuick.Layouts
import "."

Item {
    id: root

    property int intensity: 1

    Layout.fillWidth: true
    implicitHeight: 9

    Rectangle {
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 8
        anchors.rightMargin: 8
        height: 1
        color: GlassTokens.dividerColor(root.intensity)
    }
}

