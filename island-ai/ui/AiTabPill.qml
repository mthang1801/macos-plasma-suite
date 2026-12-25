import QtQuick

// The selected AI tab. The Island's tile is always glossy and see-through, so
// this lies over it and is opaque, as in the drawing.
Item {
    id: pill
    property bool dark: false
    property bool hovered: false
    AiTheme { id: theme; dark: pill.dark }

    // The 1 px of light under the pill.
    Rectangle {
        objectName: "aiTabPillShine"
        y: 1
        width: parent.width
        height: parent.height
        radius: height / 2
        color: Qt.rgba(1, 1, 1, pill.dark ? 0.28 : 0.56)
    }
    Rectangle {
        objectName: "aiTabPillFace"
        anchors.fill: parent
        radius: height / 2
        color: theme.tabAI

        // The tile's sheen under the pointer, which the pill hides.
        Rectangle {
            anchors.fill: parent
            radius: parent.radius
            visible: pill.hovered
            color: Qt.rgba(1, 1, 1, 0.12)
        }
    }
    Row {
        anchors.centerIn: parent
        spacing: 4
        AiGlyph {
            anchors.verticalCenter: parent.verticalCenter
            name: "wand"
            width: 16
            color: theme.tabInk
        }
        Text {
            objectName: "aiTabPillText"
            text: "AI"
            color: theme.tabInk
            font.family: theme.sansFamily
            font.pixelSize: 12
            font.weight: Font.DemiBold
            lineHeight: 18
            lineHeightMode: Text.FixedHeight
            // The tile is already named for screen readers.
            Accessible.ignored: true
        }
    }
}
