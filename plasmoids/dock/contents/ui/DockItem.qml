import QtQuick
import org.kde.kirigami as Kirigami
import "shared" as Glass
import "DockMath.js" as DockMath

Item {
    id: itemRoot

    property var iconSource: ""
    property string labelText: ""
    property string subtitleText: ""
    property int baseSize: 46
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

    signal activated()
    signal middleClicked()
    signal contextRequested()
    signal enteredItem()
    signal exitedItem()

    property real bounceOffset: 0
    property real animatedScale: targetScale

    Behavior on animatedScale {
        NumberAnimation {
            duration: 95
            easing.type: Easing.OutCubic
        }
    }

    readonly property real liftAmount: DockMath.computeLift(animatedScale, baseSize, popOutMode)
    readonly property int maxSafeSide: Math.max(24, Math.floor(height - 13 - liftAmount))
    readonly property int drawSide: Math.min(Math.round(baseSize * animatedScale), maxSafeSide)
    readonly property int slotSide: Math.max(baseSize + 4, Math.round(baseSize * animatedScale) + 4)

    implicitWidth: slotSide
    implicitHeight: parent ? parent.height : (baseSize + 18)

    function playBounce() {
        bounceAnim.restart();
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

    // Subtle press scale feedback on icon wrapper
    Item {
        id: iconHolder
        width: itemRoot.drawSide
        height: itemRoot.drawSide
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: dotSlot.top
        anchors.bottomMargin: Math.round(2 + itemRoot.liftAmount + itemRoot.bounceOffset)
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
            visible: itemRoot.isUtility && String(itemRoot.iconSource).endsWith("-symbolic")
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
            anchors.centerIn: parent
            width: (itemRoot.isUtility && String(itemRoot.iconSource).endsWith("-symbolic"))
                ? Math.round(parent.width * 0.56)
                : parent.width
            height: width
            source: itemRoot.iconSource || "application-x-executable"
            smooth: true
            isMask: String(itemRoot.iconSource).endsWith("-symbolic")
            color: Glass.GlassTokens.textPrimary
        }
    }

    // Running / active dot slot directly below the icon
    Item {
        id: dotSlot
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 3
        width: 16
        height: 5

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
        cursorShape: Qt.PointingHandCursor

        onEntered: itemRoot.enteredItem()
        onExited: itemRoot.exitedItem()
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
