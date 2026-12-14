import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "."

Item {
    id: root

    property string text: ""
    property string iconName: ""
    property bool showIcon: true
    property string shortcutText: ""
    property bool destructive: false
    property bool checkable: false
    property bool checked: false
    property bool hasSubmenu: false
    property bool reserveIconSpace: false
    property bool keyboardHighlighted: false
    property string subtitleText: ""
    property int intensity: 1
    readonly property bool pointerHovered: itemHover.hovered

    signal triggered()
    signal hoveredChangedItem(bool hovered)

    Layout.fillWidth: true
    implicitWidth: row.implicitWidth + 20
    implicitHeight: root.subtitleText.length > 0 ? 40 : 30
    opacity: root.enabled ? 1.0 : 0.42

    readonly property bool isHighlighted: (itemHover.hovered || root.keyboardHighlighted) && root.enabled

    Accessible.role: Accessible.MenuItem
    Accessible.name: root.text

    Rectangle {
        id: highlightPill
        anchors.fill: parent
        radius: GlassTokens.radiusItem
        color: root.isHighlighted
            ? (root.destructive
                ? GlassTokens.destructiveHoverFill()
                : GlassTokens.menuItemHoverFill(root.intensity))
            : "transparent"
        border.width: root.isHighlighted ? 1 : 0
        border.color: root.isHighlighted
            ? (root.destructive
                ? Qt.rgba(GlassTokens.destructiveColor.r, GlassTokens.destructiveColor.g, GlassTokens.destructiveColor.b, 0.35)
                : GlassTokens.specularTopColor(root.intensity))
            : "transparent"
        scale: (mouseArea.pressed && root.enabled) ? 0.985 : 1.0

        Behavior on color {
            ColorAnimation {
                duration: GlassTokens.animFast
                easing.type: Easing.OutCubic
            }
        }

        Behavior on scale {
            NumberAnimation {
                duration: GlassTokens.animFast
                easing.type: Easing.OutCubic
            }
        }
    }

    RowLayout {
        id: row
        anchors.fill: parent
        anchors.leftMargin: 10
        anchors.rightMargin: 10
        spacing: 8

        Item {
            id: iconSlot
            visible: root.reserveIconSpace || root.checkable || (root.showIcon && root.iconName.length > 0)
            Layout.preferredWidth: 16
            Layout.preferredHeight: 16
            Layout.alignment: Qt.AlignVCenter

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 15
                height: 15
                visible: root.checkable ? root.checked : (root.showIcon && root.iconName.length > 0)
                source: root.checkable ? "checkmark-symbolic" : root.iconName
                isMask: root.checkable || root.iconName.endsWith("-symbolic")
                color: root.destructive ? GlassTokens.destructiveColor : GlassTokens.textPrimary
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            spacing: 1

            Label {
                id: labelText
                Layout.fillWidth: true
                text: root.text
                font.pixelSize: 13
                color: root.destructive ? GlassTokens.destructiveColor : GlassTokens.textPrimary
                elide: Text.ElideRight
            }

            Label {
                visible: root.subtitleText.length > 0
                Layout.fillWidth: true
                text: root.subtitleText
                font.pixelSize: 11
                color: GlassTokens.textMuted
                elide: Text.ElideRight
            }
        }

        Label {
            id: shortcutLabel
            visible: root.shortcutText.length > 0
            Layout.alignment: Qt.AlignVCenter
            text: root.shortcutText
            font.pixelSize: 11
            color: GlassTokens.textMuted
        }

        Label {
            visible: root.hasSubmenu
            Layout.alignment: Qt.AlignVCenter
            text: "›"
            font.pixelSize: 15
            font.weight: Font.Medium
            color: GlassTokens.textMuted
        }
    }

    HoverHandler {
        id: itemHover
        onHoveredChanged: root.hoveredChangedItem(hovered)
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        enabled: root.enabled
        hoverEnabled: true
        cursorShape: root.enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: root.triggered()
    }
}

