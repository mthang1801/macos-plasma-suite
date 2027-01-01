import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import org.kde.layershell as LayerShell
import "shared" as Glass

Window {
    id: drawerWin

    required property var notifCtrl
    property var nowDate: new Date()
    property bool use24Hour: false
    property bool showCalendarWidget: true
    property bool weekStartsMonday: true
    property bool showLunarCalendar: true
    property bool showWeatherWidget: true
    property bool showDevicesWidget: true
    property bool showWorldClocksWidget: true
    property string worldClockZones: "Ho Chi Minh=Asia/Ho_Chi_Minh,Tokyo=Asia/Tokyo,London=Europe/London,New York=America/New_York"

    property int drawerWidth: 376
    property real popupOpacity: 0.58
    property int glassIntensity: 1
    property int tintMode: 0
    property int topInset: 34
    property bool useActiveScreen: true
    property bool animOpen: false

    readonly property int clampedDrawerWidth: Math.max(320, Math.min(440, Math.round(drawerWidth || 376)))
    readonly property real scrimAlpha: Glass.GlassTokens.isDark ? 0.14 : 0.06

    signal closed()

    visible: false
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.NoDropShadowWindowHint

    LayerShell.Window.layer: LayerShell.Window.LayerOverlay
    LayerShell.Window.anchors: LayerShell.Window.AnchorTop
        | LayerShell.Window.AnchorBottom
        | LayerShell.Window.AnchorLeft
        | LayerShell.Window.AnchorRight
    LayerShell.Window.exclusionZone: -1
    LayerShell.Window.keyboardInteractivity: LayerShell.Window.KeyboardInteractivityOnDemand
    LayerShell.Window.activateOnShow: true
    LayerShell.Window.wantsToBeOnActiveScreen: drawerWin.useActiveScreen

    function openOnScreen(targetScreen, topBarPx, preferActiveScreen) {
        if (closeHideTimer.running || (drawerWin.visible && !drawerWin.animOpen)) {
            closeHideTimer.stop();
            drawerWin.visible = false;
        }
        const activeMode = (preferActiveScreen === true) || !targetScreen;
        drawerWin.useActiveScreen = activeMode;
        if (!activeMode && targetScreen) {
            drawerWin.screen = targetScreen;
            // Set full target geometry before first show so the 0x0 window centre does not land on the wrong screen.
            drawerWin.width = targetScreen.width;
            drawerWin.height = targetScreen.height;
            drawerWin.x = targetScreen.virtualX;
            drawerWin.y = targetScreen.virtualY;
        }
        if (topBarPx && topBarPx > 0) {
            drawerWin.topInset = Math.round(topBarPx);
        }
        if (notifCtrl) {
            notifCtrl.onDrawerOpened();
        }
        animOpen = false;
        drawerWin.visible = true;
        openGraceTimer.restart();
        Qt.callLater(function() {
            if (!drawerWin.visible) {
                return;
            }
            drawerWin.requestActivate();
            keyboardScope.forceActiveFocus();
            animOpen = true;
        });
    }

    function closeDrawer() {
        if (!drawerWin.visible) {
            return;
        }
        openGraceTimer.stop();
        animOpen = false;
        closeHideTimer.restart();
    }

    Timer {
        id: openGraceTimer
        interval: 260
        repeat: false
    }

    Timer {
        id: closeHideTimer
        interval: 240
        repeat: false
        onTriggered: {
            drawerWin.visible = false;
            drawerWin.closed();
        }
    }

    onActiveChanged: {
        if (!drawerWin.active && drawerWin.visible && !openGraceTimer.running && drawerWin.animOpen) {
            closeDrawer();
        }
    }

    Item {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: drawerWin.closeDrawer()

        Rectangle {
            anchors.fill: parent
            color: Qt.rgba(0.0, 0.0, 0.0, drawerWin.animOpen ? drawerWin.scrimAlpha : 0.0)

            Behavior on color {
                ColorAnimation {
                    duration: 200
                    easing.type: Easing.OutCubic
                }
            }
        }

        // Click anywhere outside the drawer closes it cleanly
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.AllButtons
            onClicked: drawerWin.closeDrawer()
        }

        Item {
            id: drawerContainer
            width: Math.min(drawerWin.clampedDrawerWidth, Math.max(300, parent.width - 24))
            anchors.right: parent.right
            anchors.rightMargin: 12
            anchors.top: parent.top
            anchors.topMargin: Math.max(38, drawerWin.topInset + 8)
            anchors.bottom: parent.bottom
            anchors.bottomMargin: 14

            opacity: drawerWin.animOpen ? 1.0 : 0.0

            Behavior on opacity {
                NumberAnimation {
                    duration: 180
                    easing.type: Easing.OutCubic
                }
            }

            transform: Translate {
                x: drawerWin.animOpen ? 0 : (drawerContainer.width + 28)

                Behavior on x {
                    NumberAnimation {
                        duration: 240
                        easing.type: Easing.OutCubic
                    }
                }
            }

            // Swallow clicks on card padding so they do not dismiss the overlay
            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.AllButtons
                onClicked: function(mouse) {
                    mouse.accepted = true;
                }
            }

            Glass.GlassSurface {
                anchors.fill: parent
                intensity: drawerWin.glassIntensity
                tintMode: drawerWin.tintMode
                fillOpacity: drawerWin.popupOpacity
                radius: 24
                enablePointerSheen: false

                NotificationCenterContent {
                    anchors.fill: parent
                    anchors.margins: 14

                    notifCtrl: drawerWin.notifCtrl
                    panelOpen: drawerWin.visible
                    nowDate: drawerWin.nowDate
                    use24Hour: drawerWin.use24Hour
                    showCalendarWidget: drawerWin.showCalendarWidget
                    weekStartsMonday: drawerWin.weekStartsMonday
                    showLunarCalendar: drawerWin.showLunarCalendar
                    showWeatherWidget: drawerWin.showWeatherWidget
                    showDevicesWidget: drawerWin.showDevicesWidget
                    showWorldClocksWidget: drawerWin.showWorldClocksWidget
                    worldClockZones: drawerWin.worldClockZones
                    glassIntensity: drawerWin.glassIntensity
                    tintMode: drawerWin.tintMode

                    onCloseRequested: drawerWin.closeDrawer()
                }
            }
        }
    }
}
