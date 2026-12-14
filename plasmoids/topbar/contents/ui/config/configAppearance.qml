import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_showAppIcon: showAppIconCheckBox.checked
    property alias cfg_barFontSize: barFontSizeSpinBox.value
    property alias cfg_maxAppNameWidth: maxWidthSpinBox.value
    property alias cfg_menuItemSpacing: menuItemSpacingSpinBox.value
    property alias cfg_popupWidth: popupWidthSpinBox.value
    property alias cfg_showMenuIcons: showIconsCheckBox.checked
    property alias cfg_showMenuShortcuts: showShortcutsCheckBox.checked
    property alias cfg_enableTextShadow: textShadowCheckBox.checked
    property int cfg_shortcutStyle: 0
    property alias cfg_enablePanelGlass: panelGlassCheckBox.checked
    property int cfg_glassTintMode: 0
    property int cfg_panelOpacity: 18
    property int cfg_menuOpacity: 34
    property int cfg_glassIntensity: 1

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Top Bar Layout & Typography")
        }

        CheckBox {
            id: showAppIconCheckBox
            Kirigami.FormData.label: i18n("App icon:")
            text: i18n("Show application icon next to active app name")
        }

        SpinBox {
            id: barFontSizeSpinBox
            Kirigami.FormData.label: i18n("Top bar font size:")
            from: 11
            to: 16
            stepSize: 1
            textFromValue: function(value) {
                return value + " px";
            }
        }

        SpinBox {
            id: maxWidthSpinBox
            Kirigami.FormData.label: i18n("Max app name width:")
            from: 100
            to: 480
            stepSize: 10
            textFromValue: function(value) {
                return value + " px";
            }
        }

        SpinBox {
            id: menuItemSpacingSpinBox
            Kirigami.FormData.label: i18n("Pill spacing:")
            from: 0
            to: 10
            stepSize: 1
            textFromValue: function(value) {
                return value + " px";
            }
        }

        CheckBox {
            id: textShadowCheckBox
            Kirigami.FormData.label: i18n("Label readability:")
            text: i18n("Subtle contrast shadow behind top bar labels")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Dropdown Menus")
        }

        SpinBox {
            id: popupWidthSpinBox
            Kirigami.FormData.label: i18n("Menu popup width:")
            from: 200
            to: 380
            stepSize: 8
            textFromValue: function(value) {
                return value + " px";
            }
        }

        CheckBox {
            id: showIconsCheckBox
            Kirigami.FormData.label: i18n("Menu rows:")
            text: i18n("Show icons in dropdown menu items")
        }

        CheckBox {
            id: showShortcutsCheckBox
            text: i18n("Show keyboard shortcut hints in dropdown menus")
        }

        ComboBox {
            id: shortcutStyleCombo
            Kirigami.FormData.label: i18n("Shortcut format:")
            enabled: showShortcutsCheckBox.checked
            model: [
                i18n("Standard (Ctrl+Shift+T)"),
                i18n("macOS Symbols (⌃⇧T)")
            ]
            currentIndex: Math.max(0, Math.min(1, configRoot.cfg_shortcutStyle))
            onActivated: function(index) {
                configRoot.cfg_shortcutStyle = index;
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Liquid Glass")
        }

        CheckBox {
            id: panelGlassCheckBox
            Kirigami.FormData.label: i18n("Panel background:")
            text: i18n("Apply Liquid Glass transparency to parent Top Panel")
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
            Kirigami.FormData.label: i18n("Top Panel opacity:")
            Layout.fillWidth: true
            enabled: panelGlassCheckBox.checked
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 0
                to: 70
                stepSize: 1
                value: configRoot.cfg_panelOpacity
                onMoved: configRoot.cfg_panelOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_panelOpacity + "%"
            }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Dropdown menu opacity:")
            Layout.fillWidth: true
            spacing: 8

            Slider {
                Layout.fillWidth: true
                from: 10
                to: 80
                stepSize: 1
                value: configRoot.cfg_menuOpacity
                onMoved: configRoot.cfg_menuOpacity = Math.round(value)
            }

            Label {
                Layout.minimumWidth: 38
                horizontalAlignment: Text.AlignRight
                text: configRoot.cfg_menuOpacity + "%"
            }
        }

        ComboBox {
            id: glassIntensityCombo
            Kirigami.FormData.label: i18n("Specular intensity:")
            model: [i18n("Subtle"), i18n("Balanced"), i18n("Vivid")]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_glassIntensity))
            onActivated: function(index) {
                configRoot.cfg_glassIntensity = index;
            }
        }
    }
}
