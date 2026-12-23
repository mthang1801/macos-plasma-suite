import QtQuick

// Thin position indicator at the right edge of what scrolls.
Rectangle {
    objectName: "aiScrollThumb"

    required property Flickable view
    required property AiTheme theme
    // Room after the last row that is never scrolled into view.
    property real trailing: 0
    readonly property real length: view.contentHeight - trailing

    visible: length > view.height + 1
    width: 4
    height: Math.max(16, Math.round(view.height * view.height / Math.max(1, length)))
    y: Math.round((view.height - height) * Math.max(0, Math.min(1,
        (view.contentY - view.originY) / Math.max(1, length - view.height))))
    radius: 2
    color: theme.outline
}
