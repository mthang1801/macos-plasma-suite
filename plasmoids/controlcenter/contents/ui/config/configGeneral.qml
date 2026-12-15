import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_showPrivacyDot: showPrivacyDotCheckBox.checked
    property alias cfg_alwaysShowServicesPill: alwaysShowServicesCheckBox.checked
    property alias cfg_backgroundPollSeconds: pollSpinBox.value
    property alias cfg_showNowPlaying: showNowPlayingCheckBox.checked
    property alias cfg_showDisplaySlider: showDisplayCheckBox.checked
    property alias cfg_showSoundSlider: showSoundCheckBox.checked
    property alias cfg_showGlassSlider: showGlassCheckBox.checked
    property string cfg_controlsJson: ""

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("System Services & Privacy Indicator")
        }

        CheckBox {
            id: showPrivacyDotCheckBox
            Kirigami.FormData.label: i18n("Panel privacy dot:")
            text: i18n("Show live dot on top bar icon (Green: Camera, Orange: Mic, Purple: Screen, Blue: Service)")
        }

        CheckBox {
            id: alwaysShowServicesCheckBox
            Kirigami.FormData.label: i18n("Services pill:")
            text: i18n("Always show the System Services pill at top of Control Center")
        }

        SpinBox {
            id: pollSpinBox
            Kirigami.FormData.label: i18n("Background check interval:")
            enabled: showPrivacyDotCheckBox.checked
            from: 0
            to: 30
            stepSize: 1
            textFromValue: function(value) {
                return value === 0 ? i18n("Popup open only") : i18n("%1 s", value);
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Sections")
        }

        CheckBox {
            id: showNowPlayingCheckBox
            Kirigami.FormData.label: i18n("Hero cards:")
            text: i18n("Show 2×2 Now Playing media card next to Focus & Wi-Fi")
        }

        CheckBox {
            id: showDisplayCheckBox
            text: i18n("Show Display brightness capsule slider")
        }

        CheckBox {
            id: showSoundCheckBox
            text: i18n("Show Sound volume capsule slider & output selector")
        }

        CheckBox {
            id: showGlassCheckBox
            text: i18n("Show macOS 27 Liquid Glass suite sync slider")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Custom Grid Controls")
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Controls grid:")
            spacing: 8

            Label {
                text: configRoot.cfg_controlsJson.length > 0
                    ? i18n("Customized via Edit Controls")
                    : i18n("Using Tahoe default layout")
                opacity: 0.78
            }

            Button {
                text: i18n("Reset Defaults")
                enabled: configRoot.cfg_controlsJson.length > 0
                onClicked: configRoot.cfg_controlsJson = ""
            }
        }
    }
}

