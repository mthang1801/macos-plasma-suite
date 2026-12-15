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

    property bool sandboxMode: false
    property bool previewPopupOpen: true
    property Item compactInstance: null
    property bool dialogOpen: false
    property double lastDialogHideTime: 0

    switchWidth: Kirigami.Units.gridUnit * 10
    switchHeight: Kirigami.Units.gridUnit * 10

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "preferences-system-symbolic"
    toolTipMainText: i18n("Control Center")
    toolTipSubText: servicesController.activeCount > 0
        ? servicesController.pillLabel
        : i18n("Quick settings & System Services")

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

    readonly property string suiteSyncPath: decodeURIComponent(
        Qt.resolvedUrl("../code/suite_glass_sync.py").toString().replace(/^file:\/\//, "")
    )
    readonly property string themeSwitcherPath: decodeURIComponent(
        Qt.resolvedUrl("../code/theme_switcher.py").toString().replace(/^file:\/\//, "")
    )

    function toggleAppearanceMode() {
        if (themeSwitcherPath.length === 0) {
            return;
        }
        const safePath = "'" + themeSwitcherPath.replace(/'/g, "'\\''") + "'";
        execEngine.connectSource("python3 -B " + safePath + " toggle");
    }

    function syncSuiteGlass(level, tintMode) {
        if (suiteSyncPath.length === 0) {
            return;
        }
        const safePath = "'" + suiteSyncPath.replace(/'/g, "'\\''") + "'";
        const lvl = Math.max(0, Math.min(100, Math.round(Number(level || 0))));
        const t = (tintMode !== undefined && tintMode !== null) ? Math.round(Number(tintMode)) : -1;
        execEngine.connectSource("python3 -B " + safePath + " apply " + lvl + " " + t);
    }

    function handleSuiteGlassUpdate(level, tintMode, commitToSuite) {
        const lvl = Math.max(0, Math.min(100, Math.round(Number(level || 0))));
        const intensity = lvl < 35 ? 2 : (lvl < 75 ? 1 : 0);
        Plasmoid.configuration.suiteGlassLevel = lvl;
        Plasmoid.configuration.tileOpacity = Math.round(18 + lvl * 0.50);
        Plasmoid.configuration.sheetOpacity = Math.round(6 + lvl * 0.36);
        Plasmoid.configuration.glassIntensity = intensity;
        if (tintMode >= 0 && tintMode <= 3) {
            Plasmoid.configuration.glassTintMode = tintMode;
        }
        if (commitToSuite === true) {
            syncSuiteGlass(lvl, tintMode);
        }
    }

    function togglePopup() {
        if (root.inPanel) {
            if (!root.dialogOpen && (Date.now() - root.lastDialogHideTime) < 220) {
                return;
            }
            root.dialogOpen = !root.dialogOpen;
        } else {
            root.previewPopupOpen = !root.previewPopupOpen;
        }
    }

    function closePopup() {
        if (root.inPanel) {
            root.dialogOpen = false;
        } else {
            root.previewPopupOpen = false;
        }
    }

    SystemServicesController {
        id: servicesController
        pollEnabled: Plasmoid.configuration.showPrivacyDot
        pollSeconds: Plasmoid.configuration.backgroundPollSeconds
        popupOpen: root.inPanel ? root.dialogOpen : root.previewPopupOpen
    }

    AudioController {
        id: audioController
    }

    onDialogOpenChanged: function() {
        if (root.dialogOpen) {
            audioController.refresh();
            servicesController.refreshNow();
        }
    }

    onExpandedChanged: function() {
        if (root.inPanel && root.expanded) {
            root.expanded = false;
            root.togglePopup();
        } else if (!root.inPanel && root.expanded) {
            audioController.refresh();
            servicesController.refreshNow();
        }
    }

    compactRepresentation: ControlCenterCompact {
        expanded: root.inPanel ? root.dialogOpen : root.previewPopupOpen
        glassIntensity: Plasmoid.configuration.glassIntensity
        showPrivacyDot: Plasmoid.configuration.showPrivacyDot
        dotCategory: servicesController.dotCategory
        dotColor: servicesController.dotColor
        onClicked: root.togglePopup()
        Component.onCompleted: root.compactInstance = this
        Component.onDestruction: {
            if (root.compactInstance === this) {
                root.compactInstance = null;
            }
        }
    }

    PlasmaCore.Dialog {
        id: tahoeDialog
        visible: root.inPanel && root.dialogOpen
        visualParent: root.compactInstance
        location: Plasmoid.location
        type: PlasmaCore.Dialog.AppletPopup
        hideOnWindowDeactivate: true
        backgroundHints: Plasmoid.configuration.backdropMode === 0
            ? PlasmaCore.Dialog.NoBackground
            : PlasmaCore.Dialog.StandardBackground

        onVisibleChanged: function() {
            if (!tahoeDialog.visible && root.dialogOpen) {
                root.lastDialogHideTime = Date.now();
                root.dialogOpen = false;
            }
        }

        mainItem: ControlCenterPopup {
            id: dialogPopupCard
            width: implicitWidth
            height: implicitHeight
            Layout.preferredWidth: implicitWidth
            Layout.preferredHeight: implicitHeight

            servicesCtrl: servicesController
            audioCtrl: audioController
            sandboxMode: root.sandboxMode
            attachWindowGlass: true
            backdropMode: Plasmoid.configuration.backdropMode
            glassTintMode: Plasmoid.configuration.glassTintMode
            tileOpacity: Plasmoid.configuration.tileOpacity / 100.0
            sheetOpacity: Plasmoid.configuration.sheetOpacity / 100.0
            glassIntensity: Plasmoid.configuration.glassIntensity
            popupWidth: Plasmoid.configuration.popupWidth
            alwaysShowServicesPill: Plasmoid.configuration.alwaysShowServicesPill
            showNowPlaying: Plasmoid.configuration.showNowPlaying
            showDisplaySlider: Plasmoid.configuration.showDisplaySlider
            showSoundSlider: Plasmoid.configuration.showSoundSlider
            showGlassSlider: Plasmoid.configuration.showGlassSlider
            suiteGlassLevel: Plasmoid.configuration.suiteGlassLevel
            controlsJson: Plasmoid.configuration.controlsJson

            onCloseRequested: root.closePopup()
            onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
            onAppearanceToggleRequested: root.toggleAppearanceMode()
            onSuiteGlassUpdated: function(level, tintMode, commitToSuite) {
                root.handleSuiteGlassUpdate(level, tintMode, commitToSuite);
            }
            onControlsJsonUpdated: function(nextJson) {
                Plasmoid.configuration.controlsJson = nextJson;
            }
        }
    }

    fullRepresentation: Item {
        id: fullRoot

        readonly property int previewMargin: root.inPanel ? 0 : 14
        readonly property int bodyWidth: Math.max(316, popupCard.implicitWidth) + (previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? popupCard.implicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? popupCard.implicitHeight + 10 : 0) + previewMargin * 2)

        implicitWidth: bodyWidth
        implicitHeight: bodyHeight
        Layout.preferredWidth: bodyWidth
        Layout.preferredHeight: bodyHeight
        Layout.minimumWidth: bodyWidth
        Layout.minimumHeight: bodyHeight
        Layout.maximumWidth: bodyWidth
        Layout.maximumHeight: bodyHeight

        // Tier 1 plasmawindowed gradient wallpaper preview backdrop
        Rectangle {
            visible: !root.inPanel
            anchors.fill: parent
            radius: 16
            clip: true

            gradient: Gradient {
                GradientStop { position: 0.0; color: "#0b4f8c" }
                GradientStop { position: 0.55; color: "#1976d2" }
                GradientStop { position: 1.0; color: "#4da3ff" }
            }

            Rectangle {
                width: 240
                height: 240
                radius: 120
                x: -40
                y: -30
                color: "#7ad7ff"
                opacity: 0.28
            }

            Rectangle {
                width: 260
                height: 260
                radius: 130
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: -60
                anchors.bottomMargin: -50
                color: "#092542"
                opacity: 0.45
            }
        }

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: fullRoot.previewMargin
            spacing: 10

            // Top bar preview strip in Tier 1 preview mode
            Glass.GlassSurface {
                id: previewStrip
                visible: !root.inPanel
                isPanelBar: true
                intensity: Plasmoid.configuration.glassIntensity
                fillOpacity: 0.16
                tintMode: Plasmoid.configuration.glassTintMode
                radius: 10
                Layout.fillWidth: true
                implicitWidth: Math.max(316, popupCard.implicitWidth)
                implicitHeight: 34

                Loader {
                    active: !root.inPanel
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.rightMargin: 8
                    sourceComponent: Component {
                        ControlCenterCompact {
                            expanded: root.previewPopupOpen
                            glassIntensity: Plasmoid.configuration.glassIntensity
                            showPrivacyDot: Plasmoid.configuration.showPrivacyDot
                            dotCategory: servicesController.dotCategory
                            dotColor: servicesController.dotColor
                            onClicked: root.togglePopup()
                        }
                    }
                }
            }

            ControlCenterPopup {
                id: popupCard
                visible: root.inPanel || root.previewPopupOpen
                Layout.alignment: Qt.AlignRight | Qt.AlignTop
                Layout.preferredWidth: popupCard.implicitWidth
                Layout.preferredHeight: popupCard.implicitHeight

                servicesCtrl: servicesController
                audioCtrl: audioController
                sandboxMode: root.sandboxMode
                attachWindowGlass: false
                backdropMode: Plasmoid.configuration.backdropMode
                glassTintMode: Plasmoid.configuration.glassTintMode
                tileOpacity: Plasmoid.configuration.tileOpacity / 100.0
                sheetOpacity: Plasmoid.configuration.sheetOpacity / 100.0
                glassIntensity: Plasmoid.configuration.glassIntensity
                popupWidth: Plasmoid.configuration.popupWidth
                alwaysShowServicesPill: Plasmoid.configuration.alwaysShowServicesPill
                showNowPlaying: Plasmoid.configuration.showNowPlaying
                showDisplaySlider: Plasmoid.configuration.showDisplaySlider
                showSoundSlider: Plasmoid.configuration.showSoundSlider
                showGlassSlider: Plasmoid.configuration.showGlassSlider
                suiteGlassLevel: Plasmoid.configuration.suiteGlassLevel
                controlsJson: Plasmoid.configuration.controlsJson

                onCloseRequested: root.closePopup()
                onRunCommandRequested: function(cmd) { root.runCommand(cmd); }
                onAppearanceToggleRequested: root.toggleAppearanceMode()
                onSuiteGlassUpdated: function(level, tintMode, commitToSuite) {
                    root.handleSuiteGlassUpdate(level, tintMode, commitToSuite);
                }
                onControlsJsonUpdated: function(nextJson) {
                    Plasmoid.configuration.controlsJson = nextJson;
                }
            }
        }
    }
}

