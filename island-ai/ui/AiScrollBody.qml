import QtQuick

// Words that scroll when the panel is too short for them. Its owner draws the
// focus ring, clear of the words.
Flickable {
    id: body

    required property AiTheme theme
    readonly property bool cut: contentHeight > height + 1

    function scroll(delta) {
        contentY = Math.max(0, Math.min(contentHeight - height, contentY + delta))
    }

    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: cut
    activeFocusOnTab: cut
    onCutChanged: if (!cut) contentY = 0
    Keys.onUpPressed: scroll(-theme.labelLine)
    Keys.onDownPressed: scroll(theme.labelLine)

    AiScrollThumb {
        parent: body
        theme: body.theme
        view: body
        x: body.width - width
    }
}
