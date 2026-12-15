import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

ColumnLayout {
    id: timerView

    required property var timerCtrl
    property int glassIntensity: 1
    property int tintMode: 0

    spacing: 10

    readonly property var presets: [5, 10, 15, 25, 45]

    // Countdown Hero Card
    Glass.GlassTile {
        Layout.fillWidth: true
        implicitHeight: timerCardCol.implicitHeight + 22
        shape: "card"
        clickable: false
        intensity: timerView.glassIntensity
        tintMode: timerView.tintMode

        ColumnLayout {
            id: timerCardCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 8

            RowLayout {
                Layout.fillWidth: true

                Rectangle {
                    implicitWidth: badgeRow.implicitWidth + 14
                    implicitHeight: 20
                    radius: 10
                    color: {
                        if (timerCtrl && timerCtrl.completed) {
                            return Qt.rgba(1.0, 0.62, 0.04, 0.24);
                        }
                        if (timerCtrl && timerCtrl.isBreakMode) {
                            return Qt.rgba(0.19, 0.82, 0.35, 0.22);
                        }
                        return Qt.rgba(0.04, 0.52, 1.0, 0.22);
                    }

                    RowLayout {
                        id: badgeRow
                        anchors.centerIn: parent
                        spacing: 5

                        Rectangle {
                            implicitWidth: 6
                            implicitHeight: 6
                            radius: 3
                            color: (timerCtrl && timerCtrl.completed)
                                ? "#FF9F0A"
                                : ((timerCtrl && timerCtrl.isBreakMode) ? "#30D158" : "#0A84FF")
                        }

                        Label {
                            text: {
                                if (!timerCtrl) return i18n("Focus");
                                if (timerCtrl.completed) return i18n("Time's Up!");
                                if (timerCtrl.hasActiveTimer) {
                                    return timerCtrl.running
                                        ? timerCtrl.sessionLabel
                                        : (timerCtrl.sessionLabel + " · " + i18n("Paused"));
                                }
                                return i18n("Ready · %1m Pomodoro", timerCtrl.defaultPomodoroMinutes);
                            }
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                        }
                    }
                }

                Item { Layout.fillWidth: true }

                Label {
                    visible: Boolean(timerCtrl && timerCtrl.hasActiveTimer && timerCtrl.totalSeconds > 0)
                    text: timerCtrl ? Math.round(timerCtrl.progressRatio * 100) + "%" : ""
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textMuted
                }
            }

            Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: timerCtrl ? timerCtrl.formattedRemaining : "25:00"
                font.pixelSize: 34
                font.weight: Font.Bold
                font.letterSpacing: 1.0
                color: (timerCtrl && timerCtrl.completed)
                    ? "#FFD60A"
                    : Glass.GlassTokens.textPrimary
            }

            // Progress Bar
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
                    width: Math.max(0, Math.min(parent.width, parent.width * (timerCtrl ? timerCtrl.progressRatio : 0)))
                    radius: height / 2
                    color: (timerCtrl && timerCtrl.completed)
                        ? "#FF9F0A"
                        : ((timerCtrl && timerCtrl.isBreakMode) ? "#30D158" : "#0A84FF")

                    Behavior on width {
                        NumberAnimation { duration: 250; easing.type: Easing.OutCubic }
                    }
                }
            }
        }
    }

    // 1-Click Preset Duration Pills
    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Repeater {
            model: timerView.presets

            Glass.GlassTile {
                required property int modelData
                readonly property bool isCurrentPreset: Boolean(
                    timerCtrl
                    && timerCtrl.hasActiveTimer
                    && timerCtrl.totalSeconds === (modelData * 60)
                )

                Layout.fillWidth: true
                implicitHeight: 28
                shape: "pill"
                active: isCurrentPreset
                intensity: timerView.glassIntensity
                tintMode: timerView.tintMode
                onClicked: {
                    if (timerCtrl) {
                        const isBrk = modelData <= 5;
                        timerCtrl.startMinutes(modelData, isBrk ? i18n("Break") : i18n("Focus"), isBrk);
                    }
                }

                Label {
                    anchors.centerIn: parent
                    text: modelData + "m"
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: parent.active ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                }
            }
        }
    }

    // Action Controls
    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        Glass.GlassTile {
            Layout.fillWidth: true
            implicitHeight: 32
            shape: "pill"
            active: true
            intensity: timerView.glassIntensity
            tintMode: timerView.tintMode
            onClicked: {
                if (timerCtrl) {
                    timerCtrl.togglePause();
                }
            }

            Label {
                anchors.centerIn: parent
                text: {
                    if (!timerCtrl || !timerCtrl.hasActiveTimer) return i18n("Start Focus");
                    if (timerCtrl.completed) {
                        return timerCtrl.isBreakMode ? i18n("Next Focus") : i18n("Start Break");
                    }
                    return timerCtrl.running ? i18n("Pause") : i18n("Resume");
                }
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: "#FFFFFF"
            }
        }

        Glass.GlassTile {
            implicitWidth: 46
            implicitHeight: 32
            shape: "pill"
            intensity: timerView.glassIntensity
            tintMode: timerView.tintMode
            onClicked: {
                if (timerCtrl) {
                    timerCtrl.addSeconds(60);
                }
            }

            Label {
                anchors.centerIn: parent
                text: "+1m"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
            }
        }

        Glass.GlassTile {
            implicitWidth: 46
            implicitHeight: 32
            shape: "pill"
            intensity: timerView.glassIntensity
            tintMode: timerView.tintMode
            onClicked: {
                if (timerCtrl) {
                    timerCtrl.addSeconds(300);
                }
            }

            Label {
                anchors.centerIn: parent
                text: "+5m"
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
            }
        }

        Glass.GlassTile {
            implicitWidth: 52
            implicitHeight: 32
            shape: "pill"
            enabled: Boolean(timerCtrl && timerCtrl.hasActiveTimer)
            intensity: timerView.glassIntensity
            tintMode: timerView.tintMode
            onClicked: {
                if (timerCtrl) {
                    timerCtrl.reset();
                }
            }

            Label {
                anchors.centerIn: parent
                text: i18n("Reset")
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textPrimary
            }
        }
    }
}

