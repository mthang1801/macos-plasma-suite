import QtQuick
import org.kde.kirigami as Kirigami
import "shared" as Glass
import "DockMath.js" as DockMath

Item {
    id: itemRoot

    property var iconSource: ""
    property string fallbackIcon: "application-x-executable"
    property string labelText: ""
    property string subtitleText: ""
    property int baseSize: 44
    property real maxZoomCap: 1.35
    property real targetScale: 1.0
    property bool popOutMode: false
    property bool isRunning: false
    property bool isActive: false
    property bool isMinimized: false
    property bool isDemandingAttention: false
    property int windowCount: 0
    property int glassIntensity: 1
    property int tintMode: 0
    property bool showDot: true
    property bool isUtility: false
    property bool hoverBounceEnabled: true

    signal activated()
    signal middleClicked()
    signal contextRequested()
    signal wheelCycled(int delta)
    signal enteredItem()
    signal exitedItem()
    signal pointerMoved(real localX)

    property real bounceOffset: 0
    property real hoverBounceOffset: 0
    property real animatedScale: targetScale
    readonly property Item popupAnchor: popupAnchorItem

    Item {
        id: popupAnchorItem
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.top
        anchors.bottomMargin: 12
        width: parent.width
        height: 1
    }

    Behavior on animatedScale {
        SpringAnimation {
            spring: 4.5
            damping: 0.36
            mass: 0.55
            epsilon: 0.002
        }
    }

    readonly property int renderPixelSize: Math.max(64, Math.ceil(baseSize * maxZoomCap))
    readonly property int dotReserve: 7
    readonly property int bounceReserve: hoverBounceEnabled ? 6 : 3
    readonly property int maxVisualSide: Math.max(baseSize, Math.floor(height - dotReserve - bounceReserve - 1))
    readonly property real visualSide: Math.min(baseSize * animatedScale, maxVisualSide)
    readonly property real remainingHeadroom: Math.max(0, height - dotReserve - visualSide - 1)
    readonly property real liftAmount: DockMath.computeLift(animatedScale, baseSize, popOutMode, remainingHeadroom)
    readonly property real totalVerticalOffset: Math.min(remainingHeadroom, liftAmount + hoverBounceOffset + bounceOffset)
    readonly property real slotWidth: Math.max(baseSize + 4, visualSide + 4)

    implicitWidth: Math.round(slotWidth)
    implicitHeight: parent ? parent.height : (baseSize + 18)

    function playBounce() {
        hoverBounceAnim.stop();
        hoverBounceOffset = 0;
        bounceAnim.restart();
    }

    function playHoverBounce() {
        if (!bounceAnim.running && !hoverBounceAnim.running) {
            hoverBounceAnim.restart();
        }
    }

    onIsDemandingAttentionChanged: {
        if (isDemandingAttention && !bounceAnim.running) {
            playBounce();
        }
    }

    SequentialAnimation {
        id: hoverBounceAnim
        NumberAnimation {
            target: itemRoot
            property: "hoverBounceOffset"
            to: 7
            duration: 95
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: itemRoot
            property: "hoverBounceOffset"
            to: 0
            duration: 210
            easing.type: Easing.OutBounce
        }
    }

    SequentialAnimation {
        id: bounceAnim
        NumberAnimation {
            target: itemRoot
            property: "bounceOffset"
            to: 12
            duration: 140
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: itemRoot
            property: "bounceOffset"
            to: 0
            duration: 210
            easing.type: Easing.OutBounce
        }
        NumberAnimation {
            target: itemRoot
            property: "bounceOffset"
            to: 6
            duration: 110
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: itemRoot
            property: "bounceOffset"
            to: 0
            duration: 160
            easing.type: Easing.OutBounce
        }
    }

    Accessible.role: Accessible.Button
    Accessible.name: labelText

    // Subtle press scale feedback on icon wrapper (pure GPU transform for icon texture)
    Item {
        id: iconHolder
        width: Math.round(itemRoot.visualSide)
        height: Math.round(itemRoot.visualSide)
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: dotSlot.top
        anchors.bottomMargin: Math.round(2 + itemRoot.totalVerticalOffset)
        scale: mouseArea.pressed ? 0.90 : 1.0
        opacity: itemRoot.isMinimized ? 0.78 : 1.0

        Behavior on scale {
            NumberAnimation {
                duration: 85
                easing.type: Easing.OutCubic
            }
        }

        // Utility circular frosted backing badge for symbolic dock buttons if desired
        Rectangle {
            visible: itemRoot.isUtility && iconView.isSymbolicSource
            anchors.fill: parent
            anchors.margins: Math.round(parent.width * 0.08)
            radius: Math.round(width * 0.24)
            color: Glass.GlassTokens.isDark
                ? Qt.rgba(1, 1, 1, mouseArea.containsMouse ? 0.20 : 0.12)
                : Qt.rgba(0, 0, 0, mouseArea.containsMouse ? 0.14 : 0.08)
            border.width: 1
            border.color: Glass.GlassTokens.specularTopColor(itemRoot.glassIntensity)
        }

        Kirigami.Icon {
            id: iconView
            readonly property bool isSymbolicSource: String(itemRoot.iconSource).endsWith("-symbolic")
            anchors.centerIn: parent
            width: itemRoot.renderPixelSize
            height: itemRoot.renderPixelSize
            roundToIconSize: false
            source: itemRoot.iconSource || itemRoot.fallbackIcon
            fallback: itemRoot.fallbackIcon
            smooth: true
            isMask: isSymbolicSource
            color: Glass.GlassTokens.textPrimary
            scale: (itemRoot.isUtility && isSymbolicSource)
                ? ((itemRoot.visualSide * 0.56) / itemRoot.renderPixelSize)
                : (itemRoot.visualSide / itemRoot.renderPixelSize)
        }
    }

    // Running / active dot slot directly below the icon
    Item {
        id: dotSlot
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 1
        width: 16
        height: 4

        Rectangle {
            id: statusDot
            visible: itemRoot.showDot && itemRoot.isRunning
            anchors.centerIn: parent
            height: 4
            radius: 2
            width: {
                if (itemRoot.windowCount > 1) return 10;
                if (itemRoot.isActive) return 8;
                return 4;
            }
            color: {
                if (itemRoot.isDemandingAttention) return "#FF9F0A";
                if (itemRoot.isActive) return Glass.GlassTokens.isDark ? "#ffffff" : "#1c1c1e";
                return Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.72)
                    : Qt.rgba(0.10, 0.12, 0.16, 0.65);
            }

            Behavior on width {
                NumberAnimation {
                    duration: Glass.GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
        }
    }

    MouseArea {
        id: mouseArea
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        hoverEnabled: true
        preventStealing: true
        cursorShape: Qt.PointingHandCursor

        onEntered: {
            itemRoot.pointerMoved(mouseX);
            itemRoot.enteredItem();
            if (itemRoot.hoverBounceEnabled) {
                itemRoot.playHoverBounce();
            }
        }
        onPositionChanged: function(mouse) {
            itemRoot.pointerMoved(mouse.x);
        }
        onExited: itemRoot.exitedItem()
        onWheel: function(wheel) {
            if (Math.abs(wheel.angleDelta.y) >= 15) {
                itemRoot.wheelCycled(wheel.angleDelta.y > 0 ? -1 : 1);
                wheel.accepted = true;
            }
        }
        onClicked: function(mouse) {
            if (mouse.button === Qt.MiddleButton) {
                itemRoot.middleClicked();
            } else if (mouse.button === Qt.RightButton) {
                itemRoot.contextRequested();
            } else {
                itemRoot.activated();
            }
        }
    }
}
