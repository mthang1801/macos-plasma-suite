import QtQuick
import QtQuick.Controls as C

// Desktop-only read-only scope bar above the composer.
// Shows fixed capability explanations without changing permissions or sending actions.
Item {
    id: scopeBar
    objectName: "aiScopeBar"
    clip: true

    required property AiTheme theme
    required property Item panel
    property bool allowEscapeClose: true
    property bool canOpen: true
    readonly property alias popupItem: scopePopup
    readonly property bool popupOpen: scopePopup.opened || scopePopup.visible
    signal menuRequested(var menu)

    property string activeScope: "machine"

    readonly property string machineTitle: "Chat cách ly"
    readonly property string machineBody: "AI chỉ đọc nội dung bạn gửi và tệp đính kèm. Agent đang tắt nên không thể sửa tệp hoặc chạy lệnh."
    readonly property string projectBody: "Chưa hỗ trợ chọn Project cho cuộc chat này."
    readonly property string remoteBody: "Chưa hỗ trợ kết nối riêng cho cuộc chat này."

    readonly property string activeBody: activeScope === "project" ? projectBody
        : activeScope === "remote" ? remoteBody : machineBody

    readonly property Item activeAnchor: activeScope === "project" ? projectBtn
        : activeScope === "remote" ? remoteBtn : machineBtn

    implicitHeight: row.implicitHeight
    implicitWidth: row.implicitWidth

    function containsItem(item) {
        for (let p = item; p; p = p.parent) {
            if (p === scopeBar)
                return true
        }
        return false
    }

    function closePopup() {
        if (scopePopup.opened || scopePopup.visible)
            scopePopup.close()
    }

    function openScope(key) {
        if (!visible || !canOpen)
            return
        if (scopePopup.opened && activeScope === key) {
            scopePopup.close()
            return
        }
        if (scopePopup.opened || scopePopup.visible)
            scopePopup.close()
        activeScope = key
        scopePopup.open()
    }

    onVisibleChanged: {
        if (!visible)
            closePopup()
    }
    onCanOpenChanged: {
        if (!canOpen)
            closePopup()
    }
    Component.onDestruction: closePopup()

    component ScopeButton: C.ToolButton {
        id: btn
        required property string scopeKey
        required property string labelText
        required property string glyphName
        required property bool muted

        readonly property bool isCurrent: scopeBar.popupOpen && scopeBar.activeScope === scopeKey
        readonly property color ink: muted
            ? ((hovered || down || isCurrent) ? scopeBar.theme.secondary : scopeBar.theme.disabled)
            : (isCurrent ? scopeBar.theme.accent : scopeBar.theme.text)

        enabled: true
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: true
        hoverEnabled: true
        opacity: 1
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 5
        rightPadding: 5
        topInset: 0
        bottomInset: 0
        leftInset: 0
        rightInset: 0
        implicitWidth: contentRow.implicitWidth + leftPadding + rightPadding
        implicitHeight: scopeBar.theme.wide ? 22 : 20
        Accessible.role: Accessible.Button

        PointHandler {
            onActiveChanged: if (active) btn.focusReason = Qt.MouseFocusReason
        }

        background: Rectangle {
            radius: scopeBar.theme.button
            color: btn.isCurrent
                ? (btn.muted ? scopeBar.theme.hover : scopeBar.theme.bubble)
                : (btn.hovered || btn.down ? scopeBar.theme.hover : "transparent")
            border.width: btn.visualFocus ? scopeBar.theme.focus : 0
            border.color: scopeBar.theme.accent
        }

        contentItem: Item {
            implicitWidth: contentRow.implicitWidth
            implicitHeight: contentRow.implicitHeight

            Row {
                id: contentRow
                anchors.centerIn: parent
                spacing: 4

                AiGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: scopeBar.theme.small
                    height: scopeBar.theme.small
                    weight: 2.0
                    name: btn.glyphName
                    color: btn.ink
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: btn.labelText
                    textFormat: Text.PlainText
                    maximumLineCount: 1
                    font.family: scopeBar.theme.sansFamily
                    font.pixelSize: scopeBar.theme.metaSize
                    font.weight: btn.muted ? Font.Normal : Font.Medium
                    lineHeightMode: Text.FixedHeight
                    lineHeight: scopeBar.theme.metaLine
                    color: btn.ink
                }
            }
        }

        function activateByKey() {
            focusReason = Qt.ShortcutFocusReason
            scopeBar.openScope(scopeKey)
        }

        Keys.onReturnPressed: event => {
            if (!event.isAutoRepeat) {
                event.accepted = true
                activateByKey()
            }
        }
        Keys.onEnterPressed: event => {
            if (!event.isAutoRepeat) {
                event.accepted = true
                activateByKey()
            }
        }
        Keys.onSpacePressed: event => {
            if (!event.isAutoRepeat) {
                focusReason = Qt.ShortcutFocusReason
                event.accepted = false
            }
        }
        onClicked: scopeBar.openScope(scopeKey)
    }

    Row {
        id: row
        height: scopeBar.theme.wide ? 22 : 20
        spacing: 2

        ScopeButton {
            id: machineBtn
            objectName: "aiScopeMachine"
            anchors.verticalCenter: parent.verticalCenter
            scopeKey: "machine"
            labelText: "Máy này"
            glyphName: "shield"
            muted: false
            Accessible.name: "Máy này, chat cách ly, Agent đang tắt"
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "·"
            textFormat: Text.PlainText
            font.family: scopeBar.theme.sansFamily
            font.pixelSize: scopeBar.theme.metaSize
            color: scopeBar.theme.disabled
            Accessible.ignored: true
        }

        ScopeButton {
            id: projectBtn
            objectName: "aiScopeProject"
            anchors.verticalCenter: parent.verticalCenter
            scopeKey: "project"
            labelText: "Project"
            glyphName: "lock"
            muted: true
            Accessible.name: "Project, đã khóa, chưa hỗ trợ"
        }

        Text {
            anchors.verticalCenter: parent.verticalCenter
            text: "·"
            textFormat: Text.PlainText
            font.family: scopeBar.theme.sansFamily
            font.pixelSize: scopeBar.theme.metaSize
            color: scopeBar.theme.disabled
            Accessible.ignored: true
        }

        ScopeButton {
            id: remoteBtn
            objectName: "aiScopeRemote"
            anchors.verticalCenter: parent.verticalCenter
            scopeKey: "remote"
            labelText: "Remote"
            glyphName: "lock"
            muted: true
            Accessible.name: "Remote, đã khóa, chưa hỗ trợ"
        }
    }

    AiPopup {
        id: scopePopup
        objectName: "aiScopePopup"
        theme: scopeBar.theme
        panel: scopeBar.panel
        anchorItem: scopeBar.activeAnchor
        opener: scopeBar.activeAnchor
        above: true
        menuWidth: scopeBar.theme.wide ? 320 : 280
        bodyHeight: explanationCol.implicitHeight
        closePolicy: scopeBar.allowEscapeClose
            ? (C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent)
            : C.Popup.CloseOnPressOutsideParent
        onAboutToShow: scopeBar.menuRequested(scopePopup)
        onKeyPressed: event => {
            // Dismiss on Tab so focus never leaves behind a stale open popup.
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                scopeBar.closePopup()
                event.accepted = true
            }
        }
        onOpened: {
            const msg = scopeBar.activeScope === "machine"
                ? (scopeBar.machineTitle + ". " + scopeBar.machineBody)
                : scopeBar.activeBody
            say(msg)
        }

        Column {
            id: explanationCol
            width: scopePopup.innerWidth
            spacing: 4

            Text {
                visible: scopeBar.activeScope === "machine"
                width: parent.width
                text: scopeBar.machineTitle
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                font.family: scopeBar.theme.sansFamily
                font.pixelSize: scopeBar.theme.labelSize
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: scopeBar.theme.labelLine
                color: scopeBar.theme.text
            }

            Text {
                id: explanationText
                objectName: "aiScopeExplanation"
                width: parent.width
                text: scopeBar.activeBody
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                font.family: scopeBar.theme.sansFamily
                font.pixelSize: scopeBar.theme.metaSize
                lineHeightMode: Text.FixedHeight
                lineHeight: scopeBar.theme.metaLine
                color: scopeBar.theme.secondary
            }
        }
    }
}
