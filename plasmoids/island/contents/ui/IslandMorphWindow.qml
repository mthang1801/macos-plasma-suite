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
    property bool keepOpen: false

    property bool isExpanded: false
    property bool morphActive: false
    property bool animEnabled: true
    property int collapsedWidth: 68
    property int collapsedHeight: 24
    property int anchorTopY: 3
    property int anchorLeftX: 400

    readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
    readonly property int clampedExpandedWidth: clampedPopupWidth + (Glass.GlassTokens.paddingMenu * 2) + 8
    readonly property int shadowPad: 14
    readonly property int targetExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)
    readonly property bool fileDialogOpen: shelfModule.fileDialogOpen
    readonly property int targetWindowWidth: clampedExpandedWidth + (shadowPad * 2)
    readonly property int targetWindowHeight: Math.max(380, targetExpandedHeight + (shadowPad * 2))
    readonly property bool effectiveObsidian: pillStyle === 0 && Glass.GlassTokens.isDark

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
    signal closed()

    visible: false
    width: targetWindowWidth
    height: targetWindowHeight
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.NoDropShadowWindowHint

    LayerShell.Window.layer: LayerShell.Window.LayerOverlay
    LayerShell.Window.anchors: LayerShell.Window.AnchorTop | LayerShell.Window.AnchorLeft
    LayerShell.Window.exclusionZone: -1
    LayerShell.Window.keyboardInteractivity: morphWin.isExpanded
        ? LayerShell.Window.KeyboardInteractivityOnDemand
        : LayerShell.Window.KeyboardInteractivityNone
    LayerShell.Window.activateOnShow: true
    LayerShell.Window.wantsToBeOnActiveScreen: false
    LayerShell.Window.margins.top: anchorTopY
    LayerShell.Window.margins.left: anchorLeftX

    function openFromAnchor(targetScreen, pillCenterX, pillTopY, pillW, pillH, screenW) {
        collapseHideTimer.stop();
        if (targetScreen) {
            morphWin.screen = targetScreen;
        }
        collapsedWidth = Math.max(54, Math.round(pillW || 68));
        collapsedHeight = Math.max(22, Math.round(pillH || 24));
        const maxLeft = Math.max(0, Math.round((screenW || 1280) - morphWin.targetWindowWidth));
        anchorTopY = Math.max(0, Math.round(pillTopY || 0));
        anchorLeftX = Math.max(0, Math.min(maxLeft, Math.round(pillCenterX - (morphWin.targetWindowWidth / 2))));

        if (!morphWin.visible) {
            animEnabled = false;
            isExpanded = false;
            morphActive = true;
            morphWin.visible = true;
            openGraceTimer.restart();
            Qt.callLater(function() {
                if (!morphWin.morphActive) {
                    return;
                }
                morphWin.animEnabled = true;
                morphWin.isExpanded = true;
                morphWin.requestActivate();
                keyboardScope.forceActiveFocus();
            });
        } else {
            animEnabled = true;
            isExpanded = true;
            openGraceTimer.restart();
            morphWin.requestActivate();
            keyboardScope.forceActiveFocus();
        }
    }

    function collapse() {
        if (!morphWin.visible) {
            morphActive = false;
            return;
        }
        openGraceTimer.stop();
        animEnabled = true;
        isExpanded = false;
        collapseHideTimer.restart();
    }

    Timer {
        id: openGraceTimer
        interval: 260
        repeat: false
    }

    Timer {
        id: collapseHideTimer
        interval: 260
        repeat: false
        onTriggered: {
            morphWin.visible = false;
            morphWin.morphActive = false;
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
                NumberAnimation { duration: 180 }
            }
        }

        // THE SINGLE-BODY MONOLITHIC DYNAMIC ISLAND CAPSULE
        Rectangle {
            id: islandBody

            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            width: morphWin.isExpanded ? morphWin.clampedExpandedWidth : morphWin.collapsedWidth
            height: morphWin.isExpanded ? morphWin.targetExpandedHeight : morphWin.collapsedHeight
            radius: morphWin.isExpanded ? 24 : (morphWin.collapsedHeight / 2)
            clip: true

            Behavior on width {
                enabled: morphWin.animEnabled
                SpringAnimation {
                    spring: 4.8
                    damping: 0.42
                    mass: 0.52
                }
            }
            Behavior on height {
                enabled: morphWin.animEnabled
                SpringAnimation {
                    spring: 4.5
                    damping: 0.40
                    mass: 0.56
                }
            }
            Behavior on radius {
                enabled: morphWin.animEnabled
                NumberAnimation {
                    duration: 240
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

            // Inner Morphing Content
            Item {
                id: contentWrapper
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: contentCol.implicitHeight + 28
                opacity: morphWin.isExpanded ? 1.0 : 0.0
                scale: morphWin.isExpanded ? 1.0 : 0.90

                Behavior on opacity {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        duration: morphWin.isExpanded ? 180 : 90
                        easing.type: Easing.OutCubic
                    }
                }
                Behavior on scale {
                    enabled: morphWin.animEnabled
                    NumberAnimation {
                        duration: 210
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
                    spacing: 8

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
    }
}
