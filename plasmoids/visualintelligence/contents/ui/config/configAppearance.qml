import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_showGlowBorder: glowBorderCheck.checked
    property alias cfg_showPanelLabel: showLabelCheck.checked
    property int cfg_popupOpacity: 56
    property int cfg_glassIntensity: 1
    property int cfg_glassTintMode: 0

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Top Bar & Overlay Style")
        }

        CheckBox {
            id: showLabelCheck
            Kirigami.FormData.label: i18n("Top Bar pill:")
            text: i18n("Show compact \"Visual\" label beside the Lens icon")
        }

        CheckBox {
            id: glowBorderCheck
            Kirigami.FormData.label: i18n("Capture edge glow:")
            text: i18n("Animate luminous Liquid Glass perimeter glow while selecting a region")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Result Sheet Liquid Glass")
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Sheet glass opacity:")
            Layout.fillWidth: true
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 18
                to: 85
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
