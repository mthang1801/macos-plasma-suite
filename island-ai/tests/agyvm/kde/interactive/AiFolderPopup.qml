import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

C.Popup {
    id: popup
    objectName: "aiFolderPopup"

    required property QtObject theme
    property bool compact: true
    property real maxWidth: 346
    property real maxHeight: 237
    property bool canAttach: true
    property bool refused: false
    property bool dialogOpen: false
    property real bottomOffset: 0
    property var decoratedFolders: []
    property bool suppressCloseSignal: false

    signal removeRequested(string folderId, int index)
    signal addRequested()
    signal closedByUser()

    readonly property int maxFolders: 8
    readonly property int folderCount: foldersModel.count
    readonly property real rowHeight: 32
    readonly property real headerHeight: 22
    readonly property real resetGap: 6
    readonly property real dividerHeight: 1
    readonly property real dividerPad: 4
    readonly property real addRowHeight: 26
    readonly property real padTotal: 14 // 2 * (1 px border + 6 px padding)
    readonly property real fixedChrome: padTotal + headerHeight + resetGap + dividerHeight + dividerPad + addRowHeight
    readonly property real capListHeight: refused ? (compact ? 64 : 160) : (compact ? 128 : 192)
    readonly property real listViewHeight: Math.max(0, Math.min(folderCount * rowHeight, capListHeight, maxHeight - fixedChrome))
    readonly property real bodyHeight: headerHeight + listViewHeight + resetGap + dividerHeight + dividerPad + addRowHeight
    readonly property bool hasOverflow: folderList.contentHeight > folderList.height + 0.5

    focus: true
    modal: false
    enter: null
    // Empty, not null: org.kde.desktop reads popup.exit.running.
    exit: Transition {}
    x: 0
    y: -height - 6 - bottomOffset
    width: compact ? maxWidth : Math.min(382, maxWidth)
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
    closePolicy: dialogOpen
        ? C.Popup.NoAutoClose
        : (C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent)

    background: Rectangle {
        radius: 14
        color: popup.theme.card
        border.width: 1
        border.color: popup.theme.line
    }

    ListModel {
        id: foldersModel
    }

    function syncFolders(list) {
        if (!Array.isArray(list))
            return
        const keep = {}
        for (let i = 0; i < list.length; ++i)
            keep[String(list[i].folderId)] = true
        for (let i = foldersModel.count - 1; i >= 0; --i) {
            if (!keep[foldersModel.get(i).folderId])
                foldersModel.remove(i)
        }
        for (let i = 0; i < list.length; ++i) {
            const raw = list[i]
            const id = String(raw.folderId)
            const name = String(raw.name)
            const location = String(raw.location || "")
            const removeLabel = String(raw.removeLabel || ("Gỡ " + name))
            let found = -1
            for (let j = i; j < foldersModel.count; ++j) {
                if (foldersModel.get(j).folderId === id) {
                    found = j
                    break
                }
            }
            if (found === -1) {
                foldersModel.insert(i, {
                    folderId: id,
                    name: name,
                    location: location,
                    removeLabel: removeLabel
                })
            } else {
                if (found !== i)
                    foldersModel.move(found, i, 1)
                const cur = foldersModel.get(i)
                if (cur.name !== name)
                    foldersModel.setProperty(i, "name", name)
                if (cur.location !== location)
                    foldersModel.setProperty(i, "location", location)
                if (cur.removeLabel !== removeLabel)
                    foldersModel.setProperty(i, "removeLabel", removeLabel)
            }
        }
    }

    function focusRemoveAt(index) {
        if (foldersModel.count === 0)
            return focusAdd()
        const target = Math.max(0, Math.min(foldersModel.count - 1, index))
        folderList.positionViewAtIndex(target, ListView.Contain)
        folderList.forceLayout()
        const item = folderList.itemAtIndex(target)
        if (item && item.focusRemoveButton)
            return item.focusRemoveButton()
        return false
    }

    function focusAdd() {
        if (addBtn.enabled) {
            addBtn.forceActiveFocus()
            return addBtn.activeFocus
        }
        if (foldersModel.count > 0)
            return focusRemoveAt(0)
        return false
    }

    function focusInitial() {
        if (foldersModel.count > 0)
            return focusRemoveAt(0)
        return focusAdd()
    }

    function moveFocusFromRow(index, delta) {
        const next = index + delta
        if (next >= 0 && next < foldersModel.count) {
            focusRemoveAt(next)
            return
        }
        if (next >= foldersModel.count) {
            if (addBtn.enabled)
                addBtn.forceActiveFocus()
            else
                focusRemoveAt(0)
            return
        }
        if (addBtn.enabled)
            addBtn.forceActiveFocus()
        else
            focusRemoveAt(foldersModel.count - 1)
    }

    function moveFocusFromAdd(delta) {
        if (foldersModel.count === 0)
            return
        if (delta > 0)
            focusRemoveAt(0)
        else
            focusRemoveAt(foldersModel.count - 1)
    }

    function closeSilently() {
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    onDecoratedFoldersChanged: syncFolders(decoratedFolders)
    Component.onCompleted: syncFolders(decoratedFolders)

    onClosed: {
        if (!suppressCloseSignal)
            closedByUser()
    }

    contentItem: Item {
        id: contentRoot
        implicitWidth: Math.max(0, popup.width - popup.padTotal)
        implicitHeight: popup.bodyHeight

        RowLayout {
            x: 10
            y: 0
            width: Math.max(0, parent.width - 20)
            height: popup.headerHeight
            spacing: 8

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: "Thư mục cho @"
                textFormat: Text.PlainText
                font.pixelSize: 13
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.sub
            }

            Text {
                Layout.alignment: Qt.AlignVCenter
                text: popup.folderCount + " / " + popup.maxFolders
                textFormat: Text.PlainText
                font.pixelSize: 13
                font.features: ({ "tnum": 1 })
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.sub
            }
        }

        Item {
            id: listFrame
            x: 0
            y: popup.headerHeight
            width: parent.width
            height: popup.listViewHeight

            ListView {
                id: folderList
                objectName: "aiFolderList"
                x: 0
                y: 0
                width: Math.max(0, parent.width - (popup.hasOverflow ? 8 : 0))
                height: parent.height
                clip: true
                activeFocusOnTab: false
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentHeight > height + 0.5
                model: foldersModel

                // ListView sets y of its delegates; root height matches rowHeight.
                delegate: Item {
                    id: rowItem
                    objectName: "aiFolderRow"
                    required property int index
                    required property string folderId
                    required property string name
                    required property string location
                    required property string removeLabel

                    width: folderList.width
                    height: popup.rowHeight
                    // The software renderer ignores an empty clip and draws a row just past the edge.
                    opacity: y < folderList.contentY + folderList.height && y + height > folderList.contentY ? 1 : 0

                    function focusRemoveButton() {
                        removeBtn.forceActiveFocus()
                        return removeBtn.activeFocus
                    }

                    RowLayout {
                        id: rowLayout
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 6
                        spacing: 8

                        AiGlyph {
                            Layout.preferredWidth: 16
                            Layout.preferredHeight: 16
                            Layout.alignment: Qt.AlignVCenter
                            name: "folder"
                            color: popup.theme.fg
                        }

                        Text {
                            id: nameLabel
                            Layout.alignment: Qt.AlignVCenter
                            Layout.maximumWidth: locLabel.visible
                                ? Math.max(40, rowLayout.width - 16 - 24 - 32 - Math.min(locLabel.implicitWidth, Math.round(rowLayout.width * 0.4)))
                                : Math.max(40, rowLayout.width - 16 - 24 - 24)
                            text: rowItem.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: popup.theme.fg
                        }

                        Text {
                            id: locLabel
                            visible: rowItem.location.length > 0
                            Layout.alignment: Qt.AlignVCenter
                            Layout.maximumWidth: Math.round(rowLayout.width * 0.4)
                            text: rowItem.location
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: popup.theme.sub
                        }

                        Item { Layout.fillWidth: true }

                        C.ToolButton {
                            id: removeBtn
                            objectName: "aiFolderRemove"
                            Layout.preferredWidth: 24
                            Layout.preferredHeight: 24
                            Layout.alignment: Qt.AlignVCenter
                            width: 24
                            height: 24
                            implicitWidth: 24
                            implicitHeight: 24
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            topInset: 0
                            bottomInset: 0
                            leftInset: 0
                            rightInset: 0
                            focusPolicy: Qt.StrongFocus
                            activeFocusOnTab: true
                            Accessible.name: rowItem.removeLabel
                            background: Rectangle {
                                radius: 10
                                color: (removeBtn.activeFocus || removeBtn.hovered || removeBtn.down)
                                    ? popup.theme.bg
                                    : "transparent"
                                border.width: removeBtn.activeFocus ? 2 : 0
                                border.color: popup.theme.accent
                            }
                            contentItem: Item {
                                AiGlyph {
                                    anchors.centerIn: parent
                                    width: 18
                                    height: 18
                                    name: "close"
                                    color: popup.theme.fg
                                }
                            }
                            onActiveFocusChanged: {
                                if (activeFocus)
                                    folderList.positionViewAtIndex(rowItem.index, ListView.Contain)
                            }
                            Keys.onTabPressed: event => {
                                event.accepted = true
                                popup.moveFocusFromRow(rowItem.index, 1)
                            }
                            Keys.onBacktabPressed: event => {
                                event.accepted = true
                                popup.moveFocusFromRow(rowItem.index, -1)
                            }
                            Keys.onDownPressed: event => {
                                event.accepted = true
                                popup.moveFocusFromRow(rowItem.index, 1)
                            }
                            Keys.onUpPressed: event => {
                                event.accepted = true
                                popup.moveFocusFromRow(rowItem.index, -1)
                            }
                            Keys.onReturnPressed: clicked()
                            Keys.onEnterPressed: clicked()
                            Keys.onSpacePressed: clicked()
                            onClicked: popup.removeRequested(rowItem.folderId, rowItem.index)
                        }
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
                    readonly property real ratio: folderList.contentHeight > 0
                        ? Math.min(1, folderList.height / folderList.contentHeight)
                        : 1
                    readonly property real maxY: Math.max(0, vTrack.height - height)
                    readonly property real scrollRange: Math.max(1, folderList.contentHeight - folderList.height)
                    width: 4
                    height: Math.max(16, Math.round(vTrack.height * ratio))
                    y: Math.round(maxY * Math.max(0, Math.min(1, folderList.contentY / scrollRange)))
                    radius: 3
                    color: popup.theme.line
                }
            }
        }

        // Divider + "Thêm thư mục…" footer.
        Rectangle {
            x: 0
            y: popup.headerHeight + popup.listViewHeight + popup.resetGap
            width: parent.width
            height: 1
            color: popup.theme.line
        }

        C.ToolButton {
            id: addBtn
            objectName: "aiFolderAdd"
            x: 0
            y: popup.headerHeight + popup.listViewHeight + popup.resetGap + popup.dividerHeight + popup.dividerPad
            width: parent.width
            height: popup.addRowHeight
            implicitHeight: popup.addRowHeight
            padding: 0
            topPadding: 0
            bottomPadding: 0
            leftPadding: 10
            rightPadding: 10
            topInset: 0
            bottomInset: 0
            leftInset: 0
            rightInset: 0
            enabled: popup.canAttach && popup.folderCount < popup.maxFolders
            focusPolicy: enabled ? Qt.StrongFocus : Qt.NoFocus
            activeFocusOnTab: enabled
            Accessible.name: "Thêm thư mục…"
            background: Rectangle {
                radius: 10
                color: addBtn.enabled && (addBtn.activeFocus || addBtn.hovered || addBtn.down)
                    ? popup.theme.bg
                    : "transparent"
                border.width: addBtn.enabled && addBtn.activeFocus ? 2 : 0
                border.color: popup.theme.accent
            }
            contentItem: RowLayout {
                spacing: 8

                AiGlyph {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    Layout.alignment: Qt.AlignVCenter
                    name: "plus"
                    color: addBtn.enabled ? popup.theme.fg : popup.theme.sub
                }

                C.Label {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    text: "Thêm thư mục…"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.pixelSize: 13
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 18
                    color: addBtn.enabled ? popup.theme.fg : popup.theme.sub
                }
            }
            Keys.onTabPressed: event => {
                event.accepted = true
                popup.moveFocusFromAdd(1)
            }
            Keys.onBacktabPressed: event => {
                event.accepted = true
                popup.moveFocusFromAdd(-1)
            }
            Keys.onDownPressed: event => {
                event.accepted = true
                popup.moveFocusFromAdd(1)
            }
            Keys.onUpPressed: event => {
                event.accepted = true
                popup.moveFocusFromAdd(-1)
            }
            Keys.onReturnPressed: if (enabled) clicked()
            Keys.onEnterPressed: if (enabled) clicked()
            Keys.onSpacePressed: if (enabled) clicked()
            onClicked: if (enabled) popup.addRequested()
        }
    }
}
