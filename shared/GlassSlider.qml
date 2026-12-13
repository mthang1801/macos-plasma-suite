import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "."

GlassTile {
    id: root

    property string title: ""
    property real value: 50
    property real from: 0
    property real to: 100
    property real stepSize: 1
    property string leftIcon: ""
    property string rightIcon: ""
    property string accessoryIcon: ""
    property bool accessoryActive: false
    property string accessoryTooltip: ""
    property bool sliderEnabled: true
    property bool titleClickable: false
    property string titleTooltip: ""

    signal moved(real newValue)
    signal interactionFinished(real finalValue)
    signal leftIconClicked()
    signal titleClicked()
    signal accessoryClicked()

    readonly property real clampedRatio: {
        const span = root.to - root.from;
        if (span <= 0) {
            return 0;
        }
        return Math.max(0, Math.min(1, (root.value - root.from) / span));
    }

    shape: "pill"
    clickable: false
    implicitWidth: 320
    implicitHeight: root.title.length > 0 ? 52 : 34

    function valueFromX(posX) {
        if (trackArea.width <= 0) {
            return root.value;
        }
        const ratio = Math.max(0, Math.min(1, posX / trackArea.width));
        let nextVal = root.from + ratio * (root.to - root.from);
        if (root.stepSize > 0) {
            nextVal = Math.round(nextVal / root.stepSize) * root.stepSize;
        }
        return Math.max(root.from, Math.min(root.to, nextVal));
    }

    function updateFromX(posX) {
        if (!root.enabled || !root.sliderEnabled || trackArea.width <= 0) {
            return;
        }
        root.moved(root.valueFromX(posX));
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 14
        anchors.rightMargin: root.accessoryIcon.length > 0 ? 8 : 14
        anchors.topMargin: root.title.length > 0 ? 7 : 4
        anchors.bottomMargin: root.title.length > 0 ? 7 : 4
        spacing: 10

        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 4
            opacity: root.sliderEnabled ? 1.0 : 0.48

            Label {
                id: titleLabel
                visible: root.title.length > 0
                text: root.title
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: (root.titleClickable && titleMouse.containsMouse)
                    ? GlassTokens.textPrimary
                    : GlassTokens.textSecondary
                elide: Text.ElideRight
                Layout.fillWidth: true

                MouseArea {
                    id: titleMouse
                    anchors.fill: parent
                    enabled: root.titleClickable
                    hoverEnabled: root.titleClickable
                    cursorShape: root.titleClickable ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: function() { root.titleClicked(); }
                }

                ToolTip.visible: titleMouse.containsMouse && root.titleTooltip.length > 0
                ToolTip.text: root.titleTooltip
            }

            RowLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 8

                Item {
                    visible: root.leftIcon.length > 0
                    implicitWidth: 16
                    implicitHeight: 16
                    Layout.alignment: Qt.AlignVCenter

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 14
                        height: 14
                        source: root.leftIcon
                        isMask: true
                        color: GlassTokens.textSecondary
                    }

                    MouseArea {
                        anchors.fill: parent
                        enabled: root.enabled && root.sliderEnabled
                        cursorShape: (root.enabled && root.sliderEnabled) ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: root.leftIconClicked()
                    }
                }

                Item {
                    id: trackArea
                    Layout.fillWidth: true
                    implicitHeight: 20
                    Layout.alignment: Qt.AlignVCenter

                    // Background recessed trough
                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        height: 6
                        radius: 3
                        color: GlassTokens.isDark
                            ? Qt.rgba(1.0, 1.0, 1.0, 0.22)
                            : Qt.rgba(0.05, 0.08, 0.14, 0.18)
                    }

                    // Active white luminous fill bar
                    Rectangle {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.max(6, trackArea.width * root.clampedRatio)
                        height: 6
                        radius: 3
                        color: GlassTokens.isDark ? "#ffffff" : GlassTokens.textPrimary
                    }

                    // Crisp white pill knob
                    Rectangle {
                        id: thumb
                        width: trackMouse.pressed ? 16 : 14
                        height: width
                        radius: width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        x: Math.max(0, Math.min(trackArea.width - width, (trackArea.width - width) * root.clampedRatio))
                        color: "#ffffff"
                        border.width: 1
                        border.color: Qt.rgba(0.0, 0.0, 0.0, 0.18)

                        Behavior on width {
                            NumberAnimation {
                                duration: GlassTokens.animFast
                                easing.type: Easing.OutCubic
                            }
                        }
                    }

                    MouseArea {
                        id: trackMouse
                        anchors.fill: parent
                        enabled: root.enabled && root.sliderEnabled
                        preventStealing: true
                        cursorShape: (root.enabled && root.sliderEnabled) ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onPressed: function(mouse) { root.updateFromX(mouse.x); }
                        onPositionChanged: function(mouse) {
                            if (pressed) {
                                root.updateFromX(mouse.x);
                            }
                        }
                        onReleased: function(mouse) {
                            if (root.enabled && root.sliderEnabled && trackArea.width > 0) {
                                root.interactionFinished(root.valueFromX(mouse.x));
                            }
                        }
                        onWheel: function(wheel) {
                            if (!root.enabled || !root.sliderEnabled) {
                                return;
                            }
                            const delta = wheel.angleDelta.y >= 0 ? Math.max(root.stepSize, 3) : -Math.max(root.stepSize, 3);
                            const nextVal = Math.max(root.from, Math.min(root.to, root.value + delta));
                            root.moved(nextVal);
                            wheel.accepted = true;
                        }
                    }
                }

                Kirigami.Icon {
                    visible: root.rightIcon.length > 0
                    implicitWidth: 15
                    implicitHeight: 15
                    source: root.rightIcon
                    isMask: true
                    color: GlassTokens.textPrimary
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }

        // Optional right-side circular accessory button (e.g., Night Light / Audio Output)
        GlassTile {
            visible: root.accessoryIcon.length > 0
            shape: "circle"
            active: root.accessoryActive
            intensity: root.intensity
            fillOpacity: root.fillOpacity >= 0 ? Math.min(0.95, root.fillOpacity + 0.08) : -1
            tintMode: root.tintMode
            implicitWidth: 32
            implicitHeight: 32
            accessibleName: root.accessoryTooltip
            Layout.alignment: Qt.AlignVCenter
            onClicked: root.accessoryClicked()

            ToolTip.visible: hovered && root.accessoryTooltip.length > 0
            ToolTip.text: root.accessoryTooltip

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 16
                height: 16
                source: root.accessoryIcon
                isMask: true
                color: root.accessoryActive ? "#ffffff" : GlassTokens.textPrimary
            }
        }
    }
}

