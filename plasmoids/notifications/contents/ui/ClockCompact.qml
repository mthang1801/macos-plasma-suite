import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Item {
    id: clockPill

    property bool use24Hour: false
    property bool showDate: true
    property bool showWeekday: true
    property bool showSeconds: false
    property bool showUnreadDot: true
    property int clockFontSize: 13
    property bool enableTextShadow: true
    property bool dndActive: false
    property int unreadCount: 0
    property bool drawerOpen: false
    property int glassIntensity: 1
    property var nowDate: new Date()

    signal clicked()

    readonly property int resolvedFontSize: Math.max(11, Math.min(20, Math.round(clockFontSize || 13)))
    readonly property string formattedClockText: formatClock(nowDate, use24Hour, showDate, showWeekday, showSeconds)

    implicitWidth: Math.max(72, Math.round(pillRow.implicitWidth + 16))
    implicitHeight: 30
    Layout.preferredWidth: implicitWidth
    Layout.minimumWidth: implicitWidth
    Layout.fillHeight: true

    function formatClock(dt, is24, incDate, incWeekday, incSec) {
        if (!dt || typeof dt.getHours !== "function") {
            return "";
        }
        const months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
        const days = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
        const parts = [];
        if (incDate) {
            let dateStr = months[dt.getMonth()] + " " + dt.getDate();
            if (incWeekday) {
                dateStr = days[dt.getDay()] + " " + dateStr;
            }
            parts.push(dateStr);
        } else if (incWeekday) {
            parts.push(days[dt.getDay()]);
        }

        const rawH = dt.getHours();
        const mm = String(dt.getMinutes()).padStart(2, "0");
        const ss = String(dt.getSeconds()).padStart(2, "0");
        let timeStr = "";
        if (is24) {
            const hh = String(rawH).padStart(2, "0");
            timeStr = incSec ? (hh + ":" + mm + ":" + ss) : (hh + ":" + mm);
        } else {
            const ampm = rawH >= 12 ? "PM" : "AM";
            const h12 = rawH % 12 === 0 ? 12 : (rawH % 12);
            timeStr = (incSec ? (h12 + ":" + mm + ":" + ss) : (h12 + ":" + mm)) + " " + ampm;
        }
        parts.push(timeStr);
        return parts.join("  ");
    }

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: 3
        anchors.bottomMargin: 3
        radius: 6
        color: clockPill.drawerOpen
            ? Glass.GlassTokens.pillActiveFill(clockPill.glassIntensity)
            : (pillMouse.containsMouse
                ? Glass.GlassTokens.pillHoverFill(clockPill.glassIntensity)
                : "transparent")

        Behavior on color {
            ColorAnimation { duration: Glass.GlassTokens.animFast }
        }
    }

    RowLayout {
        id: pillRow
        anchors.centerIn: parent
        spacing: 5

        Kirigami.Icon {
            visible: clockPill.dndActive
            Layout.preferredWidth: 13
            Layout.preferredHeight: 13
            Layout.alignment: Qt.AlignVCenter
            source: "notifications-disabled-symbolic"
            isMask: true
            color: Glass.GlassTokens.textSecondary
        }

        Item {
            implicitWidth: mainLabel.implicitWidth
            implicitHeight: mainLabel.implicitHeight
            Layout.alignment: Qt.AlignVCenter

            Label {
                visible: clockPill.enableTextShadow
                x: 0
                y: 1
                text: clockPill.formattedClockText
                font.pixelSize: clockPill.resolvedFontSize
                font.weight: Font.Medium
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(0.0, 0.0, 0.0, 0.52)
                    : Qt.rgba(1.0, 1.0, 1.0, 0.55)
            }

            Label {
                id: mainLabel
                text: clockPill.formattedClockText
                font.pixelSize: clockPill.resolvedFontSize
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
                opacity: clockPill.dndActive ? 0.78 : 0.96
            }
        }

        Rectangle {
            visible: clockPill.showUnreadDot && clockPill.unreadCount > 0 && !clockPill.dndActive
            implicitWidth: Math.max(15, Math.round(badgeLbl.implicitWidth + 8))
            implicitHeight: 15
            radius: 8
            Layout.alignment: Qt.AlignVCenter
            color: Glass.GlassTokens.accentColor

            Label {
                id: badgeLbl
                anchors.centerIn: parent
                text: clockPill.unreadCount > 9 ? "9+" : String(clockPill.unreadCount)
                font.pixelSize: 10
                font.weight: Font.Bold
                color: "#FFFFFF"
            }
        }
    }

    MouseArea {
        id: pillMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: clockPill.clicked()
    }
}
