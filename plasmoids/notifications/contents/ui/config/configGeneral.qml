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
    property alias cfg_showWeatherWidget: showWeatherCheck.checked
    property alias cfg_weatherLocation: weatherLocationField.text
    property string cfg_weatherUnit: "C"
    property alias cfg_showDevicesWidget: showDevicesCheck.checked
    property alias cfg_showWorldClocksWidget: showWorldClocksCheck.checked
    property alias cfg_worldClockZones: worldClockZonesField.text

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
