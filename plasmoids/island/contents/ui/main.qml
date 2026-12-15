import QtQuick
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import "shared" as Glass

PlasmoidItem {
    id: root

    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
        || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property string activeTab: "media"
    property bool sandboxMode: false
    property bool previewPopupOpen: true
    property Item compactInstance: null
    property Item fullRootRef: null
    property Item popupCardRef: null

    readonly property bool keepPopupOpen: shelfController.draggingOut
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
        if (privacyController.activeCount > 0) return privacyController.summary;
        if (timerController.hasActiveTimer) return timerController.sessionLabel + " · " + timerController.formattedRemaining;
        if (mediaController.showInIsland) return mediaController.trackTitle;
        if (shelfController.count > 0) return i18np("1 staged file", "%1 staged files", shelfController.count);
        return i18n("Now Playing · Privacy · Timer · Drop Shelf");
    }

    onExpandedChanged: {
        if (root.expanded && compactInstance) {
            // If opened via global activation rather than pillClicked, snap to current top live activity
            if (!isTabEnabled(root.activeTab)) {
                root.activeTab = compactInstance.defaultTargetTab;
            }
        }
    }

    function isTabEnabled(tabId) {
        if (tabId === "media") return Plasmoid.configuration.enableMediaModule;
        if (tabId === "privacy") return Plasmoid.configuration.enablePrivacyModule;
        if (tabId === "timer") return Plasmoid.configuration.enableTimerModule;
        if (tabId === "shelf") return Plasmoid.configuration.enableShelfModule;
        return false;
    }

    function openTab(tabId) {
        if (tabId && isTabEnabled(tabId)) {
            root.activeTab = tabId;
        }
        if (root.inPanel) {
            if (!root.expanded) {
                root.expanded = true;
            }
        } else {
            root.previewPopupOpen = true;
        }
    }

    function toggleOrOpenTab(tabId) {
        if (root.inPanel) {
            if (root.expanded && (!tabId || root.activeTab === tabId)) {
                root.expanded = false;
            } else {
                if (tabId && isTabEnabled(tabId)) {
                    root.activeTab = tabId;
                }
                root.expanded = true;
            }
            return;
        }

        if (root.previewPopupOpen && (!tabId || root.activeTab === tabId)) {
            root.previewPopupOpen = false;
        } else {
            if (tabId && isTabEnabled(tabId)) {
                root.activeTab = tabId;
            }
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
        popupOpen: root.inPanel ? root.expanded : root.previewPopupOpen
    }

    PrivacyController {
        id: privacyController
        pollEnabled: Plasmoid.configuration.enablePrivacyModule
        pollSeconds: Plasmoid.configuration.privacyPollSeconds
        popupOpen: root.inPanel ? root.expanded : root.previewPopupOpen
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

    compactRepresentation: IslandCompact {
        id: compactPill

        mediaCtrl: mediaController
        privacyCtrl: privacyController
        timerCtrl: timerController
        shelfCtrl: shelfController
        idleMode: Plasmoid.configuration.idleMode
        hoverToExpand: Plasmoid.configuration.hoverToExpand
        hoverIntentMs: Plasmoid.configuration.hoverIntentMs
        pillStyle: Plasmoid.configuration.pillStyle
        animateVisualizer: Plasmoid.configuration.animateVisualizer
        enableMedia: Plasmoid.configuration.enableMediaModule
        enablePrivacy: Plasmoid.configuration.enablePrivacyModule
        enableTimer: Plasmoid.configuration.enableTimerModule
        enableShelf: Plasmoid.configuration.enableShelfModule
        expanded: root.expanded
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
        readonly property int bodyWidth: root.inPanel
            ? popupCard.implicitWidth
            : (Math.max(340, previewStrip.implicitWidth, popupCard.implicitWidth) + previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? popupCard.implicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? popupCard.implicitHeight + 10 : 0) + previewMargin * 2)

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
        Component.onCompleted: {
            root.fullRootRef = fullRoot;
            root.popupCardRef = popupCard;
            syncLayoutBounds();
        }
        Component.onDestruction: {
            if (root.fullRootRef === fullRoot) root.fullRootRef = null;
            if (root.popupCardRef === popupCard) root.popupCardRef = null;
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
                            privacyCtrl: privacyController
                            timerCtrl: timerController
                            shelfCtrl: shelfController
                            idleMode: Plasmoid.configuration.idleMode
                            hoverToExpand: false
                            pillStyle: Plasmoid.configuration.pillStyle
                            animateVisualizer: Plasmoid.configuration.animateVisualizer
                            enableMedia: Plasmoid.configuration.enableMediaModule
                            enablePrivacy: Plasmoid.configuration.enablePrivacyModule
                            enableTimer: Plasmoid.configuration.enableTimerModule
                            enableShelf: Plasmoid.configuration.enableShelfModule
                            expanded: root.previewPopupOpen
                            glassIntensity: Plasmoid.configuration.glassIntensity
                            tintMode: Plasmoid.configuration.glassTintMode

                            onPillClicked: function(tabId) { root.toggleOrOpenTab(tabId); }
                            onFilesDroppedOnPill: root.openTab("shelf")
                        }
                    }
                }
            }

            IslandPopup {
                id: popupCard
                visible: root.inPanel || root.previewPopupOpen
                Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                Layout.preferredWidth: popupCard.implicitWidth
                Layout.preferredHeight: popupCard.implicitHeight

                mediaCtrl: mediaController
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
                enablePrivacy: Plasmoid.configuration.enablePrivacyModule
                enableTimer: Plasmoid.configuration.enableTimerModule
                enableShelf: Plasmoid.configuration.enableShelfModule

                onTabSelected: function(tabId) { root.activeTab = tabId; }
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

