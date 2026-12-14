import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property string cfg_logoIcon: "start-here-kde-symbolic"
    property alias cfg_customLogoIcon: customLogoField.text
    property alias cfg_filterByScreen: filterByScreenCheckBox.checked
    property alias cfg_keepLastScreenWindow: keepLastScreenWindowCheckBox.checked
    property alias cfg_dimInactiveScreen: dimInactiveScreenCheckBox.checked
    property alias cfg_desktopFallbackLabel: fallbackLabelField.text
    property alias cfg_hoverSwitchMenus: hoverSwitchCheckBox.checked
    property alias cfg_showAppMenuBar: showAppMenuBarCheckBox.checked
    property alias cfg_showFallbackMenu: showFallbackMenuCheckBox.checked
    property alias cfg_showFallbackNotice: showFallbackNoticeCheckBox.checked
    property alias cfg_enableDesktopMenu: enableDesktopMenuCheckBox.checked
    property alias cfg_maxTopMenus: maxTopMenusSpinBox.value
    property alias cfg_showPowerActions: showPowerActionsCheckBox.checked

    readonly property var logoPresets: [
        { label: i18n("KDE Symbolic"), value: "start-here-kde-symbolic" },
        { label: i18n("Plasma Symbolic"), value: "start-here-kde-plasma-symbolic" },
        { label: i18n("Fedora Logo"), value: "fedora-logo-icon" },
        { label: i18n("Generic Symbolic"), value: "start-here-symbolic" }
    ]

    readonly property string previewLogoIcon: {
        const custom = String(cfg_customLogoIcon || "").trim();
        return custom.length > 0 ? custom : cfg_logoIcon;
    }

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

        RowLayout {
            Kirigami.FormData.label: i18n("Logo preset:")
            Layout.fillWidth: true
            spacing: 8

            ComboBox {
                id: logoPresetCombo
                Layout.fillWidth: true
                textRole: "label"
                model: configRoot.logoPresets
                currentIndex: configRoot.findLogoPresetIndex(configRoot.cfg_logoIcon)
                onActivated: function(index) {
                    configRoot.cfg_logoIcon = configRoot.logoPresets[index].value;
                }
            }

            Kirigami.Icon {
                implicitWidth: 20
                implicitHeight: 20
                source: configRoot.previewLogoIcon
                isMask: configRoot.previewLogoIcon.endsWith("-symbolic")
                Layout.alignment: Qt.AlignVCenter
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
            Kirigami.FormData.label: i18n("Multi-Monitor & Window Tracking")
        }

        CheckBox {
            id: filterByScreenCheckBox
            Kirigami.FormData.label: i18n("Screen isolation:")
            text: i18n("Only manage applications on this screen")
        }

        CheckBox {
            id: keepLastScreenWindowCheckBox
            enabled: filterByScreenCheckBox.checked
            text: i18n("Keep last visible app on this screen when another screen is focused")
        }

        CheckBox {
            id: dimInactiveScreenCheckBox
            enabled: filterByScreenCheckBox.checked
            text: i18n("Dim app name and menus when this screen is inactive")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Menus")
        }

        TextField {
            id: fallbackLabelField
            Kirigami.FormData.label: i18n("Desktop fallback label:")
            placeholderText: "Desktop"
        }

        CheckBox {
            id: hoverSwitchCheckBox
            Kirigami.FormData.label: i18n("Menu interaction:")
            text: i18n("Switch menu smoothly when hovering between Logo and App pills")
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

        CheckBox {
            id: showFallbackNoticeCheckBox
            enabled: showAppMenuBarCheckBox.checked && showFallbackMenuCheckBox.checked
            text: i18n("Show Smart Fallback info notice in Help menu")
        }

        CheckBox {
            id: enableDesktopMenuCheckBox
            enabled: showAppMenuBarCheckBox.checked
            text: i18n("Show Finder-style File / Go / Window / Help when Desktop is focused")
        }

        SpinBox {
            id: maxTopMenusSpinBox
            Kirigami.FormData.label: i18n("Max top-level menus:")
            enabled: showAppMenuBarCheckBox.checked
            from: 3
            to: 14
            stepSize: 1
        }

        CheckBox {
            id: showPowerActionsCheckBox
            Kirigami.FormData.label: i18n("System menu:")
            text: i18n("Show Sleep, Restart and Shut Down in System menu")
        }
    }
}
