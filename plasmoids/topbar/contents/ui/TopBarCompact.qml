import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Item {
    id: compactRoot

    property string logoIcon: "start-here-kde-symbolic"
    property string appName: "Desktop"
    property var appIcon: ""
    property bool showAppIcon: false
    property bool hasActiveWindow: false
    property int maxAppNameWidth: 220
    property int barFontSize: 13
    property int menuItemSpacing: 2
    property bool dimWhenInactive: false
    property bool expanded: false
    property string menuMode: "system"
    property bool hoverSwitchMenus: true
    property int glassIntensity: 1
    property bool enableTextShadow: true
    property bool transparentBar: false
    property var topMenus: []
    property string activeMenuKey: ""
    property bool showAppMenuBar: true
    property int hoveredMenuCount: 0

    readonly property bool anyHovered: logoPill.hovered || appPill.hovered || hoveredMenuCount > 0
    readonly property int resolvedFontSize: Math.max(11, Math.min(22, barFontSize))
    readonly property int resolvedSpacing: Math.max(0, Math.min(14, menuItemSpacing))
    readonly property int resolvedLogoSize: Math.max(15, Math.min(28, Math.round(resolvedFontSize * 1.24)))
    readonly property int resolvedPillPadV: Math.max(3, Math.min(8, Math.round((resolvedFontSize - 9) * 0.65)))
    readonly property int resolvedPillPadH: Math.max(8, Math.min(15, Math.round(resolvedFontSize * 0.72)))
    readonly property real inactiveAppOpacity: (dimWhenInactive && !expanded && !anyHovered) ? 0.62 : 1.0
    readonly property real inactiveLogoOpacity: (dimWhenInactive && !expanded && !anyHovered) ? 0.80 : 1.0

    signal logoClicked(var pill)
    signal appClicked(var pill)
    signal logoHovered(var pill)
    signal appHovered(var pill)
    signal menuClicked(var menuEntry, var pill)
    signal menuHovered(var menuEntry, var pill)
    signal anchorDestroyed(var pill)

    readonly property color pillTextShadowColor: Glass.GlassTokens.isDark
        ? Qt.rgba(0.0, 0.0, 0.0, compactRoot.transparentBar ? 0.62 : 0.45)
        : Qt.rgba(1.0, 1.0, 1.0, compactRoot.transparentBar ? 0.58 : 0.45)

    function pillForTarget(targetMode, menuKey) {
        if (targetMode === "system") {
            return logoPill;
        }
        if (targetMode === "app") {
            return appPill;
        }
        for (let i = 0; i < menuRepeater.count; ++i) {
            const it = menuRepeater.itemAt(i);
            if (it && it.modelData && it.modelData.key === menuKey) {
                return it;
            }
        }
        return logoPill;
    }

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
        spacing: compactRoot.resolvedSpacing

        Glass.GlassPill {
            id: logoPill
            intensity: compactRoot.glassIntensity
            active: compactRoot.expanded && compactRoot.menuMode === "system"
            horizontalPadding: compactRoot.resolvedPillPadH + 1
            verticalPadding: compactRoot.resolvedPillPadV
            accessibleName: i18n("System menu")
            Layout.alignment: Qt.AlignVCenter

            onClicked: compactRoot.logoClicked(logoPill)
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.logoHovered(logoPill);
                }
            }

            Item {
                implicitWidth: compactRoot.resolvedLogoSize
                implicitHeight: compactRoot.resolvedLogoSize
                Layout.alignment: Qt.AlignVCenter

                Kirigami.Icon {
                    visible: compactRoot.enableTextShadow && compactRoot.logoIcon.endsWith("-symbolic")
                    x: 0
                    y: 1
                    width: parent.width
                    height: parent.height
                    source: compactRoot.logoIcon
                    isMask: true
                    color: compactRoot.pillTextShadowColor
                    opacity: compactRoot.inactiveLogoOpacity * 0.85
                }

                Kirigami.Icon {
                    anchors.fill: parent
                    source: compactRoot.logoIcon
                    isMask: compactRoot.logoIcon.endsWith("-symbolic")
                    color: Glass.GlassTokens.textPrimary
                    opacity: compactRoot.inactiveLogoOpacity

                    Behavior on opacity {
                        NumberAnimation {
                            duration: Glass.GlassTokens.animNormal
                            easing.type: Easing.OutCubic
                        }
                    }
                }
            }
        }

        Glass.GlassPill {
            id: appPill
            intensity: compactRoot.glassIntensity
            active: compactRoot.expanded && compactRoot.menuMode === "app"
            horizontalPadding: compactRoot.resolvedPillPadH + 1
            verticalPadding: compactRoot.resolvedPillPadV
            accessibleName: compactRoot.appName
            Layout.alignment: Qt.AlignVCenter

            onClicked: compactRoot.appClicked(appPill)
            onEntered: {
                if (compactRoot.expanded && compactRoot.hoverSwitchMenus) {
                    compactRoot.appHovered(appPill);
                }
            }

            RowLayout {
                spacing: 5
                opacity: compactRoot.inactiveAppOpacity
                Layout.alignment: Qt.AlignVCenter

                Behavior on opacity {
                    NumberAnimation {
                        duration: Glass.GlassTokens.animNormal
                        easing.type: Easing.OutCubic
                    }
                }

                Kirigami.Icon {
                    visible: compactRoot.showAppIcon && compactRoot.hasActiveWindow
                    implicitWidth: Math.max(14, Math.min(24, compactRoot.resolvedFontSize + 2))
                    implicitHeight: implicitWidth
                    source: compactRoot.appIcon
                    Layout.alignment: Qt.AlignVCenter
                }

                Label {
                    text: compactRoot.appName
                    font.weight: Font.DemiBold
                    font.pixelSize: compactRoot.resolvedFontSize
                    color: Glass.GlassTokens.textPrimary
                    style: compactRoot.enableTextShadow ? Text.Raised : Text.Normal
                    styleColor: compactRoot.pillTextShadowColor
                    elide: Text.ElideRight
                    Layout.maximumWidth: compactRoot.maxAppNameWidth
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }

        Repeater {
            id: menuRepeater
            model: (compactRoot.showAppMenuBar && compactRoot.topMenus) ? compactRoot.topMenus : []

            Glass.GlassPill {
                id: menuPill
                required property var modelData
                property bool trackedHover: false

                intensity: compactRoot.glassIntensity
                active: compactRoot.expanded
                    && compactRoot.menuMode === "appmenu"
                    && compactRoot.activeMenuKey === modelData.key
                horizontalPadding: compactRoot.resolvedPillPadH
                verticalPadding: compactRoot.resolvedPillPadV
                accessibleName: modelData.label
                opacity: (modelData.enabled !== false ? 1.0 : 0.45) * compactRoot.inactiveAppOpacity
                Layout.alignment: Qt.AlignVCenter

                Behavior on opacity {
                    NumberAnimation {
                        duration: Glass.GlassTokens.animNormal
                        easing.type: Easing.OutCubic
                    }
                }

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
                    font.pixelSize: compactRoot.resolvedFontSize
                    font.weight: Font.Normal
                    color: Glass.GlassTokens.textPrimary
                    style: compactRoot.enableTextShadow ? Text.Raised : Text.Normal
                    styleColor: compactRoot.pillTextShadowColor
                    Layout.alignment: Qt.AlignVCenter
                }
            }
        }
    }
}
