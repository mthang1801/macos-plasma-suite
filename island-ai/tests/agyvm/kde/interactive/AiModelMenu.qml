import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

C.Popup {
    id: popup
    objectName: "aiModelMenu"

    required property QtObject theme
    property bool compact: true
    property real maxWidth: 346
    property real maxHeight: 237
    property real bottomOffset: 0
    property var modelList: []
    property var effortList: []
    property bool missingNotice: false
    property string focusZone: "model" // "model" | "effort" | "reset"
    property int focusedModelIndex: 0
    property int focusedEffortIndex: 0
    property bool suppressCloseSignal: false

    signal modelChosen(string value, string name, bool isCurrent)
    signal effortChosen(string value, string name, bool isCurrent)
    signal defaultChosen()
    signal closedByUser()

    readonly property int modelCount: Array.isArray(modelList) ? modelList.length : 0
    readonly property int effortCount: Array.isArray(effortList) ? effortList.length : 0
    readonly property bool hasEfforts: effortCount > 0
    readonly property int capRows: compact ? 3 : 7
    readonly property bool isCatalogue: modelCount > capRows
    readonly property real rowHeight: 26
    readonly property real headerHeight: 22
    readonly property real statusHeight: 30
    readonly property real effortGap: 4
    readonly property real resetGap: 6
    readonly property real dividerHeight: 1
    readonly property real dividerPad: 4
    readonly property real padTotal: 14 // 2 * (1 px border + 6 px padding)
    readonly property real targetWidth: isCatalogue
        ? (compact ? maxWidth : Math.min(420, maxWidth))
        : Math.min(268, maxWidth)
    readonly property real innerWidth: Math.max(0, width - padTotal)
    readonly property real effortsWidth: Math.min(254, innerWidth)
    readonly property var effortLayout: computeEffortRows(effortList, effortsWidth)
    readonly property var effortRows: effortLayout.rows
    readonly property var flatEfforts: effortLayout.flat
    readonly property real effortsHeight: effortRows.length === 0
        ? 0
        : (effortRows.length * rowHeight + (effortRows.length - 1) * effortGap)
    readonly property real capListHeight: compact ? 78 : 182
    readonly property real fixedChrome: padTotal
        + (missingNotice ? statusHeight : 0)
        + headerHeight
        + (hasEfforts ? (headerHeight + effortsHeight) : 0)
        + resetGap + dividerHeight + dividerPad + rowHeight
    // Whole rows only: a cut row would touch the header.
    readonly property real listViewHeight: rowHeight * Math.max(0, Math.min(modelCount, Math.floor(Math.min(capListHeight, maxHeight - fixedChrome) / rowHeight)))
    readonly property bool hasOverflow: modelCount * rowHeight > listViewHeight + 0.5
    readonly property real bodyHeight: (missingNotice ? statusHeight : 0)
        + headerHeight
        + listViewHeight
        + (hasEfforts ? (headerHeight + effortsHeight) : 0)
        + resetGap + dividerHeight + dividerPad + rowHeight

    focus: true
    modal: false
    enter: null
    // Empty, not null: org.kde.desktop reads popup.exit.running.
    exit: Transition {}
    width: targetWidth
    x: isCatalogue
        ? (compact ? 0 : Math.min(45, Math.max(0, maxWidth - width)))
        : Math.min(compact ? 42 : 45, Math.max(0, maxWidth - width))
    y: -height - 6 - bottomOffset
    implicitHeight: bodyHeight + padTotal
    height: implicitHeight
    // 1 px border and 6 px padding. org.kde.desktop sets each side itself.
    padding: 7
    topPadding: 7
    bottomPadding: 7
    leftPadding: 7
    rightPadding: 7
    topInset: 0
    bottomInset: 0
    leftInset: 0
    rightInset: 0
    closePolicy: C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent

    background: Rectangle {
        radius: 14
        color: popup.theme.card
        border.width: 1
        border.color: popup.theme.line
    }

    FontMetrics {
        id: normalMetrics
        font.pixelSize: 13
    }

    FontMetrics {
        id: boldMetrics
        font.pixelSize: 13
        font.bold: true
    }

    function computeEffortRows(list, rowWidth) {
        if (!Array.isArray(list) || list.length === 0 || rowWidth <= 0)
            return { rows: [], flat: [] }
        const gap = popup.effortGap
        const base = Math.max(0, (rowWidth - 2 * gap) / 3)
        const rows = []
        let cur = []
        let curSum = 0
        for (let i = 0; i < list.length; ++i) {
            const raw = list[i] || {}
            const name = String(raw.Name !== undefined ? raw.Name : "")
            const value = String(raw.Value !== undefined ? raw.Value : "")
            const current = Boolean(raw.Current)
            const m = current ? boldMetrics : normalMetrics
            const natural = Math.ceil(m.advanceWidth(name)) + (current ? 20 : 0) + 8
            const need = Math.min(rowWidth, Math.max(base, natural))
            if (cur.length > 0 && (cur.length >= 3 || curSum + gap + need > rowWidth + 0.5)) {
                rows.push(cur)
                cur = []
                curSum = 0
            }
            curSum += (cur.length > 0 ? gap : 0) + need
            cur.push({
                index: i,
                value: value,
                name: name,
                current: current,
                need: need,
                row: rows.length,
                col: cur.length
            })
        }
        if (cur.length > 0)
            rows.push(cur)

        const flat = []
        for (let r = 0; r < rows.length; ++r) {
            const row = rows[r]
            let totalNeed = gap * Math.max(0, row.length - 1)
            for (let c = 0; c < row.length; ++c)
                totalNeed += row[c].need
            const extra = Math.max(0, rowWidth - totalNeed)
            const eachExtra = row.length > 0 ? extra / row.length : 0
            let cx = 0
            for (let c = 0; c < row.length; ++c) {
                const cell = row[c]
                const cw = c === row.length - 1
                    ? Math.max(0, rowWidth - cx)
                    : Math.floor(cell.need + eachExtra)
                cell.x = cx
                cell.y = r * (popup.rowHeight + gap)
                cell.width = cw
                cx += cw + gap
                flat.push(cell)
            }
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

    onOpened: {
        resetFocusToCurrent()
        keyHost.forceActiveFocus()
    }

    onClosed: {
        if (!suppressCloseSignal)
            closedByUser()
    }

    contentItem: Item {
        id: keyHost
        focus: true
        implicitWidth: popup.innerWidth
        implicitHeight: popup.bodyHeight

        Keys.onUpPressed: event => {
            event.accepted = true
            popup.moveVertical(-1)
        }
        Keys.onDownPressed: event => {
            event.accepted = true
            popup.moveVertical(1)
        }
        Keys.onLeftPressed: event => {
            event.accepted = true
            popup.moveHorizontal(-1)
        }
        Keys.onRightPressed: event => {
            event.accepted = true
            popup.moveHorizontal(1)
        }
        Keys.onTabPressed: event => {
            event.accepted = true
            popup.moveLinear(1)
        }
        Keys.onBacktabPressed: event => {
            event.accepted = true
            popup.moveLinear(-1)
        }
        Keys.onReturnPressed: event => {
            event.accepted = true
            popup.activateFocused()
        }
        Keys.onEnterPressed: event => {
            event.accepted = true
            popup.activateFocused()
        }
        Keys.onSpacePressed: event => {
            event.accepted = true
            popup.activateFocused()
        }
        Keys.onEscapePressed: event => {
            event.accepted = true
            popup.close()
        }

        // Warning row for state choose + missing.
        RowLayout {
            id: missingRow
            visible: popup.missingNotice
            x: 10
            y: 0
            width: Math.max(0, parent.width - 20)
            height: popup.statusHeight
            spacing: 8

            AiGlyph {
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.alignment: Qt.AlignVCenter
                name: "warn"
                color: popup.theme.accent
            }

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: "Cần chọn lại mô hình."
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.pixelSize: 13
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.fg
            }
        }

        // "Mô hình" header with optional count when overflowing.
        RowLayout {
            id: modelHeader
            x: 10
            y: popup.missingNotice ? popup.statusHeight : 0
            width: Math.max(0, parent.width - 20)
            height: popup.headerHeight
            spacing: 8

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: "Mô hình"
                textFormat: Text.PlainText
                font.pixelSize: 13
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.sub
            }

            Text {
                visible: popup.hasOverflow
                Layout.alignment: Qt.AlignVCenter
                text: popup.modelCount + " mục"
                textFormat: Text.PlainText
                font.pixelSize: 13
                font.features: ({ "tnum": 1 })
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.sub
            }
        }

        // Scrolling model list.
        Item {
            id: listFrame
            x: 0
            y: modelHeader.y + popup.headerHeight
            width: parent.width
            height: popup.listViewHeight

            ListView {
                id: modelListView
                objectName: "aiModelList"
                x: 0
                y: 0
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
                    radius: 10
                    color: (isFocused || rowMouse.containsMouse) ? popup.theme.bg : "transparent"
                    border.width: isFocused ? 2 : 0
                    border.color: popup.theme.accent

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 8

                        Text {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            Layout.alignment: Qt.AlignVCenter
                            text: rowRect.modelData && rowRect.modelData.Name !== undefined ? String(rowRect.modelData.Name) : ""
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            font.bold: rowRect.isCurrent
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: rowRect.isCurrent ? popup.theme.accent : popup.theme.fg
                        }

                        AiGlyph {
                            visible: rowRect.isCurrent
                            Layout.preferredWidth: 16
                            Layout.preferredHeight: 16
                            Layout.alignment: Qt.AlignVCenter
                            width: 16
                            height: 16
                            name: "check"
                            color: popup.theme.accent
                        }
                    }

                    MouseArea {
                        id: rowMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: popup.chooseModel(rowRect.index)
                    }
                }
            }

            Rectangle {
                id: vTrack
                visible: popup.hasOverflow
                x: parent.width - 4
                y: 0
                width: 4
                height: parent.height
                radius: 3
                color: popup.theme.bg

                Rectangle {
                    readonly property real ratio: modelListView.contentHeight > 0
                        ? Math.min(1, modelListView.height / modelListView.contentHeight)
                        : 1
                    readonly property real maxY: Math.max(0, vTrack.height - height)
                    readonly property real scrollRange: Math.max(1, modelListView.contentHeight - modelListView.height)
                    width: 4
                    height: Math.max(16, Math.round(vTrack.height * ratio))
                    y: Math.round(maxY * Math.max(0, Math.min(1, modelListView.contentY / scrollRange)))
                    radius: 3
                    color: popup.theme.line
                }
            }
        }

        // "Mức suy luận" section (hidden when Efforts is empty).
        Text {
            id: effortHeader
            visible: popup.hasEfforts
            x: 10
            y: listFrame.y + listFrame.height
            width: Math.max(0, parent.width - 20)
            height: popup.hasEfforts ? popup.headerHeight : 0
            text: "Mức suy luận"
            textFormat: Text.PlainText
            font.pixelSize: 13
            font.weight: Font.DemiBold
            lineHeightMode: Text.FixedHeight
            lineHeight: 18
            verticalAlignment: Text.AlignVCenter
            color: popup.theme.sub
        }

        Item {
            id: effortGrid
            visible: popup.hasEfforts
            x: 0
            y: effortHeader.y + (popup.hasEfforts ? popup.headerHeight : 0)
            width: popup.effortsWidth
            height: popup.hasEfforts ? popup.effortsHeight : 0

            Repeater {
                model: popup.hasEfforts ? popup.flatEfforts : []

                delegate: Rectangle {
                    id: cellRect
                    objectName: "aiEffortCell"
                    required property var modelData
                    readonly property bool isCurrent: Boolean(modelData.current)
                    readonly property bool isFocused: popup.focusZone === "effort" && popup.focusedEffortIndex === modelData.index

                    x: modelData.x
                    y: modelData.y
                    width: modelData.width
                    height: popup.rowHeight
                    radius: 10
                    color: (isFocused || cellMouse.containsMouse) ? popup.theme.bg : "transparent"
                    border.width: isFocused ? 2 : 0
                    border.color: popup.theme.accent

                    Item {
                        anchors.centerIn: parent
                        readonly property real leadW: cellRect.isCurrent ? 20 : 0
                        readonly property real maxLabelW: Math.max(0, cellRect.width - 8 - leadW)
                        readonly property real labelW: Math.min(Math.ceil(cellLabel.implicitWidth), maxLabelW)
                        width: leadW + labelW
                        height: parent.height

                        AiGlyph {
                            id: cellCheck
                            visible: cellRect.isCurrent
                            x: 0
                            anchors.verticalCenter: parent.verticalCenter
                            width: 16
                            height: 16
                            name: "check"
                            color: popup.theme.accent
                        }

                        Text {
                            id: cellLabel
                            x: cellRect.isCurrent ? 20 : 0
                            width: parent.labelW
                            anchors.verticalCenter: parent.verticalCenter
                            text: cellRect.modelData.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            font.bold: cellRect.isCurrent
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: cellRect.isCurrent ? popup.theme.accent : popup.theme.fg
                        }
                    }

                    MouseArea {
                        id: cellMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        onClicked: popup.chooseEffort(cellRect.modelData.index)
                    }
                }
            }
        }

        // Divider + "Đặt lại mặc định" footer.
        Rectangle {
            id: resetDivider
            x: 0
            y: effortGrid.y + (popup.hasEfforts ? popup.effortsHeight : 0) + popup.resetGap
            width: parent.width
            height: 1
            color: popup.theme.line
        }

        Rectangle {
            id: resetRow
            objectName: "aiModelReset"
            readonly property bool isFocused: popup.focusZone === "reset"
            x: 0
            y: resetDivider.y + popup.dividerHeight + popup.dividerPad
            width: parent.width
            height: popup.rowHeight
            radius: 10
            color: (isFocused || resetMouse.containsMouse) ? popup.theme.bg : "transparent"
            border.width: isFocused ? 2 : 0
            border.color: popup.theme.accent

            Text {
                x: 10
                width: Math.max(0, parent.width - 20)
                anchors.verticalCenter: parent.verticalCenter
                text: "Đặt lại mặc định"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.pixelSize: 13
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.fg
            }

            MouseArea {
                id: resetMouse
                anchors.fill: parent
                hoverEnabled: true
                onClicked: popup.chooseDefault()
            }
        }
    }
}
