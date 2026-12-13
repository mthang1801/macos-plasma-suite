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
    }

    fullRepresentation: Item {
        id: fullRoot

        readonly property int previewMargin: root.inPanel ? 0 : 12
        readonly property int bodyWidth: root.inPanel
            ? popupCard.implicitWidth
            : (Math.max(280, popupCard.implicitWidth) + previewMargin * 2)
        readonly property int bodyHeight: root.inPanel
            ? popupCard.implicitHeight
            : (previewStrip.implicitHeight + (root.previewPopupOpen ? popupCard.implicitHeight + 8 : 0) + previewMargin * 2)

        implicitWidth: bodyWidth
        implicitHeight: bodyHeight
        Layout.preferredWidth: bodyWidth
        Layout.preferredHeight: bodyHeight
        Layout.minimumWidth: bodyWidth
        Layout.minimumHeight: bodyHeight

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: fullRoot.previewMargin
            spacing: 8

            Glass.GlassSurface {
                id: previewStrip
                visible: !root.inPanel
                intensity: Plasmoid.configuration.glassIntensity
                radius: 12
                Layout.fillWidth: true
                implicitWidth: Math.max(280, (previewBarLoader.item ? previewBarLoader.item.implicitWidth : 180) + 16)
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

