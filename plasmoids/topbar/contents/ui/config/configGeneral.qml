import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property string cfg_logoIcon: "start-here-kde-symbolic"
    property alias cfg_customLogoIcon: customLogoField.text
    property alias cfg_desktopFallbackLabel: fallbackLabelField.text
    property alias cfg_maxAppNameWidth: maxWidthSpinBox.value
    property alias cfg_hoverSwitchMenus: hoverSwitchCheckBox.checked
    property alias cfg_showMenuIcons: showIconsCheckBox.checked
    property alias cfg_showAppMenuBar: showAppMenuBarCheckBox.checked
    property alias cfg_showFallbackMenu: showFallbackMenuCheckBox.checked
    property alias cfg_maxTopMenus: maxTopMenusSpinBox.value
    property int cfg_glassIntensity: 1
    property alias cfg_enablePanelGlass: panelGlassCheckBox.checked
    property int cfg_panelOpacity: 18
    property int cfg_menuOpacity: 34
    property int cfg_glassTintMode: 0

    readonly property var logoPresets: [
        { label: i18n("KDE Symbolic"), value: "start-here-kde-symbolic" },
        { label: i18n("Plasma Symbolic"), value: "start-here-kde-plasma-symbolic" },
        { label: i18n("Fedora Logo"), value: "fedora-logo-icon" },
        { label: i18n("Generic Symbolic"), value: "start-here-symbolic" }
    ]

    function findLogoPresetIndex(iconValue) {
        for (let i = 0; i < logoPresets.length; ++i) {
            if (logoPresets[i].value === iconValue) {
                return i;
            }
        }
        return 0;
    }

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("System Logo")
        }

        ComboBox {
            id: logoPresetCombo
            Kirigami.FormData.label: i18n("Logo preset:")
            textRole: "label"
            model: configRoot.logoPresets
            currentIndex: configRoot.findLogoPresetIndex(configRoot.cfg_logoIcon)
            onActivated: function(index) {
                configRoot.cfg_logoIcon = configRoot.logoPresets[index].value;
            }
        }

        TextField {
            id: customLogoField
            Kirigami.FormData.label: i18n("Custom icon override:")
            placeholderText: i18n("Icon name or file path (leave empty for preset)")
            Layout.fillWidth: true
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Top Bar & Menus")
        }

        TextField {
            id: fallbackLabelField
            Kirigami.FormData.label: i18n("Desktop fallback label:")
            placeholderText: "Desktop"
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

        CheckBox {
            id: hoverSwitchCheckBox
            Kirigami.FormData.label: i18n("Menu interaction:")
            text: i18n("Switch menu smoothly when hovering between Logo and App pills")
        }

        CheckBox {
            id: showIconsCheckBox
            text: i18n("Show icons in dropdown menu items")
        }

        CheckBox {
            id: showAppMenuBarCheckBox
            Kirigami.FormData.label: i18n("Global App Menu:")
            text: i18n("Show unified File / Edit / View menus on the top bar")
        }

        CheckBox {
            id: showFallbackMenuCheckBox
            enabled: showAppMenuBarCheckBox.checked
            text: i18n("Show Smart Fallback (File / Window / Help) for non-DBusMenu apps")
        }

        SpinBox {
            id: maxTopMenusSpinBox
            Kirigami.FormData.label: i18n("Max top-level menus:")
            enabled: showAppMenuBarCheckBox.checked
            from: 3
            to: 14
            stepSize: 1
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
