import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

ColumnLayout {
    id: sheetRoot

    required property var servicesCtrl
    property bool micMuted: false
    property bool keepAwakeActive: false
    property int glassIntensity: 1
    property real tileOpacity: 0.32
    property int tintMode: 0

    signal backRequested()
    signal muteMicRequested()
    signal releaseKeepAwakeRequested()
    signal openKcmRequested(string kcmName)

    readonly property var pastHistory: {
        const list = servicesCtrl && Array.isArray(servicesCtrl.recentHistory)
            ? servicesCtrl.recentHistory
            : [];
        const out = [];
        for (let i = 0; i < list.length; ++i) {
            if (!list[i].activeNow) {
                out.push(list[i]);
            }
        }
        return out;
    }

    Layout.fillWidth: true
    spacing: 10

    // Header row
    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Glass.GlassTile {
            shape: "pill"
            intensity: sheetRoot.glassIntensity
            fillOpacity: sheetRoot.tileOpacity
            tintMode: sheetRoot.tintMode
            implicitWidth: backRow.implicitWidth + 18
            implicitHeight: 28
            accessibleName: i18n("Back to Control Center")
            onClicked: sheetRoot.backRequested()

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
            text: i18n("System Services")
            font.pixelSize: 13
            font.weight: Font.DemiBold
            color: Glass.GlassTokens.textPrimary
            horizontalAlignment: Text.AlignHCenter
        }

        Glass.GlassTile {
            shape: "circle"
            intensity: sheetRoot.glassIntensity
            fillOpacity: sheetRoot.tileOpacity
            tintMode: sheetRoot.tintMode
            implicitWidth: 28
            implicitHeight: 28
            accessibleName: i18n("Refresh System Services")
            onClicked: {
                if (sheetRoot.servicesCtrl) {
                    sheetRoot.servicesCtrl.refreshNow();
                }
            }

            Kirigami.Icon {
                anchors.centerIn: parent
                width: 14
                height: 14
                source: "view-refresh-symbolic"
                isMask: true
                color: Glass.GlassTokens.textPrimary
            }
        }
    }

    // Active Services Card
    Glass.GlassTile {
        shape: "card"
        clickable: false
        intensity: sheetRoot.glassIntensity
        fillOpacity: sheetRoot.tileOpacity
        tintMode: sheetRoot.tintMode
        Layout.fillWidth: true
        implicitHeight: activeCol.implicitHeight + 24

        ColumnLayout {
            id: activeCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 8

            Label {
                text: i18n("ACTIVE NOW")
                font.pixelSize: 10
                font.weight: Font.Bold
                color: Glass.GlassTokens.textMuted
            }

            Label {
                visible: !sheetRoot.servicesCtrl || sheetRoot.servicesCtrl.activeServices.length === 0
                Layout.fillWidth: true
                text: i18n("No apps are currently using Microphone, Camera, Screen Recording, or Power Inhibition.")
                font.pixelSize: 12
                color: Glass.GlassTokens.textSecondary
                wrapMode: Text.WordWrap
            }

            Repeater {
                model: sheetRoot.servicesCtrl ? sheetRoot.servicesCtrl.activeServices : []

                RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 10

                    Rectangle {
                        implicitWidth: 10
                        implicitHeight: 10
                        radius: 5
                        color: String(modelData.color || "#0A84FF")
                        Layout.alignment: Qt.AlignVCenter
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: String(modelData.appName || "")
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

                    Glass.GlassTile {
                        visible: modelData.category === "microphone" && !sheetRoot.micMuted
                        shape: "pill"
                        intensity: sheetRoot.glassIntensity
                        fillOpacity: sheetRoot.tileOpacity
                        tintMode: sheetRoot.tintMode
                        implicitWidth: muteLbl.implicitWidth + 14
                        implicitHeight: 22
                        onClicked: sheetRoot.muteMicRequested()

                        Label {
                            id: muteLbl
                            anchors.centerIn: parent
                            text: i18n("Mute")
                            font.pixelSize: 11
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Glass.GlassTile {
                        visible: modelData.category === "inhibition" && sheetRoot.keepAwakeActive
                        shape: "pill"
                        intensity: sheetRoot.glassIntensity
                        fillOpacity: sheetRoot.tileOpacity
                        tintMode: sheetRoot.tintMode
                        implicitWidth: releaseLbl.implicitWidth + 14
                        implicitHeight: 22
                        onClicked: sheetRoot.releaseKeepAwakeRequested()

                        Label {
                            id: releaseLbl
                            anchors.centerIn: parent
                            text: i18n("Release")
                            font.pixelSize: 11
                            color: Glass.GlassTokens.textPrimary
                        }
                    }
                }
            }
        }
    }

    // Recent session history card
    Glass.GlassTile {
        visible: sheetRoot.pastHistory.length > 0
        shape: "card"
        clickable: false
        intensity: sheetRoot.glassIntensity
        fillOpacity: sheetRoot.tileOpacity
        tintMode: sheetRoot.tintMode
        Layout.fillWidth: true
        implicitHeight: histCol.implicitHeight + 24

        ColumnLayout {
            id: histCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 6

            Label {
                text: i18n("RECENT (THIS SESSION)")
                font.pixelSize: 10
                font.weight: Font.Bold
                color: Glass.GlassTokens.textMuted
            }

            Repeater {
                model: sheetRoot.pastHistory

                RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8

                    Rectangle {
                        implicitWidth: 7
                        implicitHeight: 7
                        radius: 3.5
                        color: String(modelData.color || "#0A84FF")
                        opacity: 0.72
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
                        font.pixelSize: 11
                        color: Glass.GlassTokens.textMuted
                    }
                }
            }
        }
    }

    // Quick settings links
    RowLayout {
        Layout.fillWidth: true
        spacing: 8

        Glass.GlassTile {
            shape: "pill"
            intensity: sheetRoot.glassIntensity
            fillOpacity: sheetRoot.tileOpacity
            tintMode: sheetRoot.tintMode
            Layout.fillWidth: true
            implicitHeight: 30
            onClicked: sheetRoot.openKcmRequested("kcm_pulseaudio")

            Label {
                anchors.centerIn: parent
                text: i18n("Audio Devices")
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
            }
        }

        Glass.GlassTile {
            shape: "pill"
            intensity: sheetRoot.glassIntensity
            fillOpacity: sheetRoot.tileOpacity
            tintMode: sheetRoot.tintMode
            Layout.fillWidth: true
            implicitHeight: 30
            onClicked: sheetRoot.openKcmRequested("kcm_flatpak")

            Label {
                anchors.centerIn: parent
                text: i18n("App Permissions")
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
            }
        }
    }
}

