import QtQuick

// The question before the whole history goes, above the search field.
Rectangle {
    id: ask
    objectName: "aiDeleteAll"

    required property AiTheme theme
    property bool desktop: false
    property int count: 0
    readonly property int edge: theme.wide ? 12 : 8

    signal cancelRequested(bool byKey)
    signal confirmRequested(bool byKey)

    // The ring is there however the question was opened, as drawn: it says what Enter does.
    function focusCancel() {
        cancel.forceActiveFocus(Qt.TabFocusReason)
        cancel.focusReason = Qt.TabFocusReason
    }

    implicitHeight: actions.y + actions.height + edge
    height: implicitHeight
    radius: theme.radius
    color: theme.warnTint

    AiGlyph {
        objectName: "aiDeleteAllIcon"
        x: 12
        y: title.y + 4
        width: ask.theme.icon
        name: "warning"
        color: ask.theme.warning
    }

    Text {
        id: title
        objectName: "aiDeleteAllTitle"
        x: 12
        y: ask.edge
        width: Math.max(0, ask.width - 24)
        // Room for the icon on the first line.
        leftPadding: ask.theme.icon + 8
        text: "Xóa tất cả " + ask.count + " cuộc trò chuyện?"
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        font.family: ask.theme.sansFamily
        font.pixelSize: ask.theme.titleSize
        font.weight: Font.DemiBold
        lineHeightMode: Text.FixedHeight
        lineHeight: ask.theme.titleLine
        color: ask.theme.warning
    }

    Text {
        id: words
        objectName: "aiDeleteAllText"
        x: 12
        y: title.y + title.height + 4
        width: title.width
        text: ask.desktop
            ? "Gồm cả cuộc đã ghim và đã lưu trữ. Xóa cả bản sao của agy trên máy này; dữ liệu ở Google có thể vẫn còn. Không thể hoàn tác."
            : "Gồm cả cuộc đã ghim và đã lưu trữ. Chỉ xóa bản lưu trong Island; dữ liệu ở CLI và Google có thể vẫn còn. Không thể hoàn tác."
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        font.family: ask.theme.sansFamily
        font.pixelSize: ask.theme.labelSize
        font.weight: Font.Medium
        lineHeightMode: Text.FixedHeight
        lineHeight: ask.theme.labelLine
        color: ask.theme.warning
    }

    Row {
        id: actions
        x: ask.width - width - 12
        y: words.y + words.height + 4
        spacing: 8

        AiAction {
            id: cancel
            objectName: "aiDeleteAllCancel"
            theme: ask.theme
            text: "Hủy"
            ink: ask.theme.warning
            onClicked: ask.cancelRequested(cancel.visualFocus)
        }

        AiConfirmAction {
            objectName: "aiDeleteAllConfirm"
            theme: ask.theme
            text: "Xóa tất cả"
            onConfirmed: byKey => ask.confirmRequested(byKey)
        }
    }
}
