import QtQuick
import QtQuick.Layouts
import "."

Item {
    id: root

    property int intensity: 1
    property bool active: false
    readonly property bool hovered: pillHover.hovered
    readonly property bool pressed: mouseArea.pressed
    property real horizontalPadding: 9
    property real verticalPadding: 3
    property string accessibleName: ""
    default property alias contentData: contentRow.data

    signal clicked()
    signal entered()

    implicitWidth: contentRow.implicitWidth + horizontalPadding * 2
    implicitHeight: Math.max(24, contentRow.implicitHeight + verticalPadding * 2)

    Accessible.role: Accessible.Button
    Accessible.name: root.accessibleName

    Rectangle {
        id: pillBody
        anchors.fill: parent
        radius: height / 2
        clip: true
        color: root.active
            ? GlassTokens.pillActiveFill(root.intensity)
            : (root.hovered ? GlassTokens.pillHoverFill(root.intensity) : "transparent")

        scale: root.pressed ? 0.96 : 1.0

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

        // Specular top gloss on hover / active
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            opacity: (root.hovered || root.active) ? 1.0 : 0.0
            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: GlassTokens.surfaceTopGradient(root.intensity)
                }
                GradientStop {
                    position: 0.65
                    color: "transparent"
                }
            }

            Behavior on opacity {
                NumberAnimation {
                    duration: GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
        }

        // Pointer sheen inside capsule
        Rectangle {
            width: 56
            height: 56
            radius: width / 2
            x: pillHover.point.position.x - width / 2
            y: pillHover.point.position.y - height / 2
            color: GlassTokens.sheenColor(root.intensity)
            opacity: (root.hovered || root.active) ? 0.75 : 0.0

            Behavior on opacity {
                NumberAnimation {
                    duration: GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
        }

        // Capsule specular rim border
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            color: "transparent"
            border.width: 1
            border.color: root.active
                ? GlassTokens.specularTopColor(root.intensity)
                : GlassTokens.outerBorderColor(root.intensity)
            opacity: (root.hovered || root.active) ? 1.0 : 0.0

            Behavior on opacity {
                NumberAnimation {
                    duration: GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    RowLayout {
        id: contentRow
        anchors.centerIn: parent
        spacing: 6
    }

    HoverHandler {
        id: pillHover
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.clicked()
        onEntered: root.entered()
    }
}

