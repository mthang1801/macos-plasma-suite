import QtQuick
import "."

Item {
    id: root

    property string shape: "pill" // "pill" | "circle" | "card"
    property bool active: false
    property color customAccentColor: "#0A84FF"
    property bool useCustomAccent: false
    property int intensity: 1
    property real fillOpacity: -1
    property int tintMode: 0
    property bool clickable: true
    property string accessibleName: ""

    default property alias contentData: contentContainer.data

    readonly property bool hovered: root.clickable && tileHover.hovered && root.enabled
    readonly property bool pressed: root.clickable && tileMouse.pressed && root.enabled
    readonly property bool isHovered: hovered
    readonly property bool isPressed: pressed
    readonly property real resolvedRadius: {
        if (shape === "circle") {
            return Math.min(width, height) / 2;
        }
        if (shape === "card") {
            return 20;
        }
        return height / 2;
    }

    signal clicked()
    signal secondaryClicked()

    opacity: enabled ? 1.0 : 0.45
    scale: isPressed ? 0.965 : 1.0

    Behavior on scale {
        NumberAnimation {
            duration: GlassTokens.animFast
            easing.type: Easing.OutCubic
        }
    }

    Accessible.role: clickable ? Accessible.Button : Accessible.Pane
    Accessible.name: accessibleName

    // Subtle dark outer halo for depth when floating over bright wallpapers
    Rectangle {
        anchors.fill: parent
        anchors.margins: -1
        radius: root.resolvedRadius + 1
        color: "transparent"
        border.width: 1
        border.color: Qt.rgba(0.0, 0.0, 0.0, root.active ? 0.22 : 0.14)
    }

    // Active Liquid Blue backdrop OR frosted floating glass plate
    Rectangle {
        id: clipShell
        anchors.fill: parent
        radius: root.resolvedRadius
        clip: true
        color: root.active
            ? (root.useCustomAccent ? Qt.rgba(root.customAccentColor.r, root.customAccentColor.g, root.customAccentColor.b, 0.82) : "transparent")
            : GlassTokens.tahoeTileFill(root.intensity, root.fillOpacity, root.tintMode)

        Behavior on color {
            ColorAnimation {
                duration: GlassTokens.animFast
                easing.type: Easing.OutCubic
            }
        }

        // Default Tahoe Liquid Blue active gradient
        Rectangle {
            anchors.fill: parent
            visible: root.active && !root.useCustomAccent
            radius: root.resolvedRadius
            gradient: Gradient {
                GradientStop { position: 0.0; color: GlassTokens.tahoeBlueTop(root.intensity) }
                GradientStop { position: 1.0; color: GlassTokens.tahoeBlueBottom(root.intensity) }
            }
        }

        // Specular top gloss
        Rectangle {
            anchors.fill: parent
            radius: root.resolvedRadius
            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: root.active
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.24)
                        : GlassTokens.surfaceTopGradient(root.intensity)
                }
                GradientStop { position: 0.48; color: "transparent" }
                GradientStop {
                    position: 1.0
                    color: root.active
                        ? Qt.rgba(0.0, 0.0, 0.0, 0.08)
                        : GlassTokens.surfaceBottomGradient(root.intensity)
                }
            }
        }

        // Hover sheen boost
        Rectangle {
            anchors.fill: parent
            radius: root.resolvedRadius
            color: root.isHovered
                ? (root.active ? Qt.rgba(1.0, 1.0, 1.0, 0.12) : GlassTokens.pillHoverFill(root.intensity))
                : "transparent"

            Behavior on color {
                ColorAnimation {
                    duration: GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    // Inner subtle rim
    Rectangle {
        anchors.fill: parent
        anchors.margins: 1
        radius: Math.max(0, root.resolvedRadius - 1)
        color: "transparent"
        border.width: 1
        border.color: GlassTokens.specularBottomColor(root.intensity)
    }

    // Outer specular edge
    Rectangle {
        anchors.fill: parent
        radius: root.resolvedRadius
        color: "transparent"
        border.width: 1
        border.color: root.active
            ? GlassTokens.tahoeBlueBorder(root.intensity)
            : GlassTokens.tahoePillBorder(root.intensity)
    }

    MouseArea {
        id: tileMouse
        anchors.fill: parent
        enabled: root.clickable && root.enabled
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: function(mouse) {
            if (mouse.button === Qt.RightButton) {
                root.secondaryClicked();
            } else {
                root.clicked();
            }
        }
    }

    HoverHandler {
        id: tileHover
        enabled: root.clickable && root.enabled
    }

    Item {
        id: contentContainer
        anchors.fill: parent
    }
}
