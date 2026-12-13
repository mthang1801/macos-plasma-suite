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

    property string menuMode: "system"
    property bool sandboxMode: false
    property bool previewPopupOpen: true
    property bool compactHovered: false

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

    function openOrToggleMode(targetMode) {
        if (root.inPanel) {
            if (root.expanded && root.menuMode === targetMode) {
                root.expanded = false;
            } else {
                root.menuMode = targetMode;
                root.expanded = true;
            }
            return;
        }

        if (root.previewPopupOpen && root.menuMode === targetMode) {
            root.previewPopupOpen = false;
        } else {
            root.menuMode = targetMode;
            root.previewPopupOpen = true;
        }
    }

    function hoverSwitchMode(targetMode) {
        if (root.inPanel) {
            if (root.expanded && root.menuMode !== targetMode) {
                root.menuMode = targetMode;
            }
            return;
        }
        if (root.previewPopupOpen && root.menuMode !== targetMode) {
            root.menuMode = targetMode;
        }
    }

    ActiveWindowTracker {
        id: windowTracker
        freezeUpdates: root.inPanel ? (root.expanded || root.compactHovered) : false
        fallbackLabel: String(Plasmoid.configuration.desktopFallbackLabel || "Desktop")
    }

    compactRepresentation: TopBarCompact {
        id: compactBar
        logoIcon: root.resolvedLogoIcon
        appName: windowTracker.appName
        hasActiveWindow: windowTracker.hasActiveWindow
        maxAppNameWidth: Plasmoid.configuration.maxAppNameWidth
        expanded: root.expanded
        menuMode: root.menuMode
        hoverSwitchMenus: Plasmoid.configuration.hoverSwitchMenus
        glassIntensity: Plasmoid.configuration.glassIntensity

        onAnyHoveredChanged: root.compactHovered = anyHovered
        onLogoClicked: root.openOrToggleMode("system")
        onAppClicked: root.openOrToggleMode("app")
        onLogoHovered: root.hoverSwitchMode("system")
        onAppHovered: root.hoverSwitchMode("app")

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
            : (Math.max(300, popupCard.implicitWidth) + previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? popupCard.implicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? popupCard.implicitHeight + 8 : 0) + previewMargin * 2)

        implicitWidth: bodyWidth
        implicitHeight: bodyHeight
        Layout.preferredWidth: bodyWidth
        Layout.preferredHeight: bodyHeight
        Layout.minimumWidth: bodyWidth
        Layout.minimumHeight: bodyHeight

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
                implicitWidth: Math.max(300, (previewBarLoader.item ? previewBarLoader.item.implicitWidth : 180) + 16)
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
                            hasActiveWindow: windowTracker.hasActiveWindow
                            maxAppNameWidth: Plasmoid.configuration.maxAppNameWidth
                            expanded: root.previewPopupOpen
                            menuMode: root.menuMode
                            hoverSwitchMenus: Plasmoid.configuration.hoverSwitchMenus
                            glassIntensity: Plasmoid.configuration.glassIntensity

                            onLogoClicked: root.openOrToggleMode("system")
                            onAppClicked: root.openOrToggleMode("app")
                            onLogoHovered: root.hoverSwitchMode("system")
                            onAppHovered: root.hoverSwitchMode("app")
                        }
                    }
                }
            }

            TopBarPopup {
                id: popupCard
                visible: root.inPanel || root.previewPopupOpen
                Layout.alignment: Qt.AlignLeft | Qt.AlignTop
                menuMode: root.menuMode
                tracker: windowTracker
                sandboxMode: root.sandboxMode
                glassIntensity: Plasmoid.configuration.glassIntensity
                menuOpacity: Plasmoid.configuration.menuOpacity / 100.0
                tintMode: Plasmoid.configuration.glassTintMode
                attachWindowGlass: root.inPanel
                showMenuIcons: Plasmoid.configuration.showMenuIcons

                onCloseRequested: {
                    if (root.inPanel) {
                        root.expanded = false;
                    } else {
                        root.previewPopupOpen = false;
                    }
                }
                onRunCommandRequested: function(cmd) {
                    root.runCommand(cmd);
                }
            }
        }
    }
}

