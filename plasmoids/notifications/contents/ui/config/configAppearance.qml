import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_useSlideDrawer: useSlideDrawerCheck.checked
    property alias cfg_drawerWidth: drawerWidthSpinBox.value
    property alias cfg_clockFontSize: clockFontSizeSpinBox.value
    property alias cfg_enableTextShadow: textShadowCheck.checked
    property int cfg_popupOpacity: 58
    property int cfg_glassIntensity: 1
    property int cfg_glassTintMode: 0

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Clock Pill Typography")
        }

        SpinBox {
            id: clockFontSizeSpinBox
            Kirigami.FormData.label: i18n("Clock font size:")
            from: 11
            to: 20
            stepSize: 1
            textFromValue: function(value) { return value + " px"; }
        }

        CheckBox {
            id: textShadowCheck
            Kirigami.FormData.label: i18n("Contrast:")
            text: i18n("Render drop shadow behind clock text on transparent bars")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Right-Edge Liquid Glass Drawer")
        }

        CheckBox {
            id: useSlideDrawerCheck
            Kirigami.FormData.label: i18n("Drawer animation:")
            text: i18n("Slide drawer smoothly from the right screen edge on Wayland")
        }

        SpinBox {
            id: drawerWidthSpinBox
            Kirigami.FormData.label: i18n("Drawer width:")
            from: 340
            to: 440
            stepSize: 8
            textFromValue: function(value) { return value + " px"; }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Drawer glass opacity:")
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
