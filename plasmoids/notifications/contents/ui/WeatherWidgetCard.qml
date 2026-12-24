import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassSurface {
    id: weatherCard

    property var weatherData: ({ ok: false, loading: true, location: "", condition: "", icon: "weather-few-clouds", unit: "C" })
    property int glassIntensity: 1

    signal refreshRequested()

    readonly property bool hasValidData: weatherData && weatherData.ok === true
    readonly property string unitSuffix: "°" + (weatherData && weatherData.unit ? String(weatherData.unit) : "C")

    intensity: glassIntensity
    fillOpacity: Glass.GlassTokens.isDark ? 0.24 : 0.34
    radius: 18
    enablePointerSheen: false

    implicitHeight: Math.round(mainRow.implicitHeight + 24)

    RowLayout {
        id: mainRow
        anchors.fill: parent
        anchors.margins: 12
        spacing: 10

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2

            RowLayout {
                Layout.fillWidth: true
                spacing: 4

                Label {
                    Layout.fillWidth: true
                    text: (weatherData && weatherData.location && String(weatherData.location).length > 0)
                        ? String(weatherData.location)
                        : i18n("Weather")
                    textFormat: Text.PlainText
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                }
            }

            Label {
                text: weatherCard.hasValidData
                    ? (String(weatherData.temp) + "°")
                    : (weatherData && weatherData.loading ? "…" : "--°")
                font.pixelSize: 28
                font.weight: Font.Light
                color: Glass.GlassTokens.textPrimary
            }

            Label {
                Layout.fillWidth: true
                text: (weatherData && weatherData.condition)
                    ? String(weatherData.condition)
                    : i18n("Unavailable")
                textFormat: Text.PlainText
                font.pixelSize: 11
                color: Glass.GlassTokens.textSecondary
                elide: Text.ElideRight
            }
        }

        ColumnLayout {
            Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
            spacing: 4

            RowLayout {
                Layout.alignment: Qt.AlignRight
                spacing: 6

                Kirigami.Icon {
                    Layout.preferredWidth: 34
                    Layout.preferredHeight: 34
                    source: (weatherData && weatherData.icon) ? String(weatherData.icon) : "weather-few-clouds"
                }

                Rectangle {
                    implicitWidth: 22
                    implicitHeight: 22
                    radius: 11
                    color: refreshMouse.containsMouse
                        ? Glass.GlassTokens.pillHoverFill(weatherCard.glassIntensity)
                        : "transparent"

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 13
                        height: 13
                        source: "view-refresh-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textMuted
                    }

                    MouseArea {
                        id: refreshMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: weatherCard.refreshRequested()
                    }
                }
            }

            Label {
                Layout.alignment: Qt.AlignRight
                visible: weatherCard.hasValidData
                text: i18n("H:%1°  L:%2°", weatherData.high, weatherData.low)
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.textSecondary
            }

            Label {
                Layout.alignment: Qt.AlignRight
                visible: weatherCard.hasValidData
                text: i18n("Feels %1%2 · %3%", weatherData.feelsLike, weatherCard.unitSuffix, weatherData.humidity)
                font.pixelSize: 10
                color: Glass.GlassTokens.textMuted
            }
        }
    }
}
