import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import "AiReplyStyle.js" as AiReplyStyle

// Exclusive desktop reply-style popup opened from Cài đặt AI (aiHeaderSettings).
// Renders all preset and custom prompts strictly as plain text and never logs custom prompts.
AiPopup {
    id: menu
    objectName: "aiReplyStylePopup"

    property var currentStyle: AiReplyStyle.defaultStyle()
    property bool loading: false
    property string loadError: ""
    property bool saving: false
    property string saveError: ""

    property bool formOpen: false
    property string draftPrompt: ""
    property string formError: ""
    property int current: -1
    property bool openByKeyboard: false
    property bool saveByKeyboard: false
    property bool suppressCloseSignal: false

    readonly property var choices: AiReplyStyle.choices
    readonly property int choiceCount: choices.length
    readonly property string activeKind: currentStyle && currentStyle.Kind ? String(currentStyle.Kind) : "default"
    readonly property int promptBytes: formLoader.item ? AiReplyStyle.utf8Bytes(formLoader.item.promptText) : 0
    readonly property string previewText: {
        if (current >= 0 && current < choiceCount) {
            const c = choices[current]
            if (c.kind === "custom")
                return activeKind === "custom" ? String(currentStyle.Prompt || "") : ""
            return c.prompt
        }
        return AiReplyStyle.resolvePrompt(currentStyle)
    }

    signal styleChosen(var style)
    signal retryLoadRequested()
    signal formCancelled()
    signal closedByUser()

    readonly property alias coverGuard: guard
    readonly property bool coversOpener: live && panel !== null && anchorItem !== null
        && y < anchorAt.y + anchorItem.height && y + height > anchorAt.y
        && x < anchorAt.x + anchorItem.width && x + width > anchorAt.x

    function isChosen(kind) {
        return activeKind === kind
    }

    function openCustomForm() {
        if (saving)
            return
        draftPrompt = activeKind === "custom" && currentStyle.Prompt ? String(currentStyle.Prompt) : ""
        formError = ""
        formOpen = true
        contentCol.forceLayout()
        if (menu.contentItem)
            menu.contentItem.contentY = 0
        if (formLoader.item)
            formLoader.item.focusInput()
        Qt.callLater(() => {
            if (!menu.visible || !menu.formOpen || !formLoader.item)
                return
            menu.reveal(formLoader)
            if (!formLoader.item.hasChildFocus())
                formLoader.item.focusInput()
        })
    }

    function cancelForm(restoreFocus) {
        const wasOpen = formOpen
        formOpen = false
        draftPrompt = ""
        formError = ""
        if (wasOpen && restoreFocus)
            formCancelled()
        if (menu.visible && menu.contentItem)
            contentCol.forceLayout()
        if (restoreFocus && menu.visible && menu.contentItem)
            menu.contentItem.forceActiveFocus(Qt.ShortcutFocusReason)
    }

    function submitCustom(byKeys) {
        if (saving || !formLoader.item)
            return
        const raw = formLoader.item.promptText
        const reason = AiReplyStyle.invalidPromptReason(raw)
        if (reason) {
            formError = reason
            Qt.callLater(() => {
                if (menu.visible && menu.formOpen && formLoader.item)
                    menu.reveal(formLoader.item.errorItem)
            })
            return
        }
        formError = ""
        saveByKeyboard = Boolean(byKeys)
        styleChosen({ Kind: "custom", Prompt: String(raw) })
    }

    function pickChoice(kind, byKeys) {
        if (saving)
            return
        if (kind === "custom") {
            openCustomForm()
            return
        }
        saveByKeyboard = Boolean(byKeys)
        styleChosen({ Kind: String(kind) })
    }

    function onSaveSucceeded() {
        const byKeys = saveByKeyboard
        saveByKeyboard = false
        cancelForm(false)
        if (!visible && !opened)
            return
        if (byKeys)
            dismiss()
        else
            close()
    }

    function sayMark() {
        if (!opened || !keyboard || formOpen || current < 0 || current >= choiceCount)
            return
        say(String(choices[current].label) + ", " + (current + 1) + "/" + choiceCount)
    }

    function step(delta) {
        if (formOpen || choiceCount === 0)
            return
        const from = current < 0 && delta < 0 ? choiceCount : current
        const next = from + delta
        if (next >= 0 && next < choiceCount) {
            current = next
            reveal(choiceRows.itemAt(next))
        }
    }

    function activateCurrent() {
        if (formOpen || current < 0 || current >= choiceCount)
            return
        const c = choices[current]
        if (c)
            pickChoice(c.kind, keyboard)
    }

    function closeSilently() {
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    menuWidth: theme ? (theme.wide ? 296 : 264) : 272
    bodyHeight: formOpen
        ? (menuHeader.height + contentCol.spacing + (formLoader.item ? formLoader.item.boxHeight : 0))
        : contentCol.implicitHeight
    // Handle outside clicks here so custom editor buttons/inputs never trip AiPopup's watch,
    // and let Escape in the custom form return to choices instead of closing the whole popup.
    closePolicy: formOpen ? C.Popup.NoAutoClose : C.Popup.CloseOnEscape

    readonly property Item outsideWatch: Item {
        parent: menu.panel
        anchors.fill: parent
        z: 1001
        visible: menu.live && menu.panel !== null

        PointHandler {
            acceptedButtons: Qt.AllButtons
            onActiveChanged: {
                if (!active)
                    return
                const sp = point.scenePosition
                if (menu.opener && menu.opener.visible && menu.opener.contains(menu.opener.mapFromItem(null, sp.x, sp.y)))
                    return
                const face = menu.background || menu.contentItem || menu
                if (face && face.contains(face.mapFromItem(null, sp.x, sp.y)))
                    return
                menu.close()
            }
        }
    }

    onAboutToShow: {
        guard.restart()
        formError = ""
        saveByKeyboard = false
        const byKeys = openByKeyboard || (opener && opener.visualFocus === true)
        keyboard = Boolean(byKeys)
        current = byKeys && choiceCount > 0 ? 0 : -1
    }
    onOpened: {
        if (openByKeyboard) {
            keyboard = true
            if (current < 0 && choiceCount > 0)
                current = 0
            openByKeyboard = false
        }
        if (!formOpen && menu.contentItem)
            menu.contentItem.forceActiveFocus()
        if (current >= 0)
            reveal(choiceRows.itemAt(current))
        sayMark()
    }
    onCurrentChanged: sayMark()
    onClosed: {
        openByKeyboard = false
        saveByKeyboard = false
        cancelForm(false)
        if (!suppressCloseSignal)
            closedByUser()
    }
    onSaveErrorChanged: {
        if (saveError.length > 0 && formOpen) {
            formError = saveError
            Qt.callLater(() => {
                if (menu.visible && menu.formOpen && formLoader.item)
                    menu.reveal(formLoader.item.errorItem)
            })
        }
    }

    onKeyPressed: event => {
        if (formOpen) {
            if (event.key === Qt.Key_Escape) {
                cancelForm(true)
                event.accepted = true
            }
            return
        }
        if (event.key === Qt.Key_Tab && retryBtn.visible && retryBtn.enabled && current === choiceCount - 1) {
            keyboard = true
            retryBtn.forceActiveFocus(Qt.TabFocusReason)
            event.accepted = true
            return
        }
        if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
            keyboard = true
            step(1)
        } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab) {
            keyboard = true
            step(-1)
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            if (!event.isAutoRepeat) {
                keyboard = true
                activateCurrent()
            }
        } else {
            return
        }
        event.accepted = true
    }

    Column {
        id: contentCol
        width: menu.innerWidth
        spacing: 4

        Item {
            id: menuHeader
            width: parent.width
            height: 24

            Row {
                anchors.left: parent.left
                anchors.leftMargin: 6
                anchors.verticalCenter: parent.verticalCenter
                spacing: 6

                AiGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: menu.theme.small + 1
                    name: "wand"
                    color: menu.theme.accent
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Phong cách trả lời"
                    textFormat: Text.PlainText
                    font.family: menu.theme.sansFamily
                    font.pixelSize: menu.theme.metaSize
                    font.weight: Font.DemiBold
                    color: menu.theme.secondary
                }
            }
        }

        Repeater {
            id: choiceRows
            model: menu.choices

            delegate: T.ItemDelegate {
                id: row
                required property var modelData
                required property int index
                readonly property string kind: String(modelData.kind)
                readonly property string label: String(modelData.label)
                readonly property bool chosen: menu.isChosen(kind)
                readonly property color ink: !enabled ? menu.theme.disabled
                    : chosen ? menu.theme.accent : menu.theme.text

                objectName: "aiReplyStyleRow"
                visible: !menu.formOpen
                enabled: !menu.saving
                checked: chosen
                text: label
                highlighted: menu.current === index
                focusPolicy: Qt.NoFocus
                hoverEnabled: true
                width: contentCol.width
                height: menu.theme.control - 2
                leftPadding: 8
                rightPadding: 8

                Connections {
                    target: menu
                    function onStirred(where) {
                        if (!menu.formOpen && menu.under(row, where)) {
                            menu.keyboard = false
                            menu.current = row.index
                        }
                    }
                }
                onClicked: {
                    if (menu.formOpen || menu.saving)
                        return
                    menu.keyboard = false
                    menu.pickChoice(row.kind, false)
                }

                Accessible.role: Accessible.MenuItem
                Accessible.name: row.label
                Accessible.checkable: true
                Accessible.checked: row.chosen

                contentItem: Item {
                    Text {
                        anchors.left: parent.left
                        anchors.right: checkIcon.visible ? checkIcon.left : parent.right
                        anchors.rightMargin: checkIcon.visible ? 6 : 0
                        anchors.verticalCenter: parent.verticalCenter
                        text: row.label
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        font.family: menu.theme.sansFamily
                        font.pixelSize: menu.theme.labelSize
                        font.weight: Font.Medium
                        color: row.ink
                    }

                    AiGlyph {
                        id: checkIcon
                        visible: row.chosen
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: menu.theme.icon - 2
                        name: "check"
                        color: row.ink
                    }
                }

                background: Rectangle {
                    radius: menu.theme.button
                    color: row.chosen ? menu.theme.bubble
                        : row.highlighted ? menu.theme.hover : "transparent"
                    border.width: menu.keyboard && row.highlighted ? menu.theme.focus : 0
                    border.color: menu.theme.accent
                }
            }
        }

        // Load editor lazily so closed popups never expose extra TextArea nodes to tree walkers.
        Loader {
            id: formLoader
            active: menu.formOpen
            visible: active
            width: parent.width
            height: active && item ? item.boxHeight : 0
            sourceComponent: Component {
                Rectangle {
                    id: formBox
                    readonly property string promptText: promptInput.text
                    readonly property Item errorItem: formErrorText
                    readonly property real boxHeight: formCol.implicitHeight + 16
                    function focusInput() { promptInput.forceActiveFocus(Qt.TabFocusReason) }
                    function hasChildFocus() { return promptInput.activeFocus || cancelBtn.activeFocus || saveBtn.activeFocus }

                    width: formLoader.width
                    height: boxHeight
                    radius: menu.theme.button
                    color: menu.theme.panel
                    border.width: 1
                    border.color: menu.theme.outline

                    ColumnLayout {
                        id: formCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.margins: 8
                        spacing: 6

                        Text {
                            Layout.fillWidth: true
                            text: "Tùy chỉnh phong cách"
                            textFormat: Text.PlainText
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize
                            font.weight: Font.DemiBold
                            color: menu.theme.text
                        }

                        Rectangle {
                            id: promptBox
                            Layout.fillWidth: true
                            Layout.preferredHeight: 80
                            radius: menu.theme.corner
                            color: menu.theme.raised
                            border.width: promptInput.activeFocus ? menu.theme.focus : 1
                            border.color: promptInput.activeFocus ? menu.theme.accent : menu.theme.outline
                            clip: true

                            C.ScrollView {
                                id: promptScroll
                                anchors.fill: parent
                                anchors.margins: 2
                                clip: true
                                padding: 0
                                topPadding: 0
                                bottomPadding: 0
                                leftPadding: 0
                                rightPadding: 0
                                contentWidth: availableWidth
                                C.ScrollBar.horizontal.policy: C.ScrollBar.AlwaysOff
                                C.ScrollBar.vertical.policy: C.ScrollBar.AsNeeded
                                background: null
                                Component.onCompleted: {
                                    if (contentItem && "boundsBehavior" in contentItem)
                                        contentItem.boundsBehavior = Flickable.StopAtBounds
                                }

                                C.TextArea {
                                    id: promptInput
                                    objectName: "aiReplyStylePromptInput"
                                    enabled: !menu.saving
                                    textFormat: TextEdit.PlainText
                                    wrapMode: TextEdit.Wrap
                                    topPadding: 4
                                    bottomPadding: 4
                                    leftPadding: 6
                                    rightPadding: 6
                                    placeholderText: "Hướng dẫn riêng (tối đa 1024 byte UTF-8)"
                                    font.family: menu.theme.sansFamily
                                    font.pixelSize: menu.theme.metaSize
                                    color: menu.theme.text
                                    placeholderTextColor: menu.theme.secondary
                                    Accessible.name: "Hướng dẫn phong cách trả lời tùy chỉnh"
                                    background: null

                                    function ensureCursorVisible() {
                                        const flick = promptScroll.contentItem
                                        if (!flick || flick.contentY === undefined || flick.height <= 0)
                                            return
                                        const r = cursorRectangle
                                        const top = r.y
                                        const bot = r.y + r.height
                                        const totalH = Math.max(flick.contentHeight, implicitHeight)
                                        const maxY = Math.max(0, totalH - flick.height)
                                        if (top < flick.contentY)
                                            flick.contentY = Math.max(0, top)
                                        else if (bot > flick.contentY + flick.height)
                                            flick.contentY = Math.min(maxY, bot - flick.height)
                                    }

                                    Component.onCompleted: text = menu.draftPrompt
                                    onCursorRectangleChanged: ensureCursorVisible()
                                    Keys.onTabPressed: event => {
                                        if (cancelBtn.enabled)
                                            cancelBtn.forceActiveFocus(Qt.TabFocusReason)
                                        event.accepted = true
                                    }
                                    Keys.onBacktabPressed: event => {
                                        if (saveBtn.enabled)
                                            saveBtn.forceActiveFocus(Qt.BacktabFocusReason)
                                        event.accepted = true
                                    }
                                    Keys.onEscapePressed: event => {
                                        menu.cancelForm(true)
                                        event.accepted = true
                                    }
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: menu.promptBytes + "/" + AiReplyStyle.maxPromptBytes + " byte"
                            textFormat: Text.PlainText
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize - 1
                            color: menu.promptBytes > AiReplyStyle.maxPromptBytes ? menu.theme.error : menu.theme.secondary
                        }

                        Text {
                            id: formErrorText
                            Layout.fillWidth: true
                            visible: menu.formError.length > 0
                            text: menu.formError
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize
                            color: menu.theme.error
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Item { Layout.fillWidth: true }

                            C.Button {
                                id: cancelBtn
                                objectName: "aiReplyStyleCancel"
                                text: "Hủy"
                                enabled: !menu.saving
                                focusPolicy: Qt.StrongFocus
                                activeFocusOnTab: enabled
                                leftPadding: 10
                                rightPadding: 10
                                topPadding: 4
                                bottomPadding: 4
                                Accessible.role: Accessible.Button
                                Accessible.name: "Hủy"
                                onClicked: menu.cancelForm(true)
                                Keys.onTabPressed: event => {
                                    if (saveBtn.enabled)
                                        saveBtn.forceActiveFocus(Qt.TabFocusReason)
                                    event.accepted = true
                                }
                                Keys.onBacktabPressed: event => {
                                    if (promptInput.enabled)
                                        promptInput.forceActiveFocus(Qt.BacktabFocusReason)
                                    event.accepted = true
                                }
                                Keys.onReturnPressed: event => {
                                    if (enabled && !event.isAutoRepeat) {
                                        menu.cancelForm(true)
                                        event.accepted = true
                                    }
                                }
                                Keys.onEnterPressed: event => {
                                    if (enabled && !event.isAutoRepeat) {
                                        menu.cancelForm(true)
                                        event.accepted = true
                                    }
                                }
                                Keys.onEscapePressed: event => {
                                    menu.cancelForm(true)
                                    event.accepted = true
                                }
                                background: Rectangle {
                                    radius: menu.theme.corner
                                    color: cancelBtn.hovered ? menu.theme.hover : menu.theme.raised
                                    border.width: cancelBtn.visualFocus ? menu.theme.focus : 1
                                    border.color: cancelBtn.visualFocus ? menu.theme.accent : menu.theme.outline
                                }
                                contentItem: Text {
                                    text: cancelBtn.text
                                    textFormat: Text.PlainText
                                    font.family: menu.theme.sansFamily
                                    font.pixelSize: menu.theme.metaSize
                                    color: menu.theme.text
                                }
                            }

                            C.Button {
                                id: saveBtn
                                objectName: "aiReplyStyleSave"
                                text: "Lưu"
                                enabled: !menu.saving
                                focusPolicy: Qt.StrongFocus
                                activeFocusOnTab: enabled
                                leftPadding: 10
                                rightPadding: 10
                                topPadding: 4
                                bottomPadding: 4
                                Accessible.role: Accessible.Button
                                Accessible.name: "Lưu"
                                onClicked: menu.submitCustom(saveBtn.visualFocus)
                                Keys.onTabPressed: event => {
                                    if (promptInput.enabled)
                                        promptInput.forceActiveFocus(Qt.TabFocusReason)
                                    event.accepted = true
                                }
                                Keys.onBacktabPressed: event => {
                                    if (cancelBtn.enabled)
                                        cancelBtn.forceActiveFocus(Qt.BacktabFocusReason)
                                    event.accepted = true
                                }
                                Keys.onReturnPressed: event => {
                                    if (enabled && !event.isAutoRepeat) {
                                        menu.submitCustom(true)
                                        event.accepted = true
                                    }
                                }
                                Keys.onEnterPressed: event => {
                                    if (enabled && !event.isAutoRepeat) {
                                        menu.submitCustom(true)
                                        event.accepted = true
                                    }
                                }
                                Keys.onEscapePressed: event => {
                                    menu.cancelForm(true)
                                    event.accepted = true
                                }
                                background: Rectangle {
                                    radius: menu.theme.corner
                                    color: saveBtn.enabled ? menu.theme.accent : menu.theme.panel
                                    border.width: saveBtn.visualFocus ? menu.theme.focus : 0
                                    border.color: menu.theme.text
                                }
                                contentItem: Text {
                                    text: saveBtn.text
                                    textFormat: Text.PlainText
                                    font.family: menu.theme.sansFamily
                                    font.pixelSize: menu.theme.metaSize
                                    font.weight: Font.Medium
                                    color: saveBtn.enabled ? menu.theme.accentText : menu.theme.disabled
                                }
                            }
                        }
                    }
                }
            }
        }

        Text {
            visible: !menu.formOpen && menu.loading && !menu.saving
            width: parent.width - 12
            x: 6
            text: "Đang tải…"
            textFormat: Text.PlainText
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize
            color: menu.theme.secondary
        }

        RowLayout {
            visible: !menu.formOpen && !menu.loading && menu.loadError.length > 0
            width: parent.width - 12
            x: 6
            spacing: 6

            Text {
                Layout.fillWidth: true
                text: menu.loadError
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.family: menu.theme.sansFamily
                font.pixelSize: menu.theme.metaSize
                color: menu.theme.error
            }

            C.ToolButton {
                id: retryBtn
                objectName: "aiReplyStyleRetry"
                text: "Thử lại"
                enabled: !menu.saving && !menu.formOpen && !menu.loading && menu.loadError.length > 0
                height: 20
                leftPadding: 6
                rightPadding: 6
                topPadding: 0
                bottomPadding: 0
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: enabled
                Accessible.role: Accessible.Button
                Accessible.name: "Thử lại tải phong cách trả lời"
                onVisibleChanged: {
                    if (!visible && activeFocus && menu.visible && !menu.formOpen && menu.contentItem)
                        menu.contentItem.forceActiveFocus(Qt.ShortcutFocusReason)
                }
                onClicked: menu.retryLoadRequested()
                Keys.onTabPressed: event => {
                    if (menu.contentItem) {
                        menu.current = 0
                        menu.contentItem.forceActiveFocus(Qt.TabFocusReason)
                    }
                    event.accepted = true
                }
                Keys.onBacktabPressed: event => {
                    if (menu.contentItem)
                        menu.contentItem.forceActiveFocus(Qt.BacktabFocusReason)
                    event.accepted = true
                }
                Keys.onReturnPressed: event => {
                    if (enabled && !event.isAutoRepeat) {
                        menu.retryLoadRequested()
                        event.accepted = true
                    }
                }
                Keys.onEnterPressed: event => {
                    if (enabled && !event.isAutoRepeat) {
                        menu.retryLoadRequested()
                        event.accepted = true
                    }
                }
                background: Rectangle {
                    radius: menu.theme.corner
                    color: retryBtn.hovered ? menu.theme.hover : "transparent"
                    border.width: retryBtn.visualFocus ? menu.theme.focus : 0
                    border.color: menu.theme.accent
                }
                contentItem: Text {
                    text: retryBtn.text
                    textFormat: Text.PlainText
                    font.family: menu.theme.sansFamily
                    font.pixelSize: menu.theme.metaSize
                    color: retryBtn.enabled ? menu.theme.accent : menu.theme.disabled
                }
            }
        }

        Text {
            visible: !menu.formOpen && menu.previewText.length > 0
            width: parent.width - 12
            x: 6
            topPadding: 2
            text: menu.previewText
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize - 1
            color: menu.theme.secondary
        }

        Text {
            visible: !menu.formOpen && menu.saveError.length > 0
            width: parent.width - 12
            x: 6
            text: menu.saveError
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize
            color: menu.theme.error
        }
    }

    MouseArea {
        anchors.fill: contentCol
        enabled: menu.coversOpener && guard.running
        acceptedButtons: Qt.AllButtons

        Timer {
            id: guard
            interval: Qt.styleHints.mouseDoubleClickInterval
        }
    }
}
