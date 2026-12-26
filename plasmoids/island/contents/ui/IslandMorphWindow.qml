import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.layershell as LayerShell
import "shared" as Glass

Window {
    id: morphWin

    required property var mediaCtrl
    required property var liveCtrl
    required property var privacyCtrl
    required property var timerCtrl
    required property var shelfCtrl
    property var continuityCtrl: null

    property string activeTab: "media"
    property bool enableMedia: true
    property bool enableLive: true
    property bool enablePrivacy: true
    property bool enableTimer: true
    property bool enableShelf: true
    property int glassIntensity: 1
    property int tintMode: 0
    property int pillStyle: 0
    property real popupOpacity: 0.36
    property int popupWidth: 348
    property int savedBodyWidth: -1
    property int savedBodyHeight: -1
    property bool keepOpen: false

    property bool isExpanded: false
    property bool morphActive: false
    property bool morphSettled: false
    property bool animEnabled: true
    property bool pendingExpandOnFrame: false
    property real morphBodyOpacity: 1.0
    property int collapsedWidth: 68
    property int collapsedHeight: 24
    property int collapsedCenterOffsetX: 0
    property int anchorTopY: 3
    property int anchorLeftX: 400

    readonly property alias aiResizeModel: aiResizeModel
    readonly property int bodyWidth: Math.round(islandBody.width)
    readonly property int bodyHeight: Math.round(islandBody.height)
    readonly property bool popupSettled: morphWin.visible && morphWin.isExpanded && morphWin.morphSettled
    readonly property bool aiTabActive: resolvedTab === "ai"
    readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
    readonly property int naturalExpandedWidth: clampedPopupWidth + (Glass.GlassTokens.paddingMenu * 2) + 8
    readonly property int naturalExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)
    readonly property int clampedExpandedWidth: Math.round(aiResizeModel.effectiveWidth)
    readonly property int shadowPad: 16
    readonly property int targetExpandedHeight: Math.round(aiResizeModel.effectiveHeight)
    readonly property bool fileDialogOpen: shelfModule.fileDialogOpen
    readonly property int targetWindowWidth: clampedExpandedWidth + (shadowPad * 2)
    readonly property int targetWindowHeight: Math.max(400, targetExpandedHeight + (shadowPad * 2))
    property rect availableScreenRect: Qt.rect(0, 0, 0, 0)
    readonly property bool hasAvailableScreenRect: availableScreenRect.width > 0 && availableScreenRect.height > 0
    readonly property int availableScreenLeft: hasAvailableScreenRect ? Math.max(0, Math.round(availableScreenRect.x)) : 0
    readonly property int availableScreenWidth: {
        if (hasAvailableScreenRect) {
            return Math.round(availableScreenRect.width);
        }
        if (morphWin.screen) {
            const sw = morphWin.screen.width;
            const daw = morphWin.screen.desktopAvailableWidth;
            return daw > 0 ? Math.min(sw, daw) : sw;
        }
        return 1280;
    }
    readonly property int availableScreenBottomY: {
        if (hasAvailableScreenRect) {
            return Math.round(availableScreenRect.y + availableScreenRect.height);
        }
        if (morphWin.screen) {
            const sh = morphWin.screen.height;
            const dah = morphWin.screen.desktopAvailableHeight;
            return dah > 0 ? Math.min(sh, dah) : sh;
        }
        return 800;
    }
    readonly property bool effectiveObsidian: pillStyle === 0 && Glass.GlassTokens.isDark

    property real lastPillCenterX: 640
    property bool hasPillCenter: false
    property real lastScreenW: 1280
    property var _lastScreenRef: null
    property int _committedWindowWidth: 0
    property int _committedWindowHeight: 0
    readonly property int _windowWidth: _committedWindowWidth > 0 ? _committedWindowWidth : targetWindowWidth
    readonly property int _windowHeight: _committedWindowHeight > 0 ? _committedWindowHeight : targetWindowHeight
    property bool _sizeCommitPending: false
    property Item _aiLoaderItem: null

    readonly property var tabSpecs: {
        const tabs = [];
        if (enableMedia) tabs.push({ id: "media", label: i18n("Play"), icon: "multimedia-player-symbolic" });
        if (enableLive) tabs.push({ id: "live", label: i18n("Live"), icon: "folder-sync-symbolic" });
        if (enablePrivacy) tabs.push({ id: "privacy", label: i18n("Privacy"), icon: "security-high-symbolic" });
        if (enableTimer) tabs.push({ id: "timer", label: i18n("Timer"), icon: "chronometer-symbolic" });
        if (enableShelf) tabs.push({ id: "shelf", label: i18n("Shelf"), icon: "folder-download-symbolic" });
        return tabs;
    }

    readonly property string resolvedTab: {
        for (let i = 0; i < tabSpecs.length; ++i) {
            if (tabSpecs[i].id === activeTab) {
                return activeTab;
            }
        }
        return tabSpecs.length > 0 ? tabSpecs[0].id : "media";
    }

    signal tabSelected(string tabId)
    signal collapseAnchorRequested()
    signal bodySizeCommitted(int bodyWidth, int bodyHeight)
    signal closed()

    visible: false
    width: _windowWidth
    height: _windowHeight
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.NoDropShadowWindowHint

    AiResizeModel {
        id: aiResizeModel
        minWidth: morphWin.naturalExpandedWidth
        minHeight: morphWin.naturalExpandedHeight
        maxWidth: 600
        maxHeight: 800
        availableWidth: Math.max(0, morphWin.availableScreenWidth - (morphWin.shadowPad * 2))
        availableHeight: Math.max(0, morphWin.availableScreenBottomY - morphWin.anchorTopY - (morphWin.shadowPad * 2))
        onDragCompleted: function(nextWidth, nextHeight) {
            if (nextWidth !== morphWin.savedBodyWidth || nextHeight !== morphWin.savedBodyHeight) {
                morphWin.bodySizeCommitted(nextWidth, nextHeight);
            }
        }
    }

    function syncSavedBodyWidth() {
        if (aiResizeModel.dragging) {
            return;
        }
        const nextW = savedBodyWidth > 0 ? Math.round(savedBodyWidth) : -1;
        if (aiResizeModel.userWidth !== nextW) {
            aiResizeModel.userWidth = nextW;
        }
    }

    function syncSavedBodyHeight() {
        if (aiResizeModel.dragging) {
            return;
        }
        const nextH = savedBodyHeight > 0 ? Math.round(savedBodyHeight) : -1;
        if (aiResizeModel.userHeight !== nextH) {
            aiResizeModel.userHeight = nextH;
        }
    }

    function syncAiLoaderLayout() {
        let found = null;
        const kids = contentCol.children;
        for (let i = 0; i < kids.length; ++i) {
            if (kids[i] && kids[i].objectName === "aiTrialLoader") {
                found = kids[i];
                break;
            }
        }
        _aiLoaderItem = found;
        if (found) {
            found.Layout.fillHeight = morphWin.aiTabActive;
        }
    }

    function computeAnchorLeftX(winW) {
        const minLeft = morphWin.hasAvailableScreenRect ? morphWin.availableScreenLeft : 0;
        const effScreenW = morphWin.hasAvailableScreenRect
            ? morphWin.availableScreenWidth
            : (morphWin.lastScreenW > 0 ? morphWin.lastScreenW : morphWin.availableScreenWidth);
        const maxLeft = Math.max(minLeft, Math.round(minLeft + effScreenW - winW));
        const centerX = morphWin.hasPillCenter ? morphWin.lastPillCenterX : (morphWin.anchorLeftX + (morphWin.width / 2));
        return Math.max(minLeft, Math.min(maxLeft, Math.round(centerX - (winW / 2))));
    }

    function applyPendingWindowGeometry() {
        _sizeCommitPending = false;
        const prevW = _committedWindowWidth;
        const nextW = targetWindowWidth;
        const nextH = targetWindowHeight;
        if (nextW !== _committedWindowWidth) {
            _committedWindowWidth = nextW;
        }
        if (nextH !== _committedWindowHeight) {
            _committedWindowHeight = nextH;
        }
        if (hasPillCenter) {
            // Only re-center horizontally when width changes so height-only updates never jump anchorLeftX.
            if (prevW > 0 && nextW !== prevW) {
                const nextLeft = computeAnchorLeftX(nextW);
                if (nextLeft !== anchorLeftX) {
                    anchorLeftX = nextLeft;
                    collapsedCenterOffsetX = computeCenterOffset(lastPillCenterX, collapsedWidth, nextW);
                }
            } else if (hasAvailableScreenRect) {
                const minLeft = availableScreenLeft;
                const maxLeft = Math.max(minLeft, Math.round(minLeft + availableScreenWidth - nextW));
                const clampedLeft = Math.max(minLeft, Math.min(maxLeft, anchorLeftX));
                if (clampedLeft !== anchorLeftX) {
                    anchorLeftX = clampedLeft;
                    collapsedCenterOffsetX = computeCenterOffset(lastPillCenterX, collapsedWidth, nextW);
                }
            }
        }
    }

    function scheduleWindowGeometryCommit() {
        if (!morphWin.visible) {
            applyPendingWindowGeometry();
            return;
        }
        _sizeCommitPending = true;
        morphWin.update();
    }

    onSavedBodyWidthChanged: syncSavedBodyWidth()
    onSavedBodyHeightChanged: syncSavedBodyHeight()
    onTargetWindowWidthChanged: scheduleWindowGeometryCommit()
    onTargetWindowHeightChanged: scheduleWindowGeometryCommit()
    onAvailableScreenRectChanged: if (hasAvailableScreenRect) scheduleWindowGeometryCommit()
    onResolvedTabChanged: {
        if (aiResizeModel.dragging) {
            aiResizeModel.end();
        }
    }
    onAiTabActiveChanged: syncAiLoaderLayout()
    onVisibleChanged: {
        if (!morphWin.visible) {
            if (aiResizeModel.dragging) {
                aiResizeModel.end();
            }
            if (_sizeCommitPending) {
                applyPendingWindowGeometry();
            }
        }
    }
    onAfterAnimating: {
        if (_sizeCommitPending) {
            applyPendingWindowGeometry();
        }
    }
    onScreenChanged: {
        if (_lastScreenRef !== null && _lastScreenRef !== morphWin.screen) {
            // Preserve user resize preference across screen changes; effective size clamps automatically.
            if (morphWin.screen && morphWin.screen.width > 0) {
                lastScreenW = Math.round(morphWin.screen.width);
            }
            _committedWindowWidth = 0;
            _committedWindowHeight = 0;
            applyPendingWindowGeometry();
            if (hasPillCenter) {
                const nextLeft = computeAnchorLeftX(_windowWidth);
                if (nextLeft !== anchorLeftX) {
                    anchorLeftX = nextLeft;
                    collapsedCenterOffsetX = computeCenterOffset(lastPillCenterX, collapsedWidth, _windowWidth);
                }
            }
        }
        _lastScreenRef = morphWin.screen;
    }
    Component.onCompleted: {
        _lastScreenRef = morphWin.screen;
        syncSavedBodyWidth();
        syncSavedBodyHeight();
        syncAiLoaderLayout();
        applyPendingWindowGeometry();
    }

    LayerShell.Window.layer: LayerShell.Window.LayerOverlay
    LayerShell.Window.anchors: LayerShell.Window.AnchorTop | LayerShell.Window.AnchorLeft
    LayerShell.Window.exclusionZone: -1
    LayerShell.Window.keyboardInteractivity: LayerShell.Window.KeyboardInteractivityOnDemand
    LayerShell.Window.activateOnShow: true
    LayerShell.Window.wantsToBeOnActiveScreen: false
    LayerShell.Window.margins.top: anchorTopY
    LayerShell.Window.margins.left: anchorLeftX

    function computeCenterOffset(pillCenterX, pillW, winW) {
        const w = (winW !== undefined && winW > 0) ? winW : targetWindowWidth;
        const winCenterX = anchorLeftX + (w / 2);
        const maxOffset = Math.max(0, Math.floor((w - Math.max(54, pillW)) / 2) - 4);
        const raw = Math.round((pillCenterX || winCenterX) - winCenterX);
        return Math.max(-maxOffset, Math.min(maxOffset, raw));
    }

    function updateCollapsedMetrics(pillCenterX, pillTopY, pillW, pillH) {
        collapsedWidth = Math.max(54, Math.round(pillW || collapsedWidth || 68));
        collapsedHeight = Math.max(22, Math.round(pillH || collapsedHeight || 24));
        if (pillCenterX !== undefined && pillCenterX !== null && isFinite(pillCenterX)) {
            lastPillCenterX = pillCenterX;
            hasPillCenter = true;
        }
        collapsedCenterOffsetX = computeCenterOffset(pillCenterX, collapsedWidth);
    }

    function configureOpenAnimations() {
        widthAnim.duration = 250;
        widthAnim.easing.type = Easing.OutBack;
        widthAnim.easing.overshoot = 0.55;
        heightAnim.duration = 260;
        heightAnim.easing.type = Easing.OutBack;
        heightAnim.easing.overshoot = 0.55;
        offsetAnim.duration = 240;
        offsetAnim.easing.type = Easing.OutCubic;
        radiusAnim.duration = 220;
        radiusAnim.easing.type = Easing.OutCubic;
        contentOpacityAnim.duration = 170;
        contentOpacityAnim.easing.type = Easing.OutCubic;
        contentScaleAnim.duration = 230;
        contentScaleAnim.easing.type = Easing.OutCubic;
    }

    function configureTabSwitchAnimation() {
        widthAnim.duration = 180;
        widthAnim.easing.type = Easing.OutCubic;
        widthAnim.easing.overshoot = 0.0;
        heightAnim.duration = 180;
        heightAnim.easing.type = Easing.OutCubic;
        heightAnim.easing.overshoot = 0.0;
    }

    function configureCloseAnimations() {
        widthAnim.duration = 175;
        widthAnim.easing.type = Easing.OutCubic;
        widthAnim.easing.overshoot = 0.0;
        heightAnim.duration = 175;
        heightAnim.easing.type = Easing.OutCubic;
        heightAnim.easing.overshoot = 0.0;
        offsetAnim.duration = 175;
        offsetAnim.easing.type = Easing.OutCubic;
        radiusAnim.duration = 165;
        radiusAnim.easing.type = Easing.OutCubic;
        contentOpacityAnim.duration = 80;
        contentOpacityAnim.easing.type = Easing.OutCubic;
        contentScaleAnim.duration = 140;
        contentScaleAnim.easing.type = Easing.OutCubic;
    }

    function beginExpandAfterFirstFrame() {
        if (!pendingExpandOnFrame || !morphWin.visible) {
            return;
        }
        pendingExpandOnFrame = false;
        openStartTimer.stop();
        morphActive = true;
        configureOpenAnimations();
        animEnabled = true;
        isExpanded = true;
        openSettleTimer.restart();
        morphWin.requestActivate();
        keyboardScope.forceActiveFocus();
    }

    function openFromAnchor(targetScreen, pillCenterX, pillTopY, pillW, pillH, screenW) {
        collapseRevealTimer.stop();
        collapseHideTimer.stop();
        openSettleTimer.stop();
        openStartTimer.stop();

        if (targetScreen) {
            morphWin.screen = targetScreen;
            // Seed position before first show so Qt does not snap the window to the screen at 0,0.
            morphWin.x = targetScreen.virtualX;
            morphWin.y = targetScreen.virtualY;
        }
        collapsedWidth = Math.max(54, Math.round(pillW || 68));
        collapsedHeight = Math.max(22, Math.round(pillH || 24));
        const effScreenW = screenW || 1280;
        lastScreenW = Math.round(effScreenW);
        lastPillCenterX = pillCenterX;
        hasPillCenter = true;
        anchorTopY = Math.max(0, Math.round(pillTopY || 0));
        anchorLeftX = computeAnchorLeftX(morphWin.targetWindowWidth);
        applyPendingWindowGeometry();
        collapsedCenterOffsetX = computeCenterOffset(pillCenterX, collapsedWidth, _windowWidth);

        if (!morphWin.visible) {
            animEnabled = false;
            isExpanded = false;
            morphSettled = false;
            morphBodyOpacity = 1.0;
            pendingExpandOnFrame = true;
            morphWin.visible = true;
            openGraceTimer.restart();
            openStartTimer.restart();
        } else {
            pendingExpandOnFrame = false;
            morphSettled = false;
            morphActive = true;
            morphBodyOpacity = 1.0;
            configureOpenAnimations();
            animEnabled = true;
            isExpanded = true;
            openGraceTimer.restart();
            openSettleTimer.restart();
            morphWin.requestActivate();
            keyboardScope.forceActiveFocus();
        }
    }

    function collapse() {
        openGraceTimer.stop();
        openSettleTimer.stop();
        openStartTimer.stop();
        collapseRevealTimer.stop();
        collapseHideTimer.stop();
        morphSettled = false;
        if (aiResizeModel.dragging) {
            aiResizeModel.end();
        }

        if (!morphWin.visible) {
            pendingExpandOnFrame = false;
            morphActive = false;
            return;
        }
        if (pendingExpandOnFrame) {
            pendingExpandOnFrame = false;
            isExpanded = false;
            morphActive = false;
            morphBodyOpacity = 1.0;
            morphWin.visible = false;
            morphWin.closed();
            return;
        }

        collapseAnchorRequested();
        configureCloseAnimations();
        animEnabled = true;
        morphBodyOpacity = 1.0;
        isExpanded = false;
        collapseRevealTimer.restart();
    }

    // Wait 1 frame on the GUI thread for Wayland layer-surface configure & initial collapsed paint
    Timer {
        id: openStartTimer
        interval: 16
        repeat: false
        onTriggered: morphWin.beginExpandAfterFirstFrame()
    }

    Timer {
        id: openSettleTimer
        interval: 270
        repeat: false
        onTriggered: {
            if (morphWin.visible && morphWin.isExpanded) {
                morphWin.configureTabSwitchAnimation();
                morphWin.morphSettled = true;
            }
        }
    }

    Timer {
        id: openGraceTimer
        interval: 260
        repeat: false
    }

    Timer {
        id: collapseRevealTimer
        interval: 165
        repeat: false
        onTriggered: {
            if (!morphWin.visible || morphWin.isExpanded) {
                return;
            }
            // Reveal real top-bar pill underneath before hiding overlay to prevent 1-frame blank gap
            morphWin.morphActive = false;
            morphWin.morphBodyOpacity = 0.0;
            collapseHideTimer.restart();
        }
    }

    Timer {
        id: collapseHideTimer
        interval: 40
        repeat: false
        onTriggered: {
            if (morphWin.isExpanded) {
                return;
            }
            morphWin.visible = false;
            morphWin.morphActive = false;
            morphWin.morphBodyOpacity = 1.0;
            morphWin.closed();
        }
    }

    onActiveChanged: {
        if (!morphWin.active && morphWin.visible && morphWin.isExpanded && !openGraceTimer.running && !morphWin.keepOpen) {
            collapse();
        }
    }

    // Transparent dismiss hit area around the expanding island
    MouseArea {
        anchors.fill: parent
        onClicked: morphWin.collapse()
    }

    FocusScope {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape && !morphWin.fileDialogOpen) {
                morphWin.collapse();
                event.accepted = true;
            }
        }

        Item {
            id: morphVisual
            anchors.fill: parent
            opacity: morphWin.morphBodyOpacity

            Behavior on opacity {
                enabled: morphWin.animEnabled
                NumberAnimation {
                    duration: 35
                    easing.type: Easing.OutCubic
                }
            }

            // Soft ambient drop shadow behind the single-body island
            Rectangle {
                anchors.centerIn: islandBody
                width: islandBody.width + 8
                height: islandBody.height + 8
                radius: islandBody.radius + 4
                color: "transparent"
                border.width: 4
                border.color: Qt.rgba(0.0, 0.0, 0.0, morphWin.isExpanded ? 0.24 : 0.12)
                opacity: morphWin.isExpanded ? 1.0 : 0.4

                Behavior on opacity {
                    enabled: morphWin.animEnabled
                    NumberAnimation { duration: 160; easing.type: Easing.OutCubic }
                }
            }

            // THE SINGLE-BODY MONOLITHIC DYNAMIC ISLAND CAPSULE
            Rectangle {
                id: islandBody

                anchors.horizontalCenter: parent.horizontalCenter
                anchors.horizontalCenterOffset: morphWin.isExpanded ? 0 : morphWin.collapsedCenterOffsetX
                anchors.top: parent.top
                width: morphWin.isExpanded ? morphWin.clampedExpandedWidth : morphWin.collapsedWidth
                height: morphWin.isExpanded ? morphWin.targetExpandedHeight : morphWin.collapsedHeight
                radius: morphWin.isExpanded ? 24 : (morphWin.collapsedHeight / 2)
                clip: true

                Behavior on width {
                    enabled: morphWin.animEnabled && !aiResizeModel.dragging
                    NumberAnimation {
                        id: widthAnim
                        duration: 250
                        easing.type: Easing.OutBack
                        easing.overshoot: 0.55
                    }
                }
                Behavior on height {
                    enabled: morphWin.animEnabled && !aiResizeModel.dragging
                    NumberAnimation {
                        id: heightAnim
                        duration: 260
                        easing.type: Easing.OutBack
                        easing.overshoot: 0.55
                    }
                }
                Behavior on anchors.horizontalCenterOffset {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        id: offsetAnim
                        duration: 240
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on radius {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        id: radiusAnim
                        duration: 220
                        easing.type: Easing.OutCubic
                    }
                }

            gradient: Gradient {
                GradientStop {
                    position: 0.0
                    color: morphWin.effectiveObsidian
                        ? Qt.rgba(0.015, 0.018, 0.03, 0.96)
                        : (Glass.GlassTokens.isDark
                            ? Qt.rgba(0.07, 0.08, 0.12, Math.max(0.84, morphWin.popupOpacity + 0.46))
                            : Qt.rgba(0.94, 0.96, 0.99, Math.max(0.86, morphWin.popupOpacity + 0.48)))
                }
                GradientStop {
                    position: 0.22
                    color: morphWin.effectiveObsidian
                        ? Qt.rgba(0.035, 0.045, 0.07, 0.93)
                        : (Glass.GlassTokens.isDark
                            ? Qt.rgba(0.08, 0.10, 0.15, Math.max(0.80, morphWin.popupOpacity + 0.42))
                            : Qt.rgba(0.93, 0.95, 0.99, Math.max(0.84, morphWin.popupOpacity + 0.46)))
                }
                GradientStop {
                    position: 1.0
                    color: morphWin.effectiveObsidian
                        ? Qt.rgba(0.065, 0.08, 0.12, 0.90)
                        : (Glass.GlassTokens.isDark
                            ? Qt.rgba(0.09, 0.11, 0.17, Math.max(0.76, morphWin.popupOpacity + 0.38))
                            : Qt.rgba(0.90, 0.93, 0.98, Math.max(0.82, morphWin.popupOpacity + 0.44)))
                }
            }

            border.width: 1
            border.color: morphWin.effectiveObsidian
                ? Qt.rgba(1.0, 1.0, 1.0, morphWin.isExpanded ? 0.20 : 0.24)
                : Glass.GlassTokens.specularTopColor(morphWin.glassIntensity)

            // Block outside-dismiss MouseArea when clicking inside capsule
            MouseArea {
                anchors.fill: parent
                onClicked: function(mouse) { mouse.accepted = true; }
            }

            // Inner Liquid Specular Gloss
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                gradient: Gradient {
                    GradientStop {
                        position: 0.0
                        color: Qt.rgba(1.0, 1.0, 1.0, morphWin.effectiveObsidian ? 0.12 : 0.22)
                    }
                    GradientStop {
                        position: 0.35
                        color: "transparent"
                    }
                }
            }

            // Inner Morphing Content (fixed expanded width prevents per-frame layout reflow & text re-elision)
            Item {
                id: contentWrapper
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                width: morphWin.clampedExpandedWidth
                height: morphWin.targetExpandedHeight
                transformOrigin: Item.Top
                opacity: morphWin.isExpanded ? 1.0 : 0.0
                scale: morphWin.isExpanded ? 1.0 : 0.92

                Behavior on opacity {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        id: contentOpacityAnim
                        duration: 170
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on scale {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        id: contentScaleAnim
                        duration: 230
                        easing.type: Easing.OutCubic
                    }
                }

                ColumnLayout {
                    id: contentCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.topMargin: 6
                    height: (morphWin.aiTabActive && morphWin._aiLoaderItem !== null)
                        ? Math.max(contentCol.implicitHeight, contentWrapper.height - 28)
                        : contentCol.implicitHeight
                    spacing: 8
                    onChildrenChanged: morphWin.syncAiLoaderLayout()

                    // Subtle top Island grip pill (click to spring-collapse back into top bar)
                    Item {
                        Layout.fillWidth: true
                        implicitHeight: 12

                        Rectangle {
                            anchors.centerIn: parent
                            width: 34
                            height: 3.5
                            radius: 1.75
                            color: gripMouse.containsMouse
                                ? Glass.GlassTokens.textSecondary
                                : (Glass.GlassTokens.isDark
                                    ? Qt.rgba(1.0, 1.0, 1.0, 0.26)
                                    : Qt.rgba(0.05, 0.08, 0.14, 0.24))
                        }

                        MouseArea {
                            id: gripMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: morphWin.collapse()
                        }
                    }

                    // Segmented Liquid Glass Module Tabs
                    RowLayout {
                        visible: morphWin.tabSpecs.length > 1
                        Layout.fillWidth: true
                        spacing: 4

                        Repeater {
                            model: morphWin.tabSpecs

                            Glass.GlassTile {
                                id: tabBtn
                                required property var modelData
                                readonly property bool isSelected: morphWin.resolvedTab === modelData.id

                                Layout.fillWidth: true
                                implicitHeight: 30
                                shape: "pill"
                                active: isSelected
                                intensity: morphWin.glassIntensity
                                tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                                accessibleName: modelData.label
                                onClicked: morphWin.tabSelected(modelData.id)

                                RowLayout {
                                    anchors.centerIn: parent
                                    spacing: 3

                                    Kirigami.Icon {
                                        implicitWidth: 12
                                        implicitHeight: 12
                                        source: tabBtn.modelData.icon
                                        isMask: true
                                        color: tabBtn.isSelected ? "#FFFFFF" : Glass.GlassTokens.textSecondary
                                    }

                                    Label {
                                        text: tabBtn.modelData.label
                                        font.pixelSize: 10
                                        font.weight: tabBtn.isSelected ? Font.DemiBold : Font.Medium
                                        color: tabBtn.isSelected ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                                    }

                                    Rectangle {
                                        visible: {
                                            const id = tabBtn.modelData.id;
                                            if (id === "media") return Boolean(morphWin.mediaCtrl && morphWin.mediaCtrl.isPlaying);
                                            if (id === "live") return Boolean((morphWin.liveCtrl && (morphWin.liveCtrl.hasActiveJobs || morphWin.liveCtrl.connectedDeviceCount > 0))
                                                || (morphWin.continuityCtrl && (morphWin.continuityCtrl.hasIncomingCall || morphWin.continuityCtrl.unreadCount > 0 || morphWin.continuityCtrl.iphoneConnected)));
                                            if (id === "privacy") return Boolean(morphWin.privacyCtrl && morphWin.privacyCtrl.activeCount > 0);
                                            if (id === "timer") return Boolean(morphWin.timerCtrl && morphWin.timerCtrl.hasActiveTimer);
                                            return false;
                                        }
                                        implicitWidth: 6
                                        implicitHeight: 6
                                        radius: 3
                                        color: {
                                            const id = tabBtn.modelData.id;
                                            if (tabBtn.isSelected) return "#FFFFFF";
                                            if (id === "live") {
                                                if (morphWin.continuityCtrl && morphWin.continuityCtrl.hasIncomingCall) return "#30D158";
                                                if (morphWin.liveCtrl && morphWin.liveCtrl.hasActiveJobs) return "#64D2FF";
                                                return "#0A84FF";
                                            }
                                            if (id === "privacy" && morphWin.privacyCtrl) return morphWin.privacyCtrl.primaryColor;
                                            if (id === "timer" && morphWin.timerCtrl && morphWin.timerCtrl.completed) return "#FF9F0A";
                                            return "#30D158";
                                        }
                                    }

                                    Rectangle {
                                        visible: tabBtn.modelData.id === "shelf" && Boolean(morphWin.shelfCtrl && morphWin.shelfCtrl.count > 0)
                                        implicitWidth: Math.max(15, countLbl.implicitWidth + 6)
                                        implicitHeight: 15
                                        radius: 7.5
                                        color: tabBtn.isSelected
                                            ? Qt.rgba(1.0, 1.0, 1.0, 0.25)
                                            : Qt.rgba(0.04, 0.52, 1.0, 0.28)

                                        Label {
                                            id: countLbl
                                            anchors.centerIn: parent
                                            text: morphWin.shelfCtrl ? String(morphWin.shelfCtrl.count) : "0"
                                            font.pixelSize: 9
                                            font.weight: Font.Bold
                                            color: tabBtn.isSelected ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 5 Core Modules
                    NowPlayingModule {
                        visible: morphWin.enableMedia && morphWin.resolvedTab === "media"
                        Layout.fillWidth: true
                        mediaCtrl: morphWin.mediaCtrl
                        glassIntensity: morphWin.glassIntensity
                        tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                    }

                    LiveActivityModule {
                        visible: morphWin.enableLive && morphWin.resolvedTab === "live"
                        Layout.fillWidth: true
                        liveCtrl: morphWin.liveCtrl
                        continuityCtrl: morphWin.continuityCtrl
                        glassIntensity: morphWin.glassIntensity
                        tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                    }

                    PrivacyModule {
                        visible: morphWin.enablePrivacy && morphWin.resolvedTab === "privacy"
                        Layout.fillWidth: true
                        privacyCtrl: morphWin.privacyCtrl
                        glassIntensity: morphWin.glassIntensity
                        tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                    }

                    TimerModule {
                        visible: morphWin.enableTimer && morphWin.resolvedTab === "timer"
                        Layout.fillWidth: true
                        timerCtrl: morphWin.timerCtrl
                        glassIntensity: morphWin.glassIntensity
                        tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                    }

                    DropShelfModule {
                        id: shelfModule
                        visible: morphWin.enableShelf && morphWin.resolvedTab === "shelf"
                        Layout.fillWidth: true
                        shelfCtrl: morphWin.shelfCtrl
                        glassIntensity: morphWin.glassIntensity
                        tintMode: morphWin.effectiveObsidian ? 2 : morphWin.tintMode
                    }
                }
            }
        }

            // Resize handles sit in the 16 px shadowPad margin outside islandBody.
            Item {
                anchors.left: islandBody.left
                anchors.leftMargin: -8
                anchors.right: islandBody.right
                anchors.rightMargin: -8
                anchors.top: islandBody.top
                anchors.bottom: islandBody.bottom
                anchors.bottomMargin: -8

                AiResizeHandles {
                    id: aiResizeHandles
                    model: aiResizeModel
                    active: morphWin.popupSettled
                    windowOriginX: morphWin.anchorLeftX
                }
            }
        }
    }
}
