import QtQuick

// The question before files go to Google, or before signing out. It takes the composer's place.
Rectangle {
    id: notice
    objectName: "aiShareNotice"

    required property AiTheme theme
    property string mode: "consent" // "consent", "secret" or "signout"
    property string secretNames: ""
    // Before sign-out: deleting is advised only where the history can be opened.
    property bool canDeleteHistory: false
    // On the owner's desktop signing out is disconnecting: the conversations stay.
    property bool desktop: false
    // Disconnecting removes files that are attached and not sent.
    property bool dropsFiles: false

    // With the question the pressed button belongs to.
    signal accepted(string asked)
    signal cancelled()
    // How the question was answered: it decides whether the focus gets a ring.
    property bool answeredByKey: false

    readonly property bool isSecret: mode === "secret"
    readonly property bool isSignOut: mode === "signout"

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
        // With its ring: it shows what Enter does here.
        cancelBtn.forceActiveFocus(Qt.TabFocusReason)
    }

    // "Hủy" of a file question may lie where the button of the one before was.
    function guardCancel() {
        if (isSignOut)
            cancelGuard.stop()
        else
            cancelGuard.restart()
    }

    Component.onCompleted: {
        focusInitial()
        guardCancel()
    }
    // The sign-out question can take the place of an open one, in this same item.
    onModeChanged: {
        if (mode.length > 0) {
            focusInitial()
            guardCancel()
        }
    }

    Keys.onEscapePressed: event => {
        event.accepted = true
        notice.answeredByKey = true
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
            name: notice.isSecret || notice.isSignOut ? "warning" : "info"
            color: notice.isSecret || notice.isSignOut ? notice.theme.warning : notice.theme.text
        }

        Text {
            id: title
            objectName: "aiShareTitle"
            x: 12
            width: Math.max(0, notice.width - 24)
            // Room for the icon on the first line.
            leftPadding: notice.theme.icon + 8
            text: notice.isSignOut ? (notice.desktop ? "Ngắt kết nối?" : "Đăng xuất?")
                : notice.isSecret ? ("Vẫn gửi " + notice.secretNames + "?") : "Gửi tệp tới Google?"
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
            text: notice.isSignOut && notice.desktop ? "Gemini sẽ không còn nhớ các cuộc trò chuyện trước. Cuộc trò chuyện vẫn được giữ trong Island, đọc lại được sau khi kết nối lại. Terminal và IDE vẫn đăng nhập."
                    + (notice.dropsFiles ? " Tệp đính kèm chưa gửi sẽ bị gỡ." : "")
                : notice.isSignOut ? ("Bạn sẽ không mở lại được lịch sử hiện tại. Lịch sử này không bị xóa mà vẫn nằm trên đĩa, không mã hóa."
                    + (notice.canDeleteHistory ? " Nếu muốn xóa, hãy bấm Hủy rồi xóa lịch sử trước khi đăng xuất." : ""))
                : notice.isSecret
                ? (notice.secretNames + " có thể chứa khóa hoặc mật khẩu. Nội dung gửi tới Google không thể thu hồi. Sửa tệp xong, hãy gỡ rồi đính kèm lại.")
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
            KeyNavigation.tab: notice.isSignOut ? signOutBtn : notice.isSecret ? secretBtn : consentBtn
            KeyNavigation.backtab: notice.isSignOut ? signOutBtn : notice.isSecret ? secretBtn : consentBtn
            onClicked: {
                notice.answeredByKey = visualFocus
                notice.cancelled()
            }

            // It only swallows: keys pass, and nothing looks disabled.
            MouseArea {
                anchors.fill: parent
                enabled: cancelGuard.running
                acceptedButtons: Qt.AllButtons

                Timer {
                    id: cancelGuard
                    interval: Qt.styleHints.mouseDoubleClickInterval
                }
            }
        }

        // One button for each question: what was meant for one never reaches the next.
        component SendAction: AiConfirmAction {
            objectName: "aiShareConfirm"
            destructive: false
            primary: true
        }

        SendAction {
            id: consentBtn
            theme: notice.theme
            visible: !notice.isSignOut && !notice.isSecret
            text: "Đồng ý và gửi"
            KeyNavigation.tab: cancelBtn
            KeyNavigation.backtab: cancelBtn
            onConfirmed: notice.accepted("consent")
        }

        SendAction {
            id: secretBtn
            theme: notice.theme
            visible: notice.isSecret
            text: "Vẫn gửi"
            // A key or password cannot be called back: red, like "Đăng xuất".
            destructive: true
            primary: false
            KeyNavigation.tab: cancelBtn
            KeyNavigation.backtab: cancelBtn
            onConfirmed: notice.accepted("secret")
        }

        AiConfirmAction {
            id: signOutBtn
            objectName: "aiSignOutConfirm"
            theme: notice.theme
            visible: notice.isSignOut
            text: notice.desktop ? "Ngắt kết nối" : "Đăng xuất"
            KeyNavigation.tab: cancelBtn
            KeyNavigation.backtab: cancelBtn
            onConfirmed: byKey => {
                notice.answeredByKey = byKey
                notice.accepted("signout")
            }
        }
    }
}
