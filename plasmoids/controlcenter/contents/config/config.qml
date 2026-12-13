import QtQuick
import org.kde.plasma.configuration

ConfigModel {
    ConfigCategory {
        name: i18n("General & Services")
        icon: "configure"
        source: "config/configGeneral.qml"
    }
    ConfigCategory {
        name: i18n("Appearance & Glass")
        icon: "preferences-desktop-theme"
        source: "config/configAppearance.qml"
    }
}

