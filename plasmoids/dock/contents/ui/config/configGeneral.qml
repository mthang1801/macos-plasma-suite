import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_showLaunchpad: showLaunchpadCheckBox.checked
    property alias cfg_launchpadCommand: launchpadCmdField.text
    property alias cfg_showDownloads: showDownloadsCheckBox.checked
    property alias cfg_showTrash: showTrashCheckBox.checked
    property alias cfg_showSeparators: showSeparatorsCheckBox.checked
    property alias cfg_showTooltips: showTooltipsCheckBox.checked
    property alias cfg_onlyCurrentScreen: onlyScreenCheckBox.checked
    property alias cfg_onlyCurrentDesktop: onlyDesktopCheckBox.checked
    property alias cfg_hoverWindowSwitcher: hoverSwitcherCheckBox.checked
    property int cfg_clickGroupedAction: 0
    property var cfg_launchers: []

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Dock Utilities")
        }

        CheckBox {
            id: showLaunchpadCheckBox
            Kirigami.FormData.label: i18n("Left utility:")
            text: i18n("Show built-in AppGrid / Launchpad button")
        }

        TextField {
            id: launchpadCmdField
            Kirigami.FormData.label: i18n("Launcher command:")
            enabled: showLaunchpadCheckBox.checked
            Layout.fillWidth: true
            placeholderText: "qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.activateLauncherMenu"
        }

        CheckBox {
            id: showDownloadsCheckBox
            Kirigami.FormData.label: i18n("Right utilities:")
            text: i18n("Show Downloads folder shortcut")
        }

        CheckBox {
            id: showTrashCheckBox
            text: i18n("Show live Trash icon")
        }

        CheckBox {
            id: showSeparatorsCheckBox
            text: i18n("Show vertical dividers between pinned apps, running windows, and utilities")
        }

        CheckBox {
            id: showTooltipsCheckBox
            text: i18n("Show floating Liquid Glass tooltips on hover")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Tasks & Windows")
        }

        CheckBox {
            id: onlyScreenCheckBox
            Kirigami.FormData.label: i18n("Filtering:")
            text: i18n("Show only windows from current screen")
        }

        CheckBox {
            id: onlyDesktopCheckBox
            text: i18n("Show only windows from current virtual desktop")
        }

        CheckBox {
            id: hoverSwitcherCheckBox
            text: i18n("Show floating window switcher when hovering multi-window icons")
        }

        ComboBox {
            id: groupedClickCombo
            Kirigami.FormData.label: i18n("Click grouped app:")
            model: [
                i18n("Switch to next open window (cycle)"),
                i18n("Open App Exposé / Present Windows"),
                i18n("Show floating Window Switcher")
            ]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_clickGroupedAction))
            onActivated: function(index) {
                configRoot.cfg_clickGroupedAction = index;
            }
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Pinned Launchers")
        }

        RowLayout {
            Kirigami.FormData.label: i18n("Pinned apps:")
            spacing: 8

            Label {
                text: i18n("%1 pinned (manage via right-click on dock icons)",
                    configRoot.cfg_launchers ? configRoot.cfg_launchers.length : 0)
                opacity: 0.78
            }

            Button {
                text: i18n("Reset to Detected Defaults")
                enabled: configRoot.cfg_launchers && configRoot.cfg_launchers.length > 0
                onClicked: configRoot.cfg_launchers = []
            }
        }
    }
}

