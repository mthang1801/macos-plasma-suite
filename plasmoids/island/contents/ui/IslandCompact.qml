import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.draganddrop as DragAndDrop
import "shared" as Glass

Item {
    id: compactRoot

    required property var mediaCtrl
    required property var liveCtrl
    required property var privacyCtrl
    required property var timerCtrl
    required property var shelfCtrl
    property var continuityCtrl: null

    property int idleMode: 1
    property bool hoverToExpand: false
    property int hoverIntentMs: 240
    property int pillStyle: 0
    property bool animateVisualizer: true
    property bool enableMedia: true
    property bool enableLive: true
    property bool enablePrivacy: true
    property bool enableTimer: true
    property bool enableShelf: true
    property bool aiBusy: false
    property string rememberedTab: ""
    property bool expanded: false
    property bool morphedAway: false
    property int glassIntensity: 1
    property int tintMode: 0
    readonly property real visualPillWidth: mainPill.width
    readonly property Item mainPillItem: mainPill

    signal pillClicked(string preferredTab)
    signal hoverExpandTriggered(string preferredTab)
    signal filesDroppedOnPill()

    readonly property bool isDropActive: enableShelf && dropTarget.containsDrag
    readonly property bool isObsidian: pillStyle === 0 || isDropActive
    readonly property color fgPrimary: isObsidian ? "#F5F7FA" : Glass.GlassTokens.textPrimary
    readonly property color fgSecondary: isObsidian ? Qt.rgba(0.92, 0.95, 1.0, 0.72) : Glass.GlassTokens.textSecondary

    readonly property var activeActivities: {
        const list = [];
        if (isDropActive) {
            list.push("drop");
        }
        if (enableLive && continuityCtrl && continuityCtrl.hasIncomingCall) {
            list.push("call");
        }
        if (enableLive && continuityCtrl && continuityCtrl.hasBanner) {
            list.push("continuity_banner");
        }
        if (enableLive && liveCtrl && liveCtrl.hasBanner) {
            list.push("banner");
        }
        if (enablePrivacy && privacyCtrl && privacyCtrl.activeCount > 0) {
            list.push("privacy");
        }
        if (enableLive && liveCtrl && liveCtrl.hasActiveJobs) {
            list.push("jobs");
        }
        if (enableTimer && timerCtrl && timerCtrl.hasActiveTimer) {
            list.push("timer");
        }
        if (enableMedia && mediaCtrl && mediaCtrl.showInIsland) {
            list.push("media");
        }
        if (enableShelf && shelfCtrl && shelfCtrl.count > 0) {
            list.push("shelf");
        }
        if (aiBusy) {
            list.push("ai");
        }
        return list;
    }

    readonly property string primaryKind: activeActivities.length > 0 ? activeActivities[0] : "idle"
    readonly property string secondaryKind: (activeActivities.length > 1
            && primaryKind !== "drop"
            && primaryKind !== "call"
            && primaryKind !== "continuity_banner"
            && primaryKind !== "banner")
        ? activeActivities[1]
        : ""
    readonly property bool hasSplitPill: secondaryKind.length > 0
    readonly property bool autoHidden: idleMode === 0 && primaryKind === "idle" && !expanded && !isDropActive

    readonly property string defaultTargetTab: {
        if (primaryKind === "drop" || primaryKind === "shelf") return "shelf";
        if (primaryKind === "call" || primaryKind === "continuity_banner" || primaryKind === "banner" || primaryKind === "jobs") return "live";
        if (primaryKind === "privacy") return "privacy";
        if (primaryKind === "timer") return "timer";
        if (primaryKind === "media") return "media";
        if (primaryKind === "ai") return "ai";
        if (enableMedia) return "media";
        if (enableLive) return "live";
        if (enablePrivacy) return "privacy";
        if (enableTimer) return "timer";
        if (enableShelf) return "shelf";
        return "media";
    }

    readonly property bool hasValidRememberedTab: {
        if (rememberedTab === "media") return enableMedia;
        if (rememberedTab === "live") return enableLive;
        if (rememberedTab === "privacy") return enablePrivacy;
        if (rememberedTab === "timer") return enableTimer;
        if (rememberedTab === "shelf") return enableShelf;
        if (rememberedTab === "ai") return true;
        return false;
    }

    // Keep urgent overrides and explicit primary AI busy ahead of the remembered tab.
    readonly property string primaryTargetTab: {
        if (primaryKind === "drop"
                || primaryKind === "call"
                || primaryKind === "continuity_banner"
                || primaryKind === "banner"
                || primaryKind === "ai") {
            return defaultTargetTab;
        }
        return hasValidRememberedTab ? rememberedTab : defaultTargetTab;
    }

    readonly property string secondaryTargetTab: {
        if (secondaryKind === "privacy") return "privacy";
        if (secondaryKind === "jobs" || secondaryKind === "call" || secondaryKind === "continuity_banner") return "live";
        if (secondaryKind === "timer") return "timer";
        if (secondaryKind === "media") return "media";
        if (secondaryKind === "shelf") return "shelf";
        if (secondaryKind === "ai") return "ai";
        return defaultTargetTab;
    }

    readonly property int desiredMainWidth: {
        if (autoHidden) {
            return 0;
        }
        if (primaryKind === "idle" && idleMode === 1) {
            return expanded ? 68 : 54;
        }
        const hPad = primaryKind === "idle" ? 10 : 9;
        return Math.max(54, Math.min(248, Math.round(mainContentRow.implicitWidth) + hPad * 2));
    }

    readonly property int desiredSecondaryWidth: hasSplitPill
        ? Math.max(24, Math.round(secondaryContentRow.implicitWidth) + 12)
        : 0

    implicitWidth: pillRow.implicitWidth
    implicitHeight: Math.max(24, pillRow.implicitHeight)
    Layout.preferredWidth: pillRow.implicitWidth
    Layout.minimumWidth: pillRow.implicitWidth
    Layout.maximumWidth: pillRow.implicitWidth
    Layout.fillHeight: true

    component AiSparkle: Text {
        text: "✦"
        textFormat: Text.PlainText
        color: "#64D2FF"
        font.pixelSize: 12
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        Accessible.ignored: true
    }

    Timer {
        id: hoverIntentTimer
        interval: Math.max(80, Math.min(600, compactRoot.hoverIntentMs))
        repeat: false
        onTriggered: {
            if (compactRoot.hoverToExpand && mainHover.hovered && !compactRoot.expanded) {
                compactRoot.hoverExpandTriggered(compactRoot.primaryTargetTab);
            }
        }
    }

    RowLayout {
        id: pillRow
        anchors.verticalCenter: parent.verticalCenter
        anchors.horizontalCenter: parent.horizontalCenter
        spacing: compactRoot.hasSplitPill ? 5 : 0
        opacity: compactRoot.morphedAway ? 0.0 : 1.0

        // Primary Dynamic Island Capsule
        Rectangle {
            id: mainPill

            implicitWidth: compactRoot.desiredMainWidth
            implicitHeight: 24
            Layout.preferredWidth: implicitWidth
            Layout.preferredHeight: implicitHeight
            Layout.alignment: Qt.AlignVCenter
            radius: height / 2
            clip: true
            visible: implicitWidth > 1 || !compactRoot.autoHidden
            opacity: compactRoot.autoHidden ? 0.0 : 1.0
            scale: mainMouse.pressed ? 0.96 : (mainHover.hovered ? 1.03 : 1.0)

            Behavior on implicitWidth {
                SpringAnimation {
                    spring: 4.2
                    damping: 0.44
                    mass: 0.6
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: Glass.GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }
            Behavior on opacity {
                NumberAnimation {
                    duration: Glass.GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }

            color: {
                if (compactRoot.isDropActive) {
                    return Qt.rgba(0.06, 0.48, 0.98, 0.90);
                }
                if (compactRoot.pillStyle === 0) {
                    if (compactRoot.expanded) {
                        return Qt.rgba(0.035, 0.045, 0.07, 0.96);
                    }
                    return mainHover.hovered
                        ? Qt.rgba(0.05, 0.06, 0.10, 0.94)
                        : Qt.rgba(0.02, 0.025, 0.04, 0.92);
                }
                return Glass.GlassTokens.tahoeTileFill(
                    compactRoot.glassIntensity,
                    compactRoot.expanded ? 0.44 : (mainHover.hovered ? 0.34 : 0.24),
                    compactRoot.tintMode
                );
            }

            Behavior on color {
                ColorAnimation {
                    duration: Glass.GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }

            border.width: 1
            border.color: {
                if (compactRoot.isDropActive) {
                    return Qt.rgba(0.68, 0.88, 1.0, 0.92);
                }
                if (compactRoot.expanded) {
                    return Glass.GlassTokens.specularTopColor(compactRoot.glassIntensity);
                }
                return compactRoot.pillStyle === 0
                    ? Qt.rgba(1.0, 1.0, 1.0, Glass.GlassTokens.isDark ? 0.18 : 0.26)
                    : Glass.GlassTokens.outerBorderColor(compactRoot.glassIntensity);
            }

            // Specular upper glass gloss
            Rectangle {
                anchors.fill: parent
                radius: parent.radius
                gradient: Gradient {
                    GradientStop {
                        position: 0.0
                        color: Qt.rgba(1.0, 1.0, 1.0, compactRoot.isObsidian ? 0.14 : 0.22)
                    }
                    GradientStop {
                        position: 0.55
                        color: "transparent"
                    }
                }
            }

            RowLayout {
                id: mainContentRow
                anchors.centerIn: parent
                spacing: 6

                // === Activity 1: Drop Shelf Highlight ===
                RowLayout {
                    visible: compactRoot.primaryKind === "drop"
                    spacing: 5

                    Kirigami.Icon {
                        implicitWidth: 14
                        implicitHeight: 14
                        source: "document-import-symbolic"
                        isMask: true
                        color: "#FFFFFF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: i18n("Drop to Shelf")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: "#FFFFFF"
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 1a: iPhone Incoming Call (ANCS) ===
                RowLayout {
                    visible: compactRoot.primaryKind === "call"
                    spacing: 6

                    Rectangle {
                        implicitWidth: 8
                        implicitHeight: 8
                        radius: 4
                        color: "#30D158"
                        Layout.alignment: Qt.AlignVCenter

                        SequentialAnimation on opacity {
                            running: compactRoot.visible && !compactRoot.morphedAway && compactRoot.primaryKind === "call"
                            loops: Animation.Infinite
                            NumberAnimation { from: 1.0; to: 0.35; duration: 550; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 0.35; to: 1.0; duration: 550; easing.type: Easing.InOutSine }
                        }
                    }

                    Kirigami.Icon {
                        implicitWidth: 13
                        implicitHeight: 13
                        source: "call-start-symbolic"
                        isMask: true
                        color: "#30D158"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: (compactRoot.continuityCtrl && compactRoot.continuityCtrl.incomingCall)
                            ? String(compactRoot.continuityCtrl.incomingCall.caller || i18n("Phone Call"))
                            : i18n("Phone Call")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: compactRoot.fgPrimary
                        elide: Text.ElideRight
                        Layout.maximumWidth: 136
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 1b: iPhone Continuity Banner (ANCS / OTP / Clipboard) ===
                RowLayout {
                    visible: compactRoot.primaryKind === "continuity_banner"
                    spacing: 6

                    Kirigami.Icon {
                        implicitWidth: 14
                        implicitHeight: 14
                        source: compactRoot.continuityCtrl ? compactRoot.continuityCtrl.bannerIcon : "smartphone-symbolic"
                        fallback: "phone-symbolic"
                        isMask: true
                        color: compactRoot.continuityCtrl ? compactRoot.continuityCtrl.bannerAccent : "#0A84FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.continuityCtrl ? compactRoot.continuityCtrl.bannerTitle : ""
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: compactRoot.fgPrimary
                        elide: Text.ElideRight
                        Layout.maximumWidth: (compactRoot.continuityCtrl && compactRoot.continuityCtrl.bannerOtp.length > 0) ? 116 : 156
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Rectangle {
                        visible: Boolean(compactRoot.continuityCtrl && compactRoot.continuityCtrl.bannerOtp.length > 0)
                        implicitWidth: otpPillLbl.implicitWidth + 8
                        implicitHeight: 16
                        radius: 8
                        color: Qt.rgba(0.19, 0.82, 0.35, 0.28)
                        border.width: 1
                        border.color: Qt.rgba(0.19, 0.82, 0.35, 0.65)
                        Layout.alignment: Qt.AlignVCenter

                        Label {
                            id: otpPillLbl
                            anchors.centerIn: parent
                            text: i18n("OTP")
                            font.pixelSize: 9
                            font.weight: Font.Bold
                            color: "#30D158"
                        }
                    }
                }

                // === Activity 1c: Transient Live Banner (Bluetooth / AC / Battery) ===
                RowLayout {
                    visible: compactRoot.primaryKind === "banner"
                    spacing: 6

                    Kirigami.Icon {
                        implicitWidth: 14
                        implicitHeight: 14
                        source: compactRoot.liveCtrl ? compactRoot.liveCtrl.bannerIcon : "bluetooth-active-symbolic"
                        isMask: true
                        color: compactRoot.liveCtrl ? compactRoot.liveCtrl.bannerAccent : "#0A84FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.liveCtrl ? compactRoot.liveCtrl.bannerTitle : ""
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: compactRoot.fgPrimary
                        elide: Text.ElideRight
                        Layout.maximumWidth: 132
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        visible: Boolean(compactRoot.liveCtrl && compactRoot.liveCtrl.bannerPercent >= 0)
                        text: compactRoot.liveCtrl ? (compactRoot.liveCtrl.bannerPercent + "%") : ""
                        font.pixelSize: 11
                        font.weight: Font.Bold
                        color: "#30D158"
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 2: Privacy Live Badge ===
                RowLayout {
                    visible: compactRoot.primaryKind === "privacy"
                    spacing: 5

                    Rectangle {
                        id: privDot
                        implicitWidth: 8
                        implicitHeight: 8
                        radius: 4
                        color: compactRoot.privacyCtrl ? compactRoot.privacyCtrl.primaryColor : "#FF9F0A"
                        Layout.alignment: Qt.AlignVCenter

                        SequentialAnimation on opacity {
                            running: compactRoot.visible && !compactRoot.morphedAway && compactRoot.primaryKind === "privacy"
                            loops: Animation.Infinite
                            NumberAnimation { from: 1.0; to: 0.42; duration: 750; easing.type: Easing.InOutSine }
                            NumberAnimation { from: 0.42; to: 1.0; duration: 750; easing.type: Easing.InOutSine }
                        }
                    }

                    Kirigami.Icon {
                        implicitWidth: 13
                        implicitHeight: 13
                        source: {
                            const cat = compactRoot.privacyCtrl ? compactRoot.privacyCtrl.primaryCategory : "";
                            if (cat === "camera") return "camera-web-symbolic";
                            if (cat === "screen") return "video-display-symbolic";
                            return "audio-input-microphone-symbolic";
                        }
                        isMask: true
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: {
                            if (!compactRoot.privacyCtrl) return i18n("Privacy");
                            const svcs = compactRoot.privacyCtrl.activeServices || [];
                            if (svcs.length === 1) {
                                return String(svcs[0].appName || svcs[0].categoryLabel);
                            }
                            return i18n("%1 active", compactRoot.privacyCtrl.activeCount);
                        }
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: compactRoot.fgPrimary
                        elide: Text.ElideRight
                        Layout.maximumWidth: 112
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 2b: Active Transfer / Background Jobs ===
                RowLayout {
                    visible: compactRoot.primaryKind === "jobs"
                    spacing: 6

                    Kirigami.Icon {
                        implicitWidth: 13
                        implicitHeight: 13
                        source: "folder-sync-symbolic"
                        isMask: true
                        color: "#64D2FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.liveCtrl
                            ? (compactRoot.liveCtrl.activeJobsCount > 1
                                ? i18n("%1 jobs · %2%", compactRoot.liveCtrl.activeJobsCount, compactRoot.liveCtrl.jobsPercentage)
                                : i18n("Transfer · %1%", compactRoot.liveCtrl.jobsPercentage))
                            : ""
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 3: Quick Timer / Pomodoro ===
                RowLayout {
                    visible: compactRoot.primaryKind === "timer"
                    spacing: 5

                    Kirigami.Icon {
                        implicitWidth: 13
                        implicitHeight: 13
                        source: (compactRoot.timerCtrl && compactRoot.timerCtrl.completed)
                            ? "notifications-symbolic"
                            : "chronometer-symbolic"
                        isMask: true
                        color: (compactRoot.timerCtrl && compactRoot.timerCtrl.completed)
                            ? "#FF9F0A"
                            : (compactRoot.timerCtrl && compactRoot.timerCtrl.isBreakMode ? "#30D158" : "#64D2FF")
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: {
                            if (!compactRoot.timerCtrl) return "25:00";
                            if (compactRoot.timerCtrl.completed) return i18n("Done!");
                            return compactRoot.timerCtrl.formattedRemaining;
                        }
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: (compactRoot.timerCtrl && compactRoot.timerCtrl.completed)
                            ? "#FFD60A"
                            : compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 4: Now Playing ===
                RowLayout {
                    visible: compactRoot.primaryKind === "media"
                    spacing: 6

                    Rectangle {
                        implicitWidth: 16
                        implicitHeight: 16
                        radius: 4
                        clip: true
                        color: Qt.rgba(1.0, 1.0, 1.0, 0.14)
                        Layout.alignment: Qt.AlignVCenter

                        Image {
                            id: miniArt
                            anchors.fill: parent
                            source: compactRoot.mediaCtrl ? compactRoot.mediaCtrl.artSource : ""
                            fillMode: Image.PreserveAspectCrop
                            visible: source.length > 0 && status === Image.Ready
                            asynchronous: true
                        }

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 12
                            height: 12
                            visible: !miniArt.visible
                            source: compactRoot.mediaCtrl ? compactRoot.mediaCtrl.playerIcon : "multimedia-player-symbolic"
                            isMask: String(source).endsWith("-symbolic")
                            color: compactRoot.fgPrimary
                        }
                    }

                    Label {
                        text: compactRoot.mediaCtrl ? compactRoot.mediaCtrl.trackTitle : ""
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: compactRoot.fgPrimary
                        elide: Text.ElideRight
                        Layout.maximumWidth: 128
                        Layout.alignment: Qt.AlignVCenter
                    }

                    // 3-bar mini equalizer visualizer
                    Row {
                        id: eqRow
                        visible: Boolean(compactRoot.mediaCtrl && compactRoot.mediaCtrl.isPlaying)
                        spacing: 2
                        Layout.alignment: Qt.AlignVCenter

                        Repeater {
                            model: [
                                { lo: 4, hi: 11, ms: 380 },
                                { lo: 6, hi: 13, ms: 290 },
                                { lo: 3, hi: 10, ms: 440 }
                            ]

                            Rectangle {
                                required property var modelData
                                width: 2
                                height: compactRoot.animateVisualizer ? modelData.hi : 7
                                radius: 1
                                color: "#30D158"
                                anchors.verticalCenter: eqRow.verticalCenter

                                SequentialAnimation on height {
                                    running: compactRoot.visible
                                        && !compactRoot.morphedAway
                                        && compactRoot.animateVisualizer
                                        && compactRoot.primaryKind === "media"
                                        && Boolean(compactRoot.mediaCtrl && compactRoot.mediaCtrl.isPlaying)
                                    loops: Animation.Infinite
                                    NumberAnimation { from: modelData.lo; to: modelData.hi; duration: modelData.ms; easing.type: Easing.InOutQuad }
                                    NumberAnimation { from: modelData.hi; to: modelData.lo; duration: modelData.ms; easing.type: Easing.InOutQuad }
                                }
                            }
                        }
                    }
                }

                // === Activity 5: Shelf Staged Files ===
                RowLayout {
                    visible: compactRoot.primaryKind === "shelf"
                    spacing: 5

                    Kirigami.Icon {
                        implicitWidth: 13
                        implicitHeight: 13
                        source: "folder-download-symbolic"
                        isMask: true
                        color: "#64D2FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.shelfCtrl
                            ? i18np("1 file", "%1 files", compactRoot.shelfCtrl.count)
                            : ""
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Activity 6: AI Processing ===
                RowLayout {
                    visible: compactRoot.primaryKind === "ai"
                    spacing: 5

                    AiSparkle {
                        color: (compactRoot.isObsidian || Glass.GlassTokens.isDark) ? "#64D2FF" : "#0A84FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: i18n("AI đang xử lý")
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // === Idle Minimal Capsule / Compact Status ===
                RowLayout {
                    visible: compactRoot.primaryKind === "idle" && compactRoot.idleMode !== 0
                    spacing: 5

                    Rectangle {
                        implicitWidth: 6
                        implicitHeight: 6
                        radius: 3
                        color: compactRoot.expanded ? "#0A84FF" : Qt.rgba(0.65, 0.72, 0.85, 0.65)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Rectangle {
                        visible: compactRoot.idleMode === 1
                        implicitWidth: 14
                        implicitHeight: 4
                        radius: 2
                        color: Qt.rgba(1.0, 1.0, 1.0, compactRoot.isObsidian ? 0.28 : 0.36)
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        visible: compactRoot.idleMode === 2
                        text: i18n("Island")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: compactRoot.fgSecondary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }
            }

            HoverHandler {
                id: mainHover
                onHoveredChanged: {
                    if (hovered && compactRoot.hoverToExpand && !compactRoot.expanded) {
                        hoverIntentTimer.restart();
                    } else if (!hovered) {
                        hoverIntentTimer.stop();
                    }
                }
            }

            MouseArea {
                id: mainMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                Accessible.role: compactRoot.primaryKind === "ai" ? Accessible.Button : Accessible.NoRole
                Accessible.name: compactRoot.primaryKind === "ai" ? i18n("AI đang xử lý") : ""
                onClicked: function(mouse) {
                    hoverIntentTimer.stop();
                    if (mouse.button === Qt.MiddleButton
                            && compactRoot.primaryKind === "media"
                            && compactRoot.mediaCtrl) {
                        compactRoot.mediaCtrl.playPause();
                        return;
                    }
                    if (compactRoot.primaryKind === "continuity_banner") {
                        const ctrl = compactRoot.continuityCtrl;
                        if ((ctrl.bannerKind === "notification" || ctrl.bannerKind === "otp")
                                && ctrl.notifications.some(n => n.source === "ancs" && n.uid === ctrl.bannerUid)) {
                            ctrl.expandedAncsUid = ctrl.bannerUid;
                        }
                    }
                    compactRoot.pillClicked(compactRoot.primaryTargetTab);
                }
                onWheel: function(wheel) {
                    if (compactRoot.primaryKind === "media" && compactRoot.mediaCtrl) {
                        compactRoot.mediaCtrl.adjustVolume(wheel.angleDelta.y > 0 ? 5 : -5);
                        wheel.accepted = true;
                    }
                }
            }
        }

        // Secondary Split Pill (appears when >= 2 Live Activities run simultaneously)
        Rectangle {
            id: secondaryPill
            visible: compactRoot.hasSplitPill
            implicitWidth: compactRoot.desiredSecondaryWidth
            implicitHeight: 24
            Layout.preferredWidth: implicitWidth
            Layout.preferredHeight: implicitHeight
            Layout.alignment: Qt.AlignVCenter
            radius: height / 2
            clip: true
            scale: secMouse.pressed ? 0.94 : (secHover.hovered ? 1.06 : 1.0)

            Behavior on implicitWidth {
                SpringAnimation {
                    spring: 4.5
                    damping: 0.45
                    mass: 0.55
                }
            }
            Behavior on scale {
                NumberAnimation {
                    duration: Glass.GlassTokens.animFast
                    easing.type: Easing.OutCubic
                }
            }

            color: compactRoot.pillStyle === 0
                ? (secHover.hovered ? Qt.rgba(0.09, 0.11, 0.16, 0.92) : Qt.rgba(0.04, 0.05, 0.08, 0.84))
                : Glass.GlassTokens.tahoeTileFill(compactRoot.glassIntensity, 0.30, compactRoot.tintMode)
            border.width: 1
            border.color: compactRoot.pillStyle === 0
                ? Qt.rgba(1.0, 1.0, 1.0, Glass.GlassTokens.isDark ? 0.18 : 0.26)
                : Glass.GlassTokens.outerBorderColor(compactRoot.glassIntensity)

            RowLayout {
                id: secondaryContentRow
                anchors.centerIn: parent
                spacing: 3

                // Privacy badge in secondary pill
                Rectangle {
                    visible: compactRoot.secondaryKind === "privacy"
                    implicitWidth: 8
                    implicitHeight: 8
                    radius: 4
                    color: compactRoot.privacyCtrl ? compactRoot.privacyCtrl.primaryColor : "#FF9F0A"
                    Layout.alignment: Qt.AlignVCenter
                }

                // Timer badge in secondary pill
                Kirigami.Icon {
                    visible: compactRoot.secondaryKind === "timer"
                    implicitWidth: 13
                    implicitHeight: 13
                    source: "chronometer-symbolic"
                    isMask: true
                    color: "#64D2FF"
                    Layout.alignment: Qt.AlignVCenter
                }

                // Jobs badge in secondary pill
                RowLayout {
                    visible: compactRoot.secondaryKind === "jobs"
                    spacing: 2

                    Kirigami.Icon {
                        implicitWidth: 11
                        implicitHeight: 11
                        source: "folder-sync-symbolic"
                        isMask: true
                        color: "#64D2FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.liveCtrl ? (compactRoot.liveCtrl.jobsPercentage + "%") : "0%"
                        font.pixelSize: 10
                        font.weight: Font.Bold
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // Media badge in secondary pill
                Rectangle {
                    visible: compactRoot.secondaryKind === "media"
                    implicitWidth: 14
                    implicitHeight: 14
                    radius: 4
                    clip: true
                    color: Qt.rgba(1.0, 1.0, 1.0, 0.14)
                    Layout.alignment: Qt.AlignVCenter

                    Image {
                        anchors.fill: parent
                        source: compactRoot.mediaCtrl ? compactRoot.mediaCtrl.artSource : ""
                        fillMode: Image.PreserveAspectCrop
                        visible: source.length > 0 && status === Image.Ready
                        asynchronous: true
                    }

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 10
                        height: 10
                        visible: !(compactRoot.mediaCtrl && compactRoot.mediaCtrl.artSource.length > 0)
                        source: "multimedia-player-symbolic"
                        isMask: true
                        color: compactRoot.fgPrimary
                    }
                }

                // Shelf count badge in secondary pill
                RowLayout {
                    visible: compactRoot.secondaryKind === "shelf"
                    spacing: 3

                    Kirigami.Icon {
                        implicitWidth: 11
                        implicitHeight: 11
                        source: "folder-download-symbolic"
                        isMask: true
                        color: "#64D2FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: compactRoot.shelfCtrl ? String(compactRoot.shelfCtrl.count) : "0"
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: compactRoot.fgPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                // AI processing badge in secondary pill
                AiSparkle {
                    visible: compactRoot.secondaryKind === "ai"
                    color: (compactRoot.isObsidian || Glass.GlassTokens.isDark) ? "#64D2FF" : "#0A84FF"
                    Layout.alignment: Qt.AlignVCenter
                }
            }

            HoverHandler { id: secHover }
            MouseArea {
                id: secMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                Accessible.role: compactRoot.secondaryKind === "ai" ? Accessible.Button : Accessible.NoRole
                Accessible.name: compactRoot.secondaryKind === "ai" ? i18n("AI đang xử lý") : ""
                onClicked: compactRoot.pillClicked(compactRoot.secondaryTargetTab)
            }
        }
    }

    // Direct Drop-to-Shelf target spanning the Dynamic Island capsule
    DragAndDrop.DropArea {
        id: dropTarget
        anchors.fill: parent
        z: 20
        enabled: compactRoot.enableShelf

        onDragEnter: function(event) {
            if (event && typeof event.accept === "function") {
                event.accept(Qt.CopyAction);
            }
        }

        onDrop: function(event) {
            if (!event || !event.mimeData || !compactRoot.shelfCtrl) {
                return;
            }
            let payload = null;
            if (event.mimeData.urls && event.mimeData.urls.length > 0) {
                payload = event.mimeData.urls;
            } else if (event.mimeData.url && String(event.mimeData.url).length > 0) {
                payload = [String(event.mimeData.url)];
            } else if (event.mimeData.text && String(event.mimeData.text).length > 0) {
                payload = String(event.mimeData.text);
            }
            const added = payload ? compactRoot.shelfCtrl.addUrls(payload) : 0;
            if (typeof event.accept === "function") {
                event.accept(Qt.CopyAction);
            }
            if (added > 0) {
                compactRoot.filesDroppedOnPill();
            }
        }
    }
}

