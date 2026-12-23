import QtQuick
import QtQuick.Templates as T
import "AiHistory.js" as Logic

// History page body below the tab header. Never talks to D-Bus directly: emits
// request(serial, verb) and accepts replies through reply(serial, data, error).
Item {
    id: history
    objectName: "aiHistoryPage"

    required property AiTheme theme
    property bool wide: theme ? theme.wide : false
    property int rev: 0
    property string access: "open"
    property string phase: "ready"
    property string liveChat: ""
    property string viewedChat: ""
    property bool archived: false
    readonly property int archivedCount: shown.archivedCount
    readonly property int totalCount: shown.totalCount
    property Item panel: history
    property Item historyMenuAnchor: null
    readonly property bool listHovered: thumbHover.hovered

    readonly property int maxSearchBytes: 1024
    readonly property int bodyTop: theme.search + theme.gap
    readonly property bool canQuery: phase !== "login" && phase !== "closed"
    readonly property bool active: completed && visible && canQuery
    readonly property bool isLoading: !hasError && !shown.loaded
    readonly property string pageTitle: archived ? "Đã lưu trữ" : "Lịch sử"
    readonly property int rowCount: rowsModel.count
    readonly property string searchText: searchInput.text
    readonly property alias historyMenuItem: historyMenu
    readonly property alias rowMenuItem: rowMenu
    readonly property bool historyMenuOpen: historyMenu.opened
    readonly property bool rowMenuOpen: rowMenu.opened
    readonly property bool busy: load !== null
    readonly property real totalListHeight: rowsModel.count * theme.item
        + groupHeadingCount * theme.group
        + Math.max(0, rowsModel.count - 1) * theme.gap

    signal request(int serial, string verb)
    signal open(string id)
    signal close()
    signal menuRequested(var menu)
    signal newChatRequested()
    signal renameRequested(string id, string title)
    signal pinRequested(string id, bool on)
    signal archiveRequested(string id, bool on)
    signal deleteRequested(string id)
    signal deleteAllRequested()
    signal downloadRequested(string id)
    signal downloadAllRequested()
    signal selectManyRequested()

    // The single open load (null when idle), what is shown, and the search asked for.
    property var load: null
    property var shown: Logic.emptyShown()
    property string query: ""

    property bool completed: false
    property bool initialPending: false
    property bool hasError: false
    property bool nextError: false
    property int groupHeadingCount: 0
    property bool syncing: false
    property bool suppressSearch: false

    // Shared row menu target; cleared only when the row closes, vanishes or moves.
    property string menuRowId: ""
    readonly property var menuRow: shown.rows[findRowIndex(menuRowId)] || null
    readonly property string menuRowTitle: menuRow ? menuRow.title : ""
    readonly property bool menuRowPinned: menuRow !== null && menuRow.pinned
    readonly property bool menuRowLive: menuRowId !== "" && menuRowId === liveChat

    ListModel {
        id: rowsModel
    }

    Timer {
        id: searchDebounce
        interval: 150
        repeat: false
        onTriggered: history.applySearch(searchInput.text)
    }

    function clampContentY(value) {
        const minY = historyList.originY
        const maxY = historyList.originY + Math.max(0, historyList.contentHeight - historyList.height)
        return Math.max(minY, Math.min(maxY, value))
    }

    function startLoad(spec) {
        if (!active)
            return
        const res = Logic.requestLoad(load, spec, maxSearchBytes)
        load = res.load
        nextError = false
        if (res.emit)
            request(load.serial, load.verb)
    }

    // Every load of page 1 starts here: search, archive, rev, retry and coming back.
    function refresh() {
        startLoad(Logic.loadSpec(shown, query, archived, rev))
    }

    function loadNext() {
        startLoad({ search: shown.search, archived: shown.archived, rev: rev,
                    kind: "next", keepPlace: true, target: 0, cursor: shown.next })
    }

    function emptyInput() {
        searchDebounce.stop()
        Qt.inputMethod.reset()
        suppressSearch = true
        searchInput.text = ""
        suppressSearch = false
    }

    function deactivate() {
        closeMenus()
        emptyInput()
        query = ""
        load = null
        shown = Logic.emptyShown()
        hasError = false
        nextError = false
        groupHeadingCount = 0
        syncing = true
        rowsModel.clear()
        syncing = false
    }

    function retry() {
        if (!active)
            return
        searchDebounce.stop()
        query = Logic.cleanSearch(searchInput.text, maxSearchBytes)
        hasError = false
        refresh()
    }

    function retryNext() {
        if (nextError)
            loadNext()
    }

    function applySearch(text) {
        if (!active)
            return
        const next = Logic.cleanSearch(text, maxSearchBytes)
        if (next === query && !hasError)
            return
        query = next
        hasError = false
        closeRowMenu()
        refresh()
    }

    function clearSearch() {
        emptyInput()
        applySearch("")
        if (active)
            searchInput.forceActiveFocus(Qt.ShortcutFocusReason)
    }

    function focusSearch() {
        searchInput.forceActiveFocus(Qt.TabFocusReason)
    }

    function applyArchivedChange() {
        if (!active)
            return
        closeMenus()
        emptyInput()
        query = ""
        hasError = false
        refresh()
    }

    function setArchived(on) {
        const flag = Boolean(on)
        if (flag !== archived)
            archived = flag
    }

    function handleEscape() {
        if (searchInput.activeFocus && searchInput.inputMethodComposing)
            return false
        if (rowMenuOpen || historyMenuOpen)
            closeMenus()
        else if (searchInput.text.length > 0)
            clearSearch()
        else if (archived)
            setArchived(false)
        else
            close()
        return true
    }

    function capturePlace() {
        const atTop = historyList.contentY <= historyList.originY + 1
        const anchors = []
        let menuPos = null
        for (let i = 0; i < historyList.count; ++i) {
            const del = historyList.itemAtIndex(i)
            if (!del || !del.rowItem)
                continue
            const pt = del.rowItem.mapToItem(historyList, 0, 0)
            if (pt.y + del.rowItem.height > 0 && pt.y < historyList.height) {
                anchors.push({ id: del.rowItem.chatId, index: i, offset: pt.y })
                if (rowMenuOpen && menuRowId !== "" && del.rowItem.chatId === menuRowId)
                    menuPos = pt.y
            }
        }
        return { atTop: atTop, anchors: anchors, menuPos: menuPos }
    }

    // Holds a row that was in view; goes to the top when there is none.
    function restorePlace(rows, place) {
        historyList.forceLayout()
        const chosen = Logic.chooseAnchor(rows, place)
        if (chosen) {
            historyList.positionViewAtIndex(chosen.index, ListView.Beginning)
            historyList.forceLayout()
            const del = historyList.itemAtIndex(chosen.index)
            if (del) {
                const rowOffset = del.rowItem.mapToItem(del, 0, 0).y
                historyList.contentY = clampContentY(del.y + rowOffset - chosen.offset)
                return
            }
        }
        historyList.positionViewAtBeginning()
        historyList.forceLayout()
        historyList.contentY = historyList.originY
    }

    function findRowIndex(id) {
        for (let i = 0; i < shown.rows.length; ++i) {
            if (shown.rows[i].id === id)
                return i
        }
        return -1
    }

    function updateRowMenuAbove(anchor) {
        if (!anchor)
            return
        const pos = anchor.mapToItem(panel, 0, 0)
        const expectedHeight = shown.archived
            ? (4 * theme.control + 9 + 16)
            : (5 * theme.control + 9 + 16 + (menuRowLive ? (theme.metaLine + 8) : 0))
        const roomAbove = pos.y - 4 - 4
        const roomBelow = panel.height - (pos.y + anchor.height) - 4 - 4
        rowMenu.above = roomBelow < expectedHeight && roomAbove > roomBelow
    }

    function wholeInList(button) {
        const top = button.mapToItem(historyList, 0, 0).y
        return top >= -0.5 && top + button.height <= historyList.height + 0.5
    }

    // An open row menu stays only with the button it was opened from, wholly in the
    // view and, after a reload, at the same place.
    function syncOpenRowMenu(place) {
        if (!rowMenuOpen || menuRowId === "")
            return
        const del = historyList.itemAtIndex(findRowIndex(menuRowId))
        const button = rowMenu.anchorItem
        let keep = del !== null && del.rowItem.moreButton === button
        if (keep && place) {
            const y = del.rowItem.mapToItem(historyList, 0, 0).y
            keep = place.menuPos !== null && Math.abs(y - place.menuPos) <= 1
        }
        if (keep && wholeInList(button))
            updateRowMenuAbove(button)
        else
            closeRowMenu()
    }

    function applyRows(rows, resetTop) {
        // Another search or list: no open menu belongs to it, even on a row that is in both.
        if (resetTop)
            closeRowMenu()
        const place = resetTop ? null : capturePlace()
        const built = Logic.buildViewItems(rows, theme.gap)
        const items = built.items
        const present = ({})
        for (let i = 0; i < items.length; ++i)
            present[items[i].chatId] = items[i]

        syncing = true
        for (let i = rowsModel.count - 1; i >= 0; --i) {
            if (!present[rowsModel.get(i).chatId])
                rowsModel.remove(i)
        }
        for (let i = 0; i < items.length; ++i) {
            const it = items[i]
            let found = -1
            for (let j = i; j < rowsModel.count; ++j) {
                if (rowsModel.get(j).chatId === it.chatId) {
                    found = j
                    break
                }
            }
            if (found === -1) {
                rowsModel.insert(i, it)
            } else {
                if (found !== i)
                    rowsModel.move(found, i, 1)
                const cur = rowsModel.get(i)
                for (const key in it) {
                    if (cur[key] !== it[key])
                        rowsModel.setProperty(i, key, it[key])
                }
            }
        }
        groupHeadingCount = built.groupCount
        restorePlace(rows, place)
        syncing = false
        syncOpenRowMenu(place)
    }

    function appendRows(added, rows) {
        if (added.length === 0)
            return
        const place = capturePlace()
        const prevGroup = rowsModel.count > 0 ? rowsModel.get(rowsModel.count - 1).groupText : null
        const built = Logic.buildViewItems(added, theme.gap, prevGroup)
        syncing = true
        for (let i = 0; i < built.items.length; ++i)
            rowsModel.append(built.items[i])
        groupHeadingCount += built.groupCount
        restorePlace(rows, place)
        syncing = false
        syncOpenRowMenu(place)
    }

    function reply(serial, data, error) {
        if (!active)
            return
        const res = Logic.applyReply(load, shown, serial, data, error, maxSearchBytes)
        if (res.ignored)
            return
        load = res.load
        if (res.emit) {
            request(load.serial, load.verb)
            return
        }
        shown = res.shown
        if (res.mode === "error-full") {
            hasError = true
            groupHeadingCount = 0
            syncing = true
            rowsModel.clear()
            syncing = false
            closeMenus()
            focusRetrySoon()
            return
        }
        if (res.mode === "error-next") {
            nextError = true
            return
        }
        hasError = false
        nextError = false
        if (res.mode === "apply-reset")
            applyRows(shown.rows, true)
        else if (res.mode === "apply-refresh")
            applyRows(shown.rows, false)
        else if (res.mode === "apply-next")
            appendRows(res.added, shown.rows)
        if (load === null)
            maybeLoadMore()
    }

    function maybeLoadMore() {
        if (!active || syncing || load !== null || !shown.loaded || hasError || nextError)
            return
        if (rowsModel.count === 0 || shown.next === "" || shown.stalled || historyList.height <= 0)
            return
        const threshold = 2 * theme.item
        const distBottom = (historyList.originY + historyList.contentHeight) - (historyList.contentY + historyList.height)
        if (totalListHeight <= historyList.height || distBottom <= threshold)
            loadNext()
    }

    function focusRetrySoon() {
        if (searchInput.activeFocus)
            return
        Qt.callLater(() => {
            if (!active || !hasError)
                return
            const btn = findRetryButton(errorStrip)
            if (btn)
                btn.forceActiveFocus(Qt.TabFocusReason)
        })
    }

    function findRetryButton(item) {
        if (!item)
            return null
        if (item.objectName === "aiStripAction")
            return item
        const kids = item.children || []
        for (let i = 0; i < kids.length; ++i) {
            const found = findRetryButton(kids[i])
            if (found)
                return found
        }
        return null
    }

    function openHistoryMenu(anchor) {
        const target = anchor || historyMenuAnchor
        if (!active || !target)
            return
        if (historyMenu.opened) {
            historyMenu.close()
            return
        }
        closeRowMenu()
        historyMenu.openAt(target)
    }

    // The menu reads title, pin and live state from the shown row, so they never go stale.
    function openRowMenu(anchor, id, title, pinned, isLive) {
        if (!active || !anchor)
            return
        if (rowMenu.opened && menuRowId === id) {
            rowMenu.close()
            return
        }
        if (historyMenu.opened || historyMenu.visible)
            historyMenu.close()
        if (rowMenu.opened || rowMenu.visible)
            rowMenu.close()
        if (!wholeInList(anchor)) {
            historyList.positionViewAtIndex(findRowIndex(id), ListView.Contain)
            historyList.forceLayout()
        }
        menuRowId = id
        updateRowMenuAbove(anchor)
        rowMenu.openAt(anchor)
    }

    function closeRowMenu() {
        if (rowMenu.opened || rowMenu.visible)
            rowMenu.close()
        menuRowId = ""
    }

    function closeMenus() {
        if (historyMenu.opened || historyMenu.visible)
            historyMenu.close()
        closeRowMenu()
    }

    onActiveChanged: {
        if (!active) {
            initialPending = false
            deactivate()
        } else if (initialPending) {
            // The creator connects to request() only after completion.
            initialPending = false
            Qt.callLater(() => {
                if (history.active && history.load === null && !history.shown.loaded && !history.hasError)
                    history.refresh()
            })
        } else {
            refresh()
        }
    }

    onArchivedChanged: {
        if (active)
            applyArchivedChange()
    }

    onMenuRowLiveChanged: {
        if (rowMenuOpen)
            updateRowMenuAbove(rowMenu.anchorItem)
    }

    onRevChanged: refresh()

    Keys.onEscapePressed: event => {
        event.accepted = history.handleEscape()
    }

    Component.onCompleted: {
        if (visible && canQuery)
            initialPending = true
        completed = true
    }

    Component.onDestruction: {
        completed = false
    }

    // Search bar.
    Rectangle {
        id: searchBox
        objectName: "aiHistorySearch"
        width: history.width
        height: history.theme.search
        radius: history.theme.button
        color: history.theme.raised
        border.width: searchInput.activeFocus ? history.theme.focus : 0
        border.color: history.theme.accent

        AiGlyph {
            objectName: "aiHistorySearchIcon"
            x: 8
            y: 8
            width: history.theme.icon
            name: "search"
            color: (searchInput.activeFocus || searchInput.text.length > 0)
                ? history.theme.text : history.theme.secondary
        }

        T.TextField {
            id: searchInput
            objectName: "aiHistorySearchInput"
            x: 32
            y: 6
            width: Math.max(0, searchBox.width - x - (clearBtn.visible ? 8 + history.theme.target + 8 : 8))
            height: history.theme.labelLine
            padding: 0
            topPadding: 0
            bottomPadding: 0
            leftPadding: 0
            rightPadding: 0
            background: null
            verticalAlignment: TextInput.AlignVCenter
            clip: true
            selectByMouse: true
            placeholderText: "Tìm theo tiêu đề…"
            placeholderTextColor: history.theme.secondary
            color: history.theme.text
            selectionColor: history.theme.selection
            selectedTextColor: history.theme.text
            font.family: history.theme.sansFamily
            font.pixelSize: history.theme.labelSize
            font.weight: Font.Normal
            Accessible.name: "Tìm theo tiêu đề…"

            onTextChanged: {
                if (history.suppressSearch || !history.active)
                    return
                if (!inputMethodComposing) {
                    const cleaned = Logic.cleanSearch(text, history.maxSearchBytes)
                    if (cleaned !== text) {
                        const pos = Math.min(cursorPosition, cleaned.length)
                        history.suppressSearch = true
                        text = cleaned
                        cursorPosition = pos
                        history.suppressSearch = false
                    }
                }
                searchDebounce.restart()
            }
            Keys.onEscapePressed: event => {
                event.accepted = history.handleEscape()
            }
        }

        T.AbstractButton {
            id: clearBtn
            objectName: "aiHistorySearchClear"
            visible: searchInput.text.length > 0
            x: searchBox.width - width - 8
            y: 2
            width: history.theme.target
            height: history.theme.target
            padding: 0
            hoverEnabled: true
            focusPolicy: Qt.StrongFocus
            activeFocusOnTab: true
            Accessible.name: "Xóa tìm kiếm"
            onClicked: history.clearSearch()
            Keys.onReturnPressed: event => { if (!event.isAutoRepeat) clicked() }
            Keys.onEnterPressed: event => { if (!event.isAutoRepeat) clicked() }

            background: Rectangle {
                radius: history.theme.button
                color: (clearBtn.hovered || clearBtn.down) ? history.theme.hover : "transparent"
                border.width: clearBtn.visualFocus ? history.theme.focus : 0
                border.color: history.theme.accent
            }

            contentItem: Item {
                AiGlyph {
                    anchors.centerIn: parent
                    width: history.theme.icon
                    name: "close"
                    color: history.theme.text
                }
            }
        }
    }

    // Full-page error strip (first page or reload failure).
    AiStrip {
        id: errorStrip
        objectName: "aiHistoryError"
        visible: history.hasError
        y: history.bodyTop
        width: history.width
        theme: history.theme
        kind: "error"
        text: "Không đọc được lịch sử trên máy."
        actions: [{
            text: "Thử lại",
            run: function () { history.retry() }
        }]
    }

    // Loading, empty and no-results states.
    Item {
        id: centerBox
        objectName: "aiHistoryCenter"
        visible: !history.hasError && (history.isLoading || rowsModel.count === 0)
        y: history.bodyTop
        width: history.width
        height: Math.max(0, history.height - history.bodyTop - (history.wide ? 0 : history.theme.pad))

        Column {
            anchors.centerIn: parent
            width: parent.width
            spacing: history.theme.gap

            AiGlyph {
                objectName: "aiHistoryCenterIcon"
                visible: !history.isLoading
                anchors.horizontalCenter: parent.horizontalCenter
                width: 24
                height: 24
                name: history.shown.search.length > 0 ? "search" : "history"
                color: history.theme.text
            }

            Text {
                id: loadingText
                objectName: "aiHistoryLoadingText"
                visible: history.isLoading
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Đang tải lịch sử…"
                textFormat: Text.PlainText
                font.family: history.theme.sansFamily
                font.pixelSize: history.theme.bodySize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: history.theme.bodyLine
                color: history.theme.secondary
            }

            Text {
                id: emptyTitle
                objectName: "aiHistoryCenterTitle"
                visible: !history.isLoading && history.shown.search.length === 0
                width: Math.min(implicitWidth, parent.width)
                anchors.horizontalCenter: parent.horizontalCenter
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "Chưa có cuộc trò chuyện nào."
                textFormat: Text.PlainText
                font.family: history.theme.sansFamily
                font.pixelSize: history.theme.titleSize
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: history.theme.titleLine
                color: history.theme.text
            }

            Text {
                id: noResultsText
                objectName: "aiHistoryCenterText"
                visible: !history.isLoading && history.shown.search.length > 0
                width: Math.min(implicitWidth, parent.width)
                anchors.horizontalCenter: parent.horizontalCenter
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: "Không tìm thấy cuộc trò chuyện nào."
                textFormat: Text.PlainText
                font.family: history.theme.sansFamily
                font.pixelSize: history.theme.bodySize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: history.theme.bodyLine
                color: history.theme.text
            }

            AiAction {
                objectName: "aiHistoryClearSearchAction"
                visible: !history.isLoading && history.shown.search.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                theme: history.theme
                text: "Xóa tìm kiếm"
                ink: history.theme.accent
                sidePadding: 8
                onClicked: history.clearSearch()
            }

            T.Button {
                objectName: "aiHistoryNewChatAction"
                visible: !history.isLoading && history.shown.search.length === 0 && !history.shown.archived
                anchors.horizontalCenter: parent.horizontalCenter
                implicitWidth: newChatRow.implicitWidth + leftPadding + rightPadding
                implicitHeight: history.theme.control
                padding: 0
                leftPadding: 8
                rightPadding: 8
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                Accessible.name: "Bắt đầu cuộc mới"
                onClicked: history.newChatRequested()
                Keys.onReturnPressed: event => { if (!event.isAutoRepeat) clicked() }
                Keys.onEnterPressed: event => { if (!event.isAutoRepeat) clicked() }

                background: Rectangle {
                    radius: history.theme.button
                    color: history.theme.accent
                    border.width: parent.visualFocus ? history.theme.focus : 0
                    border.color: history.theme.text
                }

                contentItem: Item {
                    implicitWidth: newChatRow.implicitWidth
                    implicitHeight: newChatRow.implicitHeight

                    Row {
                        id: newChatRow
                        anchors.centerIn: parent
                        spacing: 4

                        AiGlyph {
                            anchors.verticalCenter: parent.verticalCenter
                            width: history.theme.icon
                            name: "plus"
                            color: history.theme.accentText
                        }

                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Bắt đầu cuộc mới"
                            textFormat: Text.PlainText
                            font.family: history.theme.sansFamily
                            font.pixelSize: history.theme.labelSize
                            font.weight: Font.Medium
                            lineHeightMode: Text.FixedHeight
                            lineHeight: history.theme.labelLine
                            color: history.theme.accentText
                        }
                    }
                }
            }
        }
    }

    // List body with right gutter for scroll thumb.
    Item {
        id: listFrame
        objectName: "aiHistoryBody"
        visible: !history.hasError && !history.isLoading && rowsModel.count > 0
        y: history.bodyTop
        width: history.width
        height: Math.max(0, history.height - history.bodyTop)

        ListView {
            id: historyList
            objectName: "aiHistoryList"
            anchors.top: parent.top
            anchors.bottom: nextErrorStrip.top
            anchors.bottomMargin: history.nextError ? history.theme.gap : 0
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.rightMargin: history.theme.gutter
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: rowsModel
            spacing: 0

            onContentYChanged: {
                if (!history.syncing)
                    history.closeRowMenu()
                history.maybeLoadMore()
            }
            onHeightChanged: {
                if (!history.syncing)
                    history.syncOpenRowMenu(null)
                history.maybeLoadMore()
            }

            delegate: Item {
                id: slot
                required property int index
                required property string chatId
                required property string title
                required property string modelName
                required property string timeText
                required property string groupKey
                required property string groupText
                required property bool showGroup
                required property int topGap
                required property bool pinned
                required property string rowState

                readonly property alias groupItem: groupHeading
                readonly property alias rowItem: rowControl

                width: historyList.width
                height: topGap + (showGroup ? history.theme.group : 0) + history.theme.item

                Text {
                    id: groupHeading
                    objectName: "aiHistoryGroup"
                    visible: slot.showGroup
                    x: 0
                    y: slot.topGap
                    width: slot.width
                    height: history.theme.group
                    leftPadding: 8
                    rightPadding: 8
                    verticalAlignment: Text.AlignVCenter
                    text: slot.groupText
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.family: history.theme.sansFamily
                    font.pixelSize: history.theme.metaSize
                    font.weight: Font.DemiBold
                    lineHeightMode: Text.FixedHeight
                    lineHeight: history.theme.metaLine
                    color: history.theme.secondary
                }

                AiHistoryRow {
                    id: rowControl
                    y: slot.topGap + (slot.showGroup ? history.theme.group : 0)
                    width: slot.width
                    theme: history.theme
                    chatId: slot.chatId
                    title: slot.title
                    modelName: slot.modelName
                    timeText: slot.timeText
                    rowState: slot.rowState
                    pinned: slot.pinned
                    archived: history.shown.archived
                    isCurrent: history.viewedChat !== "" && slot.chatId === history.viewedChat
                    isLive: history.liveChat !== "" && slot.chatId === history.liveChat
                    menuOpen: history.rowMenuOpen && history.menuRowId === slot.chatId
                    onClicked: history.open(slot.chatId)
                    onMoreClicked: anchor => history.openRowMenu(anchor, slot.chatId, slot.title, slot.pinned, rowControl.isLive)
                }
            }
        }

        // Retry of a further page: below the list, so that it is always in view.
        AiStrip {
            id: nextErrorStrip
            objectName: "aiHistoryNextError"
            visible: history.nextError
            anchors.bottom: parent.bottom
            anchors.bottomMargin: history.nextError && !history.wide ? history.theme.pad : 0
            width: parent.width
            height: history.nextError ? implicitHeight : 0
            theme: history.theme
            kind: "error"
            text: "Không đọc được lịch sử trên máy."
            actions: [{
                text: "Thử lại",
                run: function () { history.retryNext() }
            }]
        }

        Item {
            id: scrollGutter
            objectName: "aiHistoryScrollGutter"
            x: listFrame.width - history.theme.gutter
            y: 0
            width: history.theme.gutter
            height: historyList.height

            HoverHandler {
                id: thumbHover
            }

            AiScrollThumb {
                id: scrollThumb
                theme: history.theme
                view: historyList
                trailing: historyList.contentHeight - history.totalListHeight
                thumbWidth: history.listHovered ? history.theme.over : history.theme.thumb
                minHeight: history.theme.minimum
                thumbColor: history.listHovered ? history.theme.secondary : history.theme.outline
                x: Math.round((parent.width - width) / 2)
            }
        }
    }

    // Header history menu (anchored to header's more button by the caller).
    AiMenu {
        id: historyMenu
        objectName: "aiHistoryMenu"
        theme: history.theme
        panel: history.panel
        anchorItem: history.historyMenuAnchor
        above: false
        menuWidth: Math.max(0, widest + leftPadding + rightPadding)
        onAboutToShow: history.menuRequested(historyMenu)
        entries: [
            AiMenuEntry {
                objectName: "aiHistoryMenuSelect"
                text: "Chọn nhiều…"
                icon: "checkboxOn"
                onTriggered: history.selectManyRequested()
            },
            AiMenuEntry {
                objectName: "aiHistoryMenuArchive"
                text: "Đã lưu trữ (" + history.archivedCount + ")"
                icon: "archive"
                onTriggered: history.setArchived(true)
            },
            AiMenuEntry {
                objectName: "aiHistoryMenuDownloadAll"
                text: "Tải tất cả (.zip)…"
                icon: "download"
                onTriggered: history.downloadAllRequested()
            },
            AiMenuEntry {
                separator: true
            },
            AiMenuEntry {
                objectName: "aiHistoryMenuDeleteAll"
                text: "Xóa toàn bộ lịch sử…"
                icon: "trash"
                danger: true
                onTriggered: history.deleteAllRequested()
            }
        ]
    }

    // Shared row menu lent to whichever row's more button opened it.
    property list<QtObject> archivedRowEntries: [
        AiMenuEntry {
            text: "Đổi tên"
            icon: "pencil"
            onTriggered: history.renameRequested(history.menuRowId, history.menuRowTitle)
        },
        AiMenuEntry {
            text: "Bỏ lưu trữ"
            icon: "unarchive"
            onTriggered: history.archiveRequested(history.menuRowId, false)
        },
        AiMenuEntry {
            text: "Tải xuống…"
            icon: "download"
            onTriggered: history.downloadRequested(history.menuRowId)
        },
        AiMenuEntry {
            separator: true
        },
        AiMenuEntry {
            text: "Xóa…"
            icon: "trash"
            danger: true
            onTriggered: history.deleteRequested(history.menuRowId)
        }
    ]

    property list<QtObject> normalRowEntries: [
        AiMenuEntry {
            text: history.menuRowPinned ? "Bỏ ghim" : "Ghim"
            icon: history.menuRowPinned ? "unpin" : "pin"
            onTriggered: history.pinRequested(history.menuRowId, !history.menuRowPinned)
        },
        AiMenuEntry {
            text: "Đổi tên"
            icon: "pencil"
            onTriggered: history.renameRequested(history.menuRowId, history.menuRowTitle)
        },
        AiMenuEntry {
            text: "Lưu trữ"
            icon: "archive"
            onTriggered: history.archiveRequested(history.menuRowId, true)
        },
        AiMenuEntry {
            text: "Tải xuống…"
            icon: "download"
            onTriggered: history.downloadRequested(history.menuRowId)
        },
        AiMenuEntry {
            separator: true
        },
        AiMenuEntry {
            text: "Xóa…"
            icon: "trash"
            danger: true
            onTriggered: history.deleteRequested(history.menuRowId)
        }
    ]

    property list<QtObject> runningRowEntries: [
        AiMenuEntry {
            text: history.menuRowPinned ? "Bỏ ghim" : "Ghim"
            icon: history.menuRowPinned ? "unpin" : "pin"
            onTriggered: history.pinRequested(history.menuRowId, !history.menuRowPinned)
        },
        AiMenuEntry {
            text: "Đổi tên"
            icon: "pencil"
            onTriggered: history.renameRequested(history.menuRowId, history.menuRowTitle)
        },
        AiMenuEntry {
            text: "Lưu trữ"
            icon: "archive"
            enabled: false
        },
        AiMenuEntry {
            text: "Tải xuống…"
            icon: "download"
            onTriggered: history.downloadRequested(history.menuRowId)
        },
        AiMenuEntry {
            separator: true
        },
        AiMenuEntry {
            text: "Xóa…"
            icon: "trash"
            enabled: false
        },
        AiMenuEntry {
            text: "Dừng câu trả lời trước."
            note: true
        }
    ]

    AiMenu {
        id: rowMenu
        objectName: "aiHistoryRowMenu"
        theme: history.theme
        panel: history.panel
        anchorItem: history
        menuWidth: Math.max(0, widest + leftPadding + rightPadding)
        // Row menus align to the panel's right margin, not the row button inside the gutter.
        x: !live ? held.x : !panel || !anchorItem ? 0
            : Math.round(Math.max(theme.pad, panel.width - theme.pad - width))
        onAboutToShow: history.menuRequested(rowMenu)
        entries: history.shown.archived ? history.archivedRowEntries
            : (history.menuRowLive ? history.runningRowEntries : history.normalRowEntries)
    }
}
