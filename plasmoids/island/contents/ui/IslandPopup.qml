import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassSurface {
    id: popupRoot

    required property var mediaCtrl
    required property var liveCtrl
    required property var privacyCtrl
    required property var timerCtrl
    required property var shelfCtrl
    property var continuityCtrl: null

    property string activeTab: "media"
    property Item anchorPill: null
    property bool attachWindowGlass: false
    property int glassIntensity: 1
    property real popupOpacity: 0.36
    property int popupWidth: 368

    property bool enableMedia: true
    property bool enableLive: true
    property bool enablePrivacy: true
    property bool enableTimer: true
    property bool enableShelf: true

    readonly property bool fileDialogOpen: shelfModule.fileDialogOpen
    readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
    readonly property bool aiResizable: resolvedTab === "ai"

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    property Item _aiLoaderItem: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null
    readonly property var hostWindow: popupRoot.Window.window
    property int windowSizeSyncRetries: 0
    property int lastSyncedTargetW: 0
    property int lastSyncedTargetH: 0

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
    signal closeRequested()

    intensity: glassIntensity
    fillOpacity: popupOpacity
    showChrome: !popupHookAttached
    implicitWidth: mainCol.implicitWidth + (Glass.GlassTokens.paddingMenu * 2)
    implicitHeight: mainCol.implicitHeight + (Glass.GlassTokens.paddingMenu * 2)

    // Hide Plasma's opaque FrameSvgItem while keeping KWin Blur active behind dialogGlassBackdrop
    Binding {
        target: popupRoot.dialogBgItem
        property: "opacity"
        value: 0
        when: popupRoot.popupHookAttached && popupRoot.attachWindowGlass
        restoreMode: Binding.RestoreBindingOrValue
    }

    Binding {
        target: popupRoot.hostWindow
        property: "visualParent"
        value: popupRoot.anchorPill
        when: popupRoot.attachWindowGlass && popupRoot.hostWindow !== null && popupRoot.anchorPill !== null && popupRoot.anchorPill.Window.window !== null
        restoreMode: Binding.RestoreBindingOrValue
    }

    Component {
        id: dialogGlassComponent

        Glass.GlassSurface {
            anchors.fill: popupRoot.dialogBgItem
            z: -100
            radius: 14
            intensity: popupRoot.glassIntensity
            fillOpacity: popupRoot.popupOpacity
            tintMode: popupRoot.tintMode
            enablePointerSheen: false
            visible: popupRoot.dialogBgItem !== null && popupRoot.attachWindowGlass && popupRoot.visible
        }
    }

    function findDialogBackground(item, depth) {
        if (!item || depth > 2) {
            return null;
        }
        const kids = item.children;
        if (!kids) {
            return null;
        }
        for (let i = 0; i < kids.length; ++i) {
            const child = kids[i];
            if (child && child.imagePath !== undefined) {
                const pathStr = String(child.imagePath);
                if (pathStr.indexOf("widgets/background") !== -1
                        || pathStr.indexOf("dialogs/background") !== -1) {
                    return child;
                }
            }
        }
        for (let i = 0; i < kids.length; ++i) {
            const nested = findDialogBackground(kids[i], depth + 1);
            if (nested) {
                return nested;
            }
        }
        return null;
    }

    function detachDialogGlass() {
        if (dialogGlassBackdrop) {
            dialogGlassBackdrop.destroy();
            dialogGlassBackdrop = null;
        }
        dialogBgItem = null;
    }

    function tryAttachDialogGlass() {
        if (!attachWindowGlass || !visible || !hostWindow || !hostWindow.contentItem) {
            return;
        }
        if (popupHookAttached) {
            return;
        }
        const bg = findDialogBackground(hostWindow.contentItem, 0);
        if (bg && bg.parent) {
            dialogBgItem = bg;
            dialogGlassBackdrop = dialogGlassComponent.createObject(bg.parent);
        }
    }

    function syncAiLoaderLayout() {
        let found = null;
        const kids = mainCol.children;
        for (let i = 0; i < kids.length; ++i) {
            if (kids[i] && kids[i].objectName === "aiTrialLoader") {
                found = kids[i];
                break;
            }
        }
        _aiLoaderItem = found;
        if (found) {
            found.Layout.fillHeight = popupRoot.aiResizable;
        }
    }

    function desiredWindowSize() {
        const w = hostWindow;
        if (aiResizable || !w || !attachWindowGlass || !w.visible) {
            return null;
        }
        const minW = Math.round(w.minimumWidth || 0);
        const maxW = Math.round(w.maximumWidth || 0);
        const minH = Math.round(w.minimumHeight || 0);
        const maxH = Math.round(w.maximumHeight || 0);
        if (minW <= 0 || minH <= 0) {
            return null;
        }
        const targetW = (maxW > 0 && maxW < minW) ? maxW : minW;
        const targetH = (maxH > 0 && maxH < minH) ? maxH : minH;
        return { w: targetW, h: targetH };
    }

    function scheduleWindowSizeSync() {
        const target = desiredWindowSize();
        const w = hostWindow;
        if (!target || !w) {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
            return;
        }
        if (target.w !== lastSyncedTargetW || target.h !== lastSyncedTargetH) {
            lastSyncedTargetW = target.w;
            lastSyncedTargetH = target.h;
            windowSizeSyncRetries = 0;
        }
        if (Math.abs(w.width - target.w) > 1 || Math.abs(w.height - target.h) > 1) {
            if (windowSizeSyncRetries < 4) {
                windowSizeSyncTimer.restart();
            }
        } else {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
        }
    }

    Timer {
        id: windowSizeSyncTimer
        interval: 20
        repeat: false
        onTriggered: {
            const target = popupRoot.desiredWindowSize();
            const w = popupRoot.hostWindow;
            if (!target || !w || popupRoot.windowSizeSyncRetries >= 4) {
                return;
            }
            if (Math.abs(w.width - target.w) > 1 || Math.abs(w.height - target.h) > 1) {
                popupRoot.windowSizeSyncRetries += 1;
                w.width = target.w;
                w.height = target.h;
            }
        }
    }

    Connections {
        target: popupRoot.hostWindow
        function onWidthChanged() { popupRoot.scheduleWindowSizeSync(); }
        function onHeightChanged() { popupRoot.scheduleWindowSizeSync(); }
        function onVisibleChanged() {
            if (popupRoot.hostWindow && popupRoot.hostWindow.visible) {
                popupRoot.windowSizeSyncRetries = 0;
                popupRoot.lastSyncedTargetW = 0;
                popupRoot.lastSyncedTargetH = 0;
                popupRoot.scheduleWindowSizeSync();
            } else {
                windowSizeSyncTimer.stop();
            }
        }
    }

    onVisibleChanged: {
        if (visible) {
            Qt.callLater(tryAttachDialogGlass);
            Qt.callLater(function() { keyboardScope.forceActiveFocus(); });
        } else {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
            lastSyncedTargetW = 0;
            lastSyncedTargetH = 0;
        }
    }
    onHostWindowChanged: Qt.callLater(tryAttachDialogGlass)
    onAttachWindowGlassChanged: {
        if (!attachWindowGlass) {
            detachDialogGlass();
        } else {
            Qt.callLater(tryAttachDialogGlass);
        }
    }
    onAiResizableChanged: {
        syncAiLoaderLayout();
        if (aiResizable) {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
        }
    }
    Component.onCompleted: {
        syncAiLoaderLayout();
        Qt.callLater(tryAttachDialogGlass);
    }
    Component.onDestruction: {
        windowSizeSyncTimer.stop();
        detachDialogGlass();
    }

    FocusScope {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape && !popupRoot.fileDialogOpen) {
                popupRoot.closeRequested();
                event.accepted = true;
            }
        }

        ColumnLayout {
            id: mainCol
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: Glass.GlassTokens.paddingMenu
            spacing: 10
            width: popupRoot.aiResizable
                ? Math.max(popupRoot.clampedPopupWidth, parent.width - (Glass.GlassTokens.paddingMenu * 2))
                : popupRoot.clampedPopupWidth
            height: popupRoot.aiResizable
                ? Math.max(mainCol.implicitHeight, parent.height - (Glass.GlassTokens.paddingMenu * 2))
                : mainCol.implicitHeight
            onChildrenChanged: popupRoot.syncAiLoaderLayout()

            // Segmented Liquid Glass Module Tabs
            RowLayout {
                visible: popupRoot.tabSpecs.length > 1
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                spacing: 4

                Repeater {
                    model: popupRoot.tabSpecs

                    Glass.GlassTile {
                        id: tabBtn
                        required property var modelData
                        readonly property bool isSelected: popupRoot.resolvedTab === modelData.id

                        Layout.fillWidth: true
                        implicitHeight: 30
                        shape: "pill"
                        active: isSelected
                        intensity: popupRoot.glassIntensity
                        tintMode: popupRoot.tintMode
                        accessibleName: modelData.label
                        onClicked: popupRoot.tabSelected(modelData.id)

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

                            // Live status dot / count badge on tab
                            Rectangle {
                                visible: {
                                    const id = tabBtn.modelData.id;
                                    if (id === "media") return Boolean(popupRoot.mediaCtrl && popupRoot.mediaCtrl.isPlaying);
                                    if (id === "live") return Boolean((popupRoot.liveCtrl && (popupRoot.liveCtrl.hasActiveJobs || popupRoot.liveCtrl.connectedDeviceCount > 0))
                                        || (popupRoot.continuityCtrl && (popupRoot.continuityCtrl.hasIncomingCall || popupRoot.continuityCtrl.unreadCount > 0 || popupRoot.continuityCtrl.iphoneConnected)));
                                    if (id === "privacy") return Boolean(popupRoot.privacyCtrl && popupRoot.privacyCtrl.activeCount > 0);
                                    if (id === "timer") return Boolean(popupRoot.timerCtrl && popupRoot.timerCtrl.hasActiveTimer);
                                    return false;
                                }
                                implicitWidth: 6
                                implicitHeight: 6
                                radius: 3
                                color: {
                                    const id = tabBtn.modelData.id;
                                    if (tabBtn.isSelected) return "#FFFFFF";
                                    if (id === "live") {
                                        if (popupRoot.continuityCtrl && popupRoot.continuityCtrl.hasIncomingCall) return "#30D158";
                                        if (popupRoot.liveCtrl && popupRoot.liveCtrl.hasActiveJobs) return "#64D2FF";
                                        return "#0A84FF";
                                    }
                                    if (id === "privacy" && popupRoot.privacyCtrl) return popupRoot.privacyCtrl.primaryColor;
                                    if (id === "timer" && popupRoot.timerCtrl && popupRoot.timerCtrl.completed) return "#FF9F0A";
                                    return "#30D158";
                                }
                            }

                            Rectangle {
                                visible: tabBtn.modelData.id === "shelf" && Boolean(popupRoot.shelfCtrl && popupRoot.shelfCtrl.count > 0)
                                implicitWidth: Math.max(15, countLbl.implicitWidth + 6)
                                implicitHeight: 15
                                radius: 7.5
                                color: tabBtn.isSelected
                                    ? Qt.rgba(1.0, 1.0, 1.0, 0.25)
                                    : Qt.rgba(0.04, 0.52, 1.0, 0.28)

                                Label {
                                    id: countLbl
                                    anchors.centerIn: parent
                                    text: popupRoot.shelfCtrl ? String(popupRoot.shelfCtrl.count) : "0"
                                    font.pixelSize: 9
                                    font.weight: Font.Bold
                                    color: tabBtn.isSelected ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                                }
                            }
                        }
                    }
                }
            }

            // Module Stack
            NowPlayingModule {
                visible: popupRoot.enableMedia && popupRoot.resolvedTab === "media"
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                mediaCtrl: popupRoot.mediaCtrl
                glassIntensity: popupRoot.glassIntensity
                tintMode: popupRoot.tintMode
            }

            LiveActivityModule {
                visible: popupRoot.enableLive && popupRoot.resolvedTab === "live"
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                liveCtrl: popupRoot.liveCtrl
                continuityCtrl: popupRoot.continuityCtrl
                glassIntensity: popupRoot.glassIntensity
                tintMode: popupRoot.tintMode
            }

            PrivacyModule {
                visible: popupRoot.enablePrivacy && popupRoot.resolvedTab === "privacy"
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                privacyCtrl: popupRoot.privacyCtrl
                glassIntensity: popupRoot.glassIntensity
                tintMode: popupRoot.tintMode
            }

            TimerModule {
                visible: popupRoot.enableTimer && popupRoot.resolvedTab === "timer"
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                timerCtrl: popupRoot.timerCtrl
                glassIntensity: popupRoot.glassIntensity
                tintMode: popupRoot.tintMode
            }

            DropShelfModule {
                id: shelfModule
                visible: popupRoot.enableShelf && popupRoot.resolvedTab === "shelf"
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.fillWidth: true
                shelfCtrl: popupRoot.shelfCtrl
                glassIntensity: popupRoot.glassIntensity
                tintMode: popupRoot.tintMode
            }
        }
    }
}

