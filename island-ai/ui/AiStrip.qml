import QtQuick

// A line of news with what can be done about it. "info" is one row; "warning"
// and "error" wrap their text and put the actions under it.
Rectangle {
    id: strip
    objectName: "aiNoticeStrip"

    required property AiTheme theme
    property string kind: "info"
    // Allow "info" strips that opt in to wrap instead of eliding long text.
    property bool wrapText: false
    property string iconName: ""
    property string text
    property string textObjectName: "aiStripText"
    // [{ text, primary, danger, enabled, tabOnly, run }]
    property var actions: []
    readonly property var actionList: actions && actions.length ? actions : []
    readonly property int actionCount: actionList.length
    signal actionFocused(Item button)
    signal actionLostFocus()
    // False where the owner walks Tab through the buttons itself.
    property bool tabStop: true
    // False for a line that is part of a text being read, not news.
    property bool announces: true
    property string said: ""
    // False where the same words shown again are not news.
    property bool repeats: true
    property string lastSaid: ""

    function report() {
        if (!announces || !visible || text.length === 0 || (!repeats && text === lastSaid))
            return
        said = lastSaid = text
        if (typeof strip.Accessible.announce === "function")
            strip.Accessible.announce(text, kind === "error" ? Accessible.Assertive : Accessible.Polite)
    }
    Accessible.role: kind === "error" ? Accessible.AlertMessage : Accessible.StaticText
    Accessible.name: text
    onTextChanged: {
        if (text.length === 0)
            lastSaid = ""
        Qt.callLater(strip.report)
    }
    onVisibleChanged: if (visible) Qt.callLater(strip.report)
    Component.onCompleted: Qt.callLater(strip.report)

    function actionAt(index) {
        return actionButtons.itemAt(index)
    }

    function containsItem(item) {
        for (let p = item; p; p = p.parent) {
            if (p === strip)
                return true
        }
        return false
    }

    readonly property bool isShelf: kind === "shelf"
    readonly property bool oneRow: kind === "info" || isShelf
    readonly property color ink: kind === "error" ? theme.error : kind === "warning" ? theme.warning : theme.text

    color: isShelf ? theme.raised : kind === "error" ? theme.errTint : kind === "warning" ? theme.warnTint : theme.bubble
    radius: theme.radius
    implicitHeight: isShelf ? theme.shelf : oneRow
        ? Math.max(theme.control + 8, wrapText ? Math.ceil(words.height) + 12 : 0)
        : 24 + words.height + (actionList.length > 0 ? 4 + buttons.implicitHeight : 0)

    // State is never shown by colour alone.
    AiGlyph {
        objectName: "aiStripIcon"
        visible: !strip.oneRow || strip.isShelf
        x: strip.isShelf ? 8 : 12
        y: strip.isShelf ? Math.round((strip.height - height) / 2) : 16
        width: strip.theme.icon
        name: strip.isShelf ? (strip.iconName || "archive") : strip.kind === "error" ? "error" : "warning"
        color: strip.ink
    }

    Text {
        id: words
        objectName: strip.textObjectName
        readonly property real room: Math.max(0, (strip.oneRow ? buttons.x - (strip.isShelf ? 8 : 4) : strip.width - 12) - x)
        x: strip.isShelf ? 32 : strip.oneRow ? 8 : 36
        y: strip.oneRow ? Math.round((strip.height - height) / 2) : 12
        width: Math.min(Math.ceil(implicitWidth), room)
        text: strip.text
        textFormat: Text.PlainText
        wrapMode: strip.oneRow && !strip.wrapText ? Text.NoWrap : Text.Wrap
        elide: strip.oneRow && !strip.wrapText ? Text.ElideRight : Text.ElideNone
        font.family: strip.theme.sansFamily
        font.pixelSize: strip.oneRow && !strip.isShelf ? strip.theme.metaSize : strip.theme.labelSize
        font.weight: Font.Medium
        lineHeightMode: Text.FixedHeight
        lineHeight: strip.oneRow && !strip.isShelf ? strip.theme.metaLine : strip.theme.labelLine
        color: strip.ink
    }

    Grid {
        id: buttons
        // Keep the tab order when two actions need separate lines.
        columns: {
            const n = strip.actionCount
            if (strip.oneRow || n < 2)
                return Math.max(1, n)
            let needed = (n - 1) * spacing
            for (const button of children)
                needed += button.implicitWidth
            return needed <= strip.width - 24 ? n : 1
        }
        horizontalItemAlignment: Grid.AlignRight
        x: strip.width - width - (strip.isShelf ? 4 : strip.oneRow ? 8 : 12)
        y: strip.oneRow ? Math.round((strip.height - height) / 2) : words.y + words.height + 4
        spacing: strip.oneRow ? 4 : 8

        Repeater {
            id: actionButtons
            // By length, so that a rebound list keeps the buttons and their focus.
            model: strip.actionList.length

            AiAction {
                required property int index
                readonly property var entry: strip.actionList[index] || ({})
                objectName: "aiStripAction"
                theme: strip.theme
                text: entry.text || ""
                enabled: entry.enabled !== false
                primary: entry.primary === true && enabled
                ink: !enabled ? strip.theme.disabled
                    : entry.danger === true ? strip.theme.error : strip.oneRow ? strip.theme.accent : strip.ink
                sidePadding: strip.isShelf ? 8 : strip.oneRow ? 4 : 12
                textSize: strip.oneRow && !strip.isShelf ? strip.theme.metaSize : strip.theme.labelSize
                textLine: strip.oneRow && !strip.isShelf ? strip.theme.metaLine : strip.theme.labelLine
                focusPolicy: entry.tabOnly === true ? Qt.TabFocus : Qt.StrongFocus
                onClicked: if (enabled && entry.run) entry.run()
                activeFocusOnTab: strip.tabStop && enabled
                property bool hadFocus: false
                onActiveFocusChanged: {
                    if (activeFocus) {
                        hadFocus = true
                        strip.actionFocused(this)
                    } else if (visible && enabled) {
                        hadFocus = false
                    }
                }
                onEnabledChanged: {
                    if (!enabled && hadFocus) {
                        hadFocus = false
                        strip.actionLostFocus()
                    }
                }
                onVisibleChanged: {
                    if (!visible && hadFocus) {
                        hadFocus = false
                        strip.actionLostFocus()
                    }
                }
                Component.onDestruction: {
                    if (hadFocus) {
                        hadFocus = false
                        strip.actionLostFocus()
                    }
                }
            }
        }
    }
}
