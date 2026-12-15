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
    property alias cfg_showPanelBackground: showPanelBackgroundCheckBox.checked
    property alias cfg_showPanelBorder: showPanelBorderCheckBox.checked
    property int cfg_panelHeight: 0
    property int lastCustomPanelHeight: 38
    property int cfg_glassTintMode: 0
    property int cfg_panelOpacity: 18
    property int cfg_menuOpacity: 34
    property int cfg_glassIntensity: 1

    onCfg_panelHeightChanged: {
        if (cfg_panelHeight >= 24) {
            lastCustomPanelHeight = cfg_panelHeight;
        }
    }

    function applySizePreset(panelPx, fontPx, spacingPx) {
        configRoot.cfg_panelHeight = panelPx;
        configRoot.cfg_barFontSize = fontPx;
        configRoot.cfg_menuItemSpacing = spacingPx;
    }

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Top Bar Size & Typography")
        }

        Flow {
            Kirigami.FormData.label: i18n("Size preset:")
            Layout.fillWidth: true
            spacing: 6

            Button {
                text: i18n("Auto")
                highlighted: configRoot.cfg_panelHeight === 0 && configRoot.cfg_barFontSize === 13 && configRoot.cfg_menuItemSpacing === 2
                onClicked: configRoot.applySizePreset(0, 13, 2)
            }
            Button {
                text: i18n("Compact 28")
                highlighted: configRoot.cfg_panelHeight === 28 && configRoot.cfg_barFontSize === 12
                onClicked: configRoot.applySizePreset(28, 12, 1)
            }
            Button {
                text: i18n("Standard 34")
                highlighted: configRoot.cfg_panelHeight === 34 && configRoot.cfg_barFontSize === 13
                onClicked: configRoot.applySizePreset(34, 13, 2)
            }
            Button {
                text: i18n("Large 40")
                highlighted: configRoot.cfg_panelHeight === 40 && configRoot.cfg_barFontSize === 15
                onClicked: configRoot.applySizePreset(40, 15, 4)
            }
            Button {
                text: i18n("XL 46")
                highlighted: configRoot.cfg_panelHeight === 46 && configRoot.cfg_barFontSize === 17
                onClicked: configRoot.applySizePreset(46, 17, 5)
            }
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Top Panel height:")
            Layout.fillWidth: true
            spacing: 8

            CheckBox {
                id: overrideHeightCheckBox
                text: i18n("Override Top Panel height")
                checked: configRoot.cfg_panelHeight >= 24
                onToggled: configRoot.cfg_panelHeight = checked ? configRoot.lastCustomPanelHeight : 0
            }

            SpinBox {
                id: panelHeightSpinBox
                enabled: configRoot.cfg_panelHeight >= 24
                from: 24
                to: 56
                stepSize: 2
                value: configRoot.cfg_panelHeight >= 24 ? configRoot.cfg_panelHeight : configRoot.lastCustomPanelHeight
                textFromValue: function(value) {
                    return value + " px";
                }
                onValueModified: {
                    configRoot.lastCustomPanelHeight = value;
                    configRoot.cfg_panelHeight = value;
                }
            }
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
            to: 22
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
            to: 14
            stepSize: 1
            textFromValue: function(value) {
                return value + " px";
            }
        }

        CheckBox {
            id: textShadowCheckBox
            Kirigami.FormData.label: i18n("Label readability:")
            text: i18n("Subtle contrast shadow behind top bar labels and logo")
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
            Kirigami.FormData.label: i18n("Liquid Glass & Menu Bar Background")
        }

        CheckBox {
            id: panelGlassCheckBox
            Kirigami.FormData.label: i18n("Panel background:")
            text: i18n("Control parent Top Panel background & transparency")
        }

        CheckBox {
            id: showPanelBackgroundCheckBox
            enabled: panelGlassCheckBox.checked
            text: i18n("Show menu bar background (uncheck for fully transparent macOS Tahoe style)")
        }

        CheckBox {
            id: showPanelBorderCheckBox
            enabled: panelGlassCheckBox.checked && showPanelBackgroundCheckBox.checked
            text: i18n("Show 1px bottom border hairline")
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
            enabled: panelGlassCheckBox.checked && showPanelBackgroundCheckBox.checked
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
