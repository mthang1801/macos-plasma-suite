import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Item {
    id: compactRoot

    property string logoIcon: "start-here-kde-symbolic"
    property string appName: "Desktop"
    property bool hasActiveWindow: false
    property int maxAppNameWidth: 220
    property bool expanded: false
    property string menuMode: "system"
    property bool hoverSwitchMenus: true
    property int glassIntensity: 1
    property var topMenus: []
    property string activeMenuKey: ""
    property bool showAppMenuBar: true
    property int hoveredMenuCount: 0

    readonly property bool anyHovered: logoPill.hovered || appPill.hovered || hoveredMenuCount > 0

    signal logoClicked(var pill)
    signal appClicked(var pill)
    signal logoHovered(var pill)
    signal appHovered(var pill)
    signal menuClicked(var menuEntry, var pill)
    signal menuHovered(var menuEntry, var pill)
    signal anchorDestroyed(var pill)

    implicitWidth: pillRow.implicitWidth
    implicitHeight: Math.max(26, pillRow.implicitHeight)
    Layout.preferredWidth: pillRow.implicitWidth
    Layout.minimumWidth: pillRow.implicitWidth
    Layout.maximumWidth: pillRow.implicitWidth
    Layout.fillHeight: true

    RowLayout {
        id: pillRow
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        spacing: Glass.GlassTokens.spacingCompact

        Glass.GlassPill {
            id: logoPill
            intensity: compactRoot.glassIntensity
            active: compactRoot.expanded && compactRoot.menuMode === "system"
            horizontalPadding: 10
            verticalPadding: 3
            accessibleName: i18n("System menu")
            Layout.alignment: Qt.AlignVCenter

            onClicked: compactRoot.logoClicked(logoPill)
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.logoHovered(logoPill);
                }
            }

            Kirigami.Icon {
                source: compactRoot.logoIcon
                implicitWidth: 16
                implicitHeight: 16
                isMask: compactRoot.logoIcon.endsWith("-symbolic")
                color: Glass.GlassTokens.textPrimary
                Layout.alignment: Qt.AlignVCenter
            }
        }

        Glass.GlassPill {
            id: appPill
            intensity: compactRoot.glassIntensity
            active: compactRoot.expanded && compactRoot.menuMode === "app"
            horizontalPadding: 10
            verticalPadding: 3
            accessibleName: compactRoot.appName
            Layout.alignment: Qt.AlignVCenter

            onClicked: compactRoot.appClicked(appPill)
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.appHovered(appPill);
                }
            }

            Label {
                text: compactRoot.appName
                font.weight: Font.DemiBold
                font.pixelSize: 13
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
                Layout.maximumWidth: compactRoot.maxAppNameWidth
                Layout.alignment: Qt.AlignVCenter
            }
        }

        Repeater {
            model: (compactRoot.showAppMenuBar && compactRoot.topMenus) ? compactRoot.topMenus : []

            Glass.GlassPill {
                id: menuPill
                required property var modelData
                property bool trackedHover: false

                intensity: compactRoot.glassIntensity
                active: compactRoot.expanded
                    && compactRoot.menuMode === "appmenu"
                    && compactRoot.activeMenuKey === modelData.key
                horizontalPadding: 8
                verticalPadding: 3
                accessibleName: modelData.label
                opacity: modelData.enabled !== false ? 1.0 : 0.45
                Layout.alignment: Qt.AlignVCenter

                onHoveredChanged: {
                    if (hovered && !trackedHover) {
                        trackedHover = true;
                        compactRoot.hoveredMenuCount += 1;
                    } else if (!hovered && trackedHover) {
                        trackedHover = false;
                        compactRoot.hoveredMenuCount = Math.max(0, compactRoot.hoveredMenuCount - 1);
                    }
                }

                Component.onDestruction: {
                    if (trackedHover) {
                        trackedHover = false;
                        compactRoot.hoveredMenuCount = Math.max(0, compactRoot.hoveredMenuCount - 1);
                    }
                    compactRoot.anchorDestroyed(menuPill);
                }

                onClicked: {
                    if (modelData.enabled !== false) {
                        compactRoot.menuClicked(modelData, menuPill);
                    }
                }

                onEntered: {
                    if (compactRoot.expanded && compactRoot.hoverSwitchMenus && modelData.enabled !== false) {
                        compactRoot.menuHovered(modelData, menuPill);
                    }
                }

                Label {
                    text: menuPill.modelData.label
                    font.pixelSize: 13
                    font.weight: Font.Normal
                    color: Glass.GlassTokens.textPrimary
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }
    }
}
