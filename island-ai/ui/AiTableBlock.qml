import QtQuick
import QtQuick.Controls as C
import "AiTable.js" as AiTable

// Renders a Markdown table block as a styled grid with horizontal scrolling when
// wider than the panel, or falls back to selectable raw text for invalid/oversized input.
Item {
    id: root

    required property AiTheme theme
    required property Item hostPanel
    required property Item rowItem
    property string rawText: ""
    property bool forceRaw: false

    readonly property var parsed: forceRaw ? null : AiTable.parseTable(rawText)
    readonly property bool isTable: parsed !== null
    readonly property int cellPadX: 10
    readonly property int cellPadY: 8
    readonly property int minRowH: theme.labelLine + cellPadY * 2

    implicitHeight: isTable ? (styledLoader.item ? styledLoader.item.implicitHeight : 0)
                            : (fallbackLoader.item ? fallbackLoader.item.implicitHeight : 0)
    height: implicitHeight

    Loader {
        id: styledLoader
        active: root.isTable
        visible: active
        width: parent.width
        sourceComponent: Rectangle {
            id: tableBox
            objectName: "tableBlock"
            width: styledLoader.width
            implicitHeight: tableFlick.height + root.theme.line * 2
            height: implicitHeight
            radius: root.theme.well
            color: root.theme.raised
            border.width: 0
            clip: true

            property var selectedEdit: null

            FontMetrics {
                id: headerFm
                font.family: root.theme.sansFamily
                font.pixelSize: root.theme.labelSize
                font.weight: Font.DemiBold
            }
            FontMetrics {
                id: bodyFm
                font.family: root.theme.sansFamily
                font.pixelSize: root.theme.labelSize
                font.weight: Font.Normal
            }
            FontMetrics {
                id: monoFm
                font.family: root.theme.fixedFamily
                font.pixelSize: root.theme.labelSize
                font.weight: Font.Normal
            }

            readonly property real availW: Math.max(0, width - root.theme.line * 2)
            readonly property var colLayout: AiTable.computeColumns(
                root.parsed, availW, headerFm, bodyFm, monoFm, root.cellPadX)
            readonly property real tableW: Math.max(availW, colLayout.totalWidth)
            readonly property bool scrollsX: colLayout.totalWidth > availW + 1
            readonly property color headerBg: Qt.tint(
                root.theme.hover, Qt.alpha(root.theme.accent, root.theme.dark ? 0.14 : 0.08))
            readonly property color headerRule: Qt.tint(
                root.theme.hairline, Qt.alpha(root.theme.outline, 0.35))
            readonly property color altRowBg: Qt.tint(
                root.theme.raised, Qt.alpha(root.theme.code, 0.45))

            function alignmentFor(align) {
                return align === "right" ? TextEdit.AlignRight
                    : (align === "center" ? TextEdit.AlignHCenter : TextEdit.AlignLeft)
            }

            function claimSelection(edit) {
                if (selectedEdit && selectedEdit !== edit)
                    selectedEdit.deselect()
                selectedEdit = edit
            }

            // Clear text before switching textFormat so reused cells never parse raw text
            // as HTML or leak Qt's rich HTML wrapper into PlainText.
            function syncCellEdit(edit, cellData) {
                const rich = Boolean(cellData && cellData.rich)
                const nextFormat = rich ? TextEdit.RichText : TextEdit.PlainText
                const nextSource = rich ? cellData.html : (cellData ? cellData.plain : "")
                if (edit.cellSynced && edit.appliedFormat === nextFormat && edit.appliedSource === nextSource)
                    return
                if (edit.textFormat !== nextFormat) {
                    edit.text = ""
                    edit.textFormat = nextFormat
                }
                edit.text = nextSource
                edit.appliedFormat = nextFormat
                edit.appliedSource = nextSource
                edit.cellSynced = true
            }

            // Rounded backdrops live directly inside tableBox so top header tint and
            // bottom scrollbar track follow the 10 px rounded corners without square bleed.
            Rectangle {
                id: headerBackdrop
                anchors.left: parent.left
                anchors.right: parent.right
                y: 0
                height: headerBand.implicitHeight + root.theme.line
                radius: tableBox.radius
                color: tableBox.headerBg
                z: 0

                Rectangle {
                    visible: (root.parsed && root.parsed.rows.length > 0) || tableBox.scrollsX
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: Math.min(parent.height, tableBox.radius)
                    color: parent.color
                }
            }

            Rectangle {
                id: hBarBackdrop
                visible: tableBox.scrollsX
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: tableFlick.hBarHeight + root.theme.line
                radius: tableBox.radius
                color: tableBox.altRowBg
                z: 0

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: Math.min(parent.height / 2, tableBox.radius)
                    color: parent.color
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: root.theme.line
                    color: root.theme.hairline
                }
            }

            Flickable {
                id: tableFlick
                objectName: "tableFlick"
                z: 1
                x: root.theme.line
                y: root.theme.line
                width: tableBox.availW
                readonly property real hBarHeight: tableBox.scrollsX ? Math.max(hScrollBar.implicitHeight, 12) : 0
                height: tableContent.implicitHeight + hBarHeight
                clip: true
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                interactive: tableBox.scrollsX
                contentWidth: tableBox.tableW
                contentHeight: height

                function clampContentX() {
                    const maxX = Math.max(0, contentWidth - width)
                    if (contentX > maxX)
                        contentX = maxX
                    else if (contentX < 0)
                        contentX = 0
                }
                onWidthChanged: clampContentX()
                onContentWidthChanged: clampContentX()

                WheelHandler {
                    enabled: tableBox.scrollsX
                    acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                    onWheel: event => {
                        const dx = event.pixelDelta.x !== 0 ? event.pixelDelta.x : event.angleDelta.x
                        const dy = event.pixelDelta.y !== 0 ? event.pixelDelta.y : event.angleDelta.y
                        const shift = Boolean(event.modifiers & Qt.ShiftModifier)
                        if (dx !== 0 && Math.abs(dx) >= Math.abs(dy)) {
                            const step = event.pixelDelta.x !== 0 ? -event.pixelDelta.x : -(event.angleDelta.x / 120) * 48
                            const maxX = Math.max(0, tableFlick.contentWidth - tableFlick.width)
                            tableFlick.contentX = Math.max(0, Math.min(maxX, tableFlick.contentX + step))
                            event.accepted = true
                            return
                        }
                        if (shift && dy !== 0) {
                            const step = event.pixelDelta.y !== 0 ? -event.pixelDelta.y : -(event.angleDelta.y / 120) * 48
                            const maxX = Math.max(0, tableFlick.contentWidth - tableFlick.width)
                            tableFlick.contentX = Math.max(0, Math.min(maxX, tableFlick.contentX + step))
                            event.accepted = true
                            return
                        }
                        if (dy !== 0) {
                            // Ordinary vertical wheel belongs to the outer transcript ListView;
                            // forward explicitly so Qt's horizontal Flickable does not swallow it.
                            const step = event.pixelDelta.y !== 0 ? -event.pixelDelta.y : -(event.angleDelta.y / 120) * 48
                            root.hostPanel.scrollByKey(step)
                            event.accepted = true
                            return
                        }
                        event.accepted = false
                    }
                }

                C.ScrollBar.horizontal: C.ScrollBar {
                    id: hScrollBar
                    objectName: "tableHScrollBar"
                    policy: C.ScrollBar.AsNeeded
                    visible: tableBox.scrollsX
                    interactive: true
                    hoverEnabled: true
                    implicitHeight: 12
                    padding: 3
                    background: Item {
                        implicitHeight: 12
                    }
                    contentItem: Rectangle {
                        implicitHeight: 6
                        radius: 3
                        color: hScrollBar.pressed || hScrollBar.hovered ? root.theme.secondary : root.theme.outline
                        opacity: hScrollBar.visible ? (hScrollBar.pressed || hScrollBar.hovered ? 1.0 : 0.78) : 0.0
                    }
                }

                Item {
                    id: tableContent
                    objectName: "tableContent"
                    width: tableBox.tableW
                    implicitHeight: tableCol.implicitHeight
                    height: implicitHeight

                    Column {
                        id: tableCol
                        width: parent.width
                        spacing: 0

                        Item {
                            id: headerBand
                            objectName: "tableHeader"
                            readonly property color color: tableBox.headerBg
                            width: parent.width
                            implicitHeight: headerRow.implicitHeight + root.theme.line
                            height: implicitHeight

                            Row {
                                id: headerRow
                                width: parent.width
                                spacing: 0

                                Repeater {
                                    model: root.parsed ? root.parsed.colCount : 0

                                    Item {
                                        required property int index
                                        readonly property var cellData: root.parsed && index < root.parsed.headers.length
                                            ? root.parsed.headers[index] : ({ plain: "", html: "", styled: false, rich: false })
                                        readonly property string colAlign: root.parsed && index < root.parsed.aligns.length
                                            ? root.parsed.aligns[index] : "left"
                                        objectName: "tableHeaderCell"
                                        width: index < tableBox.colLayout.widths.length ? tableBox.colLayout.widths[index] : 0
                                        implicitHeight: Math.max(root.minRowH, hEdit.implicitHeight + root.cellPadY * 2)
                                        height: implicitHeight

                                        TextEdit {
                                            id: hEdit
                                            objectName: "tableCellText"
                                            readonly property var cellData: parent.cellData
                                            readonly property string sourceMarkup: cellData && cellData.rich ? cellData.html : ""
                                            property bool cellSynced: false
                                            property int appliedFormat: TextEdit.PlainText
                                            property string appliedSource: ""
                                            x: root.cellPadX
                                            y: root.cellPadY
                                            width: Math.max(0, parent.width - root.cellPadX * 2)
                                            text: ""
                                            textFormat: TextEdit.PlainText
                                            Component.onCompleted: tableBox.syncCellEdit(hEdit, cellData)
                                            onCellDataChanged: tableBox.syncCellEdit(hEdit, cellData)
                                            wrapMode: TextEdit.Wrap
                                            readOnly: true
                                            selectByMouse: true
                                            activeFocusOnTab: false
                                            font.family: root.theme.sansFamily
                                            font.pixelSize: root.theme.labelSize
                                            font.weight: Font.DemiBold
                                            color: root.theme.text
                                            selectionColor: root.theme.selection
                                            selectedTextColor: root.theme.text
                                            enabled: parent.cellData.plain.length > 0
                                            horizontalAlignment: tableBox.alignmentFor(parent.colAlign)
                                            readonly property Item rowItem: root.rowItem
                                            readonly property bool wantsHold: selectionStart !== selectionEnd || hPress.active
                                            onWantsHoldChanged: root.hostPanel.setCodeHold(hEdit, wantsHold)
                                            onSelectionStartChanged: if (selectionStart !== selectionEnd) tableBox.selectedEdit = hEdit
                                            onSelectionEndChanged: if (selectionStart !== selectionEnd) tableBox.selectedEdit = hEdit
                                            Component.onDestruction: {
                                                if (tableBox.selectedEdit === hEdit)
                                                    tableBox.selectedEdit = null
                                                root.hostPanel.setCodeHold(hEdit, false)
                                            }
                                            PointHandler {
                                                id: hPress
                                                acceptedButtons: Qt.LeftButton
                                                onActiveChanged: if (active) tableBox.claimSelection(hEdit)
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: root.theme.line
                                color: tableBox.headerRule
                            }
                        }

                        Repeater {
                            model: root.parsed ? root.parsed.rows.length : 0

                            Item {
                                id: bodyBand
                                required property int index
                                readonly property var rowCells: root.parsed && index < root.parsed.rows.length
                                    ? root.parsed.rows[index] : []
                                readonly property bool hasSep: root.parsed ? index < root.parsed.rows.length - 1 : false
                                readonly property bool isAlt: (index % 2) === 1
                                readonly property color color: isAlt ? tableBox.altRowBg : root.theme.raised
                                objectName: "tableRow"
                                width: tableCol.width
                                implicitHeight: bodyRow.implicitHeight + (hasSep ? root.theme.line : 0)
                                height: implicitHeight

                                Rectangle {
                                    visible: bodyBand.isAlt
                                    anchors.fill: parent
                                    radius: !bodyBand.hasSep && !tableBox.scrollsX ? Math.max(0, tableBox.radius - root.theme.line) : 0
                                    color: bodyBand.color

                                    Rectangle {
                                        visible: parent.radius > 0
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        height: Math.min(parent.height / 2, parent.radius)
                                        color: parent.color
                                    }
                                }

                                Row {
                                    id: bodyRow
                                    width: parent.width
                                    spacing: 0

                                    Repeater {
                                        model: root.parsed ? root.parsed.colCount : 0

                                        Item {
                                            required property int index
                                            readonly property var cellData: index < bodyBand.rowCells.length
                                                ? bodyBand.rowCells[index] : ({ plain: "", html: "", styled: false, rich: false })
                                            readonly property string colAlign: root.parsed && index < root.parsed.aligns.length
                                                ? root.parsed.aligns[index] : "left"
                                            objectName: "tableCell"
                                            width: index < tableBox.colLayout.widths.length ? tableBox.colLayout.widths[index] : 0
                                            implicitHeight: Math.max(root.minRowH, bEdit.implicitHeight + root.cellPadY * 2)
                                            height: implicitHeight

                                            TextEdit {
                                                id: bEdit
                                                objectName: "tableCellText"
                                                readonly property var cellData: parent.cellData
                                                readonly property string sourceMarkup: cellData && cellData.rich ? cellData.html : ""
                                                property bool cellSynced: false
                                                property int appliedFormat: TextEdit.PlainText
                                                property string appliedSource: ""
                                                x: root.cellPadX
                                                y: root.cellPadY
                                                width: Math.max(0, parent.width - root.cellPadX * 2)
                                                text: ""
                                                textFormat: TextEdit.PlainText
                                                Component.onCompleted: tableBox.syncCellEdit(bEdit, cellData)
                                                onCellDataChanged: tableBox.syncCellEdit(bEdit, cellData)
                                                wrapMode: TextEdit.Wrap
                                                readOnly: true
                                                selectByMouse: true
                                                activeFocusOnTab: false
                                                font.family: root.theme.sansFamily
                                                font.pixelSize: root.theme.labelSize
                                                font.weight: Font.Normal
                                                color: root.theme.text
                                                selectionColor: root.theme.selection
                                                selectedTextColor: root.theme.text
                                                enabled: parent.cellData.plain.length > 0
                                                horizontalAlignment: tableBox.alignmentFor(parent.colAlign)
                                                readonly property Item rowItem: root.rowItem
                                                readonly property bool wantsHold: selectionStart !== selectionEnd || bPress.active
                                                onWantsHoldChanged: root.hostPanel.setCodeHold(bEdit, wantsHold)
                                                onSelectionStartChanged: if (selectionStart !== selectionEnd) tableBox.selectedEdit = bEdit
                                                onSelectionEndChanged: if (selectionStart !== selectionEnd) tableBox.selectedEdit = bEdit
                                                Component.onDestruction: {
                                                    if (tableBox.selectedEdit === bEdit)
                                                        tableBox.selectedEdit = null
                                                    root.hostPanel.setCodeHold(bEdit, false)
                                                }
                                                PointHandler {
                                                    id: bPress
                                                    acceptedButtons: Qt.LeftButton
                                                    onActiveChanged: if (active) tableBox.claimSelection(bEdit)
                                                }
                                            }
                                        }
                                    }
                                }

                                Rectangle {
                                    visible: bodyBand.hasSep
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    height: root.theme.line
                                    color: root.theme.hairline
                                }
                            }
                        }
                    }

                    // One divider per column seam avoids per-cell vertical lines and height cycles.
                    Repeater {
                        model: tableBox.colLayout.offsets.length
                        Rectangle {
                            required property int index
                            x: tableBox.colLayout.offsets[index]
                            y: 0
                            width: root.theme.line
                            height: tableCol.implicitHeight
                            color: Qt.alpha(root.theme.hairline, 0.7)
                            z: 2
                        }
                    }
                }
            }

            // Crisp rounded outer border rendered above the clipped table content.
            Rectangle {
                anchors.fill: parent
                radius: tableBox.radius
                color: "transparent"
                border.width: root.theme.line
                border.color: root.theme.hairline
                z: 5
            }
        }
    }

    Loader {
        id: fallbackLoader
        active: !root.isTable
        visible: active
        width: parent.width
        sourceComponent: Rectangle {
            id: rawBox
            objectName: "codeBlock"
            width: fallbackLoader.width
            implicitHeight: root.theme.bar + rawFlick.height
            height: implicitHeight
            radius: root.theme.well
            color: root.theme.code
            border.width: 0
            clip: true

            Column {
                width: parent.width

                Item {
                    objectName: "codeBar"
                    width: parent.width
                    height: root.theme.bar

                    Text {
                        objectName: "codeLang"
                        x: 12
                        y: Math.round((parent.height - height) / 2)
                        width: Math.min(Math.ceil(implicitWidth), Math.max(0, parent.width - 24))
                        text: "bảng"
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        font.family: root.theme.sansFamily
                        font.pixelSize: root.theme.metaSize
                        font.weight: Font.Medium
                        lineHeightMode: Text.FixedHeight
                        lineHeight: root.theme.metaLine
                        color: root.theme.secondary
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        height: root.theme.line
                        color: root.theme.hairline
                    }
                }

                Flickable {
                    id: rawFlick
                    objectName: "codeText"
                    readonly property bool scrollsX: contentWidth > width + 1
                    width: parent.width
                    height: Math.max(root.theme.monoLine, rawEdit.implicitHeight) + 20 + (scrollsX ? rawHBar.implicitHeight : 0)
                    clip: true
                    flickableDirection: Flickable.HorizontalFlick
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentWidth > width
                    contentWidth: Math.max(width, rawEdit.implicitWidth + 24)
                    contentHeight: height
                    C.ScrollBar.horizontal: C.ScrollBar {
                        id: rawHBar
                        policy: C.ScrollBar.AsNeeded
                    }

                    TextEdit {
                        id: rawEdit
                        objectName: "blockText"
                        x: 12
                        y: 8
                        width: Math.max(rawFlick.width - 24, implicitWidth)
                        text: root.rawText
                        textFormat: TextEdit.PlainText
                        wrapMode: TextEdit.NoWrap
                        readOnly: true
                        selectByMouse: true
                        font.family: root.theme.fixedFamily
                        font.pixelSize: root.theme.monoSize
                        font.weight: Font.Normal
                        color: root.theme.text
                        selectionColor: root.theme.selection
                        selectedTextColor: root.theme.text
                        readonly property Item rowItem: root.rowItem
                        readonly property bool wantsHold: selectionStart !== selectionEnd || rawPress.active
                        onWantsHoldChanged: root.hostPanel.setCodeHold(rawEdit, wantsHold)
                        Component.onDestruction: root.hostPanel.setCodeHold(rawEdit, false)
                        PointHandler {
                            id: rawPress
                            acceptedButtons: Qt.LeftButton
                        }
                    }
                }
            }
        }
    }
}
