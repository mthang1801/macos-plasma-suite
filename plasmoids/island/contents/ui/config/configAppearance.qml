import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property int cfg_pillStyle: 0
    property int cfg_expandStyle: 0
    property alias cfg_animateVisualizer: visualizerCheckBox.checked
    property alias cfg_popupWidth: popupWidthSpinBox.value
    property int cfg_popupOpacity: 36
    property int cfg_glassIntensity: 1
    property int cfg_glassTintMode: 0

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Dynamic Island Pill")
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Pill style:")
            model: [
                i18n("Dynamic Obsidian Glass (macOS 27 capsule)"),
                i18n("Liquid Frosted Glass (match panel theme)")
            ]
            currentIndex: Math.max(0, Math.min(1, configRoot.cfg_pillStyle))
            onActivated: function(index) {
                configRoot.cfg_pillStyle = index;
            }
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Expand style:")
            model: [
                i18n("Monolithic Morph (iPhone / macOS 27 single-body)"),
                i18n("Classic Detached Blur Popup")
            ]
            currentIndex: Math.max(0, Math.min(1, configRoot.cfg_expandStyle))
            onActivated: function(index) {
                configRoot.cfg_expandStyle = index;
            }
        }

        CheckBox {
            id: visualizerCheckBox
            Kirigami.FormData.label: i18n("Live animation:")
            text: i18n("Animate mini equalizer bars during music playback")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Expanded Liquid Glass Popup")
        }

        SpinBox {
            id: popupWidthSpinBox
            Kirigami.FormData.label: i18n("Popup width:")
            from: 300
            to: 440
            stepSize: 8
            textFromValue: function(value) { return value + " px"; }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Popup opacity:")
            Layout.fillWidth: true
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 10
                to: 80
                stepSize: 1
                value: configRoot.cfg_popupOpacity
                onMoved: configRoot.cfg_popupOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_popupOpacity + "%"
            }
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Glass tint mode:")
            model: [
                i18n("Auto (Follow Theme)"),
                i18n("Clear Neutral"),
                i18n("Dark Smoked"),
                i18n("Light Frosted")
            ]
            currentIndex: Math.max(0, Math.min(3, configRoot.cfg_glassTintMode))
            onActivated: function(index) {
                configRoot.cfg_glassTintMode = index;
            }
        }

        ComboBox {
            Kirigami.FormData.label: i18n("Specular intensity:")
            model: [i18n("Subtle"), i18n("Balanced"), i18n("Vivid")]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_glassIntensity))
            onActivated: function(index) {
                configRoot.cfg_glassIntensity = index;
            }
        }
    }
}

