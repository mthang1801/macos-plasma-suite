import QtQuick
import "."

Item {
    id: root

    property int intensity: 1
    property real radius: GlassTokens.radiusMenu
    property real fillOpacity: -1
    property int tintMode: 0
    property bool isPanelBar: false
    property bool showChrome: true
    property bool enablePointerSheen: true
    default property alias contentData: contentContainer.data

    readonly property bool flushPanelBar: root.isPanelBar && root.radius <= 0

    // Base glass plate + clipped interior layers
    Rectangle {
        id: clipShell
        visible: root.showChrome
        anchors.fill: parent
        radius: root.radius
        clip: true
        color: root.isPanelBar
            ? GlassTokens.panelSurfaceFill(root.intensity, root.fillOpacity, root.tintMode)
            : GlassTokens.surfaceFill(root.intensity, root.fillOpacity, root.tintMode)

        Behavior on color {
            ColorAnimation {
                duration: GlassTokens.animNormal
                easing.type: Easing.OutCubic
            }
        }

        // Flush panel top sheen (keeps panel bar translucent without whitewash)
        Rectangle {
            visible: root.flushPanelBar
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            height: parent ? Math.round(parent.height * 0.55) : 0
            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: GlassTokens.surfaceTopGradient(root.intensity)
                }
                GradientStop {
                    position: 1.0
                    color: "transparent"
                }
            }
        }

        // Rounded surface liquid vertical gloss
        Rectangle {
            visible: !root.flushPanelBar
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
                    width: parent ? parent.width * 0.55 : 0
                    height: parent ? parent.height * 0.55 : 0
                    radius: width / 2
                    color: GlassTokens.sheenColor(root.intensity)
                    opacity: 0.55
                }
            }
        }

        // Crisp bottom specular hairline for docked full-width top bar
        Rectangle {
            visible: root.flushPanelBar
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: GlassTokens.specularTopColor(root.intensity)
            opacity: 0.65
        }

        // Top specular rim highlight (rounded cards/floating bars)
        Rectangle {
            visible: !root.flushPanelBar
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: Math.max(4, root.radius * 0.65)
            anchors.rightMargin: Math.max(4, root.radius * 0.65)
            anchors.topMargin: 1
            height: 1
            color: GlassTokens.specularTopColor(root.intensity)
        }

        // Soft bottom bounce highlight (rounded cards/floating bars)
        Rectangle {
            visible: !root.flushPanelBar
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

    // Inner specular bevel ring (rounded cards/floating bars only)
    Rectangle {
        visible: root.showChrome && !root.flushPanelBar
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, root.radius - 1)
        color: "transparent"
        border.width: 1
        border.color: GlassTokens.specularBottomColor(root.intensity)
    }

    // Crisp outer hairline edge (rounded cards/floating bars only)
    Rectangle {
        visible: root.showChrome && !root.flushPanelBar
        anchors.fill: parent
        radius: root.radius
        color: "transparent"
        border.width: 1
        border.color: GlassTokens.outerBorderColor(root.intensity)
    }

    HoverHandler {
        id: surfaceHover
        enabled: root.showChrome && root.enablePointerSheen
    }

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}
