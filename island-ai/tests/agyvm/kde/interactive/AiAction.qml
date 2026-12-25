import QtQuick
import QtQuick.Templates as T

// A worded button of the drawing: in strips, the question before sending and the recorder.
T.Button {
    id: action

    required property AiTheme theme
    property bool primary: false
    property bool destructive: false
    property color ink: theme.text
    property real sidePadding: 12
    property int textSize: theme.labelSize
    property int textLine: theme.labelLine

    implicitWidth: Math.max(theme.control, label.implicitWidth + leftPadding + rightPadding)
    implicitHeight: theme.control
    padding: 0
    topPadding: 0
    bottomPadding: 0
    leftPadding: sidePadding
    rightPadding: sidePadding
    focusPolicy: Qt.StrongFocus
    activeFocusOnTab: true
    Accessible.name: text

    background: Rectangle {
        radius: action.theme.button
        color: action.destructive ? action.theme.error
            : action.primary ? action.theme.accent
            : (action.hovered || action.down) ? action.theme.hover : "transparent"
        border.width: action.visualFocus ? action.theme.focus : 0
        border.color: (action.primary || action.destructive) ? action.theme.text : action.theme.accent
    }
    contentItem: Text {
        id: label
        text: action.text
        textFormat: Text.PlainText
        font.family: action.theme.sansFamily
        font.pixelSize: action.textSize
        font.weight: Font.Medium
        lineHeightMode: Text.FixedHeight
        lineHeight: action.textLine
        color: (action.primary || action.destructive) ? action.theme.accentText : action.ink
        horizontalAlignment: Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
    }

    // A press on a button that has the focus leaves its ring behind.
    PointHandler {
        onActiveChanged: if (active) action.focusReason = Qt.MouseFocusReason
    }

    // A held key must not act again.
    property var pressKey: function (event) {
        if (!event.isAutoRepeat)
            clicked()
    }
    Keys.onReturnPressed: event => pressKey(event)
    Keys.onEnterPressed: event => pressKey(event)
}
