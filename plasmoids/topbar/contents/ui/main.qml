import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import "shared" as Glass

PlasmoidItem {
    id: root

    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
        || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property string menuMode: "system"
    property bool sandboxMode: false
    property bool previewPopupOpen: true
    property bool compactHovered: false
    property Item activeAnchorPill: null
    property Item compactInstance: null

    readonly property string resolvedLogoIcon: {
        const custom = String(Plasmoid.configuration.customLogoIcon || "").trim();
        if (custom.length > 0) {
            return custom;
        }
        const preset = String(Plasmoid.configuration.logoIcon || "").trim();
        return preset.length > 0 ? preset : "start-here-kde-symbolic";
    }

    switchWidth: Kirigami.Units.gridUnit * 10
    switchHeight: Kirigami.Units.gridUnit * 8

    Plasmoid.backgroundHints: PlasmaCore.Types.DefaultBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: resolvedLogoIcon

    onExpandedChanged: function() {
        if (!root.expanded) {
            appMenuController.clearActiveMenu();
        }
    }

    Plasma5Support.DataSource {
        id: execEngine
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

    function runCommand(cmd) {
        if (cmd && cmd.length > 0) {
            execEngine.connectSource(cmd);
        }
    }

    function closeMenuPopup() {
        if (root.inPanel) {
            root.expanded = false;
        } else {
            root.previewPopupOpen = false;
        }
    }

    function openOrToggleMode(targetMode, pill) {
        root.activeAnchorPill = pill || root.compactInstance;
        if (root.inPanel) {
            if (root.expanded && root.menuMode === targetMode) {
                root.expanded = false;
            } else {
                appMenuController.clearActiveMenu();
                root.menuMode = targetMode;
                root.expanded = true;
            }
            return;
        }

        if (root.previewPopupOpen && root.menuMode === targetMode) {
            root.previewPopupOpen = false;
        } else {
            appMenuController.clearActiveMenu();
            root.menuMode = targetMode;
            root.previewPopupOpen = true;
        }
    }

    function hoverSwitchMode(targetMode, pill) {
        if (root.inPanel) {
            if (root.expanded && root.menuMode !== targetMode) {
                appMenuController.clearActiveMenu();
                root.activeAnchorPill = pill || root.compactInstance;
                root.menuMode = targetMode;
            }
            return;
        }
        if (root.previewPopupOpen && root.menuMode !== targetMode) {
            appMenuController.clearActiveMenu();
            root.activeAnchorPill = pill || root.compactInstance;
            root.menuMode = targetMode;
        }
    }

    function openOrToggleAppMenu(entry, pill) {
        root.activeAnchorPill = pill || root.compactInstance;
        if (root.inPanel) {
            if (root.expanded && root.menuMode === "appmenu" && appMenuController.activeMenuKey === entry.key) {
                root.expanded = false;
            } else {
                root.menuMode = "appmenu";
                appMenuController.openTopMenu(entry);
                root.expanded = true;
            }
            return;
        }

        if (root.previewPopupOpen && root.menuMode === "appmenu" && appMenuController.activeMenuKey === entry.key) {
            root.previewPopupOpen = false;
        } else {
            root.menuMode = "appmenu";
            appMenuController.openTopMenu(entry);
            root.previewPopupOpen = true;
        }
    }

    function hoverSwitchAppMenu(entry, pill) {
        if (root.inPanel) {
            if (root.expanded && (root.menuMode !== "appmenu" || appMenuController.activeMenuKey !== entry.key)) {
                root.activeAnchorPill = pill || root.compactInstance;
                root.menuMode = "appmenu";
                appMenuController.openTopMenu(entry);
            }
            return;
        }
        if (root.previewPopupOpen && (root.menuMode !== "appmenu" || appMenuController.activeMenuKey !== entry.key)) {
            root.activeAnchorPill = pill || root.compactInstance;
            root.menuMode = "appmenu";
            appMenuController.openTopMenu(entry);
        }
    }

    function stepMenuPill(delta) {
        const stops = [
            { mode: "system", key: "", entry: null },
            { mode: "app", key: "", entry: null }
        ];
        if (Plasmoid.configuration.showAppMenuBar && appMenuController.topMenus) {
            for (let i = 0; i < appMenuController.topMenus.length; ++i) {
                const entry = appMenuController.topMenus[i];
                if (entry && entry.enabled !== false) {
                    stops.push({ mode: "appmenu", key: entry.key, entry: entry });
                }
            }
        }
        if (stops.length === 0) {
            return;
        }
        let curIdx = 0;
        for (let i = 0; i < stops.length; ++i) {
            const st = stops[i];
            if (st.mode === root.menuMode && (st.mode !== "appmenu" || st.key === appMenuController.activeMenuKey)) {
                curIdx = i;
                break;
            }
        }
        const nextIdx = (curIdx + delta + stops.length) % stops.length;
        const target = stops[nextIdx];
        const barRef = root.inPanel ? root.compactInstance : previewBarLoader.item;
        const pill = (barRef && typeof barRef.pillForTarget === "function")
            ? barRef.pillForTarget(target.mode, target.key)
            : root.compactInstance;

        root.activeAnchorPill = pill || root.compactInstance;
        if (target.mode === "appmenu") {
            root.menuMode = "appmenu";
            appMenuController.openTopMenu(target.entry);
        } else {
            appMenuController.clearActiveMenu();
            root.menuMode = target.mode;
        }
    }

    ActiveWindowTracker {
        id: windowTracker
        freezeUpdates: root.inPanel ? (root.expanded || root.compactHovered) : false
        fallbackLabel: String(Plasmoid.configuration.desktopFallbackLabel || "Desktop")
        filterByScreen: root.inPanel && Plasmoid.configuration.filterByScreen
        screenGeometry: root.screenGeometry
        keepLastScreenWindow: Plasmoid.configuration.keepLastScreenWindow
    }

    AppMenuController {
        id: appMenuController
        tracker: windowTracker
        enabled: Plasmoid.configuration.showAppMenuBar
        registerAppMenuView: root.inPanel
        fallbackEnabled: Plasmoid.configuration.showFallbackMenu
        showFallbackNotice: Plasmoid.configuration.showFallbackNotice
        enableDesktopMenu: Plasmoid.configuration.enableDesktopMenu
        maxTopMenus: Plasmoid.configuration.maxTopMenus
        shortcutStyle: Plasmoid.configuration.shortcutStyle

        onCloseRequested: root.closeMenuPopup()
        onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
        onOpenAboutRequested: KCM.KCMLauncher.openInfoCenter("kcm_about-distro")
        onOpenSettingsRequested: KCM.KCMLauncher.openSystemSettings("")
    }

    compactRepresentation: TopBarCompact {
        id: compactBar
        logoIcon: root.resolvedLogoIcon
        appName: windowTracker.appName
        appIcon: windowTracker.appIcon
        showAppIcon: Plasmoid.configuration.showAppIcon
        hasActiveWindow: windowTracker.hasActiveWindow
        maxAppNameWidth: Plasmoid.configuration.maxAppNameWidth
        barFontSize: Plasmoid.configuration.barFontSize
        menuItemSpacing: Plasmoid.configuration.menuItemSpacing
        dimWhenInactive: root.inPanel
            && Plasmoid.configuration.filterByScreen
            && Plasmoid.configuration.dimInactiveScreen
            && windowTracker.hasActiveWindow
            && !windowTracker.isWindowActive
        expanded: root.expanded
        menuMode: root.menuMode
        hoverSwitchMenus: Plasmoid.configuration.hoverSwitchMenus
        glassIntensity: Plasmoid.configuration.glassIntensity
        enableTextShadow: Plasmoid.configuration.enableTextShadow
        topMenus: appMenuController.topMenus
        activeMenuKey: appMenuController.activeMenuKey
        showAppMenuBar: Plasmoid.configuration.showAppMenuBar

        Component.onCompleted: root.compactInstance = compactBar
        Component.onDestruction: {
            if (root.compactInstance === compactBar) {
                root.compactInstance = null;
            }
        }

        onAnyHoveredChanged: root.compactHovered = anyHovered
        onLogoClicked: function(pill) { root.openOrToggleMode("system", pill); }
        onAppClicked: function(pill) { root.openOrToggleMode("app", pill); }
        onLogoHovered: function(pill) { root.hoverSwitchMode("system", pill); }
        onAppHovered: function(pill) { root.hoverSwitchMode("app", pill); }
        onMenuClicked: function(entry, pill) { root.openOrToggleAppMenu(entry, pill); }
        onMenuHovered: function(entry, pill) { root.hoverSwitchAppMenu(entry, pill); }
        onAnchorDestroyed: function(pill) {
            if (root.activeAnchorPill === pill) {
                root.activeAnchorPill = root.compactInstance;
            }
        }

        Glass.PanelGlassBackdrop {
            anchorItem: compactBar
            active: root.inPanel && Plasmoid.configuration.enablePanelGlass
            intensity: Plasmoid.configuration.glassIntensity
            glassOpacity: Plasmoid.configuration.panelOpacity / 100.0
            tintMode: Plasmoid.configuration.glassTintMode
        }
    }

    fullRepresentation: Item {
        id: fullRoot

        readonly property int previewMargin: root.inPanel ? 0 : 14
        readonly property int bodyWidth: root.inPanel
            ? popupCard.implicitWidth
            : (Math.max(320, previewStrip.implicitWidth, popupCard.implicitWidth) + previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? popupCard.implicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? popupCard.implicitHeight + 8 : 0) + previewMargin * 2)

        implicitWidth: bodyWidth
        implicitHeight: bodyHeight
        Layout.preferredWidth: bodyWidth
        Layout.preferredHeight: bodyHeight
        Layout.minimumWidth: bodyWidth
        Layout.minimumHeight: bodyHeight
        Layout.maximumWidth: bodyWidth
        Layout.maximumHeight: bodyHeight

        // Tier 1 plasmawindowed preview backdrop so CSS-opacity glass shines over color
        Rectangle {
            visible: !root.inPanel
            anchors.fill: parent
            radius: 14
            clip: true

            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: Glass.GlassTokens.isDark ? "#131c31" : "#5e7ce2"
                }
                GradientStop {
                    position: 0.55
                    color: Glass.GlassTokens.isDark ? "#231942" : "#9c6ade"
                }
                GradientStop {
                    position: 1.0
                    color: Glass.GlassTokens.isDark ? "#0f2c3f" : "#f28482"
                }
            }

            Rectangle {
                width: 180
                height: 180
                radius: 90
                x: -30
                y: -20
                color: Glass.GlassTokens.isDark ? "#3a86ff" : "#ffd166"
                opacity: 0.35
            }

            Rectangle {
                width: 210
                height: 210
                radius: 105
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: -50
                anchors.bottomMargin: -40
                color: Glass.GlassTokens.isDark ? "#ff006e" : "#4cc9f0"
                opacity: 0.28
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: fullRoot.previewMargin
            spacing: 8

            Glass.GlassSurface {
                id: previewStrip
                visible: !root.inPanel
                isPanelBar: true
                intensity: Plasmoid.configuration.glassIntensity
                fillOpacity: Plasmoid.configuration.panelOpacity / 100.0
                tintMode: Plasmoid.configuration.glassTintMode
                radius: 10
                Layout.fillWidth: true
                implicitWidth: Math.max(320, (previewBarLoader.item ? previewBarLoader.item.implicitWidth : 180) + 16)
                implicitHeight: 34

                Loader {
                    id: previewBarLoader
                    active: !root.inPanel
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 8
                    sourceComponent: Component {
                        TopBarCompact {
                            logoIcon: root.resolvedLogoIcon
                            appName: windowTracker.appName
                            appIcon: windowTracker.appIcon
                            showAppIcon: Plasmoid.configuration.showAppIcon
                            hasActiveWindow: windowTracker.hasActiveWindow
                            maxAppNameWidth: Plasmoid.configuration.maxAppNameWidth
                            barFontSize: Plasmoid.configuration.barFontSize
                            menuItemSpacing: Plasmoid.configuration.menuItemSpacing
                            dimWhenInactive: false
                            expanded: root.previewPopupOpen
                            menuMode: root.menuMode
                            hoverSwitchMenus: Plasmoid.configuration.hoverSwitchMenus
                            glassIntensity: Plasmoid.configuration.glassIntensity
                            enableTextShadow: Plasmoid.configuration.enableTextShadow
                            topMenus: appMenuController.topMenus
                            activeMenuKey: appMenuController.activeMenuKey
                            showAppMenuBar: Plasmoid.configuration.showAppMenuBar

                            onLogoClicked: function(pill) { root.openOrToggleMode("system", pill); }
                            onAppClicked: function(pill) { root.openOrToggleMode("app", pill); }
                            onLogoHovered: function(pill) { root.hoverSwitchMode("system", pill); }
                            onAppHovered: function(pill) { root.hoverSwitchMode("app", pill); }
                            onMenuClicked: function(entry, pill) { root.openOrToggleAppMenu(entry, pill); }
                            onMenuHovered: function(entry, pill) { root.hoverSwitchAppMenu(entry, pill); }
                        }
                    }
                }
            }

            TopBarPopup {
                id: popupCard
                visible: root.inPanel || root.previewPopupOpen
                Layout.alignment: Qt.AlignLeft | Qt.AlignTop
                Layout.preferredWidth: popupCard.implicitWidth
                Layout.preferredHeight: popupCard.implicitHeight
                menuMode: root.menuMode
                tracker: windowTracker
                menuController: appMenuController
                anchorPill: root.activeAnchorPill
                fallbackAnchor: root.inPanel ? root.compactInstance : null
                sandboxMode: root.sandboxMode
                glassIntensity: Plasmoid.configuration.glassIntensity
                menuOpacity: Plasmoid.configuration.menuOpacity / 100.0
                popupWidth: Plasmoid.configuration.popupWidth
                tintMode: Plasmoid.configuration.glassTintMode
                attachWindowGlass: root.inPanel
                showMenuIcons: Plasmoid.configuration.showMenuIcons
                showMenuShortcuts: Plasmoid.configuration.showMenuShortcuts
                showPowerActions: Plasmoid.configuration.showPowerActions

                onCloseRequested: root.closeMenuPopup()
                onRunCommandRequested: function(cmd) {
                    root.runCommand(cmd);
                }
                onSwitchPillRequested: function(delta) {
                    root.stepMenuPill(delta);
                }
            }
        }
    }
}
