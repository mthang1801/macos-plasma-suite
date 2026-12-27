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
    property bool showStopAction: false
    property bool stopEnabled: true
    property bool stopHadFocus: false
    readonly property alias popupItem: scopePopup
    readonly property bool popupOpen: scopePopup.opened || scopePopup.visible
    signal menuRequested(var menu)
    signal stopRequested()
    signal stopHiddenWithFocus()

    property string activeScope: "machine"

    readonly property string machineTitle: "Chat cách ly"
    readonly property string machineBody: "AI chỉ đọc nội dung bạn gửi và tệp đính kèm. Agent đang tắt nên không thể sửa tệp hoặc chạy lệnh."
    readonly property string projectBody: "Chưa hỗ trợ chọn Project cho cuộc chat này."
    readonly property string remoteBody: "Chưa hỗ trợ kết nối riêng cho cuộc chat này."

    readonly property string activeBody: activeScope === "project" ? projectBody
        : activeScope === "remote" ? remoteBody : machineBody

    readonly property Item activeAnchor: activeScope === "project" ? projectBtn
        : activeScope === "remote" ? remoteBtn : machineBtn

    implicitHeight: Math.max(row.implicitHeight, showStopAction ? stopBtn.implicitHeight : 0)
    implicitWidth: row.implicitWidth + (showStopAction ? stopBtn.implicitWidth + 6 : 0)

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
        anchors.verticalCenter: parent.verticalCenter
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

    C.ToolButton {
        id: stopBtn
        objectName: "aiScopeStop"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        visible: scopeBar.showStopAction
        enabled: scopeBar.showStopAction && scopeBar.stopEnabled
        // Keep composer focus and active IME composition on mouse click.
        focusPolicy: Qt.TabFocus
        activeFocusOnTab: enabled && visible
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
        implicitWidth: stopContentRow.implicitWidth + leftPadding + rightPadding
        implicitHeight: scopeBar.theme.wide ? 22 : 20
        Accessible.role: Accessible.Button
        Accessible.name: "Dừng trả lời"

        readonly property color ink: !enabled ? scopeBar.theme.disabled : scopeBar.theme.error

        onActiveFocusChanged: {
            if (activeFocus)
                scopeBar.stopHadFocus = true
            else if (visible && enabled)
                scopeBar.stopHadFocus = false
        }
        onVisibleChanged: {
            if (!visible && scopeBar.stopHadFocus) {
                scopeBar.stopHadFocus = false
                scopeBar.stopHiddenWithFocus()
            }
        }
        onEnabledChanged: {
            if (!enabled && scopeBar.stopHadFocus) {
                scopeBar.stopHadFocus = false
                scopeBar.stopHiddenWithFocus()
            }
        }

        PointHandler {
            onActiveChanged: if (active) stopBtn.focusReason = Qt.MouseFocusReason
        }

        background: Rectangle {
            radius: scopeBar.theme.button
            color: (stopBtn.hovered || stopBtn.down) && stopBtn.enabled
                ? scopeBar.theme.hover : "transparent"
            border.width: stopBtn.visualFocus ? scopeBar.theme.focus : 0
            border.color: scopeBar.theme.accent
        }

        contentItem: Item {
            implicitWidth: stopContentRow.implicitWidth
            implicitHeight: stopContentRow.implicitHeight

            Row {
                id: stopContentRow
                anchors.centerIn: parent
                spacing: 3

                AiGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: scopeBar.theme.small
                    height: scopeBar.theme.small
                    name: "stop"
                    color: stopBtn.ink
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Dừng"
                    textFormat: Text.PlainText
                    maximumLineCount: 1
                    font.family: scopeBar.theme.sansFamily
                    font.pixelSize: scopeBar.theme.metaSize
                    font.weight: Font.Medium
                    lineHeightMode: Text.FixedHeight
                    lineHeight: scopeBar.theme.metaLine
                    color: stopBtn.ink
                }
            }
        }

        Keys.onReturnPressed: event => {
            if (!event.isAutoRepeat && enabled) {
                event.accepted = true
                focusReason = Qt.ShortcutFocusReason
                clicked()
            }
        }
        Keys.onEnterPressed: event => {
            if (!event.isAutoRepeat && enabled) {
                event.accepted = true
                focusReason = Qt.ShortcutFocusReason
                clicked()
            }
        }
        Keys.onSpacePressed: event => {
            if (!event.isAutoRepeat) {
                focusReason = Qt.ShortcutFocusReason
                event.accepted = false
            }
        }
        onClicked: if (scopeBar.showStopAction && scopeBar.stopEnabled) scopeBar.stopRequested()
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
