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
    property bool showBorder: true
    property bool enablePointerSheen: true
    property bool clearGlassRim: false
    default property alias contentData: contentContainer.data

    readonly property bool flushPanelBar: root.isPanelBar && root.radius <= 0

    // Base glass plate + clipped interior layers
    Rectangle {
        id: clipShell
        visible: root.showChrome
        anchors.fill: parent
        radius: root.radius
        clip: true
        color: {
            if (root.clearGlassRim && (root.tintMode === 0 || root.tintMode === 1)) {
                const a = GlassTokens.clampOpacity(root.fillOpacity, 0.08);
                return Qt.rgba(1.0, 1.0, 1.0, a * (GlassTokens.isDark ? 0.55 : 0.90));
            }
            return root.isPanelBar
                ? GlassTokens.panelSurfaceFill(root.intensity, root.fillOpacity, root.tintMode)
                : GlassTokens.surfaceFill(root.intensity, root.fillOpacity, root.tintMode);
        }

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
            opacity: root.clearGlassRim ? (root.fillOpacity <= 0.02 ? 0.0 : 0.35) : 1.0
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
            visible: root.flushPanelBar && root.showBorder
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: 1
            color: GlassTokens.specularTopColor(root.intensity)
            opacity: 0.65
        }

        // Top specular rim highlight (rounded cards/floating bars)
        Rectangle {
            visible: !root.flushPanelBar && root.showBorder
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
            visible: !root.flushPanelBar && root.showBorder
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
        visible: root.showChrome && !root.flushPanelBar && root.showBorder
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, root.radius - 1)
        color: "transparent"
        border.width: 1
        border.color: root.clearGlassRim
            ? Qt.rgba(1.0, 1.0, 1.0, GlassTokens.isDark ? 0.12 : 0.24)
            : GlassTokens.specularBottomColor(root.intensity)
    }

    // Crisp outer hairline edge (rounded cards/floating bars only)
    Rectangle {
        visible: root.showChrome && !root.flushPanelBar && root.showBorder
        anchors.fill: parent
        radius: root.radius
        color: "transparent"
        border.width: 1
        border.color: root.clearGlassRim
            ? (GlassTokens.isDark
                ? Qt.rgba(1.0, 1.0, 1.0, [0.28, 0.38, 0.52][GlassTokens.clampIntensity(root.intensity)])
                : Qt.rgba(1.0, 1.0, 1.0, [0.46, 0.62, 0.78][GlassTokens.clampIntensity(root.intensity)]))
            : GlassTokens.outerBorderColor(root.intensity)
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
