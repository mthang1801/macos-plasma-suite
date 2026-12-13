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

    readonly property bool anyHovered: logoPill.hovered || appPill.hovered

    signal logoClicked()
    signal appClicked()
    signal logoHovered()
    signal appHovered()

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

            onClicked: compactRoot.logoClicked()
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.logoHovered();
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

            onClicked: compactRoot.appClicked()
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.appHovered();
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
    }
}

