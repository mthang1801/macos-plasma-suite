import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T

// One conversation row in the history list.
T.AbstractButton {
    id: row
    objectName: "aiHistoryRow"

    required property AiTheme theme
    property string chatId: ""
    property string title: ""
    property string modelName: ""
    property string timeText: ""
    property string rowState: ""
    property bool pinned: false
    property bool archived: false
    property bool isCurrent: false
    property bool isLive: false
    property bool selecting: false
    property bool selected: false
    property bool menuOpen: false
    property bool menuByKey: false
    property bool closingMenu: false
    property var renameSpec: null
    readonly property bool renaming: renameSpec !== null
    property bool canSaveRename: false
    property bool confirming: false
    // Wholly inside the list: only then can a delete be confirmed.
    property bool inView: true
    // The list is one Tab stop: only this row and its button are in the Tab order.
    property bool tabStop: true
    property bool tipAllowed: true
    // A property of its own, so that a test can stand in for an input method.
    property bool composing: renameInput.inputMethodComposing
    property int rowIndex: 0
    property bool syncingRename: false

    readonly property alias moreButton: moreBtn
    readonly property string metaText: modelName && timeText ? modelName + " · " + timeText : (modelName || timeText)
    readonly property bool showPin: pinned && !archived
    // Keep moreBtn visible across AiPopup.dismiss() so Esc can restore focus to it.
    readonly property bool showMore: !selecting && (hovered || menuOpen || closingMenu || visualFocus || moreBtn.visualFocus || menuByKey)

    signal moreClicked(Item anchor)
    signal renameEdited(string text, int cursor, int selStart, int selEnd)
    signal renameSaveRequested(bool byKey)
    signal renameCancelRequested(bool byKey)
    signal confirmCancelRequested(bool byKey)
    signal confirmDeleteRequested(bool byKey)
    signal stepFocus(int index, int delta)
    signal jumpFocus(int index, int key)

    function openMore(byKey) {
        if (renaming || confirming || selecting)
            return
        menuByKey = byKey
        if (byKey) {
            moreBtn.forceActiveFocus(Qt.ShortcutFocusReason)
            if ("focusReason" in moreBtn)
                moreBtn.focusReason = Qt.ShortcutFocusReason
        }
        moreClicked(moreBtn)
    }

    function applyRenameState() {
        const s = renameSpec
        if (!s)
            return
        syncingRename = true
        renameInput.text = s.text
        if (s.selStart !== s.selEnd) {
            const from = s.cursor === s.selStart ? s.selEnd : s.selStart
            const to = s.cursor === s.selStart ? s.selStart : s.selEnd
            renameInput.select(from, to)
        } else {
            renameInput.cursorPosition = Math.min(s.cursor, s.text.length)
        }
        syncingRename = false
    }

    function reportRename() {
        if (!syncingRename && renaming)
            renameEdited(renameInput.text, renameInput.cursorPosition,
                         renameInput.selectionStart, renameInput.selectionEnd)
    }

    function focusMore() {
        // Visible first: a row that had the focus by pointer hides its button.
        menuByKey = true
        moreBtn.forceActiveFocus(Qt.TabFocusReason)
        menuByKey = false
    }

    // To the field of a rename, or to the safe button of a confirmation.
    function focusWork() {
        const target = renaming ? renameInput : confirmCancelBtn
        target.forceActiveFocus(Qt.TabFocusReason)
        return true
    }

    Timer {
        id: menuCloseTimer
        interval: 0
        onTriggered: if (!row.menuOpen) row.closingMenu = false
    }

    onMenuOpenChanged: {
        if (menuOpen) {
            menuCloseTimer.stop()
            closingMenu = false
        } else {
            closingMenu = true
            menuByKey = false
            menuCloseTimer.restart()
        }
    }

    onRenamingChanged: {
        if (renaming)
            applyRenameState()
    }

    Component.onCompleted: {
        if (renaming)
            applyRenameState()
    }

    implicitHeight: theme.item
    height: theme.item
    padding: 0
    hoverEnabled: true
    // Out of the Tab order while in work, once the focus has left the row itself.
    focusPolicy: activeFocusOnTab ? Qt.StrongFocus : renaming || confirming ? Qt.NoFocus : Qt.ClickFocus
    activeFocusOnTab: renaming || confirming ? activeFocus : tabStop || activeFocus || moreBtn.activeFocus
    Accessible.role: row.selecting ? Accessible.CheckBox : Accessible.ListItem
    Accessible.checkable: row.selecting
    Accessible.checked: row.selecting && row.selected
    Accessible.onToggleAction: if (row.selecting) row.clicked()
    Accessible.name: title
        + ((isLive ? modelName : metaText) ? ", " + (isLive ? modelName : metaText) : "")
        + (showPin ? ", Đã ghim" : "")
        + (isCurrent ? ", Cuộc đang mở" : "")
        + (isLive ? ", Đang trả lời…" : "")

    Keys.onReturnPressed: event => {
        if (!renaming && !confirming && !event.isAutoRepeat)
            clicked()
    }
    Keys.onEnterPressed: event => {
        if (!renaming && !confirming && !event.isAutoRepeat)
            clicked()
    }
    Keys.onMenuPressed: event => {
        if (renaming || confirming || selecting)
            return
        openMore(true)
        event.accepted = true
    }
    Keys.onUpPressed: event => {
        if (renaming || confirming)
            return
        stepFocus(rowIndex, -1)
        event.accepted = true
    }
    Keys.onDownPressed: event => {
        if (renaming || confirming)
            return
        stepFocus(rowIndex, 1)
        event.accepted = true
    }
    Keys.onRightPressed: event => {
        if (renaming || confirming || selecting)
            return
        focusMore()
        event.accepted = true
    }

    // Also from the row's button: the keys go up to the row.
    Keys.onPressed: event => {
        if (renaming || confirming || (event.key !== Qt.Key_Home && event.key !== Qt.Key_End
                && event.key !== Qt.Key_PageUp && event.key !== Qt.Key_PageDown))
            return
        jumpFocus(rowIndex, event.key)
        event.accepted = true
    }

    // Only a shortened title has a tooltip, made when it is wanted.
    Loader {
        active: titleLabel.truncated && !row.renaming && !row.confirming && row.tipAllowed
            && row.inView && (row.hovered || row.visualFocus)
        sourceComponent: C.ToolTip {
            id: titleTip
            parent: row
            // The card's margins are the edges: the row and the list's gutter.
            readonly property real room: row.width + row.theme.gutter
            x: Math.min(8, room - width)
            y: -height - 4
            width: Math.min(implicitWidth, room)
            margins: 6
            delay: 400
            // Visible once complete, or the delay is passed over. A popup keeps the pointer
            // from what it covers; this one lets it through to the row above.
            Component.onCompleted: {
                contentItem.parent.containmentMask = noPointer
                visible = true
            }
            // It must not take Esc from the page.
            closePolicy: C.Popup.NoAutoClose
            topPadding: 5
            bottomPadding: 5
            leftPadding: 8
            rightPadding: 8
            implicitWidth: Math.ceil(titleMetrics.advanceWidth(row.title)) + leftPadding + rightPadding
            implicitHeight: Math.max(row.theme.tip, implicitContentHeight + topPadding + bottomPadding)
            background: Rectangle {
                radius: row.theme.button
                color: row.theme.text
            }
            contentItem: Text {
                objectName: "aiHistoryRowTip"
                text: row.title
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                horizontalAlignment: Text.AlignLeft
                verticalAlignment: Text.AlignVCenter
                font: titleMetrics.font
                color: row.theme.panel
            }
            QtObject {
                id: noPointer
                function contains(point: point): bool { return false }
            }
            FontMetrics {
                id: titleMetrics
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.metaSize
            }
        }
    }

    TapHandler {
        acceptedButtons: Qt.RightButton
        enabled: !row.renaming && !row.confirming && !row.selecting
        onTapped: row.openMore(false)
    }

    background: Rectangle {
        radius: row.theme.button
        color: row.confirming ? row.theme.errTint
            : row.renaming ? row.theme.raised
            : (row.selecting ? row.selected : row.isCurrent) ? row.theme.bubble
            : (row.hovered || row.menuOpen) ? row.theme.hover : "transparent"
        border.width: (row.renaming || row.visualFocus) ? row.theme.focus : 0
        border.color: row.theme.accent
    }

    contentItem: Item {
        readonly property real rightEdge: rightSide.visible && rightSide.width > 0
            ? rightSide.x - row.theme.gap : width - 8

        Item {
            objectName: "aiHistoryRowBox"
            visible: row.selecting && !row.renaming && !row.confirming
            x: 8
            width: row.theme.target
            height: row.theme.target
            anchors.verticalCenter: parent.verticalCenter
            Accessible.ignored: true

            AiGlyph {
                anchors.centerIn: parent
                width: row.theme.box
                name: row.selected ? "checkboxOn" : "checkboxOff"
                color: row.selected ? row.theme.accent : row.theme.secondary
            }
        }

        Column {
            id: summary
            visible: !row.renaming && !row.confirming
            x: row.selecting ? 8 + row.theme.target + row.theme.gap : 8
            width: Math.max(0, parent.rightEdge - x)
            anchors.verticalCenter: parent.verticalCenter
            spacing: 0

            Text {
                id: titleLabel
                objectName: "aiHistoryRowTitle"
                width: parent.width
                text: row.title
                textFormat: Text.PlainText
                // Arabic and Hebrew would else move to the right, away from the line below.
                horizontalAlignment: Text.AlignLeft
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.labelSize
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.labelLine
                color: row.theme.text
            }

            Text {
                id: metaLabel
                objectName: "aiHistoryRowMeta"
                visible: !row.isLive
                width: parent.width
                text: row.metaText
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.metaSize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.metaLine
                color: row.theme.secondary
            }

            Row {
                id: liveMeta
                visible: row.isLive
                width: parent.width
                clip: true
                spacing: 4

                Text {
                    text: row.modelName ? row.modelName + " ·" : ""
                    visible: row.modelName.length > 0
                    width: Math.min(implicitWidth, Math.max(0,
                        liveMeta.width - Math.min(liveLabel.implicitWidth, liveMeta.width) - liveMeta.spacing))
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.family: row.theme.sansFamily
                    font.pixelSize: row.theme.metaSize
                    font.weight: Font.Normal
                    lineHeightMode: Text.FixedHeight
                    lineHeight: row.theme.metaLine
                    color: row.theme.secondary
                }

                Text {
                    id: liveLabel
                    objectName: "aiHistoryRowLive"
                    width: Math.min(implicitWidth, liveMeta.width)
                    text: "Đang trả lời…"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.family: row.theme.sansFamily
                    font.pixelSize: row.theme.metaSize
                    font.weight: Font.Normal
                    lineHeightMode: Text.FixedHeight
                    lineHeight: row.theme.metaLine
                    color: row.theme.accent
                }
            }
        }

        Item {
            id: rightSide
            readonly property bool hasPin: row.showPin
            readonly property bool hasMark: !row.selecting && row.isCurrent
            readonly property bool hasOpenTag: row.selecting && row.isCurrent
            readonly property bool hasMore: row.showMore
            readonly property real pinW: hasPin ? row.theme.target : 0
            readonly property real markW: hasMark ? row.theme.icon : 0
            readonly property real openTagW: hasOpenTag ? Math.ceil(openTagLabel.implicitWidth) : 0
            readonly property real moreW: hasMore ? row.theme.target : 0
            readonly property int count: (hasPin ? 1 : 0) + (hasMark ? 1 : 0) + (hasOpenTag ? 1 : 0) + (hasMore ? 1 : 0)
            // Compute positions synchronously so toggling the menu button never lags a frame.
            width: pinW + markW + openTagW + moreW + Math.max(0, count - 1) * row.theme.gap
            height: row.theme.target
            x: parent.width - 8 - width
            anchors.verticalCenter: parent.verticalCenter
            visible: !row.renaming && !row.confirming && count > 0

            Item {
                objectName: "aiHistoryRowPin"
                visible: rightSide.hasPin
                x: 0
                width: row.theme.target
                height: row.theme.icon
                anchors.verticalCenter: parent.verticalCenter
                Accessible.ignored: true

                AiGlyph {
                    anchors.centerIn: parent
                    width: row.theme.icon
                    name: "pin"
                    color: row.theme.secondary
                }
            }

            AiGlyph {
                objectName: "aiHistoryRowMark"
                visible: rightSide.hasMark
                x: rightSide.hasPin ? rightSide.pinW + row.theme.gap : 0
                width: row.theme.icon
                height: row.theme.icon
                anchors.verticalCenter: parent.verticalCenter
                name: "check"
                color: row.theme.accent
            }

            Text {
                id: openTagLabel
                objectName: "aiHistoryRowOpen"
                visible: rightSide.hasOpenTag
                x: (rightSide.hasPin ? rightSide.pinW + row.theme.gap : 0)
                    + (rightSide.hasMark ? rightSide.markW + row.theme.gap : 0)
                height: row.theme.metaLine
                anchors.verticalCenter: parent.verticalCenter
                verticalAlignment: Text.AlignVCenter
                text: "Đang mở"
                textFormat: Text.PlainText
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.metaSize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.metaLine
                color: row.theme.secondary
                Accessible.ignored: true
            }

            T.AbstractButton {
                id: moreBtn
                objectName: "aiHistoryRowMore"
                visible: rightSide.hasMore
                enabled: rightSide.hasMore
                x: (rightSide.hasPin ? rightSide.pinW + row.theme.gap : 0)
                    + (rightSide.hasMark ? rightSide.markW + row.theme.gap : 0)
                    + (rightSide.hasOpenTag ? rightSide.openTagW + row.theme.gap : 0)
                width: row.theme.target
                height: row.theme.target
                anchors.verticalCenter: parent.verticalCenter
                padding: 0
                focusPolicy: activeFocusOnTab ? Qt.StrongFocus : Qt.ClickFocus
                activeFocusOnTab: row.tabStop || row.activeFocus || activeFocus
                hoverEnabled: true
                Accessible.role: Accessible.ButtonMenu
                Accessible.name: "Tùy chọn cho " + row.title

                Keys.onReturnPressed: event => {
                    if (!event.isAutoRepeat) {
                        focusReason = Qt.ShortcutFocusReason
                        clicked()
                    }
                }
                Keys.onEnterPressed: event => {
                    if (!event.isAutoRepeat) {
                        focusReason = Qt.ShortcutFocusReason
                        clicked()
                    }
                }
                Keys.onSpacePressed: event => {
                    focusReason = Qt.ShortcutFocusReason
                    event.accepted = false
                }
                Keys.onLeftPressed: row.forceActiveFocus(Qt.TabFocusReason)
                onClicked: row.moreClicked(moreBtn)

                background: Rectangle {
                    radius: row.theme.button
                    color: row.menuOpen ? row.theme.raised
                        : (moreBtn.hovered || moreBtn.down) ? row.theme.hover : "transparent"
                    border.width: moreBtn.visualFocus ? row.theme.focus : 0
                    border.color: row.theme.accent
                }

                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: row.theme.icon
                        name: "more"
                        color: row.menuOpen ? row.theme.accent : row.theme.text
                    }
                }
            }
        }

        // Inline rename mode.
        Item {
            anchors.fill: parent
            visible: row.renaming

            T.TextField {
                id: renameInput
                objectName: "aiHistoryRenameInput"
                x: 8
                y: 16
                width: Math.max(0, parent.width - 8 - 4 - row.theme.target - 4 - row.theme.target - 8)
                height: row.theme.labelLine
                padding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 4
                rightPadding: 4
                background: null
                verticalAlignment: TextInput.AlignVCenter
                horizontalAlignment: TextInput.AlignLeft
                clip: true
                selectByMouse: true
                // The selection stays while the search field or the header has the focus.
                persistentSelection: true
                color: row.theme.text
                placeholderTextColor: row.theme.text
                selectionColor: row.theme.selection
                selectedTextColor: row.theme.text
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.labelSize
                font.weight: Font.DemiBold
                Accessible.name: "Tên cuộc trò chuyện"

                onTextChanged: row.reportRename()
                onCursorPositionChanged: row.reportRename()
                onSelectionStartChanged: row.reportRename()
                onSelectionEndChanged: row.reportRename()
                Keys.onReturnPressed: event => {
                    if (row.composing) {
                        event.accepted = false
                        return
                    }
                    if (event.isAutoRepeat) {
                        event.accepted = true
                        return
                    }
                    if (row.canSaveRename)
                        row.renameSaveRequested(true)
                    event.accepted = true
                }
                Keys.onEnterPressed: event => {
                    if (row.composing) {
                        event.accepted = false
                        return
                    }
                    if (event.isAutoRepeat) {
                        event.accepted = true
                        return
                    }
                    if (row.canSaveRename)
                        row.renameSaveRequested(true)
                    event.accepted = true
                }
                Keys.onEscapePressed: event => {
                    if (row.composing) {
                        event.accepted = false
                        return
                    }
                    row.renameCancelRequested(true)
                    event.accepted = true
                }
            }

            Text {
                objectName: "aiHistoryRenameHint"
                visible: row.renaming && renameInput.text.length === 0 && !renameInput.preeditText
                x: renameInput.x + 4
                y: renameInput.y
                width: Math.min(Math.ceil(implicitWidth), Math.max(0, renameInput.width - 8))
                height: renameInput.height
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                text: "Tên cuộc trò chuyện"
                textFormat: Text.PlainText
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.labelSize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.labelLine
                color: row.theme.secondary
            }

            T.AbstractButton {
                id: renameSaveBtn
                objectName: "aiHistoryRenameSave"
                x: parent.width - 8 - width - 4 - row.theme.target
                y: Math.round((parent.height - height) / 2)
                width: row.theme.target
                height: row.theme.target
                padding: 0
                enabled: row.canSaveRename
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                hoverEnabled: true
                Accessible.name: "Lưu tên"
                onClicked: row.renameSaveRequested(renameSaveBtn.visualFocus)
                Keys.onReturnPressed: event => { if (!event.isAutoRepeat) clicked() }
                Keys.onEnterPressed: event => { if (!event.isAutoRepeat) clicked() }
                Keys.onEscapePressed: event => { row.renameCancelRequested(true); event.accepted = true }

                background: Rectangle {
                    radius: row.theme.button
                    color: renameSaveBtn.enabled && (renameSaveBtn.hovered || renameSaveBtn.down) ? row.theme.hover : "transparent"
                    border.width: renameSaveBtn.visualFocus ? row.theme.focus : 0
                    border.color: row.theme.accent
                }
                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: row.theme.icon
                        name: "check"
                        color: row.canSaveRename ? row.theme.accent : row.theme.disabled
                    }
                }
            }

            T.AbstractButton {
                id: renameCancelBtn
                objectName: "aiHistoryRenameCancel"
                x: parent.width - 8 - width
                y: Math.round((parent.height - height) / 2)
                width: row.theme.target
                height: row.theme.target
                padding: 0
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                hoverEnabled: true
                Accessible.name: "Hủy đổi tên"
                onClicked: row.renameCancelRequested(renameCancelBtn.visualFocus)
                Keys.onReturnPressed: event => { if (!event.isAutoRepeat) clicked() }
                Keys.onEnterPressed: event => { if (!event.isAutoRepeat) clicked() }
                Keys.onEscapePressed: event => { row.renameCancelRequested(true); event.accepted = true }

                background: Rectangle {
                    radius: row.theme.button
                    color: (renameCancelBtn.hovered || renameCancelBtn.down) ? row.theme.hover : "transparent"
                    border.width: renameCancelBtn.visualFocus ? row.theme.focus : 0
                    border.color: row.theme.accent
                }
                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: row.theme.icon
                        name: "close"
                        color: row.theme.text
                    }
                }
            }
        }

        // Inline single-row delete confirmation.
        Item {
            anchors.fill: parent
            visible: row.confirming

            Text {
                objectName: "aiHistoryConfirmText"
                x: 8
                y: 16
                width: Math.min(Math.ceil(implicitWidth), Math.max(0, confirmActions.x - row.theme.gap - x))
                height: row.theme.labelLine
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                text: "Xóa cuộc này khỏi Island?"
                textFormat: Text.PlainText
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.labelSize
                font.weight: Font.Medium
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.labelLine
                color: row.theme.text
            }

            Row {
                id: confirmActions
                x: parent.width - 8 - width
                y: Math.round((parent.height - height) / 2)
                spacing: 4

                AiAction {
                    id: confirmCancelBtn
                    objectName: "aiHistoryConfirmCancel"
                    theme: row.theme
                    text: "Hủy"
                    sidePadding: 8
                    onClicked: row.confirmCancelRequested(confirmCancelBtn.visualFocus)
                    Keys.onEscapePressed: event => { row.confirmCancelRequested(true); event.accepted = true }
                }

                AiAction {
                    id: confirmDeleteBtn
                    objectName: "aiHistoryConfirmDelete"
                    theme: row.theme
                    text: "Xóa"
                    destructive: true
                    sidePadding: 8
                    enabled: row.inView
                    onClicked: row.confirmDeleteRequested(confirmDeleteBtn.visualFocus)
                    Keys.onEscapePressed: event => { row.confirmCancelRequested(true); event.accepted = true }
                }
            }
        }
    }
}
