import QtQuick
import QtQuick.Layouts

AiPopup {
    id: popup
    objectName: "aiModelMenu"

    property var modelList: []
    property var effortList: []
    property bool desktop: false
    property var modelGlyphFor: null
    property var effortGlyphFor: null
    readonly property int effortIconSize: 14
    property bool missingNotice: false
    // Said here too: the menu lies over the dock's notice.
    property string failedNotice: ""
    readonly property string warningText: failedNotice.length > 0 ? failedNotice
        : missingNotice ? "Cần chọn lại mô hình." : ""
    property string focusZone: "model" // "model" | "effort" | "reset"
    property int focusedModelIndex: 0
    property int focusedEffortIndex: 0
    property bool suppressCloseSignal: false

    signal modelChosen(string value, string name, bool isCurrent)
    signal effortChosen(string value, string name, bool isCurrent)
    signal defaultChosen()
    signal pointerChosen()
    signal closedByUser()

    readonly property int modelCount: Array.isArray(modelList) ? modelList.length : 0
    readonly property int effortCount: Array.isArray(effortList) ? effortList.length : 0
    readonly property bool hasEfforts: effortCount > 0
    readonly property int capRows: theme.wide ? 7 : 3
    readonly property real rowHeight: theme.control
    readonly property real headerHeight: 24
    readonly property real statusHeight: warningText.length === 0 ? 0 : Math.max(30, warning.implicitHeight + 8)
    readonly property real effortGap: 4
    readonly property real resetGap: 8
    readonly property var effortLayout: computeEffortRows(effortList, innerWidth, desktop)
    readonly property var effortRows: effortLayout.rows
    readonly property var flatEfforts: effortLayout.flat
    readonly property real effortsHeight: effortRows.length === 0
        ? 0
        : (effortRows.length * rowHeight + (effortRows.length - 1) * effortGap)
    readonly property real fixedChrome: statusHeight
        + headerHeight
        + (hasEfforts ? (headerHeight + effortsHeight) : 0)
        + resetGap + rowHeight
    // Whole rows only: a cut row would touch the header. Where not even one fits, the menu scrolls.
    readonly property real listViewHeight: rowHeight * Math.max(Math.min(1, modelCount), Math.min(modelCount, capRows,
        Math.floor((room - topPadding - bottomPadding - fixedChrome) / rowHeight)))
    readonly property bool hasOverflow: modelCount * rowHeight > listViewHeight + 0.5

    menuWidth: theme.menu
    bodyHeight: fixedChrome + listViewHeight

    FontMetrics {
        id: effortMetrics
        font.family: popup.theme.sansFamily
        font.pixelSize: popup.theme.metaSize
        font.weight: Font.Medium
    }

    // Four equal columns, as drawn; a longer name takes more than one.
    function computeEffortRows(list, rowWidth, showIcons) {
        if (!Array.isArray(list) || list.length === 0 || rowWidth <= 0)
            return { rows: [], flat: [] }
        const gap = popup.effortGap
        const column = Math.max(0, (rowWidth - 3 * gap) / 4)
        const rows = []
        const flat = []
        let used = 4
        for (let i = 0; i < list.length; ++i) {
            const raw = list[i] || {}
            const name = String(raw.Name !== undefined ? raw.Name : "")
            // Room for the check mark in every cell, so that choosing one moves nothing.
            const natural = Math.ceil(effortMetrics.advanceWidth(name)) + 20 + (showIcons ? (popup.effortIconSize + 4) : 0)
            const span = Math.max(1, Math.min(4, Math.ceil((natural + gap) / (column + gap))))
            if (used + span > 4) {
                rows.push([])
                used = 0
            }
            const cell = {
                index: i,
                value: String(raw.Value !== undefined ? raw.Value : ""),
                name: name,
                current: Boolean(raw.Current),
                x: used * (column + gap),
                row: rows.length - 1,
                width: span * column + (span - 1) * gap
            }
            used += span
            rows[rows.length - 1].push(cell)
            flat.push(cell)
        }
        return { rows: rows, flat: flat }
    }

    function currentModelIdx() {
        for (let i = 0; i < modelCount; ++i) {
            if (modelList[i] && modelList[i].Current === true)
                return i
        }
        return -1
    }

    function currentEffortIdx() {
        for (let i = 0; i < effortCount; ++i) {
            if (effortList[i] && effortList[i].Current === true)
                return i
        }
        return -1
    }

    function ensureModelVisible(index) {
        if (modelCount === 0 || index < 0 || index >= modelCount)
            return
        // The rows change height with the panel's width and are not yet moved.
        modelListView.forceLayout()
        modelListView.positionViewAtIndex(index, ListView.Contain)
        modelListView.forceLayout()
    }

    function resetFocusToCurrent() {
        focusZone = "model"
        const curM = currentModelIdx()
        focusedModelIndex = curM >= 0 ? curM : 0
        const curE = currentEffortIdx()
        focusedEffortIndex = curE >= 0 ? curE : 0
        ensureModelVisible(focusedModelIndex)
    }

    function findEffortPos(idx) {
        for (let r = 0; r < effortRows.length; ++r) {
            const row = effortRows[r]
            for (let c = 0; c < row.length; ++c) {
                if (row[c].index === idx)
                    return { row: r, col: c }
            }
        }
        return { row: 0, col: 0 }
    }

    function moveVertical(delta) {
        if (focusZone === "model") {
            const nm = focusedModelIndex + delta
            if (nm >= 0 && nm < modelCount) {
                focusedModelIndex = nm
                ensureModelVisible(nm)
            } else if (nm < 0) {
                focusZone = "reset"
            } else if (hasEfforts) {
                focusZone = "effort"
                focusedEffortIndex = 0
            } else {
                focusZone = "reset"
            }
            return
        }
        if (focusZone === "effort") {
            if (!hasEfforts || effortRows.length === 0) {
                focusZone = delta > 0 ? "reset" : "model"
                return
            }
            const pos = findEffortPos(focusedEffortIndex)
            const nr = pos.row + delta
            if (nr >= 0 && nr < effortRows.length) {
                const targetRow = effortRows[nr]
                focusedEffortIndex = targetRow[Math.min(pos.col, targetRow.length - 1)].index
            } else if (nr < 0) {
                focusZone = "model"
                focusedModelIndex = Math.max(0, modelCount - 1)
                ensureModelVisible(focusedModelIndex)
            } else {
                focusZone = "reset"
            }
            return
        }
        if (delta > 0) {
            focusZone = "model"
            focusedModelIndex = 0
            ensureModelVisible(0)
        } else if (hasEfforts && effortRows.length > 0) {
            focusZone = "effort"
            focusedEffortIndex = effortRows[effortRows.length - 1][0].index
        } else {
            focusZone = "model"
            focusedModelIndex = Math.max(0, modelCount - 1)
            ensureModelVisible(focusedModelIndex)
        }
    }

    function moveHorizontal(delta) {
        if (focusZone !== "effort" || effortCount === 0)
            return
        focusedEffortIndex = (focusedEffortIndex + delta + effortCount) % effortCount
    }

    function moveLinear(delta) {
        if (focusZone === "model") {
            const nm = focusedModelIndex + delta
            if (nm >= 0 && nm < modelCount) {
                focusedModelIndex = nm
                ensureModelVisible(nm)
            } else if (nm < 0) {
                focusZone = "reset"
            } else if (hasEfforts) {
                focusZone = "effort"
                focusedEffortIndex = 0
            } else {
                focusZone = "reset"
            }
            return
        }
        if (focusZone === "effort") {
            const ne = focusedEffortIndex + delta
            if (ne >= 0 && ne < effortCount) {
                focusedEffortIndex = ne
            } else if (ne < 0) {
                focusZone = "model"
                focusedModelIndex = Math.max(0, modelCount - 1)
                ensureModelVisible(focusedModelIndex)
            } else {
                focusZone = "reset"
            }
            return
        }
        if (delta > 0) {
            focusZone = "model"
            focusedModelIndex = 0
            ensureModelVisible(0)
        } else if (hasEfforts) {
            focusZone = "effort"
            focusedEffortIndex = Math.max(0, effortCount - 1)
        } else {
            focusZone = "model"
            focusedModelIndex = Math.max(0, modelCount - 1)
            ensureModelVisible(focusedModelIndex)
        }
    }

    function chooseModel(index) {
        if (index < 0 || index >= modelCount)
            return
        const m = modelList[index]
        if (!m)
            return
        const value = String(m.Value)
        const name = String(m.Name)
        const isCurrent = Boolean(m.Current)
        close()
        modelChosen(value, name, isCurrent)
    }

    function chooseEffort(index) {
        if (index < 0 || index >= effortCount)
            return
        const e = effortList[index]
        if (!e)
            return
        const value = String(e.Value)
        const name = String(e.Name)
        const isCurrent = Boolean(e.Current)
        close()
        effortChosen(value, name, isCurrent)
    }

    function chooseDefault() {
        close()
        defaultChosen()
    }

    function activateFocused() {
        if (focusZone === "model")
            chooseModel(focusedModelIndex)
        else if (focusZone === "effort")
            chooseEffort(focusedEffortIndex)
        else
            chooseDefault()
    }

    function closeSilently() {
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    onModelListChanged: {
        if (modelCount === 0) {
            focusedModelIndex = 0
        } else if (focusedModelIndex >= modelCount) {
            focusedModelIndex = modelCount - 1
        }
    }

    onEffortListChanged: {
        if (effortCount === 0) {
            focusedEffortIndex = 0
            if (focusZone === "effort")
                focusZone = "model"
        } else if (focusedEffortIndex >= effortCount) {
            focusedEffortIndex = effortCount - 1
        }
    }

    function revealFocused() {
        keyboard = true
        if (focusZone === "model") {
            reveal(modelListView.parent)
        } else if (focusZone === "effort") {
            for (let i = 0; i < effortCells.count; ++i) {
                if (effortCells.itemAt(i).modelData.index === focusedEffortIndex)
                    reveal(effortCells.itemAt(i))
            }
        } else {
            reveal(resetRow)
        }
    }

    function sayMark() {
        if (!opened || !keyboard)
            return
        if (focusZone === "reset") {
            say("Đặt lại mặc định")
            return
        }
        const model = focusZone === "model"
        const index = model ? focusedModelIndex : focusedEffortIndex
        const choice = (model ? modelList : effortList)[index]
        if (choice)
            say(String(choice.Name) + ", " + (index + 1) + "/" + (model ? modelCount : effortCount))
    }

    onOpened: {
        resetFocusToCurrent()
        sayMark()
    }

    onClosed: {
        if (!suppressCloseSignal)
            closedByUser()
    }

    onKeyPressed: event => {
        if (event.key === Qt.Key_Up)
            moveVertical(-1)
        else if (event.key === Qt.Key_Down)
            moveVertical(1)
        else if (event.key === Qt.Key_Left)
            moveHorizontal(-1)
        else if (event.key === Qt.Key_Right)
            moveHorizontal(1)
        else if (event.key === Qt.Key_Tab)
            moveLinear(1)
        else if (event.key === Qt.Key_Backtab)
            moveLinear(-1)
        else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            event.accepted = true
            activateFocused()
            return
        } else {
            return
        }
        event.accepted = true
        revealFocused()
        sayMark()
    }

    // Warning row for state choose: the model is missing, or the change failed.
    // Placed by hand: its height comes from the text, so the text's width cannot.
    Item {
        visible: popup.warningText.length > 0
        width: parent.width
        height: popup.statusHeight

        AiGlyph {
            x: 8
            anchors.verticalCenter: parent.verticalCenter
            width: 16
            height: 16
            name: "warning"
            color: popup.theme.warning
        }

        Text {
            id: warning
            x: 32
            width: Math.max(0, parent.width - x - 8)
            anchors.verticalCenter: parent.verticalCenter
            text: popup.warningText
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            elide: Text.ElideRight
            maximumLineCount: 3
            font.family: popup.theme.sansFamily
            font.pixelSize: popup.theme.metaSize
            color: popup.theme.text
        }
    }

    Text {
        id: modelHeader
        objectName: "aiModelLabel"
        y: popup.statusHeight
        width: parent.width
        height: popup.headerHeight
        leftPadding: 8
        rightPadding: 8
        text: "Mô hình"
        textFormat: Text.PlainText
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
        font.family: popup.theme.sansFamily
        font.pixelSize: popup.theme.metaSize
        font.weight: Font.DemiBold
        color: popup.theme.secondary
    }

    // Scrolling model list.
    Item {
        id: listFrame
        y: modelHeader.y + popup.headerHeight
        width: parent.width
        height: popup.listViewHeight

        ListView {
            id: modelListView
            objectName: "aiModelList"
            width: Math.max(0, parent.width - (popup.hasOverflow ? 8 : 0))
            height: parent.height
            clip: true
            activeFocusOnTab: false
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height + 0.5
            model: popup.modelList

            delegate: Rectangle {
                id: rowRect
                objectName: "aiModelRow"
                required property var modelData
                required property int index
                readonly property bool isCurrent: Boolean(modelData && modelData.Current === true)
                readonly property bool isFocused: popup.focusZone === "model" && popup.focusedModelIndex === index

                width: modelListView.width
                height: popup.rowHeight
                // The software renderer ignores an empty clip and draws a row just past the edge.
                opacity: y < modelListView.contentY + modelListView.height && y + height > modelListView.contentY ? 1 : 0
                radius: popup.theme.button
                Accessible.role: Accessible.RadioButton
                Accessible.name: modelData && modelData.Name !== undefined ? String(modelData.Name) : ""
                Accessible.checkable: true
                Accessible.checked: isCurrent
                Accessible.onPressAction: popup.chooseModel(index)
                color: isCurrent ? popup.theme.bubble
                    : isFocused || (popup.pointerMoved && rowMouse.containsMouse) ? popup.theme.hover : "transparent"
                border.width: popup.keyboard && isFocused ? popup.theme.focus : 0
                border.color: popup.theme.accent

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 8

                    AiGlyph {
                        objectName: "aiModelIcon"
                        visible: popup.desktop
                        Layout.preferredWidth: popup.theme.icon
                        Layout.preferredHeight: popup.theme.icon
                        Layout.alignment: Qt.AlignVCenter
                        width: popup.theme.icon
                        name: rowRect.modelData && popup.modelGlyphFor
                            ? popup.modelGlyphFor(rowRect.modelData.Value, rowRect.modelData.Name) : "modelDefault"
                        color: rowRect.isCurrent ? popup.theme.accent : popup.theme.text
                    }

                    Text {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.alignment: Qt.AlignVCenter
                        text: rowRect.modelData && rowRect.modelData.Name !== undefined ? String(rowRect.modelData.Name) : ""
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        font.family: popup.theme.sansFamily
                        font.pixelSize: popup.theme.labelSize
                        font.weight: Font.Medium
                        color: rowRect.isCurrent ? popup.theme.accent : popup.theme.text
                    }

                    AiGlyph {
                        visible: rowRect.isCurrent
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                        Layout.alignment: Qt.AlignVCenter
                        width: 16
                        name: "check"
                        color: popup.theme.accent
                    }
                }

                MouseArea {
                    id: rowMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: {
                        popup.chooseModel(rowRect.index)
                        popup.pointerChosen()
                    }
                }
            }
        }

        Rectangle {
            id: vTrack
            visible: popup.hasOverflow
            x: parent.width - 4
            width: 4
            height: parent.height
            radius: 2
            color: popup.theme.hairline

            Rectangle {
                readonly property real ratio: modelListView.contentHeight > 0
                    ? Math.min(1, modelListView.height / modelListView.contentHeight)
                    : 1
                readonly property real maxY: Math.max(0, vTrack.height - height)
                readonly property real scrollRange: Math.max(1, modelListView.contentHeight - modelListView.height)
                width: 4
                height: Math.min(vTrack.height, Math.max(16, Math.round(vTrack.height * ratio)))
                y: Math.round(maxY * Math.max(0, Math.min(1, modelListView.contentY / scrollRange)))
                radius: 2
                color: popup.theme.outline
            }
        }
    }

    // "Mức suy luận" section (hidden when Efforts is empty).
    Text {
        id: effortHeader
        objectName: "aiEffortLabel"
        visible: popup.hasEfforts
        y: listFrame.y + listFrame.height
        width: parent.width
        height: popup.hasEfforts ? popup.headerHeight : 0
        leftPadding: 8
        rightPadding: 8
        text: "Mức suy luận"
        textFormat: Text.PlainText
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
        font.family: popup.theme.sansFamily
        font.pixelSize: popup.theme.metaSize
        font.weight: Font.DemiBold
        color: popup.theme.secondary
    }

    Item {
        id: effortGrid
        visible: popup.hasEfforts
        y: effortHeader.y + effortHeader.height
        width: parent.width
        height: popup.hasEfforts ? popup.effortsHeight : 0

        Repeater {
            id: effortCells
            model: popup.hasEfforts ? popup.flatEfforts : []

            delegate: Rectangle {
                id: cellRect
                objectName: "aiEffortCell"
                required property var modelData
                readonly property bool isCurrent: Boolean(modelData.current)
                readonly property bool isFocused: popup.focusZone === "effort" && popup.focusedEffortIndex === modelData.index

                x: modelData.x
                y: modelData.row * (popup.rowHeight + popup.effortGap)
                width: modelData.width
                height: popup.rowHeight
                radius: popup.theme.button
                Accessible.role: Accessible.RadioButton
                Accessible.name: String(modelData.name)
                Accessible.checkable: true
                Accessible.checked: isCurrent
                Accessible.onPressAction: popup.chooseEffort(modelData.index)
                color: isCurrent ? popup.theme.bubble
                    : isFocused || (popup.pointerMoved && cellMouse.containsMouse) ? popup.theme.hover : "transparent"
                border.width: popup.keyboard && isFocused ? popup.theme.focus : 0
                border.color: popup.theme.accent

                Row {
                    anchors.centerIn: parent
                    spacing: 4

                    AiGlyph {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: cellRect.isCurrent
                        name: "check"
                        width: popup.theme.icon
                        color: popup.theme.accent
                    }
                    AiGlyph {
                        objectName: "aiEffortIcon"
                        anchors.verticalCenter: parent.verticalCenter
                        visible: popup.desktop
                        width: popup.effortIconSize
                        weight: 2.2
                        name: popup.effortGlyphFor
                            ? popup.effortGlyphFor(cellRect.modelData.value, cellRect.modelData.name) : "effortDefault"
                        color: cellRect.isCurrent ? popup.theme.accent : popup.theme.text
                    }
                    Text {
                        objectName: "aiEffortName"
                        width: Math.min(implicitWidth, Math.max(0, cellRect.width
                            - (cellRect.isCurrent ? popup.theme.icon + 4 : 0)
                            - (popup.desktop ? popup.effortIconSize + 4 : 0)))
                        text: cellRect.modelData.name
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        font.family: popup.theme.sansFamily
                        font.pixelSize: popup.theme.metaSize
                        font.weight: Font.Medium
                        color: cellRect.isCurrent ? popup.theme.accent : popup.theme.text
                    }
                }

                MouseArea {
                    id: cellMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    onClicked: {
                        popup.chooseEffort(cellRect.modelData.index)
                        popup.pointerChosen()
                    }
                }
            }
        }
    }

    Rectangle {
        id: resetRow
        objectName: "aiModelReset"
        readonly property bool isFocused: popup.focusZone === "reset"
        Accessible.role: Accessible.Button
        Accessible.name: "Đặt lại mặc định"
        Accessible.onPressAction: popup.chooseDefault()
        y: effortGrid.y + effortGrid.height + popup.resetGap
        width: parent.width
        height: popup.rowHeight
        radius: popup.theme.button
        color: isFocused || (popup.pointerMoved && resetMouse.containsMouse) ? popup.theme.hover : "transparent"
        border.width: popup.keyboard && isFocused ? popup.theme.focus : 0
        border.color: popup.theme.accent

        Text {
            x: 8
            width: Math.max(0, parent.width - 16)
            anchors.verticalCenter: parent.verticalCenter
            text: "Đặt lại mặc định"
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            font.family: popup.theme.sansFamily
            font.pixelSize: popup.theme.labelSize
            font.weight: Font.Medium
            color: popup.theme.accent
        }

        MouseArea {
            id: resetMouse
            anchors.fill: parent
            hoverEnabled: true
            onClicked: {
                popup.chooseDefault()
                popup.pointerChosen()
            }
        }
    }
}
