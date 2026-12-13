import QtQuick
import QtQuick.Layouts
import "shared" as Glass

Item {
    id: compactRoot

    property bool expanded: false
    property int glassIntensity: 1
    property bool showPrivacyDot: true
    property string dotCategory: "none"
    property string dotColor: "transparent"

    signal clicked()

    implicitWidth: ccPill.implicitWidth
    implicitHeight: Math.max(26, ccPill.implicitHeight)
    Layout.preferredWidth: ccPill.implicitWidth
    Layout.minimumWidth: ccPill.implicitWidth
    Layout.maximumWidth: ccPill.implicitWidth
    Layout.fillHeight: true

    Glass.GlassPill {
        id: ccPill
        anchors.centerIn: parent
        intensity: compactRoot.glassIntensity
        active: compactRoot.expanded
        horizontalPadding: 9
        verticalPadding: 4
        accessibleName: i18n("Control Center")
        onClicked: compactRoot.clicked()

        // Authentic macOS dual-slider Control Center glyph + optional Tahoe privacy dot
        Item {
            implicitWidth: 20
            implicitHeight: 16
            Layout.alignment: Qt.AlignVCenter

            readonly property color glyphColor: Glass.GlassTokens.textPrimary

            // Top slider track + right knob
            Rectangle {
                x: 1
                y: 2
                width: 15
                height: 5
                radius: 2.5
                color: "transparent"
                border.width: 1.2
                border.color: parent.glyphColor
                opacity: 0.92

                Rectangle {
                    width: 5
                    height: 5
                    radius: 2.5
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    color: parent.border.color
                }
            }

            // Bottom slider track + left knob
            Rectangle {
                x: 1
                y: 9
                width: 15
                height: 5
                radius: 2.5
                color: "transparent"
                border.width: 1.2
                border.color: parent.glyphColor
                opacity: 0.92

                Rectangle {
                    width: 5
                    height: 5
                    radius: 2.5
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    color: parent.border.color
                }
            }

            // Live Tahoe Privacy Indicator Dot (Camera green / Mic orange / Screen purple / Service blue)
            Rectangle {
                visible: compactRoot.showPrivacyDot && compactRoot.dotCategory !== "none"
                width: 6
                height: 6
                radius: 3
                anchors.right: parent.right
                anchors.top: parent.top
                color: compactRoot.dotColor
                border.width: 1
                border.color: Glass.GlassTokens.isDark ? Qt.rgba(0, 0, 0, 0.45) : Qt.rgba(1, 1, 1, 0.85)
            }
        }
    }
}

