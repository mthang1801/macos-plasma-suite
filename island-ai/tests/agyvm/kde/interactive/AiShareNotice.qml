import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

Rectangle {
    id: notice
    objectName: "aiShareNotice"

    required property QtObject theme
    property string mode: "consent" // "consent" or "secret"
    property string secretNames: ""
    property bool compact: width <= 400

    signal accepted()
    signal cancelled()

    readonly property bool isSecret: mode === "secret"
    readonly property real padY: (isSecret && compact) ? 8 : 10
    readonly property real padX: 12

    radius: 14
    color: theme.card
    border.width: 1
    border.color: isSecret ? theme.accent : theme.line
    implicitHeight: contentCol.implicitHeight + 2 * (border.width + padY)

    function focusInitial() {
        cancelBtn.forceActiveFocus()
    }

    Component.onCompleted: focusInitial()

    Keys.onEscapePressed: event => {
        event.accepted = true
        notice.cancelled()
    }

    ColumnLayout {
        id: contentCol
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.leftMargin: notice.border.width + notice.padX
        anchors.rightMargin: notice.border.width + notice.padX
        anchors.topMargin: notice.border.width + notice.padY
        spacing: 4

        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            AiGlyph {
                visible: notice.isSecret
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.alignment: Qt.AlignVCenter
                name: "warn"
                color: notice.theme.accent
            }

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: notice.isSecret ? ("Vẫn gửi " + notice.secretNames + "?") : "Gửi tệp tới Google?"
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.pixelSize: 14
                font.bold: true
                lineHeightMode: Text.FixedHeight
                lineHeight: 20
                color: notice.theme.fg
            }
        }

        Text {
            Layout.fillWidth: true
            text: notice.isSecret
                ? (notice.secretNames + " có thể chứa khoá hoặc mật khẩu. Nội dung gửi tới Google không thể thu hồi. Sửa tệp xong, hãy gỡ rồi đính kèm lại.")
                : "Nội dung tệp, ảnh và ghi âm bạn đính kèm sẽ được gửi tới Gemini qua tài khoản Google của bạn. Google có thể lưu lại theo cài đặt tài khoản. Không thu hồi được sau khi gửi."
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.pixelSize: 13
            lineHeightMode: Text.FixedHeight
            lineHeight: 18
            color: notice.theme.fg
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8

            Item { Layout.fillWidth: true }

            C.Button {
                id: cancelBtn
                objectName: "aiShareCancel"
                Layout.preferredHeight: 26
                implicitHeight: 26
                leftPadding: 12
                rightPadding: 12
                topPadding: 0
                bottomPadding: 0
                text: "Huỷ"
                Accessible.name: "Huỷ"
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                KeyNavigation.tab: confirmBtn
                KeyNavigation.backtab: confirmBtn
                background: Rectangle {
                    radius: 10
                    color: (cancelBtn.activeFocus || cancelBtn.hovered || cancelBtn.down) ? notice.theme.bg : "transparent"
                    border.width: cancelBtn.activeFocus ? 2 : 0
                    border.color: notice.theme.accent
                }
                contentItem: Text {
                    text: cancelBtn.text
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 18
                    color: notice.theme.fg
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                Keys.onReturnPressed: clicked()
                Keys.onEnterPressed: clicked()
                onClicked: notice.cancelled()
            }

            C.Button {
                id: confirmBtn
                objectName: "aiShareConfirm"
                Layout.preferredHeight: 26
                implicitHeight: 26
                leftPadding: 12
                rightPadding: 12
                topPadding: 0
                bottomPadding: 0
                text: notice.isSecret ? "Vẫn gửi" : "Đồng ý và gửi"
                Accessible.name: text
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                KeyNavigation.tab: cancelBtn
                KeyNavigation.backtab: cancelBtn
                background: Rectangle {
                    radius: 10
                    color: notice.theme.accent
                    border.width: confirmBtn.activeFocus ? 2 : 0
                    border.color: notice.theme.fg
                }
                contentItem: Text {
                    text: confirmBtn.text
                    textFormat: Text.PlainText
                    font.pixelSize: 13
                    font.bold: true
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 18
                    color: notice.theme.accentText
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                }
                Keys.onReturnPressed: clicked()
                Keys.onEnterPressed: clicked()
                onClicked: notice.accepted()
            }
        }
    }
}
