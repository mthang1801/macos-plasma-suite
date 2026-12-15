import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import "shared" as Glass

ColumnLayout {
    id: privacyView

    required property var privacyCtrl
    property int glassIntensity: 1
    property int tintMode: 0

    spacing: 8

    readonly property int activeCount: privacyCtrl ? privacyCtrl.activeCount : 0
    readonly property var activeServices: privacyCtrl ? (privacyCtrl.activeServices || []) : []
    readonly property var historyList: privacyCtrl ? (privacyCtrl.recentHistory || []) : []

    // Status Banner
    Rectangle {
        Layout.fillWidth: true
        implicitHeight: 36
        radius: 12
        color: privacyView.activeCount > 0
            ? (Glass.GlassTokens.isDark ? Qt.rgba(1.0, 0.62, 0.04, 0.16) : Qt.rgba(1.0, 0.62, 0.04, 0.14))
            : (Glass.GlassTokens.isDark ? Qt.rgba(0.19, 0.82, 0.35, 0.14) : Qt.rgba(0.19, 0.82, 0.35, 0.12))
        border.width: 1
        border.color: privacyView.activeCount > 0
            ? Qt.rgba(1.0, 0.68, 0.22, 0.38)
            : Qt.rgba(0.25, 0.84, 0.42, 0.34)

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 8

            Rectangle {
                implicitWidth: 9
                implicitHeight: 9
                radius: 4.5
                color: privacyView.activeCount > 0
                    ? (privacyCtrl ? privacyCtrl.primaryColor : "#FF9F0A")
                    : "#30D158"
                Layout.alignment: Qt.AlignVCenter
            }

            Label {
                Layout.fillWidth: true
                text: privacyView.activeCount > 0
                    ? (privacyCtrl ? privacyCtrl.summary : i18n("Active"))
                    : i18n("Privacy All Clear — no mic, camera, or screen capture")
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
                Layout.alignment: Qt.AlignVCenter
            }
        }
    }

    // Active Sensors / Apps List
    ColumnLayout {
        visible: privacyView.activeServices.length > 0
        Layout.fillWidth: true
        spacing: 5

        Repeater {
            model: privacyView.activeServices

            Glass.GlassTile {
                required property var modelData
                Layout.fillWidth: true
                implicitHeight: 44
                shape: "pill"
                clickable: false
                intensity: privacyView.glassIntensity
                tintMode: privacyView.tintMode

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    spacing: 10

                    Rectangle {
                        implicitWidth: 26
                        implicitHeight: 26
                        radius: 13
                        color: modelData.color || "#FF9F0A"
                        Layout.alignment: Qt.AlignVCenter

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 14
                            height: 14
                            source: {
                                if (modelData.category === "camera") return "camera-web-symbolic";
                                if (modelData.category === "screen") return "video-display-symbolic";
                                if (modelData.category === "audio_capture") return "audio-card-symbolic";
                                return "audio-input-microphone-symbolic";
                            }
                            isMask: true
                            color: "#FFFFFF"
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: String(modelData.appName || i18n("Application"))
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: String(modelData.categoryLabel || "")
                                + (modelData.detail ? (" · " + String(modelData.detail)) : "")
                            font.pixelSize: 11
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }
    }

    // Recent History (up to 4 compact entries)
    ColumnLayout {
        visible: privacyView.historyList.length > 0 && privacyView.activeServices.length === 0
        Layout.fillWidth: true
        spacing: 4

        Label {
            text: i18n("Recent Privacy Activity")
            font.pixelSize: 11
            font.weight: Font.DemiBold
            color: Glass.GlassTokens.textMuted
            Layout.leftMargin: 4
        }

        Repeater {
            model: privacyView.historyList.slice(0, 4)

            RowLayout {
                required property var modelData
                Layout.fillWidth: true
                Layout.leftMargin: 4
                Layout.rightMargin: 4
                spacing: 8

                Rectangle {
                    implicitWidth: 7
                    implicitHeight: 7
                    radius: 3.5
                    color: modelData.color || Glass.GlassTokens.textMuted
                    opacity: 0.75
                    Layout.alignment: Qt.AlignVCenter
                }

                Label {
                    Layout.fillWidth: true
                    text: String(modelData.appName || "") + " — " + String(modelData.categoryLabel || "")
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textSecondary
                    elide: Text.ElideRight
                }

                Label {
                    text: String(modelData.time || "")
                    font.pixelSize: 10
                    color: Glass.GlassTokens.textMuted
                }
            }
        }
    }

    // Footer Actions
    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Glass.GlassTile {
            implicitWidth: refreshRow.implicitWidth + 20
            implicitHeight: 28
            shape: "pill"
            intensity: privacyView.glassIntensity
            tintMode: privacyView.tintMode
            onClicked: {
                if (privacyCtrl) {
                    privacyCtrl.refreshNow();
                }
            }

            RowLayout {
                id: refreshRow
                anchors.centerIn: parent
                spacing: 5

                Kirigami.Icon {
                    implicitWidth: 13
                    implicitHeight: 13
                    source: "view-refresh-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                Label {
                    text: (privacyCtrl && privacyCtrl.loading) ? i18n("Scanning…") : i18n("Scan Now")
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    color: Glass.GlassTokens.textPrimary
                }
            }
        }

        Item { Layout.fillWidth: true }

        Glass.GlassTile {
            implicitWidth: privSettingsLbl.implicitWidth + 20
            implicitHeight: 28
            shape: "pill"
            intensity: privacyView.glassIntensity
            tintMode: privacyView.tintMode
            onClicked: KCM.KCMLauncher.openSystemSettings("kcm_pulseaudio")

            Label {
                id: privSettingsLbl
                anchors.centerIn: parent
                text: i18n("Audio & Privacy…")
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
            }
        }
    }
}

