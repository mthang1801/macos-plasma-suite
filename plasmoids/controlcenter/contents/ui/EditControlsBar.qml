import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassTile {
    id: editorRoot

    property var availableAddons: []
    property bool showCustomForm: false
    property string customSize: "pill"

    signal addBuiltinRequested(var addon)
    signal addCustomRequested(string label, string iconName, string command, string sizeMode)
    signal resetDefaultsRequested()

    shape: "card"
    clickable: false
    Layout.fillWidth: true
    implicitHeight: editorCol.implicitHeight + 24

    ColumnLayout {
        id: editorCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: 12
        spacing: 8

        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Label {
                Layout.fillWidth: true
                text: i18n("EDIT CONTROLS")
                font.pixelSize: 10
                font.weight: Font.Bold
                color: Glass.GlassTokens.textMuted
            }

            Glass.GlassTile {
                shape: "pill"
                intensity: editorRoot.intensity
                fillOpacity: editorRoot.fillOpacity
                tintMode: editorRoot.tintMode
                implicitWidth: customToggleLbl.implicitWidth + 14
                implicitHeight: 22
                onClicked: editorRoot.showCustomForm = !editorRoot.showCustomForm

                Label {
                    id: customToggleLbl
                    anchors.centerIn: parent
                    text: editorRoot.showCustomForm ? i18n("Hide Custom") : i18n("+ Custom Action")
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textPrimary
                }
            }

            Glass.GlassTile {
                shape: "pill"
                intensity: editorRoot.intensity
                fillOpacity: editorRoot.fillOpacity
                tintMode: editorRoot.tintMode
                implicitWidth: resetLbl.implicitWidth + 14
                implicitHeight: 22
                onClicked: editorRoot.resetDefaultsRequested()

                Label {
                    id: resetLbl
                    anchors.centerIn: parent
                    text: i18n("Reset")
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textSecondary
                }
            }
        }

        // Quick-add removed built-in controls
        Flow {
            visible: editorRoot.availableAddons.length > 0
            Layout.fillWidth: true
            spacing: 6

            Repeater {
                model: editorRoot.availableAddons

                Glass.GlassTile {
                    required property var modelData
                    shape: "pill"
                    intensity: editorRoot.intensity
                    fillOpacity: editorRoot.fillOpacity
                    tintMode: editorRoot.tintMode
                    implicitWidth: addonRow.implicitWidth + 16
                    implicitHeight: 26
                    onClicked: editorRoot.addBuiltinRequested(modelData)

                    RowLayout {
                        id: addonRow
                        anchors.centerIn: parent
                        spacing: 5

                        Rectangle {
                            implicitWidth: 14
                            implicitHeight: 14
                            radius: 7
                            color: "#30D158"

                            Label {
                                anchors.centerIn: parent
                                text: "+"
                                font.pixelSize: 11
                                font.weight: Font.Bold
                                color: "#ffffff"
                            }
                        }

                        Label {
                            text: String(modelData.label || "")
                            font.pixelSize: 11
                            color: Glass.GlassTokens.textPrimary
                        }
                    }
                }
            }
        }

        // Custom command shortcut creator (like Tahoe's Shortcut controls)
        ColumnLayout {
            visible: editorRoot.showCustomForm
            Layout.fillWidth: true
            spacing: 6

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                TextField {
                    id: labelInput
                    Layout.fillWidth: true
                    placeholderText: i18n("Label (e.g. Terminal)")
                    font.pixelSize: 11
                }

                TextField {
                    id: iconInput
                    Layout.preferredWidth: 118
                    placeholderText: i18n("Icon name")
                    text: "utilities-terminal-symbolic"
                    font.pixelSize: 11
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                TextField {
                    id: cmdInput
                    Layout.fillWidth: true
                    placeholderText: i18n("Command (e.g. konsole)")
                    font.pixelSize: 11
                }

                Glass.GlassTile {
                    shape: "pill"
                    active: editorRoot.customSize === "pill"
                    intensity: editorRoot.intensity
                    fillOpacity: editorRoot.fillOpacity
                    tintMode: editorRoot.tintMode
                    implicitWidth: 44
                    implicitHeight: 26
                    onClicked: editorRoot.customSize = (editorRoot.customSize === "pill" ? "circle" : "pill")

                    Label {
                        anchors.centerIn: parent
                        text: editorRoot.customSize === "pill" ? "2×1" : "1×1"
                        font.pixelSize: 11
                        color: editorRoot.customSize === "pill" ? "#ffffff" : Glass.GlassTokens.textPrimary
                    }
                }

                Glass.GlassTile {
                    shape: "pill"
                    active: true
                    intensity: editorRoot.intensity
                    implicitWidth: 52
                    implicitHeight: 26
                    enabled: labelInput.text.trim().length > 0 && cmdInput.text.trim().length > 0
                    onClicked: {
                        editorRoot.addCustomRequested(
                            labelInput.text.trim(),
                            iconInput.text.trim() || "utilities-terminal-symbolic",
                            cmdInput.text.trim(),
                            editorRoot.customSize
                        );
                        labelInput.text = "";
                        cmdInput.text = "";
                        editorRoot.showCustomForm = false;
                    }

                    Label {
                        anchors.centerIn: parent
                        text: i18n("Add")
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: "#ffffff"
                    }
                }
            }
        }
    }
}

