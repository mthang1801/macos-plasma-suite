import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Item {
    id: lensPill

    property bool active: false
    property bool showLabel: false
    property int glassIntensity: 1

    signal clicked()

    implicitWidth: Math.max(28, Math.round(rowLayout.implicitWidth + (showLabel ? 14 : 10)))
    implicitHeight: 28
    Layout.preferredWidth: implicitWidth
    Layout.minimumWidth: implicitWidth
    Layout.fillHeight: true

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        radius: 7
        color: lensPill.active
            ? Glass.GlassTokens.pillActiveFill(lensPill.glassIntensity)
            : (mouseArea.containsMouse
                ? Glass.GlassTokens.pillHoverFill(lensPill.glassIntensity)
                : "transparent")

        Behavior on color {
            ColorAnimation { duration: Glass.GlassTokens.animFast }
        }
    }

    RowLayout {
        id: rowLayout
        anchors.centerIn: parent
        spacing: 5

        Kirigami.Icon {
            Layout.preferredWidth: 16
            Layout.preferredHeight: 16
            Layout.alignment: Qt.AlignVCenter
            source: "view-barcode-qr"
            isMask: true
            color: lensPill.active ? "#5AC8FA" : Glass.GlassTokens.textPrimary
        }

        Label {
            visible: lensPill.showLabel
            text: i18n("Visual")
            font.pixelSize: 12
            font.weight: Font.Medium
            color: Glass.GlassTokens.textPrimary
            Layout.alignment: Qt.AlignVCenter
        }

        Rectangle {
            visible: lensPill.active
            Layout.preferredWidth: 5
            Layout.preferredHeight: 5
            radius: 3
            Layout.alignment: Qt.AlignVCenter
            color: "#5AC8FA"
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: lensPill.clicked()
    }
}
