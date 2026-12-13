import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property int cfg_backdropMode: 0
    property int cfg_glassTintMode: 0
    property int cfg_glassOpacity: 8
    property int cfg_glassIntensity: 1
    property alias cfg_iconSize: iconSizeSpinBox.value
    property alias cfg_iconSpacing: iconSpacingSpinBox.value
    property alias cfg_enableMagnification: magnificationCheckBox.checked
    property alias cfg_magnificationScale: magnificationScaleSpinBox.value
    property alias cfg_enableHoverBounce: hoverBounceCheckBox.checked
    property alias cfg_cornerRadius: cornerRadiusSpinBox.value

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Liquid Glass Dock Backdrop")
        }

        ComboBox {
            id: backdropModeCombo
            Kirigami.FormData.label: i18n("Backdrop mode:")
            model: [
                i18n("Real KWin Blur Pill (Panel Glass)"),
                i18n("Pop-Out Glass Capsule (Icons rise above top edge)")
            ]
            currentIndex: Math.max(0, Math.min(1, configRoot.cfg_backdropMode))
            onActivated: function(index) {
                configRoot.cfg_backdropMode = index;
            }
        }

        Label {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            font.pixelSize: 11
            opacity: 0.72
            text: configRoot.cfg_backdropMode === 0
                ? i18n("Real KWin Blur Pill hooks into Plasma's bottom panel for native KWin backdrop blur behind the floating dock.")
                : i18n("Pop-Out Glass Capsule hides the outer Plasma panel frame so hovered icons rise cleanly above the glass shelf.")
        }

        ComboBox {
            id: tintModeCombo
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

        RowLayout {
            Kirigami.FormData.label: i18n("Dock glass opacity:")
            Layout.fillWidth: true
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 0
                to: 70
                stepSize: 1
                value: configRoot.cfg_glassOpacity
                onMoved: configRoot.cfg_glassOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_glassOpacity + "%"
            }
        }

        ComboBox {
            id: intensityCombo
            Kirigami.FormData.label: i18n("Specular & glow intensity:")
            model: [i18n("Subtle"), i18n("Balanced"), i18n("Vivid")]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_glassIntensity))
            onActivated: function(index) {
                configRoot.cfg_glassIntensity = index;
            }
        }

        SpinBox {
            id: cornerRadiusSpinBox
            Kirigami.FormData.label: i18n("Corner radius:")
            from: 12
            to: 28
            stepSize: 1
            textFromValue: function(value) {
                return value + " px";
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Icons & Magnification")
        }

        SpinBox {
            id: iconSizeSpinBox
            Kirigami.FormData.label: i18n("Base icon size:")
            from: 32
            to: 64
            stepSize: 2
            textFromValue: function(value) {
                return value + " px";
            }
        }

        SpinBox {
            id: iconSpacingSpinBox
            Kirigami.FormData.label: i18n("Icon spacing:")
            from: 2
            to: 14
            stepSize: 1
            textFromValue: function(value) {
                return value + " px";
            }
        }

        CheckBox {
            id: magnificationCheckBox
            Kirigami.FormData.label: i18n("Parabolic hover zoom:")
            text: i18n("Magnify icons smoothly along a macOS cosine curve")
        }

        SpinBox {
            id: magnificationScaleSpinBox
            Kirigami.FormData.label: i18n("Zoom factor:")
            enabled: magnificationCheckBox.checked
            from: 110
            to: 165
            stepSize: 2
            textFromValue: function(value) {
                return value + "%";
            }
        }

        CheckBox {
            id: hoverBounceCheckBox
            Kirigami.FormData.label: i18n("Hover bounce:")
            text: i18n("Add a playful elastic hop when entering an icon")
        }
    }
}

