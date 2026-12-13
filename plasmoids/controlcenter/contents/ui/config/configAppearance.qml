import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property int cfg_backdropMode: 0
    property int cfg_glassTintMode: 0
    property int cfg_tileOpacity: 32
    property int cfg_sheetOpacity: 14
    property int cfg_glassIntensity: 1
    property alias cfg_popupWidth: popupWidthSpinBox.value

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("macOS 26 Tahoe Backdrop")
        }

        ComboBox {
            id: backdropModeCombo
            Kirigami.FormData.label: i18n("Popup style:")
            model: [
                i18n("Tahoe Floating Bubbles (No outer blur box)"),
                i18n("Frosted Blur Sheet (KWin Blur behind tiles)")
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
                ? i18n("Floating Bubbles keeps the gaps between circles and pills transparent like the macOS 26 Tahoe Control Center.")
                : i18n("Frosted Blur Sheet places a translucent KWin-blurred glass container behind the floating tiles.")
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
            Kirigami.FormData.label: i18n("Tile / pill opacity:")
            Layout.fillWidth: true
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 10
                to: 80
                stepSize: 1
                value: configRoot.cfg_tileOpacity
                onMoved: configRoot.cfg_tileOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_tileOpacity + "%"
            }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Outer sheet opacity:")
            Layout.fillWidth: true
            enabled: configRoot.cfg_backdropMode === 1
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 0
                to: 60
                stepSize: 1
                value: configRoot.cfg_sheetOpacity
                onMoved: configRoot.cfg_sheetOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_sheetOpacity + "%"
            }
        }

        ComboBox {
            id: glassIntensityCombo
            Kirigami.FormData.label: i18n("Specular & glow intensity:")
            model: [i18n("Subtle"), i18n("Balanced"), i18n("Vivid")]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_glassIntensity))
            onActivated: function(index) {
                configRoot.cfg_glassIntensity = index;
            }
        }

        SpinBox {
            id: popupWidthSpinBox
            Kirigami.FormData.label: i18n("Popup width:")
            from: 316
            to: 420
            stepSize: 8
            textFromValue: function(value) {
                return value + " px";
            }
        }
    }
}

