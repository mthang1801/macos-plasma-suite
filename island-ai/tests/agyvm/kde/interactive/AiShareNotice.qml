import QtQuick

// The question before files go to Google. It takes the composer's place.
Rectangle {
    id: notice
    objectName: "aiShareNotice"

    required property AiTheme theme
    property string mode: "consent" // "consent" or "secret"
    property string secretNames: ""

    signal accepted()
    signal cancelled()

    readonly property bool isSecret: mode === "secret"

    radius: theme.radius
    color: theme.raised
    readonly property real naturalHeight: 12 + body.contentHeight + 8 + actions.height + 12
    // One line of the title above the buttons.
    readonly property real minimumHeight: 12 + theme.titleLine + 8 + actions.height + 12
    // A short panel: the words scroll and the buttons stay.
    property real maxHeight: Infinity
    implicitHeight: Math.min(naturalHeight, maxHeight)

    Keys.onUpPressed: body.scroll(-theme.bodyLine)
    Keys.onDownPressed: body.scroll(theme.bodyLine)

    function focusInitial() {
        cancelBtn.forceActiveFocus()
    }

    Component.onCompleted: focusInitial()

    Keys.onEscapePressed: event => {
        event.accepted = true
        notice.cancelled()
    }

    AiScrollBody {
        id: body
        objectName: "aiShareBody"
        theme: notice.theme
        y: 12
        width: Math.max(0, notice.width - 4)
        height: Math.max(0, actions.y - 8 - y)
        contentWidth: width
        contentHeight: words.y + words.height
        // The buttons pass Up and Down on, so Tab has no stop here.
        activeFocusOnTab: false

        // State is never shown by colour alone.
        AiGlyph {
            objectName: "aiShareIcon"
            x: 12
            y: title.y + 4
            width: notice.theme.icon
            name: notice.isSecret ? "warning" : "info"
            color: notice.isSecret ? notice.theme.warning : notice.theme.text
        }

        Text {
            id: title
            objectName: "aiShareTitle"
            x: 12
            width: Math.max(0, notice.width - 24)
            // Room for the icon on the first line.
            leftPadding: notice.theme.icon + 8
            text: notice.isSecret ? ("Vẫn gửi " + notice.secretNames + "?") : "Gửi tệp tới Google?"
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: notice.theme.sansFamily
            font.pixelSize: notice.theme.titleSize
            font.weight: Font.DemiBold
            lineHeightMode: Text.FixedHeight
            lineHeight: notice.theme.titleLine
            color: notice.theme.text
        }

        Text {
            id: words
            objectName: "aiShareText"
            x: 12
            y: title.y + title.height + 4
            width: title.width
            text: notice.isSecret
                ? (notice.secretNames + " có thể chứa khoá hoặc mật khẩu. Nội dung gửi tới Google không thể thu hồi. Sửa tệp xong, hãy gỡ rồi đính kèm lại.")
                : "Nội dung tệp, ảnh và ghi âm bạn đính kèm sẽ được gửi tới Gemini qua tài khoản Google của bạn. Google có thể lưu lại theo cài đặt tài khoản. Không thu hồi được sau khi gửi."
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: notice.theme.sansFamily
            font.pixelSize: notice.theme.bodySize
            lineHeightMode: Text.FixedHeight
            lineHeight: notice.theme.bodyLine
            color: notice.theme.text
        }
    }

    Row {
        id: actions
        x: notice.width - width - 12
        y: notice.height - height - 12
        spacing: 8

        AiAction {
            id: cancelBtn
            objectName: "aiShareCancel"
            theme: notice.theme
            text: "Hủy"
            KeyNavigation.tab: confirmBtn
            KeyNavigation.backtab: confirmBtn
            onClicked: notice.cancelled()
        }

        AiAction {
            id: confirmBtn
            objectName: "aiShareConfirm"
            theme: notice.theme
            primary: true
            text: notice.isSecret ? "Vẫn gửi" : "Đồng ý và gửi"
            KeyNavigation.tab: cancelBtn
            KeyNavigation.backtab: cancelBtn
            onClicked: notice.accepted()
        }
    }
}
