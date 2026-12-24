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
    property string pendingMenuCommitKey: ""
    property bool pendingExpandAfterReady: false
    property Item pendingAnchorPill: null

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
            cancelPendingMenuCommit();
            appMenuController.clearActiveMenu();
        }
    }

    function cancelPendingMenuCommit() {
        pendingExpandTimer.stop();
        pendingMenuCommitKey = "";
        pendingExpandAfterReady = false;
        pendingAnchorPill = null;
    }

    Timer {
        id: pendingExpandTimer
        interval: 130
        repeat: false
        onTriggered: {
            if (root.pendingMenuCommitKey.length === 0) {
                return;
            }
            const shouldExpand = root.pendingExpandAfterReady;
            const targetPill = root.pendingAnchorPill;
            root.pendingMenuCommitKey = "";
            root.pendingExpandAfterReady = false;
            root.pendingAnchorPill = null;
            if (targetPill) {
                root.activeAnchorPill = targetPill;
            }
            root.menuMode = "appmenu";
            if (appMenuController.fetchingPrimaryMenu) {
                appMenuController.loadingMenu = true;
            }
            if (shouldExpand && root.inPanel) {
                root.expanded = true;
            }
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
        cancelPendingMenuCommit();
        if (root.inPanel) {
            root.expanded = false;
        } else {
            root.previewPopupOpen = false;
        }
    }

    function openOrToggleMode(targetMode, pill) {
        cancelPendingMenuCommit();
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
            if (root.expanded && (root.menuMode !== targetMode || root.pendingMenuCommitKey.length > 0)) {
                cancelPendingMenuCommit();
                appMenuController.clearActiveMenu();
                root.activeAnchorPill = pill || root.compactInstance;
                root.menuMode = targetMode;
            }
            return;
        }
        if (root.previewPopupOpen && (root.menuMode !== targetMode || root.pendingMenuCommitKey.length > 0)) {
            cancelPendingMenuCommit();
            appMenuController.clearActiveMenu();
            root.activeAnchorPill = pill || root.compactInstance;
            root.menuMode = targetMode;
        }
    }

    // While the menus of another window are on their way, the bar still shows the old ones.
    function openOrToggleAppMenu(entry, pill) {
        if (!appMenuController.isCurrent(entry)) {
            return;
        }
        if (root.inPanel) {
            const effectiveMode = root.pendingMenuCommitKey.length > 0 ? "appmenu" : root.menuMode;
            if ((root.expanded || root.pendingMenuCommitKey.length > 0)
                    && effectiveMode === "appmenu"
                    && appMenuController.highlightedMenuKey === entry.key) {
                cancelPendingMenuCommit();
                root.expanded = false;
                appMenuController.clearActiveMenu();
            } else if (entry.kind === "native") {
                cancelPendingMenuCommit();
                root.pendingMenuCommitKey = entry.key;
                root.pendingAnchorPill = pill || root.compactInstance;
                root.pendingExpandAfterReady = !root.expanded;
                if (!root.expanded) {
                    root.activeAnchorPill = root.pendingAnchorPill;
                    root.menuMode = "appmenu";
                }
                appMenuController.openTopMenu(entry, root.expanded && root.menuMode === "appmenu");
                pendingExpandTimer.restart();
            } else {
                cancelPendingMenuCommit();
                root.activeAnchorPill = pill || root.compactInstance;
                root.menuMode = "appmenu";
                appMenuController.openTopMenu(entry, false);
                root.expanded = true;
            }
            return;
        }

        root.activeAnchorPill = pill || root.compactInstance;
        if (root.previewPopupOpen && root.menuMode === "appmenu" && appMenuController.highlightedMenuKey === entry.key) {
            root.previewPopupOpen = false;
        } else {
            root.menuMode = "appmenu";
            appMenuController.openTopMenu(entry, root.previewPopupOpen && entry.kind === "native");
            root.previewPopupOpen = true;
        }
    }

    function hoverSwitchAppMenu(entry, pill) {
        if (!appMenuController.isCurrent(entry)) {
            return;
        }
        if (root.inPanel) {
            const effectiveMode = root.pendingMenuCommitKey.length > 0 ? "appmenu" : root.menuMode;
            if (root.expanded && (effectiveMode !== "appmenu" || appMenuController.highlightedMenuKey !== entry.key)) {
                cancelPendingMenuCommit();
                if (entry.kind === "native") {
                    root.pendingMenuCommitKey = entry.key;
                    root.pendingAnchorPill = pill || root.compactInstance;
                    root.pendingExpandAfterReady = false;
                    appMenuController.openTopMenu(entry, root.menuMode === "appmenu");
                    pendingExpandTimer.restart();
                } else {
                    root.activeAnchorPill = pill || root.compactInstance;
                    root.menuMode = "appmenu";
                    appMenuController.openTopMenu(entry, false);
                }
            }
            return;
        }
        if (root.previewPopupOpen && (root.menuMode !== "appmenu" || appMenuController.highlightedMenuKey !== entry.key)) {
            root.activeAnchorPill = pill || root.compactInstance;
            root.menuMode = "appmenu";
            appMenuController.openTopMenu(entry, entry.kind === "native");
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
                if (appMenuController.isCurrent(entry) && entry.enabled !== false) {
                    stops.push({ mode: "appmenu", key: entry.key, entry: entry });
                }
            }
        }
        if (stops.length === 0) {
            return;
        }
        let curIdx = 0;
        const activeMode = root.pendingMenuCommitKey.length > 0 ? "appmenu" : root.menuMode;
        const activeKey = appMenuController.highlightedMenuKey;
        for (let i = 0; i < stops.length; ++i) {
            const st = stops[i];
            if (st.mode === activeMode && (st.mode !== "appmenu" || st.key === activeKey)) {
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

        cancelPendingMenuCommit();
        if (target.mode === "appmenu") {
            if (target.entry.kind === "native" && root.inPanel) {
                root.pendingMenuCommitKey = target.entry.key;
                root.pendingAnchorPill = pill || root.compactInstance;
                root.pendingExpandAfterReady = false;
                appMenuController.openTopMenu(target.entry, root.menuMode === "appmenu");
                pendingExpandTimer.restart();
            } else {
                root.activeAnchorPill = pill || root.compactInstance;
                root.menuMode = "appmenu";
                appMenuController.openTopMenu(target.entry, target.entry.kind === "native");
            }
        } else {
            root.activeAnchorPill = pill || root.compactInstance;
            appMenuController.clearActiveMenu();
            root.menuMode = target.mode;
        }
    }

    ActiveWindowTracker {
        id: windowTracker
        freezeUpdates: root.inPanel ? (root.expanded || root.compactHovered || root.pendingMenuCommitKey.length > 0) : false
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
        onPrimaryMenuReady: function(menuKey) {
            if (root.pendingMenuCommitKey.length > 0 && menuKey === root.pendingMenuCommitKey) {
                pendingExpandTimer.stop();
                const shouldExpand = root.pendingExpandAfterReady;
                const targetPill = root.pendingAnchorPill;
                root.pendingMenuCommitKey = "";
                root.pendingExpandAfterReady = false;
                root.pendingAnchorPill = null;
                if (targetPill) {
                    root.activeAnchorPill = targetPill;
                }
                root.menuMode = "appmenu";
                if (shouldExpand && root.inPanel) {
                    root.expanded = true;
                }
            }
        }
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
        transparentBar: Plasmoid.configuration.enablePanelGlass && !Plasmoid.configuration.showPanelBackground
        topMenus: appMenuController.topMenus
        activeMenuKey: appMenuController.highlightedMenuKey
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
            hidePanelBlurCompletely: !Plasmoid.configuration.showPanelBackground
            showBorder: Plasmoid.configuration.showPanelBorder
            targetPanelThickness: Plasmoid.configuration.panelHeight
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
        Layout.minimumWidth: 1
        Layout.minimumHeight: 1
        Layout.maximumWidth: 2000
        Layout.maximumHeight: 2000

        function syncLayoutBounds() {
            const w = Math.max(1, Math.round(bodyWidth));
            const h = Math.max(1, Math.round(bodyHeight));
            if (w > Layout.maximumWidth) {
                Layout.maximumWidth = w;
                Layout.minimumWidth = w;
            } else {
                Layout.minimumWidth = w;
                Layout.maximumWidth = w;
            }
            if (h > Layout.maximumHeight) {
                Layout.maximumHeight = h;
                Layout.minimumHeight = h;
            } else {
                Layout.minimumHeight = h;
                Layout.maximumHeight = h;
            }
            popupCard.scheduleWindowSizeSync();
        }

        onBodyWidthChanged: syncLayoutBounds()
        onBodyHeightChanged: syncLayoutBounds()
        Component.onCompleted: syncLayoutBounds()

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
                showChrome: !Plasmoid.configuration.enablePanelGlass || Plasmoid.configuration.showPanelBackground
                showBorder: Plasmoid.configuration.showPanelBorder
                intensity: Plasmoid.configuration.glassIntensity
                fillOpacity: Plasmoid.configuration.panelOpacity / 100.0
                tintMode: Plasmoid.configuration.glassTintMode
                radius: 10
                Layout.fillWidth: true
                implicitWidth: Math.max(320, (previewBarLoader.item ? previewBarLoader.item.implicitWidth : 180) + 16)
                implicitHeight: Math.max(34, Plasmoid.configuration.panelHeight >= 24 ? Plasmoid.configuration.panelHeight : 0, (previewBarLoader.item ? previewBarLoader.item.implicitHeight : 26) + 8)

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
                            transparentBar: Plasmoid.configuration.enablePanelGlass && !Plasmoid.configuration.showPanelBackground
                            topMenus: appMenuController.topMenus
                            activeMenuKey: appMenuController.highlightedMenuKey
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
