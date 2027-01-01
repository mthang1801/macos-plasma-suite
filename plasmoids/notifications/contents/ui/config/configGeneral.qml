import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property alias cfg_use24Hour: use24HourCheck.checked
    property alias cfg_showDate: showDateCheck.checked
    property alias cfg_showWeekday: showWeekdayCheck.checked
    property alias cfg_showSeconds: showSecondsCheck.checked
    property alias cfg_showUnreadDot: showUnreadDotCheck.checked
    property alias cfg_showCalendarWidget: showCalendarCheck.checked
    property alias cfg_weekStartsMonday: weekMondayCheck.checked
    property alias cfg_showLunarCalendar: showLunarCalendarCheck.checked
    property alias cfg_showWeatherWidget: showWeatherCheck.checked
    property alias cfg_weatherLocation: weatherLocationField.text
    property string cfg_weatherUnit: "C"
    property alias cfg_showDevicesWidget: showDevicesCheck.checked
    property alias cfg_showWorldClocksWidget: showWorldClocksCheck.checked
    property alias cfg_worldClockZones: worldClockZonesField.text

    // The days the history keeps a message are stored by macosglass-agent, not by Plasma: they are
    // read from it and written only with "Apply".
    property Component historySourceComponent: Qt.createComponent(Qt.resolvedUrl("../HistorySource.qml"), configRoot)
    readonly property var history: historyLoader.item
    readonly property bool historyReady: history !== null && history.ready
    property int chosenDays: -1     // -1: as the agent has it
    property int appliedDays: -1    // sent, and not yet confirmed
    property bool refused: false
    readonly property int shownDays: chosenDays >= 0 ? chosenDays : history ? history.retentionDays : 0
    readonly property bool unsavedChanges: historyReady && chosenDays >= 0
        && chosenDays !== (appliedDays >= 0 ? appliedDays : history.retentionDays)

    function saveConfig() {
        if (!unsavedChanges) {
            return;
        }
        appliedDays = chosenDays;
        history.setRetentionDays(appliedDays, function(done) {
            if (!done) {
                configRoot.appliedDays = -1;
                configRoot.refused = true;
            }
        });
    }

    Loader {
        id: historyLoader
        sourceComponent: configRoot.historySourceComponent.status === Component.Ready
            ? configRoot.historySourceComponent : null
    }

    Connections {
        target: historyLoader.item

        function onRetentionDaysChanged() {
            if (configRoot.history.retentionDays === configRoot.appliedDays) {
                // Not a number chosen since, which is still to be written.
                if (configRoot.chosenDays === configRoot.appliedDays) {
                    configRoot.chosenDays = -1;
                }
                configRoot.appliedDays = -1;
            }
        }
    }

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Top Bar Clock Pill")
        }

        CheckBox {
            id: use24HourCheck
            Kirigami.FormData.label: i18n("Time format:")
            text: i18n("Use 24-hour clock")
        }

        CheckBox {
            id: showDateCheck
            text: i18n("Show date (month and day)")
        }

        CheckBox {
            id: showWeekdayCheck
            text: i18n("Show weekday abbreviation")
        }

        CheckBox {
            id: showSecondsCheck
            text: i18n("Show seconds")
        }

        CheckBox {
            id: showUnreadDotCheck
            Kirigami.FormData.label: i18n("Badge:")
            text: i18n("Show unread notification count pill")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Notification History")
        }

        SpinBox {
            id: historyDaysBox
            objectName: "historyDaysBox"
            Kirigami.FormData.label: i18n("Days to keep:")
            enabled: configRoot.historyReady
            from: 0
            to: 30
            onValueModified: {
                configRoot.chosenDays = value;
                configRoot.refused = false;
            }

            Binding {
                target: historyDaysBox
                property: "value"
                value: configRoot.shownDays
            }
        }

        Label {
            objectName: "historyDaysNote"
            Layout.fillWidth: true
            Layout.maximumWidth: Kirigami.Units.gridUnit * 20
            wrapMode: Text.Wrap
            font: Kirigami.Theme.smallFont
            text: !configRoot.historyReady
                ? i18n("The history needs macosglass-agent, which is not running or cannot store messages now.")
                : configRoot.refused ? i18n("macosglass-agent did not take the new number of days.")
                : configRoot.shownDays === 0 ? i18n("0 turns the history off and deletes the stored messages.")
                : i18n("Older messages are deleted. At most 5,000 are kept.")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Drawer Widgets")
        }

        CheckBox {
            id: showCalendarCheck
            Kirigami.FormData.label: i18n("Calendar:")
            text: i18n("Show Interactive Monthly Calendar widget")
        }

        CheckBox {
            id: weekMondayCheck
            enabled: showCalendarCheck.checked
            text: i18n("Start week on Monday")
        }

        CheckBox {
            id: showLunarCalendarCheck
            enabled: showCalendarCheck.checked
            text: i18n("Show Vietnamese lunar dates")
        }

        CheckBox {
            id: showWeatherCheck
            Kirigami.FormData.label: i18n("Weather:")
            text: i18n("Show Weather Summary widget")
        }

        TextField {
            id: weatherLocationField
            enabled: showWeatherCheck.checked
            Kirigami.FormData.label: i18n("City / Query:")
            placeholderText: i18n("Auto-detect location (or e.g. Ho Chi Minh)")
        }

        ComboBox {
            enabled: showWeatherCheck.checked
            Kirigami.FormData.label: i18n("Unit:")
            model: ["°C (Celsius)", "°F (Fahrenheit)"]
            currentIndex: String(configRoot.cfg_weatherUnit || "C").toUpperCase() === "F" ? 1 : 0
            onActivated: function(index) {
                configRoot.cfg_weatherUnit = index === 1 ? "F" : "C";
            }
        }

        CheckBox {
            id: showDevicesCheck
            Kirigami.FormData.label: i18n("Devices:")
            text: i18n("Show Batteries & Connected Devices widget")
        }

        CheckBox {
            id: showWorldClocksCheck
            Kirigami.FormData.label: i18n("World Clock:")
            text: i18n("Show World Clocks widget")
        }

        TextField {
            id: worldClockZonesField
            enabled: showWorldClocksCheck.checked
            Kirigami.FormData.label: i18n("Timezones:")
            placeholderText: "City=Area/Zone,..."
        }
    }
}
