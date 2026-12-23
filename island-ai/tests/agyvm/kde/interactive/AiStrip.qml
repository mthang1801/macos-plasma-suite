import QtQuick

// A line of news with what can be done about it. "info" is one row; "warning"
// and "error" wrap their text and put the actions under it.
Rectangle {
    id: strip
    objectName: "aiNoticeStrip"

    required property AiTheme theme
    property string kind: "info"
    property string text
    property string textObjectName: "aiStripText"
    // [{ text, primary, danger, run }]
    property var actions: []
    readonly property var actionList: actions && actions.length ? actions : []
    readonly property int actionCount: actionList.length

    function containsItem(item) {
        for (let p = item; p; p = p.parent) {
            if (p === strip)
                return true
        }
        return false
    }

    readonly property bool oneRow: kind === "info"
    readonly property color ink: kind === "error" ? theme.error : kind === "warning" ? theme.warning : theme.text

    color: kind === "error" ? theme.errTint : kind === "warning" ? theme.warnTint : theme.bubble
    radius: theme.radius
    implicitHeight: oneRow ? theme.control + 8
        : 24 + words.height + (actionList.length > 0 ? 4 + theme.control : 0)

    // State is never shown by colour alone.
    AiGlyph {
        objectName: "aiStripIcon"
        visible: !strip.oneRow
        x: 12
        y: 16
        width: strip.theme.icon
        name: strip.kind === "error" ? "error" : "warning"
        color: strip.ink
    }

    Text {
        id: words
        objectName: strip.textObjectName
        readonly property real room: Math.max(0, (strip.oneRow ? buttons.x - 4 : strip.width - 12) - x)
        x: strip.oneRow ? 8 : 36
        y: strip.oneRow ? Math.round((strip.height - height) / 2) : 12
        width: Math.min(Math.ceil(implicitWidth), room)
        text: strip.text
        textFormat: Text.PlainText
        wrapMode: strip.oneRow ? Text.NoWrap : Text.Wrap
        elide: strip.oneRow ? Text.ElideRight : Text.ElideNone
        font.family: strip.theme.sansFamily
        font.pixelSize: strip.oneRow ? strip.theme.metaSize : strip.theme.labelSize
        font.weight: Font.Medium
        lineHeightMode: Text.FixedHeight
        lineHeight: strip.oneRow ? strip.theme.metaLine : strip.theme.labelLine
        color: strip.ink
    }

    Row {
        id: buttons
        x: strip.width - width - (strip.oneRow ? 8 : 12)
        y: strip.oneRow ? 4 : words.y + words.height + 4
        spacing: strip.oneRow ? 4 : 8

        Repeater {
            // By length, so that a rebound list keeps the buttons and their focus.
            model: strip.actionList.length

            AiAction {
                required property int index
                readonly property var entry: strip.actionList[index] || ({})
                objectName: "aiStripAction"
                theme: strip.theme
                text: entry.text || ""
                primary: entry.primary === true
                ink: entry.danger === true ? strip.theme.error : strip.oneRow ? strip.theme.accent : strip.ink
                sidePadding: strip.oneRow ? 4 : 12
                textSize: strip.oneRow ? strip.theme.metaSize : strip.theme.labelSize
                textLine: strip.oneRow ? strip.theme.metaLine : strip.theme.labelLine
                onClicked: if (entry.run) entry.run()
            }
        }
    }
}
