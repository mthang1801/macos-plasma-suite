import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.notificationmanager as NotificationManager
import "shared" as Glass

ColumnLayout {
    id: liveView

    required property var liveCtrl
    property int glassIntensity: 1
    property int tintMode: 0

    spacing: 8

    // Transient banner quick-dismiss strip when currently showing
    Glass.GlassTile {
        visible: Boolean(liveCtrl && liveCtrl.hasBanner)
        Layout.fillWidth: true
        implicitHeight: 38
        shape: "pill"
        active: true
        useCustomAccent: true
        customAccentColor: liveCtrl ? liveCtrl.bannerAccent : "#0A84FF"
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode
        onClicked: {
            if (liveCtrl) {
                liveCtrl.dismissBanner();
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
                source: liveCtrl ? liveCtrl.bannerIcon : "dialog-information-symbolic"
                isMask: true
                color: "#FFFFFF"
            }

            Label {
                Layout.fillWidth: true
                text: liveCtrl ? liveCtrl.bannerTitle : ""
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: "#FFFFFF"
                elide: Text.ElideRight
            }

            Label {
                visible: Boolean(liveCtrl && liveCtrl.bannerPercent >= 0)
                text: liveCtrl ? (liveCtrl.bannerPercent + "%") : ""
                font.pixelSize: 11
                font.weight: Font.Bold
                color: "#FFFFFF"
            }
        }
    }

    // Section 1: Active Transfers / Plasma Jobs
    Label {
        text: (liveCtrl && liveCtrl.hasActiveJobs)
            ? i18np("Active Transfer (1)", "Active Transfers (%1)", liveCtrl.activeJobsCount)
            : i18n("Transfers & Background Jobs")
        font.pixelSize: 11
        font.weight: Font.DemiBold
        color: Glass.GlassTokens.textSecondary
        Layout.leftMargin: 2
    }

    Glass.GlassTile {
        visible: !liveCtrl || !liveCtrl.hasActiveJobs
        Layout.fillWidth: true
        implicitHeight: 54
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 10

            Kirigami.Icon {
                implicitWidth: 20
                implicitHeight: 20
                source: "folder-sync-symbolic"
                isMask: true
                color: Glass.GlassTokens.textMuted
            }

            Label {
                Layout.fillWidth: true
                text: i18n("No active file transfers or background jobs")
                font.pixelSize: 12
                color: Glass.GlassTokens.textSecondary
                elide: Text.ElideRight
            }
        }
    }

    Repeater {
        model: liveCtrl ? liveCtrl.jobsModelRef : null

        delegate: Glass.GlassTile {
            id: jobCard

            required property int index
            required property var model

            readonly property bool isSuspended: model.jobState === NotificationManager.Notifications.JobStateSuspended
            readonly property int pct: Math.max(0, Math.min(100, Number(model.percentage || 0)))

            Layout.fillWidth: true
            implicitHeight: jobCol.implicitHeight + 18
            shape: "card"
            clickable: false
            intensity: liveView.glassIntensity
            tintMode: liveView.tintMode

            ColumnLayout {
                id: jobCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 10
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: model.applicationIconName || model.iconName || "system-run-symbolic"
                        fallback: "system-run-symbolic"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: String(model.summary || model.applicationName || i18n("Background Task"))
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: (model.applicationName ? (model.applicationName + " · ") : "")
                                + (jobCard.isSuspended ? i18n("Paused (%1%)", jobCard.pct) : (jobCard.pct + "%"))
                            font.pixelSize: 10
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }
                    }

                    Glass.GlassPill {
                        visible: model.suspendable === true
                        intensity: liveView.glassIntensity
                        horizontalPadding: 6
                        verticalPadding: 3
                        accessibleName: jobCard.isSuspended ? i18n("Resume") : i18n("Pause")
                        onClicked: {
                            if (!liveView.liveCtrl) return;
                            if (jobCard.isSuspended) {
                                liveView.liveCtrl.resumeJobAt(jobCard.index);
                            } else {
                                liveView.liveCtrl.suspendJobAt(jobCard.index);
                            }
                        }

                        Kirigami.Icon {
                            implicitWidth: 13
                            implicitHeight: 13
                            source: jobCard.isSuspended ? "media-playback-start-symbolic" : "media-playback-pause-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Glass.GlassPill {
                        visible: model.killable === true
                        intensity: liveView.glassIntensity
                        horizontalPadding: 6
                        verticalPadding: 3
                        accessibleName: i18n("Cancel transfer")
                        onClicked: {
                            if (liveView.liveCtrl) {
                                liveView.liveCtrl.killJobAt(jobCard.index);
                            }
                        }

                        Kirigami.Icon {
                            implicitWidth: 13
                            implicitHeight: 13
                            source: "process-stop-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.destructiveColor
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 5
                    radius: 2.5
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.14)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.12)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(0, Math.min(parent.width, parent.width * (jobCard.pct / 100.0)))
                        radius: 2.5
                        color: jobCard.isSuspended ? "#FF9F0A" : "#0A84FF"
                    }
                }
            }
        }
    }

    // Section 2: Power & Connected Bluetooth Devices
    Label {
        text: i18n("Power & Connected Devices")
        font.pixelSize: 11
        font.weight: Font.DemiBold
        color: Glass.GlassTokens.textSecondary
        Layout.leftMargin: 2
    }

    Glass.GlassTile {
        Layout.fillWidth: true
        implicitHeight: devicesCol.implicitHeight + 20
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        ColumnLayout {
            id: devicesCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 8

            // System Battery row (when laptop/UPS battery exists)
            ColumnLayout {
                visible: Boolean(liveCtrl && liveCtrl.hasBattery)
                Layout.fillWidth: true
                spacing: 5

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: {
                            const pct = liveCtrl ? liveCtrl.batteryPercent : 100;
                            const step = Math.max(0, Math.min(100, Math.round(pct / 10) * 10));
                            const pad = ("00" + step).slice(-3);
                            return "battery-" + pad + ((liveCtrl && liveCtrl.batteryPluggedIn) ? "-charging" : "") + "-symbolic";
                        }
                        isMask: true
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : ((liveCtrl && liveCtrl.batteryPercent <= 15) ? "#FF453A" : Glass.GlassTokens.textPrimary)
                    }

                    Label {
                        Layout.fillWidth: true
                        text: (liveCtrl && liveCtrl.batteryPluggedIn) ? i18n("Power · Charging") : i18n("Battery Power")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                    }

                    Label {
                        text: liveCtrl ? (liveCtrl.batteryPercent + "%") : ""
                        font.pixelSize: 12
                        font.weight: Font.Bold
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : Glass.GlassTokens.textSecondary
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 5
                    radius: 2.5
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.14)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.12)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(0, Math.min(parent.width, parent.width * ((liveCtrl ? liveCtrl.batteryPercent : 0) / 100.0)))
                        radius: 2.5
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : ((liveCtrl && liveCtrl.batteryPercent <= 15) ? "#FF453A" : "#64D2FF")
                    }
                }
            }

            Glass.GlassDivider {
                visible: Boolean(liveCtrl && liveCtrl.hasBattery)
                intensity: liveView.glassIntensity
            }

            // Connected Bluetooth Devices
            Repeater {
                model: (liveCtrl && liveCtrl.connectedDevices) ? liveCtrl.connectedDevices : []

                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: modelData.icon || "bluetooth-active-symbolic"
                        fallback: "bluetooth-active-symbolic"
                    }

                    Label {
                        Layout.fillWidth: true
                        text: modelData.name || i18n("Bluetooth Device")
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        visible: modelData.hasBattery === true
                        implicitWidth: btBatLbl.implicitWidth + 12
                        implicitHeight: 20
                        radius: 10
                        color: modelData.batteryPercent <= 20
                            ? Qt.rgba(1.0, 0.27, 0.23, 0.24)
                            : Qt.rgba(0.19, 0.82, 0.35, 0.22)
                        border.width: 1
                        border.color: modelData.batteryPercent <= 20
                            ? Qt.rgba(1.0, 0.45, 0.40, 0.5)
                            : Qt.rgba(0.35, 0.90, 0.50, 0.45)

                        Label {
                            id: btBatLbl
                            anchors.centerIn: parent
                            text: modelData.batteryPercent + "%"
                            font.pixelSize: 10
                            font.weight: Font.Bold
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Rectangle {
                        visible: modelData.hasBattery !== true
                        implicitWidth: connLbl.implicitWidth + 10
                        implicitHeight: 18
                        radius: 9
                        color: Qt.rgba(0.04, 0.52, 1.0, 0.20)

                        Label {
                            id: connLbl
                            anchors.centerIn: parent
                            text: i18n("Connected")
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textSecondary
                        }
                    }
                }
            }

            RowLayout {
                visible: !liveCtrl || liveCtrl.connectedDeviceCount === 0
                Layout.fillWidth: true
                spacing: 8

                Kirigami.Icon {
                    implicitWidth: 16
                    implicitHeight: 16
                    source: "bluetooth-active-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textMuted
                }

                Label {
                    Layout.fillWidth: true
                    text: (liveCtrl && !liveCtrl.hasBattery)
                        ? i18n("AC Power · No Bluetooth devices connected")
                        : i18n("No Bluetooth devices connected")
                    font.pixelSize: 12
                    color: Glass.GlassTokens.textMuted
                    elide: Text.ElideRight
                }
            }
        }
    }
}
