import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassSurface {
    id: root

    property bool dndActive: false

    fillOpacity: Glass.GlassTokens.isDark ? 0.20 : 0.28
    radius: 16
    enablePointerSheen: false
    implicitHeight: Math.round(emptyCol.implicitHeight + 24)

    ColumnLayout {
        id: emptyCol
        anchors.centerIn: parent
        width: parent.width - 28
        spacing: 4

        Kirigami.Icon {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 22
            Layout.preferredHeight: 22
            source: root.dndActive
                ? "notifications-disabled-symbolic"
                : "notifications-symbolic"
            isMask: true
            color: Glass.GlassTokens.textMuted
        }

        Label {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: i18n("No New Notifications")
            font.pixelSize: 12
            font.weight: Font.DemiBold
            color: Glass.GlassTokens.textSecondary
        }

        Label {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: root.dndActive
                ? i18n("Focus is silencing desktop alerts")
                : i18n("Recent desktop alerts will stack here")
            font.pixelSize: 11
            color: Glass.GlassTokens.textMuted
            wrapMode: Text.WordWrap
        }
    }

    // Its height, now and not only at the next polish.
    function settleHeight() {
        emptyCol.ensurePolished();
    }

    Component.onCompleted: settleHeight()
}
