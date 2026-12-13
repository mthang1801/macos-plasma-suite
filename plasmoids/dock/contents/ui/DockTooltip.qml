import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import "shared" as Glass

PlasmaCore.Dialog {
    id: tooltipDlg

    property Item anchorItem: null
    property string titleText: ""
    property string subtitleText: ""
    property bool shown: false
    property int glassIntensity: 1
    property int tintMode: 0

    visible: shown
        && anchorItem !== null
        && anchorItem.Window.window !== null
        && titleText.length > 0
    visualParent: (anchorItem && anchorItem.Window.window) ? anchorItem : null
    location: Plasmoid.location !== PlasmaCore.Types.Floating
        ? Plasmoid.location
        : PlasmaCore.Types.BottomEdge
    type: PlasmaCore.Dialog.Tooltip
    flags: Qt.ToolTip | Qt.WindowDoesNotAcceptFocus | Qt.FramelessWindowHint
    backgroundHints: PlasmaCore.Dialog.NoBackground

    mainItem: Glass.GlassSurface {
        id: pillSurface

        radius: 10
        intensity: tooltipDlg.glassIntensity
        fillOpacity: Glass.GlassTokens.isDark ? 0.62 : 0.78
        tintMode: tooltipDlg.tintMode
        enablePointerSheen: false
        showChrome: true

        implicitWidth: Math.max(48, textCol.implicitWidth + 24)
        implicitHeight: textCol.implicitHeight + 12

        ColumnLayout {
            id: textCol
            anchors.centerIn: parent
            spacing: 1

            Label {
                Layout.alignment: Qt.AlignHCenter
                text: tooltipDlg.titleText
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
                Layout.maximumWidth: 260
            }

            Label {
                visible: tooltipDlg.subtitleText.length > 0
                Layout.alignment: Qt.AlignHCenter
                text: tooltipDlg.subtitleText
                font.pixelSize: 10
                color: Glass.GlassTokens.textMuted
                elide: Text.ElideRight
                Layout.maximumWidth: 260
            }
        }
    }
}

