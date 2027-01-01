import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kwindowsystem
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import "shared" as Glass

PlasmoidItem {
    id: root

    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
        || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property bool sandboxMode: false
    property Item compactInstance: null
    property var nowDate: new Date()
    property bool previewDrawerOpen: true

    readonly property bool useSlideDrawer: root.inPanel
        && KWindowSystem.isPlatformWayland
        && Plasmoid.configuration.useSlideDrawer

    readonly property int topBarInset: {
        if (compactInstance && compactInstance.Window.window && compactInstance.Window.window.height > 0) {
            return Math.round(compactInstance.Window.window.height);
        }
        return 34;
    }

    switchWidth: Kirigami.Units.gridUnit * 10
    switchHeight: Kirigami.Units.gridUnit * 8

    activationTogglesExpanded: false
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "preferences-desktop-notification-bell"

    toolTipMainText: {
        const dt = root.nowDate || new Date();
        try {
            return dt.toLocaleDateString(Qt.locale(), "dddd, MMMM d, yyyy");
        } catch (e) {
            return i18n("macOS Notification & Widgets Center");
        }
    }
    toolTipSubText: {
        const parts = [];
        if (notificationController.dndActive) {
            parts.push(i18n("Focus On"));
        }
        if (notificationController.badgeCount > 0) {
            parts.push(i18np("%1 unread notification", "%1 unread notifications", notificationController.badgeCount));
        } else if (notificationController.notifCount > 0) {
            parts.push(i18np("%1 notification", "%1 notifications", notificationController.notifCount));
        } else {
            parts.push(i18n("No new notifications"));
        }
        return parts.join(" · ");
    }

    function resolvePanelScreen() {
        const screens = Qt.application.screens;
        if (!screens || screens.length === 0) {
            return null;
        }
        if (root.compactInstance && root.compactInstance.Window.window && root.compactInstance.Window.window.screen) {
            return root.compactInstance.Window.window.screen;
        }
        const sg = root.screenGeometry;
        if (sg && sg.width > 0 && sg.height > 0) {
            const cx = sg.x + (sg.width / 2);
            const cy = sg.y + (sg.height / 2);
            for (let i = 0; i < screens.length; ++i) {
                const sc = screens[i];
                if (cx >= sc.virtualX && cx < (sc.virtualX + sc.width)
                        && cy >= sc.virtualY && cy < (sc.virtualY + sc.height)) {
                    return sc;
                }
            }
        }
        return screens[0];
    }

    function toggleDrawer(fromGlobalShortcut) {
        if (root.useSlideDrawer) {
            if (drawerWindow.visible && drawerWindow.animOpen) {
                drawerWindow.closeDrawer();
            } else if (fromGlobalShortcut === true) {
                drawerWindow.openOnScreen(null, root.topBarInset, true);
            } else {
                drawerWindow.openOnScreen(resolvePanelScreen(), root.topBarInset, false);
            }
            return;
        }
        if (root.inPanel) {
            root.expanded = !root.expanded;
        } else {
            root.previewDrawerOpen = !root.previewDrawerOpen;
        }
    }

    onExpandedChanged: function() {
        if (root.useSlideDrawer && root.expanded) {
            root.expanded = false;
        } else if (!root.useSlideDrawer && root.expanded) {
            notificationController.onDrawerOpened();
        }
    }

    Connections {
        target: Plasmoid
        function onActivated() {
            root.toggleDrawer(true);
        }
    }

    Timer {
        id: clockTickTimer
        interval: 1000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.nowDate = new Date()
    }

    Plasma5Support.DataSource {
        id: envEngine
        engine: "executable"
        connectedSources: []

        readonly property string sandboxCheckCmd: "sh -c 'printf \"%s\" \"${MACOS_GLASS_SANDBOX:-0}\"'"

        onNewData: function(sourceName, data) {
            if (sourceName === sandboxCheckCmd) {
                const val = String(data.stdout || "").trim();
                root.sandboxMode = (val === "1" || val.toLowerCase() === "true");
            }
            disconnectSource(sourceName);
        }

        Component.onCompleted: connectSource(sandboxCheckCmd)
    }

    NotificationsController {
        id: notificationController
        sandboxMode: root.sandboxMode
        panelOpen: drawerWindow.visible || root.expanded || !root.inPanel
        showWeatherWidget: Plasmoid.configuration.showWeatherWidget
        showDevicesWidget: Plasmoid.configuration.showDevicesWidget
        showWorldClocksWidget: Plasmoid.configuration.showWorldClocksWidget
        weatherLocation: Plasmoid.configuration.weatherLocation
        weatherUnit: Plasmoid.configuration.weatherUnit
        worldClockZones: Plasmoid.configuration.worldClockZones
    }

    NotificationCenterDrawer {
        id: drawerWindow
        notifCtrl: notificationController
        nowDate: root.nowDate
        use24Hour: Plasmoid.configuration.use24Hour
        showCalendarWidget: Plasmoid.configuration.showCalendarWidget
        weekStartsMonday: Plasmoid.configuration.weekStartsMonday
        showLunarCalendar: Plasmoid.configuration.showLunarCalendar
        showWeatherWidget: Plasmoid.configuration.showWeatherWidget
        showDevicesWidget: Plasmoid.configuration.showDevicesWidget
        showWorldClocksWidget: Plasmoid.configuration.showWorldClocksWidget
        worldClockZones: Plasmoid.configuration.worldClockZones
        drawerWidth: Plasmoid.configuration.drawerWidth
        popupOpacity: Plasmoid.configuration.popupOpacity / 100.0
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
    }

    compactRepresentation: ClockCompact {
        id: compactClock
        use24Hour: Plasmoid.configuration.use24Hour
        showDate: Plasmoid.configuration.showDate
        showWeekday: Plasmoid.configuration.showWeekday
        showSeconds: Plasmoid.configuration.showSeconds
        showUnreadDot: Plasmoid.configuration.showUnreadDot
        clockFontSize: Plasmoid.configuration.clockFontSize
        enableTextShadow: Plasmoid.configuration.enableTextShadow
        dndActive: notificationController.dndActive
        unreadCount: notificationController.badgeCount
        drawerOpen: drawerWindow.visible && drawerWindow.animOpen
        glassIntensity: Plasmoid.configuration.glassIntensity
        nowDate: root.nowDate

        Component.onCompleted: root.compactInstance = compactClock
        Component.onDestruction: {
            if (root.compactInstance === compactClock) {
                root.compactInstance = null;
            }
        }

        onClicked: root.toggleDrawer(false)
    }

    // Fallback representation (plasmawindowed Tier 1 preview or non-Wayland)
    fullRepresentation: Item {
        id: fallbackRoot

        readonly property int clampedW: Math.max(336, Math.min(440, Math.round(Plasmoid.configuration.drawerWidth || 376)))
        readonly property int previewPad: root.inPanel ? 0 : 12

        implicitWidth: clampedW + (previewPad * 2)
        implicitHeight: root.inPanel ? 580 : 640
        Layout.preferredWidth: implicitWidth
        Layout.preferredHeight: implicitHeight
        Layout.minimumWidth: 320
        Layout.minimumHeight: 420

        Rectangle {
            visible: !root.inPanel
            anchors.fill: parent
            radius: 16
            gradient: Gradient {
                GradientStop { position: 0.0; color: Glass.GlassTokens.isDark ? "#131c31" : "#5e7ce2" }
                GradientStop { position: 0.55; color: Glass.GlassTokens.isDark ? "#231942" : "#9c6ade" }
                GradientStop { position: 1.0; color: Glass.GlassTokens.isDark ? "#0f2c3f" : "#f28482" }
            }
        }

        Glass.GlassSurface {
            anchors.fill: parent
            anchors.margins: fallbackRoot.previewPad
            intensity: Plasmoid.configuration.glassIntensity
            tintMode: Plasmoid.configuration.glassTintMode
            fillOpacity: Plasmoid.configuration.popupOpacity / 100.0
            radius: 20
            enablePointerSheen: false

            NotificationCenterContent {
                anchors.fill: parent
                anchors.margins: 14

                notifCtrl: notificationController
                panelOpen: root.expanded || !root.inPanel
                nowDate: root.nowDate
                use24Hour: Plasmoid.configuration.use24Hour
                showCalendarWidget: Plasmoid.configuration.showCalendarWidget
                weekStartsMonday: Plasmoid.configuration.weekStartsMonday
                showLunarCalendar: Plasmoid.configuration.showLunarCalendar
                showWeatherWidget: Plasmoid.configuration.showWeatherWidget
                showDevicesWidget: Plasmoid.configuration.showDevicesWidget
                showWorldClocksWidget: Plasmoid.configuration.showWorldClocksWidget
                worldClockZones: Plasmoid.configuration.worldClockZones
                glassIntensity: Plasmoid.configuration.glassIntensity
                tintMode: Plasmoid.configuration.glassTintMode

                onCloseRequested: {
                    if (root.inPanel) {
                        root.expanded = false;
                    }
                }
            }
        }
    }
}
