import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import "AiQuickAction.js" as AiQuickAction

// Exclusive desktop quick-action menu listing the 6 presets, custom templates
// from quick-list, and an inline CRUD form persisted via quick-save:.
AiPopup {
    id: menu
    objectName: "aiQuickActionMenu"

    property var presets: AiQuickAction.presets
    property var customTemplates: []
    property var selectedAction: null
    property bool listLoaded: false
    property bool listLoading: false
    property string listError: ""
    property bool saving: false
    property string saveError: ""

    property string formMode: "" // "" | "add" | "edit"
    property int editIndex: -1
    property string draftName: ""
    property string draftPrompt: ""
    property string formError: ""
    property int current: -1
    property bool suppressCloseSignal: false

    readonly property int presetCount: Array.isArray(presets) ? presets.length : 0
    readonly property int customCount: Array.isArray(customTemplates) ? customTemplates.length : 0
    readonly property int navCount: presetCount + customCount
    readonly property bool formOpen: formMode !== ""
    readonly property bool atCap: customCount >= AiQuickAction.maxTemplates
    readonly property int promptBytes: formLoader.item ? AiQuickAction.utf8Bytes(formLoader.item.promptText) : 0

    signal actionChosen(var entry)
    signal saveListRequested(var templates, var meta)
    signal retryListRequested()
    signal pointerChosen()
    signal closedByUser()

    readonly property alias coverGuard: guard
    readonly property bool coversOpener: live && panel !== null && anchorItem !== null
        && y < anchorAt.y + anchorItem.height && y + height > anchorAt.y
        && x < anchorAt.x + anchorItem.width && x + width > anchorAt.x

    function isSelected(kind, label) {
        return Boolean(selectedAction && selectedAction.kind === kind && selectedAction.label === label)
    }

    function openAddForm() {
        if (!listLoaded || saving || atCap)
            return
        draftName = ""
        draftPrompt = ""
        editIndex = -1
        formError = ""
        formMode = "add"
        contentCol.forceLayout()
        if (menu.contentItem)
            menu.contentItem.contentY = 0
        Qt.callLater(() => {
            if (!menu.visible || !menu.formOpen || !formLoader.item)
                return
            menu.reveal(formLoader)
            formLoader.item.focusName()
        })
    }

    function openEditForm(index) {
        if (!listLoaded || saving || index < 0 || index >= customCount)
            return
        const tpl = customTemplates[index]
        if (!tpl)
            return
        draftName = String(tpl.Name)
        draftPrompt = String(tpl.Prompt)
        editIndex = index
        formError = ""
        formMode = "edit"
        contentCol.forceLayout()
        if (menu.contentItem)
            menu.contentItem.contentY = 0
        Qt.callLater(() => {
            if (!menu.visible || !menu.formOpen || !formLoader.item)
                return
            menu.reveal(formLoader)
            formLoader.item.focusName()
        })
    }

    function cancelForm(restoreFocus) {
        formMode = ""
        editIndex = -1
        draftName = ""
        draftPrompt = ""
        formError = ""
        if (menu.visible && menu.contentItem)
            contentCol.forceLayout()
        if (restoreFocus && menu.visible && menu.contentItem)
            menu.contentItem.forceActiveFocus(Qt.ShortcutFocusReason)
    }

    function submitForm() {
        if (!listLoaded || saving || !formLoader.item)
            return
        const check = AiQuickAction.validateTemplateDraft(
            formLoader.item.nameText, formLoader.item.promptText, customTemplates, formMode === "edit" ? editIndex : -1)
        if (!check.ok) {
            formError = check.error
            reveal(formLoader.item.errorItem)
            return
        }
        const nextList = customTemplates.map(t => ({ Name: String(t.Name), Prompt: String(t.Prompt) }))
        let meta = null
        if (formMode === "edit" && editIndex >= 0 && editIndex < nextList.length) {
            const oldName = String(nextList[editIndex].Name)
            nextList[editIndex] = { Name: check.name, Prompt: check.prompt }
            meta = { kind: "edit", oldName: oldName, newName: check.name, newPrompt: check.prompt }
        } else {
            if (nextList.length >= AiQuickAction.maxTemplates) {
                formError = "Tối đa " + AiQuickAction.maxTemplates + " mẫu tác vụ."
                reveal(formLoader.item.errorItem)
                return
            }
            nextList.push({ Name: check.name, Prompt: check.prompt })
            meta = { kind: "add", newName: check.name, newPrompt: check.prompt }
        }
        formError = ""
        saveListRequested(nextList, meta)
    }

    function deleteTemplateAt(index) {
        if (!listLoaded || saving || index < 0 || index >= customCount)
            return
        const oldName = String(customTemplates[index].Name)
        const nextList = []
        for (let i = 0; i < customCount; ++i) {
            if (i !== index)
                nextList.push({ Name: String(customTemplates[i].Name), Prompt: String(customTemplates[i].Prompt) })
        }
        formError = ""
        saveListRequested(nextList, { kind: "delete", oldName: oldName })
    }

    function onSaveSucceeded() {
        if (formOpen)
            cancelForm(true)
    }

    function step(delta) {
        if (formOpen || navCount === 0)
            return
        const from = current < 0 && delta < 0 ? navCount : current
        const next = from + delta
        if (next >= 0 && next < navCount) {
            current = next
            const target = next < presetCount
                ? presetRows.itemAt(next)
                : customRows.itemAt(next - presetCount)
            reveal(target)
        }
    }

    function pickEntry(kind, label, prompt) {
        const byKeys = keyboard
        close()
        actionChosen({ kind: kind, label: String(label), prompt: String(prompt) })
        if (!byKeys)
            pointerChosen()
    }

    function activateCurrent() {
        if (formOpen || current < 0 || current >= navCount)
            return
        if (current < presetCount) {
            const p = presets[current]
            if (p)
                pickEntry("preset", p.label, p.prompt)
        } else {
            const c = customTemplates[current - presetCount]
            if (c)
                pickEntry("custom", c.Name, c.Prompt)
        }
    }

    function closeSilently() {
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    readonly property string previewText: {
        if (current >= 0 && current < presetCount && presets[current])
            return String(presets[current].prompt)
        if (current >= presetCount && current < navCount && customTemplates[current - presetCount])
            return String(customTemplates[current - presetCount].Prompt)
        if (selectedAction && selectedAction.prompt)
            return String(selectedAction.prompt)
        return ""
    }

    menuWidth: theme ? (theme.wide ? 304 : 268) : 280
    bodyHeight: formOpen
        ? (menuHeader.height + contentCol.spacing + (formLoader.item ? formLoader.item.boxHeight : 0))
        : contentCol.implicitHeight
    // Handle outside clicks inside the menu itself so AiPopup's watch never closes on CRUD controls or inputs.
    closePolicy: C.Popup.CloseOnEscape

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
        current = opener && opener.visualFocus === true && navCount > 0 ? 0 : -1
    }
    onClosed: {
        cancelForm(false)
        if (!suppressCloseSignal)
            closedByUser()
    }
    onSaveErrorChanged: {
        if (saveError.length > 0 && formOpen) {
            formError = saveError
            if (formLoader.item)
                reveal(formLoader.item.errorItem)
        }
    }
    onCustomTemplatesChanged: {
        if (current >= navCount)
            current = navCount - 1
    }

    onKeyPressed: event => {
        if (formOpen) {
            if (event.key === Qt.Key_Escape) {
                cancelForm(true)
                event.accepted = true
            }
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
                    name: "bolt"
                    color: menu.theme.accent
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Tác vụ nhanh"
                    textFormat: Text.PlainText
                    font.family: menu.theme.sansFamily
                    font.pixelSize: menu.theme.metaSize
                    font.weight: Font.DemiBold
                    color: menu.theme.secondary
                }
            }

            C.ToolButton {
                id: addBtn
                objectName: "aiQuickActionAdd"
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                height: 22
                leftPadding: 6
                rightPadding: 6
                topPadding: 0
                bottomPadding: 0
                enabled: menu.listLoaded && !menu.saving && !menu.atCap && !menu.formOpen
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: enabled
                hoverEnabled: true
                Accessible.role: Accessible.Button
                Accessible.name: "Thêm mẫu tác vụ"
                onClicked: menu.openAddForm()
                Keys.onReturnPressed: if (enabled) menu.openAddForm()
                Keys.onEnterPressed: if (enabled) menu.openAddForm()

                background: Rectangle {
                    radius: menu.theme.corner
                    color: addBtn.hovered && addBtn.enabled ? menu.theme.hover : "transparent"
                    border.width: addBtn.visualFocus ? menu.theme.focus : 0
                    border.color: menu.theme.accent
                }
                contentItem: Row {
                    spacing: 3
                    AiGlyph {
                        anchors.verticalCenter: parent.verticalCenter
                        width: menu.theme.small
                        name: "plus"
                        color: addBtn.enabled ? menu.theme.accent : menu.theme.disabled
                    }
                    Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "Thêm"
                        textFormat: Text.PlainText
                        font.family: menu.theme.sansFamily
                        font.pixelSize: menu.theme.metaSize
                        font.weight: Font.Medium
                        color: addBtn.enabled ? menu.theme.accent : menu.theme.disabled
                    }
                }
            }
        }

        Repeater {
            id: presetRows
            model: menu.presets

            delegate: T.ItemDelegate {
                id: pRow
                required property var modelData
                required property int index
                readonly property string label: String(modelData.label)
                readonly property string prompt: String(modelData.prompt)
                readonly property bool chosen: menu.isSelected("preset", label)
                readonly property color ink: chosen ? menu.theme.accent : menu.theme.text

                objectName: "aiQuickActionPresetRow"
                visible: !menu.formOpen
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
                        if (!menu.formOpen && menu.under(pRow, where)) {
                            menu.keyboard = false
                            menu.current = pRow.index
                        }
                    }
                }
                onClicked: {
                    if (menu.formOpen)
                        return
                    menu.keyboard = false
                    menu.pickEntry("preset", pRow.label, pRow.prompt)
                }

                Accessible.role: Accessible.MenuItem
                Accessible.name: pRow.label
                Accessible.description: pRow.prompt
                Accessible.checkable: true
                Accessible.checked: pRow.chosen

                contentItem: Item {
                    Text {
                        anchors.left: parent.left
                        anchors.right: pCheck.visible ? pCheck.left : parent.right
                        anchors.rightMargin: pCheck.visible ? 6 : 0
                        anchors.verticalCenter: parent.verticalCenter
                        text: pRow.label
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        font.family: menu.theme.sansFamily
                        font.pixelSize: menu.theme.labelSize
                        font.weight: Font.Medium
                        color: pRow.ink
                    }

                    AiGlyph {
                        id: pCheck
                        visible: pRow.chosen
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: menu.theme.icon - 2
                        name: "check"
                        color: pRow.ink
                    }
                }

                background: Rectangle {
                    radius: menu.theme.button
                    color: pRow.chosen ? menu.theme.bubble
                        : pRow.highlighted ? menu.theme.hover : "transparent"
                    border.width: menu.keyboard && pRow.highlighted ? menu.theme.focus : 0
                    border.color: menu.theme.accent
                }
            }
        }

        Rectangle {
            visible: !menu.formOpen
            width: parent.width - 12
            x: 6
            height: 1
            color: menu.theme.hairline
        }

        RowLayout {
            visible: !menu.formOpen
            width: parent.width
            spacing: 6

            Text {
                Layout.fillWidth: true
                Layout.leftMargin: 6
                text: "Mẫu của bạn (" + menu.customCount + "/" + AiQuickAction.maxTemplates + ")"
                textFormat: Text.PlainText
                font.family: menu.theme.sansFamily
                font.pixelSize: menu.theme.metaSize
                font.weight: Font.DemiBold
                color: menu.theme.secondary
            }

            C.ToolButton {
                visible: menu.listError.length > 0 && !menu.listLoading
                Layout.rightMargin: 2
                height: 20
                leftPadding: 6
                rightPadding: 6
                topPadding: 0
                bottomPadding: 0
                onClicked: menu.retryListRequested()
                background: Rectangle {
                    radius: menu.theme.corner
                    color: parent.hovered ? menu.theme.hover : "transparent"
                }
                contentItem: Text {
                    text: "Thử lại"
                    textFormat: Text.PlainText
                    font.family: menu.theme.sansFamily
                    font.pixelSize: menu.theme.metaSize
                    color: menu.theme.accent
                }
            }
        }

        Text {
            visible: !menu.formOpen && menu.listLoading
            width: parent.width - 12
            x: 6
            text: "Đang tải mẫu…"
            textFormat: Text.PlainText
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize
            color: menu.theme.secondary
        }

        Text {
            visible: !menu.formOpen && !menu.listLoading && menu.listError.length > 0
            width: parent.width - 12
            x: 6
            text: menu.listError
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize
            color: menu.theme.error
        }

        Text {
            visible: !menu.formOpen && !menu.listLoading && menu.listError.length === 0 && menu.customCount === 0
            width: parent.width - 12
            x: 6
            text: "Chưa có mẫu riêng."
            textFormat: Text.PlainText
            font.family: menu.theme.sansFamily
            font.pixelSize: menu.theme.metaSize
            color: menu.theme.secondary
        }

        Repeater {
            id: customRows
            model: menu.customTemplates

            delegate: Rectangle {
                id: cRow
                required property var modelData
                required property int index
                readonly property string label: modelData && modelData.Name !== undefined ? String(modelData.Name) : ""
                readonly property string prompt: modelData && modelData.Prompt !== undefined ? String(modelData.Prompt) : ""
                readonly property bool chosen: menu.isSelected("custom", label)
                readonly property bool highlighted: menu.current === (menu.presetCount + index)
                readonly property color ink: chosen ? menu.theme.accent : menu.theme.text

                objectName: "aiQuickActionCustomRow"
                visible: !menu.formOpen
                width: contentCol.width
                height: menu.theme.control - 2
                radius: menu.theme.button
                color: chosen ? menu.theme.bubble : highlighted ? menu.theme.hover : "transparent"
                border.width: menu.keyboard && highlighted ? menu.theme.focus : 0
                border.color: menu.theme.accent

                Connections {
                    target: menu
                    function onStirred(where) {
                        if (!menu.formOpen && menu.under(cRow, where)) {
                            menu.keyboard = false
                            menu.current = menu.presetCount + cRow.index
                        }
                    }
                }

                T.ItemDelegate {
                    id: cPick
                    anchors.left: parent.left
                    anchors.right: cActions.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    leftPadding: 8
                    rightPadding: 4
                    focusPolicy: Qt.NoFocus
                    hoverEnabled: true
                    background: null
                    Accessible.role: Accessible.MenuItem
                    Accessible.name: cRow.label
                    Accessible.description: cRow.prompt
                    Accessible.checkable: true
                    Accessible.checked: cRow.chosen
                    onClicked: {
                        if (menu.formOpen)
                            return
                        menu.keyboard = false
                        menu.pickEntry("custom", cRow.label, cRow.prompt)
                    }
                    contentItem: Text {
                        text: cRow.label
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        verticalAlignment: Text.AlignVCenter
                        font.family: menu.theme.sansFamily
                        font.pixelSize: menu.theme.labelSize
                        font.weight: Font.Medium
                        color: cRow.ink
                    }
                }

                Row {
                    id: cActions
                    anchors.right: parent.right
                    anchors.rightMargin: 4
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 2

                    C.ToolButton {
                        id: editBtn
                        objectName: "aiQuickActionEdit"
                        width: 22
                        height: 22
                        padding: 0
                        enabled: menu.listLoaded && !menu.saving
                        focusPolicy: Qt.StrongFocus
                        activeFocusOnTab: enabled
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: "Sửa mẫu " + cRow.label
                        onClicked: menu.openEditForm(cRow.index)
                        background: Rectangle {
                            radius: menu.theme.corner
                            color: editBtn.hovered && editBtn.enabled ? menu.theme.panel : "transparent"
                            border.width: editBtn.visualFocus ? menu.theme.focus : 0
                            border.color: menu.theme.accent
                        }
                        contentItem: Item {
                            AiGlyph {
                                anchors.centerIn: parent
                                width: menu.theme.small
                                name: "pencil"
                                color: editBtn.enabled ? menu.theme.secondary : menu.theme.disabled
                            }
                        }
                    }

                    C.ToolButton {
                        id: deleteBtn
                        objectName: "aiQuickActionDelete"
                        width: 22
                        height: 22
                        padding: 0
                        enabled: menu.listLoaded && !menu.saving
                        focusPolicy: Qt.StrongFocus
                        activeFocusOnTab: enabled
                        hoverEnabled: true
                        Accessible.role: Accessible.Button
                        Accessible.name: "Xóa mẫu " + cRow.label
                        onClicked: menu.deleteTemplateAt(cRow.index)
                        background: Rectangle {
                            radius: menu.theme.corner
                            color: deleteBtn.hovered && deleteBtn.enabled ? menu.theme.errTint : "transparent"
                            border.width: deleteBtn.visualFocus ? menu.theme.focus : 0
                            border.color: menu.theme.accent
                        }
                        contentItem: Item {
                            AiGlyph {
                                anchors.centerIn: parent
                                width: menu.theme.small
                                name: "trash"
                                color: deleteBtn.enabled ? menu.theme.error : menu.theme.disabled
                            }
                        }
                    }
                }
            }
        }

        // Create form inputs lazily so closed menus never expose extra TextArea nodes to tree walkers.
        Loader {
            id: formLoader
            active: menu.formOpen
            visible: active
            width: parent.width
            height: active && item ? item.boxHeight : 0
            sourceComponent: Component {
                Rectangle {
                    id: formBox
                    readonly property string nameText: nameInput.text
                    readonly property string promptText: promptInput.text
                    readonly property Item errorItem: formErrorText
                    readonly property real boxHeight: formCol.implicitHeight + 16
                    function focusName() { nameInput.forceActiveFocus(Qt.TabFocusReason) }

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
                            text: menu.formMode === "edit" ? "Sửa mẫu tác vụ" : "Thêm mẫu tác vụ"
                            textFormat: Text.PlainText
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize
                            font.weight: Font.DemiBold
                            color: menu.theme.text
                        }

                        C.TextField {
                            id: nameInput
                            objectName: "aiQuickActionNameInput"
                            Layout.fillWidth: true
                            enabled: !menu.saving
                            placeholderText: "Tên mẫu (1–48 ký tự)"
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize
                            color: menu.theme.text
                            placeholderTextColor: menu.theme.secondary
                            Accessible.name: "Tên mẫu tác vụ"
                            Component.onCompleted: text = menu.draftName
                            Keys.onEscapePressed: event => {
                                menu.cancelForm(true)
                                event.accepted = true
                            }
                            background: Rectangle {
                                radius: menu.theme.corner
                                color: menu.theme.raised
                                border.width: nameInput.activeFocus ? menu.theme.focus : 1
                                border.color: nameInput.activeFocus ? menu.theme.accent : menu.theme.outline
                            }
                        }

                        Rectangle {
                            id: promptBox
                            Layout.fillWidth: true
                            Layout.preferredHeight: 76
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
                                    objectName: "aiQuickActionPromptInput"
                                    enabled: !menu.saving
                                    textFormat: TextEdit.PlainText
                                    wrapMode: TextEdit.Wrap
                                    topPadding: 4
                                    bottomPadding: 4
                                    leftPadding: 6
                                    rightPadding: 6
                                    placeholderText: "Hướng dẫn ngắn (tối đa 1024 byte UTF-8)"
                                    font.family: menu.theme.sansFamily
                                    font.pixelSize: menu.theme.metaSize
                                    color: menu.theme.text
                                    placeholderTextColor: menu.theme.secondary
                                    Accessible.name: "Nội dung hướng dẫn mẫu tác vụ"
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
                                    Keys.onEscapePressed: event => {
                                        menu.cancelForm(true)
                                        event.accepted = true
                                    }
                                }
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: menu.promptBytes + "/" + AiQuickAction.maxPromptBytes + " byte"
                            textFormat: Text.PlainText
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize - 1
                            color: menu.promptBytes > AiQuickAction.maxPromptBytes ? menu.theme.error : menu.theme.secondary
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
                                objectName: "aiQuickActionCancel"
                                enabled: !menu.saving
                                leftPadding: 10
                                rightPadding: 10
                                topPadding: 4
                                bottomPadding: 4
                                onClicked: menu.cancelForm(true)
                                background: Rectangle {
                                    radius: menu.theme.corner
                                    color: cancelBtn.hovered ? menu.theme.hover : menu.theme.raised
                                    border.width: cancelBtn.visualFocus ? menu.theme.focus : 1
                                    border.color: cancelBtn.visualFocus ? menu.theme.accent : menu.theme.outline
                                }
                                contentItem: Text {
                                    text: "Hủy"
                                    textFormat: Text.PlainText
                                    font.family: menu.theme.sansFamily
                                    font.pixelSize: menu.theme.metaSize
                                    color: menu.theme.text
                                }
                            }

                            C.Button {
                                id: saveBtn
                                objectName: "aiQuickActionSave"
                                enabled: menu.listLoaded && !menu.saving
                                leftPadding: 10
                                rightPadding: 10
                                topPadding: 4
                                bottomPadding: 4
                                onClicked: menu.submitForm()
                                background: Rectangle {
                                    radius: menu.theme.corner
                                    color: saveBtn.enabled ? menu.theme.accent : menu.theme.panel
                                    border.width: saveBtn.visualFocus ? menu.theme.focus : 0
                                    border.color: menu.theme.text
                                }
                                contentItem: Text {
                                    text: "Lưu"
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
