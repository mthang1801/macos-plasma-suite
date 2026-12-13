import QtQuick
import "."

Item {
    id: root

    property int intensity: 1
    property real radius: GlassTokens.radiusMenu
    property bool enablePointerSheen: true
    default property alias contentData: contentContainer.data

    // Base glass plate + clipped interior layers
    Rectangle {
        id: clipShell
        anchors.fill: parent
        radius: root.radius
        clip: true
        color: GlassTokens.surfaceFill(root.intensity)

        Behavior on color {
            ColorAnimation {
                duration: GlassTokens.animNormal
                easing.type: Easing.OutCubic
            }
        }

        // Liquid vertical depth gloss
        Rectangle {
            anchors.fill: parent
            radius: root.radius
            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: GlassTokens.surfaceTopGradient(root.intensity)
                }
                GradientStop {
                    position: 0.42
                    color: "transparent"
                }
                GradientStop {
                    position: 1.0
                    color: GlassTokens.surfaceBottomGradient(root.intensity)
                }
            }
        }

        // Subtle pointer-following liquid sheen
        Item {
            id: pointerSheenLayer
            anchors.fill: parent
            visible: root.enablePointerSheen
            opacity: surfaceHover.hovered ? 1.0 : 0.0

            Behavior on opacity {
                NumberAnimation {
                    duration: GlassTokens.animNormal
                    easing.type: Easing.OutCubic
                }
            }

            Rectangle {
                id: outerGlow
                width: 150
                height: 150
                radius: width / 2
                x: surfaceHover.point.position.x - width / 2
                y: surfaceHover.point.position.y - height / 2
                color: GlassTokens.sheenColor(root.intensity)
                opacity: 0.45

                Rectangle {
                    anchors.centerIn: parent
                    width: parent.width * 0.55
                    height: parent.height * 0.55
                    radius: width / 2
                    color: GlassTokens.sheenColor(root.intensity)
                    opacity: 0.55
                }
            }
        }

        // Top specular rim highlight (bright upper glass bevel)
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: Math.max(4, root.radius * 0.65)
            anchors.rightMargin: Math.max(4, root.radius * 0.65)
            anchors.topMargin: 1
            height: 1
            color: GlassTokens.specularTopColor(root.intensity)
        }

        // Soft bottom bounce highlight
        Rectangle {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            anchors.leftMargin: Math.max(6, root.radius * 0.8)
            anchors.rightMargin: Math.max(6, root.radius * 0.8)
            anchors.bottomMargin: 1
            height: 1
            color: GlassTokens.specularBottomColor(root.intensity)
        }
    }

    // Inner specular bevel ring
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, root.radius - 1)
        color: "transparent"
        border.width: 1
        border.color: GlassTokens.specularBottomColor(root.intensity)
    }

    // Crisp outer hairline edge
    Rectangle {
        anchors.fill: parent
        radius: root.radius
        color: "transparent"
        border.width: 1
        border.color: GlassTokens.outerBorderColor(root.intensity)
    }

    HoverHandler {
        id: surfaceHover
        enabled: root.enablePointerSheen
    }

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}

