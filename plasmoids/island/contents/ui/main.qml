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

    property string activeTab: "media"
    property string lastUsedTab: ""
    property bool _openingExplicitTab: false
    readonly property string rememberedTab: isTabEnabled(root.lastUsedTab) ? root.lastUsedTab : ""
    property bool sandboxMode: false
    property bool previewPopupOpen: true
    property Item compactInstance: null
    property Item fullRootRef: null
    property Item popupCardRef: null

    readonly property bool useMonolithicMorph: root.inPanel
        && KWindowSystem.isPlatformWayland
        && Plasmoid.configuration.expandStyle === 0
    readonly property bool keepPopupOpen: shelfController.draggingOut
        || morphOverlay.fileDialogOpen
        || (popupCardRef !== null && popupCardRef.fileDialogOpen === true)

    switchWidth: Kirigami.Units.gridUnit * 10
    switchHeight: Kirigami.Units.gridUnit * 8

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: (compactInstance && compactInstance.autoHidden)
        ? PlasmaCore.Types.PassiveStatus
        : PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "media-playback-start-symbolic"
    hideOnWindowDeactivate: !keepPopupOpen

    toolTipMainText: i18n("macOS 27 Dynamic Island")
    toolTipSubText: {
        if (continuityController.hasIncomingCall) return i18n("Incoming call: %1", continuityController.incomingCall.caller || i18n("iPhone"));
        if (continuityController.hasBanner) return continuityController.bannerTitle;
        if (liveActivityController.hasBanner) return liveActivityController.bannerTitle;
        if (privacyController.activeCount > 0) return privacyController.summary;
        if (liveActivityController.hasActiveJobs) return i18np("1 active transfer (%1%)", "%1 active transfers (%2%)", liveActivityController.activeJobsCount, liveActivityController.jobsPercentage);
        if (timerController.hasActiveTimer) return timerController.sessionLabel + " · " + timerController.formattedRemaining;
        if (mediaController.showInIsland) return mediaController.trackTitle;
        if (continuityController.unreadCount > 0) return i18np("1 iPhone notification", "%1 iPhone notifications", continuityController.unreadCount);
        if (shelfController.count > 0) return i18np("1 staged file", "%1 staged files", shelfController.count);
        return i18n("Now Playing · Live Activities · Continuity · Privacy · Timer · Drop Shelf");
    }

    onExpandedChanged: {
        if (root.expanded && compactInstance) {
            if (root._openingExplicitTab) {
                return;
            }
            if (root.useMonolithicMorph) {
                root.expanded = false;
                if (morphOverlay.isExpanded || morphOverlay.pendingExpandOnFrame) {
                    morphOverlay.collapse();
                    return;
                }
                openMonolithicMorph(resolveTargetTab(""));
                return;
            }
            // Global activation reopens the remembered tab unless a priority activity overrides it.
            selectTab(resolveTargetTab(""));
        }
    }

    onPreviewPopupOpenChanged: {
        // Preview starts open; remember the visible tab on first close rather than at startup.
        if (!root.inPanel && !root.previewPopupOpen && root.lastUsedTab === "") {
            selectTab(visibleTab());
        }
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

    function measureCompactAnchor() {
        const targetScreen = resolvePanelScreen();
        const sg = root.screenGeometry;
        const screenW = (sg && sg.width > 0)
            ? sg.width
            : (targetScreen ? targetScreen.width : 1280);
        let pillCenterX = screenW / 2;
        let pillTopY = 3;
        let pillW = 68;
        let pillH = 24;

        if (compactInstance) {
            const pill = compactInstance.mainPillItem || compactInstance;
            const pillPt = pill.mapToItem(null, 0, 0);
            const panelWin = compactInstance.Window.window;
            if (pillPt && isFinite(pillPt.x) && isFinite(pillPt.y)) {
                const winOffsetX = (panelWin && isFinite(panelWin.x) && targetScreen && Math.abs(panelWin.x - targetScreen.virtualX) < screenW)
                    ? (panelWin.x - targetScreen.virtualX)
                    : 0;
                const winOffsetY = (panelWin && panelWin.y > 0 && targetScreen)
                    ? Math.max(0, panelWin.y - targetScreen.virtualY)
                    : 0;
                const w = pill.width > 0 ? pill.width : pillW;
                pillCenterX = winOffsetX + pillPt.x + (w / 2);
                pillTopY = winOffsetY + pillPt.y;
            }
            if (pill.width > 0) {
                pillW = pill.width;
            }
            if (pill.height > 0) {
                pillH = pill.height;
            }
        }
        return {
            screen: targetScreen,
            screenW: screenW,
            pillCenterX: pillCenterX,
            pillTopY: pillTopY,
            pillW: pillW,
            pillH: pillH
        };
    }

    function syncMorphAnchorMetrics() {
        const m = measureCompactAnchor();
        morphOverlay.updateCollapsedMetrics(m.pillCenterX, m.pillTopY, m.pillW, m.pillH);
    }

    function openMonolithicMorph(tabId) {
        selectTab(resolveTargetTab(tabId));
        const m = measureCompactAnchor();

        if (root.expanded) {
            root.expanded = false;
        }
        morphOverlay.openFromAnchor(m.screen, m.pillCenterX, m.pillTopY, m.pillW, m.pillH, m.screenW);
    }

    function isTabEnabled(tabId) {
        if (tabId === "media") return Plasmoid.configuration.enableMediaModule;
        if (tabId === "live") return Plasmoid.configuration.enableLiveActivityModule;
        if (tabId === "privacy") return Plasmoid.configuration.enablePrivacyModule;
        if (tabId === "timer") return Plasmoid.configuration.enableTimerModule;
        if (tabId === "shelf") return Plasmoid.configuration.enableShelfModule;
        return false;
    }

    function selectTab(tabId) {
        if (tabId && isTabEnabled(tabId)) {
            root.activeTab = tabId;
            root.lastUsedTab = tabId;
        }
    }

    function visibleTab() {
        const candidate = root.useMonolithicMorph
            ? morphOverlay.resolvedTab
            : (popupCardRef ? popupCardRef.resolvedTab : morphOverlay.resolvedTab);
        if (isTabEnabled(candidate)) {
            return candidate;
        }
        if (isTabEnabled(morphOverlay.resolvedTab)) {
            return morphOverlay.resolvedTab;
        }
        return candidate || root.activeTab;
    }

    function resolveTargetTab(tabId) {
        if (tabId && isTabEnabled(tabId)) {
            return tabId;
        }
        if (compactInstance && isTabEnabled(compactInstance.primaryTargetTab)) {
            return compactInstance.primaryTargetTab;
        }
        if (isTabEnabled(root.lastUsedTab)) {
            return root.lastUsedTab;
        }
        if (compactInstance && isTabEnabled(compactInstance.defaultTargetTab)) {
            return compactInstance.defaultTargetTab;
        }
        return visibleTab();
    }

    function openTab(tabId) {
        if (root.useMonolithicMorph) {
            openMonolithicMorph(tabId);
            return;
        }
        selectTab(resolveTargetTab(tabId));
        if (root.inPanel) {
            if (!root.expanded) {
                root._openingExplicitTab = true;
                try {
                    root.expanded = true;
                } finally {
                    root._openingExplicitTab = false;
                }
            }
        } else {
            root.previewPopupOpen = true;
        }
    }

    function toggleOrOpenTab(tabId) {
        const currentTab = visibleTab();
        const targetTab = resolveTargetTab(tabId);
        const matchesVisible = !tabId || currentTab === targetTab;
        if (root.useMonolithicMorph) {
            if ((morphOverlay.isExpanded || morphOverlay.pendingExpandOnFrame) && matchesVisible) {
                morphOverlay.collapse();
            } else {
                openMonolithicMorph(targetTab);
            }
            return;
        }
        if (root.inPanel) {
            if (root.expanded && matchesVisible) {
                root.expanded = false;
            } else {
                selectTab(targetTab);
                if (!root.expanded) {
                    root._openingExplicitTab = true;
                    try {
                        root.expanded = true;
                    } finally {
                        root._openingExplicitTab = false;
                    }
                }
            }
            return;
        }

        if (root.previewPopupOpen && matchesVisible) {
            root.previewPopupOpen = false;
        } else {
            selectTab(targetTab);
            root.previewPopupOpen = true;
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

    MediaController {
        id: mediaController
        showPausedMedia: Plasmoid.configuration.showPausedMedia
        popupOpen: (root.inPanel && root.expanded) || (!root.inPanel && root.previewPopupOpen) || morphOverlay.popupSettled
        onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
        onPlayerActivated: {
            if (morphOverlay.visible) {
                morphOverlay.collapse();
            }
            if (root.inPanel && root.expanded) {
                root.expanded = false;
            }
        }
    }

    LiveActivityController {
        id: liveActivityController
        showBanners: Plasmoid.configuration.enableLiveActivityModule && Plasmoid.configuration.showLiveBanners
    }

    ContinuityController {
        id: continuityController
        bridgeEnabled: Plasmoid.configuration.enableContinuityBridge
        showBanners: Plasmoid.configuration.showContinuityBanners
        localPort: Plasmoid.configuration.continuityLocalPort
    }

    PrivacyController {
        id: privacyController
        pollEnabled: Plasmoid.configuration.enablePrivacyModule
        pollSeconds: Plasmoid.configuration.privacyPollSeconds
        popupOpen: (root.inPanel && root.expanded) || (!root.inPanel && root.previewPopupOpen) || morphOverlay.popupSettled
    }

    TimerController {
        id: timerController
        sandboxMode: root.sandboxMode
        notifyOnFinish: Plasmoid.configuration.notifyOnTimerFinish
        defaultPomodoroMinutes: Plasmoid.configuration.defaultPomodoroMinutes
        defaultBreakMinutes: Plasmoid.configuration.defaultBreakMinutes
        onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
    }

    ShelfController {
        id: shelfController
        persistEnabled: Plasmoid.configuration.persistShelf
        onShelfJsonUpdated: function(nextJson) {
            if (String(Plasmoid.configuration.shelfJson || "[]") !== nextJson) {
                Plasmoid.configuration.shelfJson = nextJson;
            }
        }
        onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
        Component.onCompleted: loadFromJson(Plasmoid.configuration.shelfJson)
    }

    IslandMorphWindow {
        id: morphOverlay

        mediaCtrl: mediaController
        liveCtrl: liveActivityController
        continuityCtrl: continuityController
        privacyCtrl: privacyController
        timerCtrl: timerController
        shelfCtrl: shelfController
        activeTab: root.activeTab
        enableMedia: Plasmoid.configuration.enableMediaModule
        enableLive: Plasmoid.configuration.enableLiveActivityModule
        enablePrivacy: Plasmoid.configuration.enablePrivacyModule
        enableTimer: Plasmoid.configuration.enableTimerModule
        enableShelf: Plasmoid.configuration.enableShelfModule
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
        pillStyle: Plasmoid.configuration.pillStyle
        popupOpacity: Plasmoid.configuration.popupOpacity / 100.0
        popupWidth: Plasmoid.configuration.popupWidth
        savedBodyWidth: Plasmoid.configuration.expandedWidth
        savedBodyHeight: Plasmoid.configuration.expandedHeight
        keepOpen: root.keepPopupOpen
        availableScreenRect: root.availableScreenRect

        onTabSelected: function(tabId) { root.selectTab(tabId); }
        onResolvedTabChanged: {
            if (!root.isTabEnabled(root.activeTab) && root.isTabEnabled(resolvedTab)
                    && (isExpanded || pendingExpandOnFrame || (root.inPanel ? root.expanded : root.previewPopupOpen))) {
                root.activeTab = resolvedTab;
            }
        }
        onCollapseAnchorRequested: root.syncMorphAnchorMetrics()
        onBodySizeCommitted: function(nextWidth, nextHeight) {
            if (Plasmoid.configuration.expandedWidth !== nextWidth) {
                Plasmoid.configuration.expandedWidth = nextWidth;
            }
            if (Plasmoid.configuration.expandedHeight !== nextHeight) {
                Plasmoid.configuration.expandedHeight = nextHeight;
            }
        }
    }

    compactRepresentation: IslandCompact {
        id: compactPill

        mediaCtrl: mediaController
        liveCtrl: liveActivityController
        continuityCtrl: continuityController
        privacyCtrl: privacyController
        timerCtrl: timerController
        shelfCtrl: shelfController
        idleMode: Plasmoid.configuration.idleMode
        hoverToExpand: Plasmoid.configuration.hoverToExpand
        hoverIntentMs: Plasmoid.configuration.hoverIntentMs
        pillStyle: Plasmoid.configuration.pillStyle
        animateVisualizer: Plasmoid.configuration.animateVisualizer
        enableMedia: Plasmoid.configuration.enableMediaModule
        enableLive: Plasmoid.configuration.enableLiveActivityModule
        enablePrivacy: Plasmoid.configuration.enablePrivacyModule
        enableTimer: Plasmoid.configuration.enableTimerModule
        enableShelf: Plasmoid.configuration.enableShelfModule
        rememberedTab: root.rememberedTab
        expanded: root.expanded || morphOverlay.morphActive
        morphedAway: morphOverlay.morphActive
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode

        Component.onCompleted: root.compactInstance = compactPill
        Component.onDestruction: {
            if (root.compactInstance === compactPill) {
                root.compactInstance = null;
            }
        }

        onPillClicked: function(tabId) { root.toggleOrOpenTab(tabId); }
        onHoverExpandTriggered: function(tabId) { root.openTab(tabId); }
        onFilesDroppedOnPill: root.openTab("shelf")
    }

    fullRepresentation: Item {
        id: fullRoot

        readonly property int previewMargin: root.inPanel ? 0 : 14
        readonly property Item popupCardItem: popupCardLoader.item
        readonly property int cardImplicitWidth: popupCardItem ? popupCardItem.implicitWidth : 340
        readonly property int cardImplicitHeight: popupCardItem ? popupCardItem.implicitHeight : 160
        readonly property int bodyWidth: root.inPanel
            ? cardImplicitWidth
            : (Math.max(340, previewStrip.implicitWidth, cardImplicitWidth) + previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? cardImplicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? cardImplicitHeight + 10 : 0) + previewMargin * 2)
        readonly property int aiPreviewChromeWidth: root.inPanel ? 0 : (previewMargin * 2)
        readonly property int aiPreviewChromeHeight: root.inPanel ? 0 : (previewStrip.implicitHeight + 10 + previewMargin * 2)
        readonly property var popupHostWindow: (root.inPanel && popupCardItem) ? popupCardItem.hostWindow : null
        readonly property int aiWindowPadWidth: popupHostWindow
            ? Math.max(0, Math.ceil((popupHostWindow.leftPadding || 0) + (popupHostWindow.rightPadding || 0)))
            : 0
        readonly property int aiWindowPadHeight: popupHostWindow
            ? Math.max(0, Math.ceil((popupHostWindow.topPadding || 0) + (popupHostWindow.bottomPadding || 0)))
            : 0
        readonly property bool hasAvailableScreenRect: root.availableScreenRect.width > 0 && root.availableScreenRect.height > 0
        readonly property int aiAvailableWidth: {
            if (hasAvailableScreenRect) {
                return Math.round(root.availableScreenRect.width);
            }
            const sc = root.resolvePanelScreen();
            if (sc) {
                return sc.desktopAvailableWidth > 0 ? Math.min(sc.width, sc.desktopAvailableWidth) : sc.width;
            }
            return 600 + aiPreviewChromeWidth + aiWindowPadWidth;
        }
        readonly property int aiAvailableHeight: {
            if (hasAvailableScreenRect) {
                return Math.round(root.availableScreenRect.height);
            }
            const sc = root.resolvePanelScreen();
            if (sc) {
                return sc.desktopAvailableHeight > 0 ? Math.min(sc.height, sc.desktopAvailableHeight) : sc.height;
            }
            return 800 + aiPreviewChromeHeight + aiWindowPadHeight;
        }
        readonly property bool popupResizable: !root.useMonolithicMorph
            && (root.inPanel || root.previewPopupOpen)
            && popupCardItem !== null
        readonly property int preferredBodyWidth: popupResizable
            ? Math.round(popupAiResizeModel.effectiveWidth)
            : bodyWidth
        readonly property int preferredBodyHeight: popupResizable
            ? Math.round(popupAiResizeModel.effectiveHeight)
            : bodyHeight

        implicitWidth: bodyWidth
        implicitHeight: bodyHeight
        Layout.preferredWidth: preferredBodyWidth
        Layout.preferredHeight: preferredBodyHeight
        Layout.minimumWidth: 1
        Layout.minimumHeight: 1
        Layout.maximumWidth: 2000
        Layout.maximumHeight: 2000

        AiResizeModel {
            id: popupAiResizeModel
            minWidth: Math.max(1, Math.round(fullRoot.bodyWidth))
            minHeight: Math.max(1, Math.round(fullRoot.bodyHeight))
            maxWidth: 600 + fullRoot.aiPreviewChromeWidth
            maxHeight: 800 + fullRoot.aiPreviewChromeHeight
            availableWidth: Math.max(0, fullRoot.aiAvailableWidth - fullRoot.aiWindowPadWidth)
            availableHeight: Math.max(0, fullRoot.aiAvailableHeight - fullRoot.aiWindowPadHeight)
            // Honor R1 Morph dimensions as initial preferred size when Plasma has no native saved popup size.
            userWidth: Plasmoid.configuration.expandedWidth > 0
                ? (Math.round(Plasmoid.configuration.expandedWidth) + fullRoot.aiPreviewChromeWidth)
                : -1
            userHeight: Plasmoid.configuration.expandedHeight > 0
                ? (Math.round(Plasmoid.configuration.expandedHeight) + fullRoot.aiPreviewChromeHeight)
                : -1
            onUpperWidthChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()
            onUpperHeightChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()
        }

        function syncLayoutBounds() {
            const minW = Math.max(1, Math.round(bodyWidth));
            const minH = Math.max(1, Math.round(bodyHeight));
            const maxW = popupResizable ? Math.max(minW, Math.round(popupAiResizeModel.upperWidth)) : minW;
            const maxH = popupResizable ? Math.max(minH, Math.round(popupAiResizeModel.upperHeight)) : minH;
            if (minW > Layout.maximumWidth) {
                Layout.maximumWidth = maxW;
                Layout.minimumWidth = minW;
            } else {
                Layout.minimumWidth = minW;
                Layout.maximumWidth = maxW;
            }
            if (minH > Layout.maximumHeight) {
                Layout.maximumHeight = maxH;
                Layout.minimumHeight = minH;
            } else {
                Layout.minimumHeight = minH;
                Layout.maximumHeight = maxH;
            }
        }

        onBodyWidthChanged: syncLayoutBounds()
        onBodyHeightChanged: syncLayoutBounds()
        onPopupResizableChanged: syncLayoutBounds()
        Component.onCompleted: {
            root.fullRootRef = fullRoot;
            root.popupCardRef = popupCardLoader.item;
            syncLayoutBounds();
        }
        Component.onDestruction: {
            if (root.fullRootRef === fullRoot) root.fullRootRef = null;
            if (root.popupCardRef === popupCardLoader.item) root.popupCardRef = null;
        }

        // Tier 1 plasmawindowed preview backdrop
        Rectangle {
            visible: !root.inPanel
            anchors.fill: parent
            radius: 16
            clip: true

            gradient: Gradient {
                GradientStop { position: 0.0; color: Glass.GlassTokens.isDark ? "#131c31" : "#5e7ce2" }
                GradientStop { position: 0.55; color: Glass.GlassTokens.isDark ? "#231942" : "#9c6ade" }
                GradientStop { position: 1.0; color: Glass.GlassTokens.isDark ? "#0f2c3f" : "#f28482" }
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: fullRoot.previewMargin
            spacing: 10

            Glass.GlassSurface {
                id: previewStrip
                visible: !root.inPanel
                isPanelBar: true
                intensity: Plasmoid.configuration.glassIntensity
                fillOpacity: 0.16
                tintMode: Plasmoid.configuration.glassTintMode
                radius: 10
                Layout.fillWidth: true
                implicitWidth: Math.max(340, (previewPillLoader.item ? previewPillLoader.item.implicitWidth : 120) + 24)
                implicitHeight: 34

                Loader {
                    id: previewPillLoader
                    active: !root.inPanel
                    anchors.centerIn: parent
                    sourceComponent: Component {
                        IslandCompact {
                            mediaCtrl: mediaController
                            liveCtrl: liveActivityController
                            continuityCtrl: continuityController
                            privacyCtrl: privacyController
                            timerCtrl: timerController
                            shelfCtrl: shelfController
                            idleMode: Plasmoid.configuration.idleMode
                            hoverToExpand: false
                            pillStyle: Plasmoid.configuration.pillStyle
                            animateVisualizer: Plasmoid.configuration.animateVisualizer
                            enableMedia: Plasmoid.configuration.enableMediaModule
                            enableLive: Plasmoid.configuration.enableLiveActivityModule
                            enablePrivacy: Plasmoid.configuration.enablePrivacyModule
                            enableTimer: Plasmoid.configuration.enableTimerModule
                            enableShelf: Plasmoid.configuration.enableShelfModule
                            rememberedTab: root.rememberedTab
                            expanded: root.previewPopupOpen
                            glassIntensity: Plasmoid.configuration.glassIntensity
                            tintMode: Plasmoid.configuration.glassTintMode

                            onPillClicked: function(tabId) { root.toggleOrOpenTab(tabId); }
                            onFilesDroppedOnPill: root.openTab("shelf")
                        }
                    }
                }
            }

            Loader {
                id: popupCardLoader
                active: !root.useMonolithicMorph
                visible: active && (root.inPanel || root.previewPopupOpen)
                Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                Layout.fillWidth: fullRoot.popupResizable
                Layout.fillHeight: fullRoot.popupResizable
                Layout.preferredWidth: item ? item.implicitWidth : 340
                Layout.preferredHeight: item ? item.implicitHeight : 160

                onItemChanged: {
                    root.popupCardRef = item;
                    fullRoot.syncLayoutBounds();
                    if (item && !root.inPanel && root.previewPopupOpen && !root.isTabEnabled(root.activeTab)
                            && root.isTabEnabled(item.resolvedTab)) {
                        root.activeTab = item.resolvedTab;
                    }
                }

                sourceComponent: Component {
                    IslandPopup {
                        visible: root.inPanel || root.previewPopupOpen

                        mediaCtrl: mediaController
                        liveCtrl: liveActivityController
                        continuityCtrl: continuityController
                        privacyCtrl: privacyController
                        timerCtrl: timerController
                        shelfCtrl: shelfController
                        activeTab: root.activeTab
                        anchorPill: root.inPanel ? root.compactInstance : null
                        attachWindowGlass: root.inPanel
                        glassIntensity: Plasmoid.configuration.glassIntensity
                        popupOpacity: Plasmoid.configuration.popupOpacity / 100.0
                        popupWidth: Plasmoid.configuration.popupWidth
                        tintMode: Plasmoid.configuration.glassTintMode
                        enableMedia: Plasmoid.configuration.enableMediaModule
                        enableLive: Plasmoid.configuration.enableLiveActivityModule
                        enablePrivacy: Plasmoid.configuration.enablePrivacyModule
                        enableTimer: Plasmoid.configuration.enableTimerModule
                        enableShelf: Plasmoid.configuration.enableShelfModule

                        onTabSelected: function(tabId) { root.selectTab(tabId); }
                        onCloseRequested: {
                            if (root.inPanel) {
                                root.expanded = false;
                            } else {
                                root.previewPopupOpen = false;
                            }
                        }
                    }
                }
            }
        }
    }
}

