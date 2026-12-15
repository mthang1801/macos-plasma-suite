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
    property bool pendingPreferActiveScreen: true

    switchWidth: Kirigami.Units.gridUnit * 14
    switchHeight: Kirigami.Units.gridUnit * 10

    activationTogglesExpanded: false
    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "view-barcode-qr"

    toolTipMainText: i18n("macOS 27 Visual Intelligence")
    toolTipSubText: i18n("Shift+Meta+Space · Screen OCR, QR scanner, smart entities & Ask AI")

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

    function launchCapture(fromGlobalShortcut) {
        if (captureOverlay.visible) {
            captureOverlay.closeOverlay();
            return;
        }
        if (!KWindowSystem.isPlatformWayland || !root.inPanel) {
            if (root.inPanel) {
                root.expanded = !root.expanded;
            }
            viController.startCapture("monitor");
            return;
        }
        pendingPreferActiveScreen = (fromGlobalShortcut === true);
        const mode = Plasmoid.configuration.captureMethod === 1 ? "region" : "monitor";
        viController.startCapture(mode);
    }

    onExpandedChanged: function() {
        if (KWindowSystem.isPlatformWayland && root.inPanel && root.expanded) {
            root.expanded = false;
        }
    }

    Connections {
        target: Plasmoid
        function onActivated() {
            root.launchCapture(true);
        }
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

    VisualIntelligenceController {
        id: viController
        sandboxMode: root.sandboxMode
        ocrLanguage: Plasmoid.configuration.ocrLanguage
        autoCopyOcr: Plasmoid.configuration.autoCopyOcr
        autoOpenSingleQrUrl: Plasmoid.configuration.autoOpenSingleQrUrl
        aiProvider: Plasmoid.configuration.aiProvider
        aiApiKey: Plasmoid.configuration.aiApiKey
        aiBaseUrl: Plasmoid.configuration.aiBaseUrl
        aiModel: Plasmoid.configuration.aiModel

        onCaptureReady: {
            if (KWindowSystem.isPlatformWayland && root.inPanel) {
                captureOverlay.openOn(
                    root.pendingPreferActiveScreen ? null : root.resolvePanelScreen(),
                    root.pendingPreferActiveScreen
                );
            } else if (viController.phase === "selecting") {
                viController.analyzeFullFrame();
            }
        }
    }

    VisualCaptureOverlay {
        id: captureOverlay
        viCtrl: viController
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
        popupOpacity: Plasmoid.configuration.popupOpacity / 100.0
        showGlowBorder: Plasmoid.configuration.showGlowBorder

        function openOn(targetScreen, activeMode) {
            openOverlay(targetScreen, activeMode);
        }
    }

    compactRepresentation: VisualLensCompact {
        id: compactPill
        active: captureOverlay.visible || viController.phase !== "idle"
        showLabel: Plasmoid.configuration.showPanelLabel
        glassIntensity: Plasmoid.configuration.glassIntensity

        Component.onCompleted: root.compactInstance = compactPill
        Component.onDestruction: {
            if (root.compactInstance === compactPill) {
                root.compactInstance = null;
            }
        }

        onClicked: root.launchCapture(false)
    }

    // Tier 1 plasmawindowed preview or X11 fallback
    fullRepresentation: Item {
        id: previewRoot

        implicitWidth: 740
        implicitHeight: 540
        Layout.preferredWidth: 740
        Layout.preferredHeight: 540
        Layout.minimumWidth: 640
        Layout.minimumHeight: 440

        Component.onCompleted: {
            if (!root.inPanel && viController.phase === "idle") {
                viController.startCapture("clipboard", true);
            }
        }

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

        VisualResultSheet {
            anchors.fill: parent
            anchors.margins: root.inPanel ? 0 : 14
            viCtrl: viController
            showCloseButton: root.inPanel
            intensity: Plasmoid.configuration.glassIntensity
            tintMode: Plasmoid.configuration.glassTintMode
            fillOpacity: Plasmoid.configuration.popupOpacity / 100.0
            radius: 22

            onReselectRequested: viController.analyzeFullFrame()
            onNewCaptureRequested: viController.startCapture("monitor")
            onClipboardCaptureRequested: viController.startCapture("clipboard")
            onCloseRequested: {
                if (root.inPanel) {
                    root.expanded = false;
                }
            }
        }
    }
}
