import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassSurface {
    id: devCard

    property bool hasBattery: false
    property int batteryPercent: 0
    property bool batteryPluggedIn: false
    property var btDevices: []
    property var kdeConnectDevices: []
    property int glassIntensity: 1

    readonly property var combinedDevices: {
        const list = [];
        if (hasBattery) {
            list.push({
                name: i18n("This Computer"),
                icon: "computer-laptop-symbolic",
                percent: Math.max(0, Math.min(100, batteryPercent)),
                hasPct: true,
                charging: batteryPluggedIn,
                subtitle: batteryPluggedIn ? i18n("Charging") : i18n("Battery")
            });
        }
        if (Array.isArray(kdeConnectDevices)) {
            for (let i = 0; i < kdeConnectDevices.length; ++i) {
                const kd = kdeConnectDevices[i];
                if (!kd) continue;
                const pct = Number(kd.battery);
                list.push({
                    name: String(kd.name || i18n("Phone")),
                    icon: String(kd.type || "") === "tablet" ? "tablet-symbolic" : "smartphone-symbolic",
                    percent: (pct >= 0 && pct <= 100) ? Math.round(pct) : -1,
                    hasPct: (pct >= 0 && pct <= 100),
                    charging: kd.charging === true,
                    subtitle: kd.charging === true ? i18n("Charging") : i18n("KDE Connect")
                });
            }
        }
        if (Array.isArray(btDevices)) {
            for (let i = 0; i < btDevices.length; ++i) {
                const bt = btDevices[i];
                if (!bt) continue;
                const pct = Number(bt.batteryPercent);
                const hasPct = bt.hasBattery === true && pct >= 0;
                list.push({
                    name: String(bt.name || i18n("Bluetooth Device")),
                    icon: String(bt.icon || "bluetooth-active-symbolic"),
                    percent: hasPct ? Math.round(pct) : -1,
                    hasPct: hasPct,
                    charging: false,
                    subtitle: i18n("Connected")
                });
            }
        }
        return list;
    }

    function levelColor(pct, charging) {
        if (charging) return "#30D158";
        if (pct <= 15) return "#FF453A";
        if (pct <= 25) return "#FF9F0A";
        return "#30D158";
    }

    intensity: glassIntensity
    fillOpacity: Glass.GlassTokens.isDark ? 0.24 : 0.34
    radius: 18
    enablePointerSheen: false

    implicitHeight: Math.round(col.implicitHeight + 22)

    ColumnLayout {
        id: col
        anchors.fill: parent
        anchors.margins: 11
        spacing: 8

        RowLayout {
            Layout.fillWidth: true

            Label {
                Layout.fillWidth: true
                text: i18n("Batteries & Devices")
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
            }

            Label {
                visible: devCard.combinedDevices.length > 0
                text: String(devCard.combinedDevices.length)
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textMuted
            }
        }

        Label {
            visible: devCard.combinedDevices.length === 0
            Layout.fillWidth: true
            text: i18n("AC Power · No wireless devices connected")
            font.pixelSize: 11
            color: Glass.GlassTokens.textMuted
            wrapMode: Text.WordWrap
        }

        Repeater {
            model: devCard.combinedDevices

            Rectangle {
                id: devRow
                required property var modelData

                Layout.fillWidth: true
                implicitHeight: 34
                radius: 11
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.06)
                    : Qt.rgba(0.05, 0.08, 0.14, 0.05)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(devCard.glassIntensity)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 9
                    anchors.rightMargin: 9
                    spacing: 8

                    Kirigami.Icon {
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                        source: devRow.modelData.icon
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }

                    Label {
                        Layout.fillWidth: true
                        text: devRow.modelData.name
                        textFormat: Text.PlainText
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        visible: devRow.modelData.hasPct
                        Layout.preferredWidth: 52
                        implicitHeight: 5
                        radius: 3
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(1.0, 1.0, 1.0, 0.14)
                            : Qt.rgba(0.05, 0.08, 0.14, 0.14)

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: Math.max(4, Math.round(parent.width * Math.max(0, Math.min(100, devRow.modelData.percent)) / 100))
                            radius: parent.radius
                            color: devCard.levelColor(devRow.modelData.percent, devRow.modelData.charging)
                        }
                    }

                    Label {
                        Layout.minimumWidth: 42
                        horizontalAlignment: Text.AlignRight
                        text: devRow.modelData.hasPct
                            ? ((devRow.modelData.charging ? "⚡ " : "") + String(devRow.modelData.percent) + "%")
                            : devRow.modelData.subtitle
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: devRow.modelData.hasPct
                            ? Glass.GlassTokens.textPrimary
                            : Glass.GlassTokens.textMuted
                    }
                }
            }
        }
    }
}
