import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

ColumnLayout {
    id: audioSheet

    required property var audioCtrl
    property int glassIntensity: 1
    property real tileOpacity: 0.32
    property int tintMode: 0

    signal backRequested()
    signal openSoundSettingsRequested()

    Layout.fillWidth: true
    spacing: 10

    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Glass.GlassTile {
            shape: "pill"
            intensity: audioSheet.glassIntensity
            fillOpacity: audioSheet.tileOpacity
            tintMode: audioSheet.tintMode
            implicitWidth: backRow.implicitWidth + 18
            implicitHeight: 28
            accessibleName: i18n("Back to Control Center")
            onClicked: audioSheet.backRequested()

            RowLayout {
                id: backRow
                anchors.centerIn: parent
                spacing: 4

                Kirigami.Icon {
                    implicitWidth: 13
                    implicitHeight: 13
                    source: "go-previous-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                Label {
                    text: i18n("Back")
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    color: Glass.GlassTokens.textPrimary
                }
            }
        }

        Label {
            Layout.fillWidth: true
            text: i18n("Sound Output")
            font.pixelSize: 13
            font.weight: Font.DemiBold
            color: Glass.GlassTokens.textPrimary
            horizontalAlignment: Text.AlignHCenter
        }

        Glass.GlassTile {
            shape: "circle"
            intensity: audioSheet.glassIntensity
            fillOpacity: audioSheet.tileOpacity
            tintMode: audioSheet.tintMode
            implicitWidth: 28
            implicitHeight: 28
            accessibleName: i18n("Audio Settings")
            onClicked: audioSheet.openSoundSettingsRequested()

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 14
                height: 14
                source: "settings-configure-symbolic"
                isMask: true
                color: Glass.GlassTokens.textPrimary
            }
        }
    }

    Glass.GlassTile {
        shape: "card"
        clickable: false
        intensity: audioSheet.glassIntensity
        fillOpacity: audioSheet.tileOpacity
        tintMode: audioSheet.tintMode
        Layout.fillWidth: true
        implicitHeight: sinkListCol.implicitHeight + 20

        ColumnLayout {
            id: sinkListCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 6

            Label {
                visible: !audioSheet.audioCtrl || audioSheet.audioCtrl.sinks.length === 0
                Layout.fillWidth: true
                text: i18n("No audio output devices found")
                font.pixelSize: 12
                color: Glass.GlassTokens.textMuted
            }

            Repeater {
                model: audioSheet.audioCtrl ? audioSheet.audioCtrl.sinks : []

                Glass.GlassTile {
                    required property var modelData
                    shape: "pill"
                    active: modelData.active === true
                    intensity: audioSheet.glassIntensity
                    fillOpacity: audioSheet.tileOpacity
                    tintMode: audioSheet.tintMode
                    Layout.fillWidth: true
                    implicitHeight: 36
                    onClicked: {
                        if (audioSheet.audioCtrl) {
                            audioSheet.audioCtrl.setSink(modelData.name);
                        }
                    }

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        spacing: 8

                        Kirigami.Icon {
                            implicitWidth: 16
                            implicitHeight: 16
                            source: "audio-speakers-symbolic"
                            isMask: true
                            color: modelData.active === true ? "#ffffff" : Glass.GlassTokens.textPrimary
                        }

                        Label {
                            Layout.fillWidth: true
                            text: String(modelData.label || modelData.name || "")
                            font.pixelSize: 12
                            font.weight: modelData.active === true ? Font.DemiBold : Font.Normal
                            color: modelData.active === true ? "#ffffff" : Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Kirigami.Icon {
                            visible: modelData.active === true
                            implicitWidth: 14
                            implicitHeight: 14
                            source: "checkmark-symbolic"
                            isMask: true
                            color: "#ffffff"
                        }
                    }
                }
            }
        }
    }
}

