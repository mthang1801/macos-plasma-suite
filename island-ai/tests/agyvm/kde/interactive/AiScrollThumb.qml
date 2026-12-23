import QtQuick

// Thin position indicator at the right edge of what scrolls.
Rectangle {
    objectName: "aiScrollThumb"

    required property Flickable view
    required property AiTheme theme
    // Room after the last row that is never scrolled into view.
    property real trailing: 0
    property real thumbWidth: 4
    property real minHeight: 16
    property color thumbColor: theme.outline
    readonly property real length: view.contentHeight - trailing

    visible: view.height > 1 && length > view.height + 1
    width: thumbWidth
    height: Math.min(view.height, Math.max(minHeight, Math.round(view.height * view.height / Math.max(1, length))))
    y: Math.round((view.height - height) * Math.max(0, Math.min(1,
        (view.contentY - view.originY) / Math.max(1, length - view.height))))
    radius: width / 2
    color: thumbColor
}
