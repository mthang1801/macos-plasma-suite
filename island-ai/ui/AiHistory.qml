import QtQuick
import QtQuick.Templates as T
import "AiHistory.js" as Logic

// History page body below the tab header. Never talks to D-Bus directly: emits
// request(serial, verb) and accepts replies through reply(serial, data, error).
Item {
    id: history
    objectName: "aiHistoryPage"

    required property AiTheme theme
    property bool desktop: false
    property bool wide: theme ? theme.wide : false
    property int rev: 0
    // The broker run of the tab's latest view.
    property string run: ""
    property string access: "open"
    property string phase: "ready"
    property string liveChat: ""
    property string viewedChat: ""
    property bool archived: false
    readonly property int archivedCount: shown.archivedCount
    readonly property int totalCount: shown.totalCount
    property Item panel: history
    property Item historyMenuAnchor: null
    property var waitingStripSpec: null
    property bool selectManyEnabled: true
    property bool downloadEnabled: true
    property bool deleteAllEnabled: true
    // null, or { State, Done, Total, Name, Folder, Damaged } as the broker sends it.
    property var exportState: null
    property string exportFormat: "zip"
    property alias searchIme: searchWord.input
    property alias commitInput: searchWord.commitInput
    readonly property alias searchComposing: searchWord.composing
    readonly property bool listHovered: thumbHover.hovered

    readonly property int maxSearchBytes: 1024
    readonly property int undoDurationMs: 6000
    // One export at a time.
    readonly property bool canDownload: downloadEnabled && !(exportState && exportState.State === "running")
    // A conversation that is only being opened has no ID yet.
    readonly property bool answerRuns: liveChat !== "" || phase === "connecting" || phase === "streaming"
    // What is shown is what is stored: "Chọn tất cả" and "Xóa toàn bộ" ask for it.
    // A reply may know of a change before the tab does.
    readonly property int shownRev: shown.loaded ? shown.rev : -1
    readonly property bool current: shown.loaded && shownRev >= rev && shown.run === run
        && Object.keys(openActions).length === 0
    readonly property string shownRun: shown.run
    // The save dialog of an export is open.
    property bool saveAsking: false
    // An export leaves out what is deleted before it is written: nothing is deleted
    // from the question for its place to its end, so that the file is not the only
    // copy of less.
    readonly property bool bulkHeld: !canDownload || saveAsking
    readonly property bool canDeleteAll: deleteAllEnabled && !bulkHeld && !answerRuns && totalCount > 0 && current
    readonly property bool canDeleteChosen: !bulkHeld
    readonly property bool confirmingAll: askAllActive
    readonly property bool deletingAll: Object.values(openActions).some(info => info.kind === "delete-all")
    // Above the list: the question about all, the search field, "elsewhere".
    // Below it: strips and the selection bar.
    readonly property bool topStripVisible: active && waitingStripSpec !== null
    readonly property real searchTop: askAllActive ? deleteAllAsk.implicitHeight + theme.gap : 0
    readonly property int bodyTop: searchTop + theme.search + theme.gap + (topStripVisible ? topStrip.implicitHeight + theme.gap : 0)
    readonly property bool selectLiveVisible: selectMode && hasLiveSelected
    // The room below the list that leaves the search field free, and one row or
    // the whole of what stands for an empty list. Each strip takes its height and
    // a gap. When they do not all fit, the download strip waits first, then the
    // paging error, then the undo strip, and last the final line of the question
    // about several.
    readonly property real stripRoom: height - bodyTop - (!wide ? theme.pad : 0)
        - (rowsModel.count > 0 || hasError ? theme.item : centerColumn.implicitHeight)
    readonly property real actErrH: actionErrorText !== "" ? actionErrorStrip.implicitHeight + theme.gap : 0
    readonly property real liveWarnH: selectLiveVisible ? selectLiveStrip.implicitHeight + theme.gap : 0
    readonly property real barH: selectMode ? historyBar.implicitHeight + theme.gap : 0
    readonly property real fixedH: actErrH + liveWarnH + barH
    readonly property bool undoVisible: undoItem !== null && fixedH + undoStrip.implicitHeight + theme.gap <= stripRoom
    readonly property real undoH: undoVisible ? undoStrip.implicitHeight + theme.gap : 0
    readonly property bool nextErrorVisible: nextError && (undoVisible || undoItem === null)
        && fixedH + undoH + nextErrorStrip.implicitHeight + theme.gap <= stripRoom
    readonly property real nextErrH: nextErrorVisible ? nextErrorStrip.implicitHeight + theme.gap : 0
    readonly property bool exportVisible: exportStrip.shows && (undoVisible || undoItem === null)
        && (nextErrorVisible || !nextError)
        && fixedH + undoH + nextErrH + exportStrip.implicitHeight + theme.gap <= stripRoom
    readonly property real exportH: exportVisible ? exportStrip.implicitHeight + theme.gap : 0
    readonly property real bottomStackH: Math.max(0, fixedH + undoH + nextErrH + exportH - theme.gap)
    readonly property real bottomReserve: bottomStackH > 0 ? bottomStackH + (!wide ? theme.pad : 0) + theme.gap : 0
    readonly property bool canQuery: phase !== "login" && phase !== "closed"
    readonly property bool active: completed && visible && canQuery
    readonly property bool isLoading: !hasError && !shown.loaded
    readonly property string pageTitle: selectMode ? ("Đã chọn " + selectedCount) : (archived ? "Đã lưu trữ" : "Lịch sử")
    readonly property bool selecting: selectMode
    readonly property var selectedIds: Object.keys(selectedMap)
    readonly property int selectedCount: selectedIds.length
    readonly property bool selectAllEnabled: active && selectMode && !hasError && current && rowsModel.count > 0
        && (load === null || load.kind === "next")
        && shown.search === query && Logic.cleanSearch(searchInput.text, maxSearchBytes) === query
    readonly property bool selectingAll: selectAllRun !== null
    readonly property bool confirmingMany: confirmManyActive
    readonly property bool hasLiveSelected: Boolean(selectedMap[liveChat])
    readonly property bool bulkPending: Object.values(openActions).some(info => info.kind === "archive-many" || info.kind === "delete-many")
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
    // no is the number of the action; its reply brings it back.
    signal renameRequested(string id, string title, int no)
    signal pinRequested(string id, bool on, int no)
    signal archiveRequested(string id, bool on, int no)
    signal archiveManyRequested(var ids, int no)
    // run is that of the list the question was asked of.
    signal deleteRequested(string id, int no, string run)
    signal deleteManyRequested(var ids, int no, string run)
    signal deleteAllRequested(int no, string run)
    signal exportCancelRequested()
    signal exportCloseRequested()
    signal exportFolderRequested(string folder)
    signal exportRetryRequested()
    signal downloadRequested(string id)
    signal downloadManyRequested(var ids)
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
    // Typed in since the list was last asked for by other means.
    property bool searchEdited: false

    // Shared row menu target; cleared only when the row closes, vanishes or moves.
    property string menuRowId: ""
    property bool exportNoteShown: false
    property bool historyNoteShown: false
    property bool answerNoteShown: false
    readonly property var menuRow: shown.rows[findRowIndex(menuRowId)] || null
    readonly property string menuRowTitle: menuRow ? menuRow.title : ""
    readonly property bool menuRowPinned: menuRow !== null && menuRow.pinned
    readonly property bool menuRowLive: menuRowId !== "" && menuRowId === liveChat

    // One row at most is in work: a rename, whose text and selection live here,
    // or a delete confirmation.
    property var renameState: null
    readonly property string editingRowId: renameState ? renameState.id : ""
    readonly property string renameDraft: renameState ? renameState.text : ""
    readonly property bool canSaveRename: renameState !== null && Logic.cleanTitle(renameState.text, 80).valid
    property string confirmRowId: ""
    // The run of the list when the open question about a deletion was asked.
    property string questionRun: ""
    readonly property string workRowId: editingRowId || confirmRowId
    property var undoItem: null
    property int undoRemainingMs: 0
    property double undoStartedAt: 0
    property string actionErrorText: ""
    property var openActions: ({})
    property bool selectMode: false
    property var selectedMap: ({})
    property bool confirmManyActive: false
    // "Chọn tất cả" while it loads pages: whether all it met were chosen before.
    property var selectAllRun: null
    property bool askAllActive: false
    property string lastRowFocusId: ""
    property int selectGen: 0
    // Unlike lastRowFocusId, kept while the focus is off the page.
    property string tabMemory: ""
    property string tabRowId: ""
    // The row title's tooltip goes with the last input: the row the pointer moved onto,
    // or the row the keys brought the focus to.
    property Item hoveredRow: null
    property Item keyRow: null
    property bool tipByPointer: false
    readonly property Item tipRow: hoveredRow && (tipByPointer || !keyRow) ? hoveredRow : keyRow
    onKeyRowChanged: {
        if (keyRow)
            tipByPointer = false
    }
    // Only a pointer that moves counts, not a list that scrolls under a resting one.
    HoverHandler {
        property point at
        onPointChanged: {
            const now = point.scenePosition
            if (hovered && (now.x !== at.x || now.y !== at.y))
                history.tipByPointer = true
            at = now
        }
    }

    // A question shows the ring on its safe button however it was opened. Opened by
    // the pointer, that ring does not say the keys are in use.
    property Item ringOnly: null
    function ringByKey(item) { return Boolean(item && item.visualFocus === true && item !== ringOnly) }

    // What had the focus on this page, and so where it goes when that goes away.
    property Item focused: null
    property var held: null

    ListModel {
        id: rowsModel
    }

    Timer {
        id: searchDebounce
        interval: 150
        repeat: false
        onTriggered: history.applySearch(searchInput.text)
    }

    Timer {
        id: undoTimer
        objectName: "aiHistoryUndoTimer"
        interval: history.undoDurationMs
        repeat: false
        onTriggered: history.clearUndo()
    }

    // Not Qt.callLater: the view still moves while the page is destroyed.
    Timer {
        id: tabSync
        interval: 0
        onTriggered: history.syncTabRow()
    }

    Connections {
        target: history.Window.window
        function onActiveFocusItemChanged() {
            history.focused = history.Window.activeFocusItem
            history.trackFocus()
        }
    }

    Connections {
        target: history.focused
        ignoreUnknownSignals: true
        // A row's own button is hidden from inside a binding of the row.
        function onVisibleChanged() {
            if (history.rowIdOf(history.focused) !== "") Qt.callLater(history.heal)
            else history.heal()
        }
    }

    function hasOpenAction(id) {
        return Object.values(openActions).some(info => info.id === id || info.ids !== undefined && info.ids.includes(id))
    }

    // What the last action left to read goes with the next one.
    function noteAction() {
        actionErrorText = ""
        exportStrip.close()
    }

    function beginAction(id, kind, extra) {
        noteAction()
        const no = Logic.nextSerial()
        const info = Object.assign(neighborsOf(id), { kind: kind, archived: history.archived }, extra)
        openActions = Object.assign({}, openActions, { [no]: info })
        return no
    }

    // The action this reply belongs to; none for a reply to an earlier page.
    function takeAction(req) {
        const no = Logic.actionNo(req), info = openActions[no] || null
        if (info) { const copy = Object.assign({}, openActions); delete copy[no]; openActions = copy }
        return info
    }

    function clearUndo() {
        undoTimer.stop(); undoItem = null; undoRemainingMs = 0; undoStartedAt = 0
    }

    function showUndo(id, title, near) {
        undoTimer.stop()
        undoItem = { id: id, title: title, nextId: near ? near.nextId : "", prevId: near ? near.prevId : "" }
        undoRemainingMs = undoDurationMs
        if (!undoHeld) { undoStartedAt = Date.now(); undoTimer.interval = undoRemainingMs; undoTimer.start() }
    }

    // The paging error's "Thử lại" is in use, in the same way.
    readonly property bool nextErrorHeld: nextErrorHover.hovered
        || Logic.isWithin(focused, nextErrorStrip) && focused.visualFocus === true

    // While a name is edited, Ctrl+Z is the text's.
    readonly property bool undoByKey: active && undoVisible && editingRowId === ""
    // The time to undo stands still under the pointer, or a focus that came by key.
    readonly property bool undoHeld: undoHover.hovered
        || Logic.isWithin(focused, undoStrip) && focused.visualFocus === true
    onUndoHeldChanged: syncUndoHold()

    function syncUndoHold() {
        if (!undoItem || hasOpenAction(undoItem.id)) return
        if (undoHeld && undoTimer.running) {
            undoRemainingMs = Math.max(1, undoRemainingMs - Math.max(0, Date.now() - undoStartedAt))
            undoTimer.stop()
        } else if (!undoHeld && !undoTimer.running && undoRemainingMs > 0) {
            undoStartedAt = Date.now(); undoTimer.interval = undoRemainingMs; undoTimer.start()
        }
    }

    function neighborsOf(id) {
        const idx = findRowIndex(id)
        return { id: id, nextId: idx >= 0 && idx + 1 < shown.rows.length ? shown.rows[idx + 1].id : "", prevId: idx > 0 ? shown.rows[idx - 1].id : "" }
    }

    function findModelIndex(id) {
        for (let i = 0; id && i < rowsModel.count; ++i)
            if (rowsModel.get(i).chatId === id) return i
        return -1
    }

    function activeFocusByKey() { return ringByKey(focused) }
    function renameComposing() { const row = editingRowId ? workRow() : null; return row !== null && row.composing }

    // The view keeps the row in work as its current item, also far out of sight,
    // where itemAtIndex() knows nothing of it.
    function workRow() {
        const cur = historyList.currentItem
        if (cur && cur.rowItem.chatId === workRowId) return cur.rowItem
        const del = historyList.itemAtIndex(findRowIndex(workRowId))
        return del ? del.rowItem : null
    }

    function rowIdOf(item) {
        for (let p = item; p && p !== history; p = p.parent)
            if (p.objectName === "aiHistoryRow") return p.chatId
        return ""
    }

    // Somewhere a key press means something. Qt leaves the focus of an item that
    // went on the frames around it.
    function usable(item) {
        return item.visible && item.enabled && item !== historyList && item !== historyList.contentItem
            && item.objectName !== "aiHistorySlot" && item !== Window.window.contentItem && !Logic.isWithin(history, item)
    }

    // A confirmation needs the focus in its row or bar; a rename also outlives the
    // search field, the header and another window.
    function endLeftWork() {
        const cur = Window.activeFocusItem, id = rowIdOf(cur)
        const inBody = Logic.isWithin(cur, history) && !Logic.isWithin(cur, searchBox)
        if (confirmManyActive && !(cur && historyBar.inConfirm(cur)))
            cancelDeleteMany()
        if (askAllActive && !Logic.isWithin(cur, deleteAllAsk))
            endDeleteAll()
        if (confirmRowId !== "" ? id !== confirmRowId : editingRowId !== "" && inBody && id !== editingRowId)
            endWork()
    }

    function trackFocus() {
        if (!active || syncing) return
        const cur = Window.activeFocusItem
        if (cur && !usable(cur)) {
            // The view may be releasing delegates, or a row changing its buttons.
            if (cur === Window.window.contentItem || Logic.isWithin(cur, historyList)) Qt.callLater(heal)
            else heal()
            return
        }
        endLeftWork()
        reveal(cur)
        noteFocus()
    }

    // Tab can reach a row, its button or its field after it was scrolled away.
    function reveal(item) {
        if (!item || (item.focusReason !== Qt.TabFocusReason && item.focusReason !== Qt.BacktabFocusReason
                && item.focusReason !== Qt.ShortcutFocusReason))
            return
        const i = findRowIndex(rowIdOf(item))
        if (i < 0) return
        const del = historyList.itemAtIndex(i)
        if (!del || !Logic.wholeInList(historyList, del.rowItem))
            historyList.positionViewAtIndex(i, ListView.Contain)
    }

    // The list is entered at the row last focused, or where the user is looking.
    function syncTabRow() {
        let id = workRowId || rowIdOf(Window.activeFocusItem)
        if (id === "") {
            const del = historyList.itemAtIndex(findRowIndex(tabMemory))
            id = del && Logic.wholeInList(historyList, del.rowItem) ? tabMemory : Logic.firstRowInView(historyList)
        }
        tabRowId = id
    }

    function noteFocus() {
        const cur = Window.activeFocusItem
        if (!cur || !usable(cur)) return
        if (cur !== ringOnly) ringOnly = null
        const id = rowIdOf(cur)
        if (id !== "") {
            lastRowFocusId = id
            tabMemory = id
        }
        syncTabRow()
        if (undoItem && undoStrip.containsItem(cur))
            held = { id: undoItem.id, nextId: undoItem.nextId, prevId: undoItem.prevId, byKey: ringByKey(cur) }
        else if (Logic.isWithin(cur, exportStrip) || askAllActive && Logic.isWithin(cur, deleteAllAsk)
                || selectMode && (Logic.isWithin(cur, historyBar) || selectLiveStrip.containsItem(cur)))
            held = Object.assign(neighborsOf(lastRowFocusId), { byKey: ringByKey(cur) })
        else if (Logic.isWithin(cur, history))
            held = Object.assign(neighborsOf(id), { byKey: ringByKey(cur) || id !== "" && id === editingRowId })
        else if (!Logic.isWithin(cur, rowMenu.contentItem.parent)) {
            held = null
            if (!selectMode && cur.objectName !== "aiHeaderMore" && !Logic.isWithin(cur, historyMenu.contentItem.parent))
                lastRowFocusId = ""
        }
    }

    // The only move of the focus that no key or click asked for: what had it is
    // gone, hidden or nowhere.
    function heal() {
        if (!active || !visible || syncing) return
        const cur = Window.activeFocusItem
        if (cur && !usable(cur) && (held || Logic.isWithin(cur, history)))
            land(held || {})
    }

    // The row, else the next, else the one before, else the search field.
    function land(to) {
        const reason = to.byKey ? Qt.TabFocusReason : Qt.MouseFocusReason
        let done = false
        syncing = true
        if (to.id && to.id === workRowId) {
            done = focusWork()
        } else {
            let i = findRowIndex(to.id)
            // The view is not pulled back to a row that was only scrolled away.
            if (i >= 0 && !to.follow && !Logic.rowInSight(historyList, i)) i = Logic.nearestInView(historyList, i)
            if (i < 0) i = findRowIndex(to.nextId)
            if (i < 0) i = findRowIndex(to.prevId)
            // After the pointer the list stays where it is, so what takes the place of a
            // row that left is one in sight.
            if (i >= 0 && !to.byKey && findRowIndex(to.id) < 0 && !Logic.rowInSight(historyList, i)) {
                const near = Logic.nearestInView(historyList, i)
                if (near >= 0) i = near
            }
            done = i >= 0 && focusRow(i, reason, !to.byKey)
        }
        if (!done) focusItem((hasError && errorStrip.actionAt(0)) || searchInput, reason)
        syncing = false
        endLeftWork()
        noteFocus()
    }

    function focusItem(item, reason) {
        item.forceActiveFocus(reason)
        if ("focusReason" in item) item.focusReason = reason
        return true
    }

    // With stay, a row that is only partly in view is left there.
    function focusRow(index, reason, stay) {
        let del = historyList.itemAtIndex(index)
        // No new layout for a row in view: the view may be in the middle of one.
        if (!del || !(stay ? Logic.rowInSight(historyList, index) : Logic.wholeInList(historyList, del.rowItem))) {
            historyList.positionViewAtIndex(index, ListView.Contain); historyList.forceLayout()
            del = historyList.itemAtIndex(index)
        }
        return del !== null && focusItem(del.rowItem, reason)
    }

    function focusWork() {
        const row = workRow()
        return row !== null && row.visible && row.focusWork()
    }

    function stepFocusRow(index, delta) {
        if (rowsModel.count > 0)
            focusRow(Math.max(0, Math.min(rowsModel.count - 1, index + delta)), Qt.TabFocusReason)
    }

    function jumpFocusRow(index, key) {
        if (key === Qt.Key_Home) {
            historyList.positionViewAtBeginning(); historyList.forceLayout()
            focusRow(0, Qt.TabFocusReason)
        } else if (key === Qt.Key_End) {
            focusRow(rowsModel.count - 1, Qt.TabFocusReason)
        } else {
            // On from what is wholly in view, so that no row is passed unseen.
            const down = key === Qt.Key_PageDown, whole = Logic.wholeRows(historyList)
            let to = whole.first < 0 ? index + (down ? 1 : -1)
                : down ? Math.max(whole.last, index) + 1 : Math.min(whole.first, index) - 1
            to = Math.max(0, Math.min(rowsModel.count - 1, to))
            historyList.positionViewAtIndex(to, down ? ListView.Beginning : ListView.End)
            historyList.forceLayout()
            focusRow(to, Qt.TabFocusReason)
        }
    }

    // The row in work stays the current item, so that its delegate, its text and
    // a composed word live on while it is scrolled away.
    function syncKeptRow() {
        const want = findModelIndex(workRowId)
        if (historyList.currentIndex !== want)
            historyList.currentIndex = want
    }

    function endWork() {
        if (workRowId === "") return
        const was = syncing
        syncing = true
        renameState = null
        confirmRowId = ""
        syncKeptRow()
        syncing = was
    }

    function beginWork(id, confirm, byKey) {
        if (!active || selectMode || !id || hasOpenAction(id)) return
        const idx = findRowIndex(id)
        if (idx < 0) return
        closeMenus()
        syncing = true
        historyList.positionViewAtIndex(idx, ListView.Contain); historyList.forceLayout()
        const t = shown.rows[idx].title
        renameState = confirm ? null : { id: id, text: t, cursor: t.length, selStart: 0, selEnd: t.length }
        confirmRowId = confirm ? id : ""
        questionRun = shown.run
        syncKeptRow()
        focusWork()
        ringOnly = confirm && byKey === false ? Window.activeFocusItem : null
        syncing = false
        noteFocus()
    }

    function beginRename(id) { beginWork(id, false) }
    function beginDelete(id, byKey) { beginWork(id, true, byKey) }

    function updateRename(id, text, cursor, selStart, selEnd) {
        if (editingRowId === id)
            renameState = { id: id, text: text, cursor: cursor, selStart: selStart, selEnd: selEnd }
    }

    function cancelWork(byKey) {
        if (held && held.id === workRowId) {
            held.byKey = byKey !== false
            held.follow = true
        }
        endWork()
        heal()
    }

    function cancelRename(byKey) { if (editingRowId !== "") cancelWork(byKey) }
    function cancelDelete(byKey) { if (confirmRowId !== "") cancelWork(byKey) }

    function commitRename(byKey) {
        const id = editingRowId
        if (!active || !id || hasOpenAction(id)) return
        const cleaned = Logic.cleanTitle(renameDraft, 80)
        if (!cleaned.valid) return
        const no = beginAction(id, "rename", { byKey: byKey === undefined ? activeFocusByKey() : Boolean(byKey) })
        renameRequested(id, cleaned.text, no)
    }

    function confirmDelete(byKey) {
        const id = confirmRowId, row = workRow()
        // Nothing is deleted that the user cannot see.
        if (!active || bulkHeld || !id || hasOpenAction(id) || !row || !Logic.wholeInList(historyList, row)) return
        const no = beginAction(id, "delete", { byKey: byKey === undefined ? activeFocusByKey() : Boolean(byKey) })
        deleteRequested(id, no, questionRun)
    }

    function startRowAction(id, kind, extra, byKey) {
        if (!active || !id || hasOpenAction(id)) return 0
        const k = byKey === undefined ? activeFocusByKey() : Boolean(byKey)
        const no = beginAction(id, kind, Object.assign({ byKey: k }, extra))
        // The menu that gave the order is gone: back to its row.
        if (rowIdOf(Window.activeFocusItem) === id)
            land(Object.assign(neighborsOf(id), { byKey: k }))
        return no
    }

    function startSelecting() {
        if (!active || archived || shown.archived || selectMode) return
        const byKey = historyMenu.opened ? historyMenu.keyboard : activeFocusByKey()
        const prevId = (held && held.id) ? held.id : lastRowFocusId
        closeMenus()
        endDeleteAll()
        syncing = true
        endWork(); noteAction()
        clearSelection()
        selectMode = true
        let idx = findRowIndex(prevId)
        if (idx < 0 && rowsModel.count > 0) idx = 0
        if (idx >= 0) focusRow(idx, byKey ? Qt.TabFocusReason : Qt.MouseFocusReason)
        else focusItem(searchInput, byKey ? Qt.TabFocusReason : Qt.MouseFocusReason)
        syncing = false
        noteFocus()
    }

    function endSelecting(byKey) {
        if (!selectMode) return
        const cur = Window.activeFocusItem
        const vanishing = cur !== null && (Logic.isWithin(cur, historyBar) || selectLiveStrip.containsItem(cur)
            || cur.objectName === "aiHeaderSelectClose" || cur.objectName === "aiHeaderSelectAll")
        const target = held || (lastRowFocusId !== "" ? neighborsOf(lastRowFocusId) : {})
        const useKey = byKey === undefined ? Boolean((vanishing && ringByKey(cur)) || target.byKey) : Boolean(byKey)
        syncing = true
        selectMode = false
        clearSelection()
        lastRowFocusId = ""
        if (vanishing || (cur && !usable(cur)))
            land(Object.assign({}, target, { byKey: useKey }))
        syncing = false
        noteFocus()
    }

    function clearSelection() {
        selectGen += 1
        confirmManyActive = false; selectAllRun = null; selectedMap = ({})
    }

    function toggleSelected(id) {
        if (!active || !selectMode || !id) return
        selectAllRun = null
        selectedMap = Logic.withToggled(selectedMap, id)
    }

    function toggleAll() {
        if (!selectAllEnabled || selectingAll) return
        selectAllRun = { allChosen: true }
        chooseShown(shown.rows)
    }

    // Takes in the rows that came; with no page left, all chosen before turns to none.
    function chooseShown(added) {
        selectAllRun = { allChosen: selectAllRun.allChosen && Logic.allChosen(selectedMap, added) }
        selectedMap = Logic.withRows(selectedMap, added)
        if (load !== null) return
        if (shown.next !== "" && !shown.stalled) {
            loadNext()
            return
        }
        if (selectAllRun.allChosen)
            selectedMap = Logic.without(selectedMap, shown.rows.map(row => row.id))
        selectAllRun = null
    }

    // Common to the actions on all chosen: nothing is sent above the broker's limit.
    function canActOnSelection() {
        return active && selectMode && !selectingAll && selectedCount > 0 && selectedCount <= Logic.maxSelectIds
    }

    function beginBulk(kind, byKey) {
        const k = byKey === undefined ? activeFocusByKey() : Boolean(byKey)
        const at = Logic.survivors(shown.rows, lastRowFocusId, selectedMap)
        const no = beginAction(selectedIds[0], kind, { ids: selectedIds, at: at, byKey: k, selectGen: selectGen })
        held = Object.assign({ byKey: k }, at) // the chosen rows may leave before the reply does
        return no
    }

    function requestArchiveMany(byKey) {
        if (!canActOnSelection() || bulkPending || hasLiveSelected) return
        const ids = selectedIds, no = beginBulk("archive-many", byKey)
        archiveManyRequested(ids, no)
    }

    function requestDownload(id) {
        if (!active || !canDownload) return
        noteAction()
        downloadRequested(id)
    }

    function requestDownloadAll() {
        if (!active || !canDownload || totalCount === 0) return
        noteAction()
        downloadAllRequested()
    }

    function requestDownloadMany() {
        if (!canActOnSelection() || !canDownload) return
        noteAction()
        downloadManyRequested(selectedIds)
    }

    function beginDeleteAll(byKey) {
        if (!active || selectMode || !canDeleteAll || deletingAll) return
        closeMenus()
        syncing = true
        endWork(); noteAction()
        askAllActive = true
        questionRun = shown.run
        deleteAllAsk.focusCancel()
        ringOnly = byKey ? null : Window.activeFocusItem
        syncing = false
        noteFocus()
    }

    // The focus moves only if the question had it.
    function endDeleteAll(byKey) {
        if (!askAllActive) return
        const had = Logic.isWithin(Window.activeFocusItem, deleteAllAsk)
        const k = byKey === undefined ? activeFocusByKey() : Boolean(byKey)
        syncing = true
        askAllActive = false
        if (had)
            land(Object.assign(neighborsOf(lastRowFocusId), { byKey: k }))
        syncing = false
        noteFocus()
    }

    function confirmDeleteAll(byKey) {
        if (!active || !askAllActive || !canDeleteAll || deletingAll) return
        const no = beginAction("", "delete-all", { byKey: Boolean(byKey) })
        deleteAllRequested(no, questionRun)
    }

    function beginDeleteMany(byKey) {
        if (!canActOnSelection() || !canDeleteChosen || bulkPending || hasLiveSelected) return
        noteAction()
        syncing = true
        const k = byKey === undefined ? activeFocusByKey() : Boolean(byKey)
        confirmManyActive = true
        questionRun = shown.run
        historyBar.focusCancel(true)
        ringOnly = k ? null : Window.activeFocusItem
        syncing = false
        noteFocus()
    }

    // The focus moves only if the question had it.
    function cancelDeleteMany(byKey) {
        if (!confirmManyActive) return
        const had = historyBar.inConfirm(Window.activeFocusItem)
        const k = byKey === undefined ? activeFocusByKey() : Boolean(byKey)
        syncing = true
        confirmManyActive = false
        if (had) {
            if (historyBar.deleteButton.enabled)
                focusItem(historyBar.deleteButton, k ? Qt.TabFocusReason : Qt.MouseFocusReason)
            else
                land(Object.assign({}, held || {}, { byKey: k }))
        }
        syncing = false
        noteFocus()
    }

    function confirmDeleteMany(byKey) {
        if (!confirmManyActive || !canActOnSelection() || !canDeleteChosen || bulkPending || hasLiveSelected) return
        const ids = selectedIds, no = beginBulk("delete-many", byKey)
        deleteManyRequested(ids, no, questionRun)
    }

    function requestPin(id, on, byKey) {
        if (selectMode) return
        const no = startRowAction(id, "pin", { on: Boolean(on) }, byKey)
        if (no) pinRequested(id, Boolean(on), no)
    }

    function requestArchive(id, on, byKey) {
        if (selectMode) return
        const row = shown.rows[findRowIndex(id)]
        const no = startRowAction(id, "archive", { title: row ? row.title : "", on: Boolean(on) }, byKey)
        if (no) archiveRequested(id, Boolean(on), no)
    }

    function triggerUndo() {
        if (!active || !undoItem || hasOpenAction(undoItem.id)) return
        undoTimer.stop()
        const no = beginAction(undoItem.id, "archive", { title: undoItem.title, on: false, byKey: activeFocusByKey() })
        archiveRequested(undoItem.id, false, no)
    }

    // A reply without an open action of this page shows nothing: the list is
    // only read again.
    function actionSucceeded(req, prevRev, newRev) {
        if (!active) return
        const info = takeAction(req)
        if (info) {
            const undone = undoItem && undoItem.id === info.id
            if (info.kind === "delete" && undone)
                clearUndo()
            const takesAway = info.kind.indexOf("delete") === 0 || info.kind.indexOf("archive") === 0 && info.on !== false
            const many = info.ids !== undefined
            if (info.kind === "delete-all") {
                clearUndo()
                endDeleteAll(info.byKey)
                emptyInput(); query = ""
            } else if (info.archived !== history.archived) {
                // The list the action was on is gone.
            } else if (many && selectMode && info.selectGen === selectGen) {
                held = Object.assign({ byKey: info.byKey, follow: true }, info.at)
                endSelecting(info.byKey)
            } else {
                if (selectMode && takesAway)
                    selectedMap = Logic.without(selectedMap, info.ids || [info.id])
                if (info.kind === "archive" && info.on && !history.archived)
                    showUndo(info.id, info.title || "", info)
                else if (info.kind === "archive" && !info.on && undone)
                    clearUndo()
                if (!many && held && held.id === info.id) {
                    held.byKey = info.byKey
                    held.follow = true
                    if (info.kind === "delete") held.id = ""
                }
                if (info.kind === "delete" ? confirmRowId === info.id : info.kind === "rename" && editingRowId === info.id)
                    endWork()
                heal()
            }
        }
        if (newRev === prevRev) refresh()
    }

    function actionFailed(req, errName) {
        if (!active) return
        const info = takeAction(req)
        if (info) {
            if (info.kind === "archive" && undoItem && undoItem.id === info.id)
                syncUndoHold()
            if (info.kind === "delete" && confirmRowId === info.id)
                cancelWork(info.byKey)
            if (info.kind === "delete-all")
                endDeleteAll(info.byKey)
            if (info.kind === "delete-many")
                cancelDeleteMany(info.byKey)
            if (info.ids !== undefined)
                noteFocus()
            const msg = Logic.actionErrorText(errName)
            if (msg !== "" && info.archived === history.archived)
                actionErrorText = msg
        }
        refresh()
    }

    function startLoad(spec) {
        if (!active) return
        const res = Logic.requestLoad(load, spec, maxSearchBytes)
        load = res.load; nextError = false
        if (res.emit) request(load.serial, load.verb)
    }

    // Every load of page 1 starts here: search, archive, rev, retry and coming back.
    function refresh() { startLoad(Logic.loadSpec(shown, query, archived)) }
    function loadNext() { startLoad({ search: shown.search, archived: shown.archived, kind: "next", keepPlace: true, target: 0, cursor: shown.next }) }
    function emptyInput() { searchDebounce.stop(); Qt.inputMethod.reset(); suppressSearch = true; searchInput.text = ""; suppressSearch = false }

    function deactivate() {
        closeMenus()
        held = null
        lastRowFocusId = ""
        tabMemory = ""
        syncing = true
        selectMode = false; clearSelection()
        askAllActive = false
        clearUndo(); endWork(); noteAction(); openActions = ({})
        emptyInput(); query = ""; load = null; shown = Logic.emptyShown()
        hasError = false; nextError = false; groupHeadingCount = 0; searchEdited = false
        rowsModel.clear()
        syncing = false
    }

    function retry() {
        if (!active) return
        searchDebounce.stop(); query = Logic.cleanSearch(searchInput.text, maxSearchBytes); hasError = false
        searchEdited = false
        refresh()
    }

    function retryNext() { if (nextError) loadNext() }

    function applySearch(text) {
        if (!active) return
        const next = Logic.cleanSearch(text, maxSearchBytes)
        if (next !== query) selectAllRun = null
        if (next === query && !hasError) return
        query = next; hasError = false; closeRowMenu(); refresh()
    }

    function clearSearch() { emptyInput(); applySearch(""); focusSearch() }
    function focusSearch() { if (active) focusItem(searchInput, Qt.TabFocusReason) }
    // The broker did not take "Hủy": it can be pressed again.
    function exportCancelFailed() { exportStrip.cancelAsked = false }

    function applyArchivedChange() {
        if (!active) return
        closeMenus()
        // The list on screen goes away as a whole.
        const cur = Window.activeFocusItem
        const gone = cur !== null && (rowIdOf(cur) !== "" || undoStrip.containsItem(cur)
            || Logic.isWithin(cur, deleteAllAsk) || Logic.isWithin(cur, exportStrip))
        const byKey = gone && (ringByKey(cur) || editingRowId !== "")
        held = null
        lastRowFocusId = ""
        tabMemory = ""
        syncing = true
        selectMode = false; clearSelection()
        askAllActive = false
        endWork()
        if (gone) focusItem(searchInput, byKey ? Qt.TabFocusReason : Qt.MouseFocusReason)
        clearUndo(); noteAction()
        syncing = false
        emptyInput(); query = ""; hasError = false; searchEdited = false
        noteFocus()
        refresh()
    }

    function setArchived(on) { if (Boolean(on) !== archived) archived = Boolean(on) }

    function handleEscape() {
        if ((searchInput.activeFocus && searchComposing) || (editingRowId !== "" && renameComposing())) return false
        if (rowMenuOpen || historyMenuOpen) closeMenus()
        else if (editingRowId !== "") cancelRename(true)
        else if (confirmRowId !== "") cancelDelete(true)
        else if (askAllActive) endDeleteAll(true)
        else if (confirmManyActive) cancelDeleteMany(true)
        else if (selectMode) endSelecting(true)
        else if (searchInput.text.length > 0) clearSearch()
        else if (archived) setArchived(false)
        else close()
        return true
    }

    function findRowIndex(id) {
        for (let i = 0; i < shown.rows.length; ++i)
            if (shown.rows[i].id === id) return i
        return -1
    }

    // While the menu is open its entries keep their place, so which notes it has
    // is decided only when it opens.
    function updateRowMenuAbove(anchor, opening) {
        if (!anchor) return
        const pos = anchor.mapToItem(panel, 0, 0)
        const note = theme.metaLine + 8
        if (opening) {
            answerNoteShown = menuRowLive && !shown.archived
            exportNoteShown = bulkHeld
        }
        const expectedHeight = (shown.archived ? 4 : 5) * theme.control + 25
            + (answerNoteShown ? note : 0) + (exportNoteShown ? note : 0)
        const roomAbove = pos.y - 8, roomBelow = panel.height - (pos.y + anchor.height) - 8
        rowMenu.above = roomBelow < expectedHeight && roomAbove > roomBelow
    }

    // An open row menu stays only with the button it was opened from, wholly in the
    // view and, after a reload, at the same place.
    function syncOpenRowMenu(place) {
        if (!rowMenuOpen || menuRowId === "") return
        const del = historyList.itemAtIndex(findRowIndex(menuRowId)), button = rowMenu.anchorItem
        let keep = del !== null && del.rowItem.moreButton === button
        if (keep && place) keep = place.menuPos !== null && Math.abs(del.rowItem.mapToItem(historyList, 0, 0).y - place.menuPos) <= 1
        if (keep && Logic.wholeInList(historyList, button)) updateRowMenuAbove(button)
        else closeRowMenu()
    }

    function applyRows(rows, resetTop) {
        // Another search or list: no open menu belongs to it, even on a row that is in both.
        if (resetTop) closeRowMenu()
        const at = held ? findModelIndex(held.id) : -1
        if (at >= 0) {
            held.nextId = at + 1 < rowsModel.count ? rowsModel.get(at + 1).chatId : ""
            held.prevId = at > 0 ? rowsModel.get(at - 1).chatId : ""
        }
        const place = resetTop ? null : Logic.capturePlace(historyList, rowMenuOpen ? menuRowId : "")
        const built = Logic.buildViewItems(rows, theme.gap)
        const items = built.items
        const present = ({})
        for (let i = 0; i < items.length; ++i)
            present[items[i].chatId] = items[i]

        syncing = true
        // Before the rows change, so that the view never hands the row in work on.
        if (workRowId !== "" && !present[workRowId])
            endWork()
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
                const curItem = rowsModel.get(i)
                for (const key in it) {
                    if (curItem[key] !== it[key])
                        rowsModel.setProperty(i, key, it[key])
                }
            }
        }
        groupHeadingCount = built.groupCount
        syncKeptRow()
        Logic.restorePlace(historyList, rows, place)
        if (held && held.follow) {
            const i = findRowIndex(held.id)
            if (i >= 0) { historyList.positionViewAtIndex(i, ListView.Contain); historyList.forceLayout() }
        }
        syncing = false
        syncOpenRowMenu(place)
        heal()
        if (held) held.follow = false
        syncTabRow()
    }

    function appendRows(added, rows) {
        if (added.length === 0)
            return
        const place = Logic.capturePlace(historyList, rowMenuOpen ? menuRowId : "")
        const prevGroup = rowsModel.count > 0 ? rowsModel.get(rowsModel.count - 1).groupText : null
        const built = Logic.buildViewItems(added, theme.gap, prevGroup)
        syncing = true
        for (let i = 0; i < built.items.length; ++i)
            rowsModel.append(built.items[i])
        groupHeadingCount += built.groupCount
        Logic.restorePlace(historyList, rows, place)
        syncing = false
        syncOpenRowMenu(place)
        syncTabRow()
    }

    function reply(serial, data, error) {
        if (!active)
            return
        const res = Logic.applyReply(load, shown, serial, data, error, maxSearchBytes)
        if (res.ignored)
            return
        load = res.load
        if (res.emit) {
            // The list on screen is old as soon as a newer one is told of.
            if (data && (data.Rev > shownRev || String(data.Run || "") !== shown.run))
                shown = Object.assign({}, shown, { rev: -1 })
            request(load.serial, load.verb)
            return
        }
        const wasLoaded = shown.loaded, failedBefore = hasError
        shown = res.shown
        if (res.mode === "error-full") {
            selectAllRun = null
            hasError = true
            groupHeadingCount = 0
            syncing = true
            endWork()
            rowsModel.clear()
            syncing = false
            closeMenus()
            heal()
            // Not from someone at the field again: after the error was shown, or typing.
            if (!wasLoaded && !failedBefore && !searchEdited && !searchComposing
                    && searchInput.activeFocus && searchInput.text === "" && errorStrip.actionAt(0))
                focusItem(errorStrip.actionAt(0), Qt.TabFocusReason)
            return
        }
        if (res.mode === "error-next") {
            selectAllRun = null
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
        // Only further pages of the same list go on with "Chọn tất cả".
        if (selectAllRun !== null && res.mode === "apply-next" && current)
            chooseShown(res.added)
        else
            selectAllRun = null
        if (res.mode === "apply-next" && shown.rev < 0)
            refresh()
        if (selectMode && shown.loaded && !shown.archived) {
            // Gone: all when the counts leave the main list empty, else those
            // that the whole unfiltered list lacks.
            const gone = shown.totalCount === shown.archivedCount ? selectedIds
                : shown.search !== "" || shown.next !== "" || shown.stalled ? []
                : selectedIds.filter(id => !shown.idMap[id])
            if (gone.length > 0)
                selectedMap = Logic.without(selectedMap, gone)
        }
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

    function openHistoryMenu(anchor) {
        const target = anchor || historyMenuAnchor
        if (!active || !target)
            return
        if (historyMenu.opened) {
            historyMenu.close()
            return
        }
        closeRowMenu()
        // Decided as it opens: an open menu does not move.
        historyNoteShown = bulkHeld
        historyMenu.openAt(target)
    }

    // The menu reads title, pin and live state from the shown row, so they never go stale.
    function openRowMenu(anchor, id, title, pinned, isLive) {
        if (!active || selectMode || !anchor)
            return
        if (rowMenu.opened && menuRowId === id) {
            rowMenu.close()
            return
        }
        if (workRowId !== id)
            endWork()
        if (historyMenu.opened || historyMenu.visible)
            historyMenu.close()
        if (rowMenu.opened || rowMenu.visible)
            rowMenu.close()
        if (!Logic.wholeInList(historyList, anchor)) {
            historyList.positionViewAtIndex(findRowIndex(id), ListView.Contain)
            historyList.forceLayout()
        }
        menuRowId = id
        updateRowMenuAbove(anchor, true)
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
            heal() // what had the focus went with the old list
        }
    }

    onArchivedChanged: {
        if (active)
            applyArchivedChange()
    }


    onWorkRowIdChanged: syncTabRow()
    onRevChanged: refresh()
    onRunChanged: refresh()
    // A question is of the list it was asked of. One already sent keeps it for the reply.
    onShownRunChanged: {
        if (confirmRowId !== "" && !hasOpenAction(confirmRowId))
            cancelDelete(activeFocusByKey())
        if (!bulkPending)
            cancelDeleteMany()
        if (!deletingAll)
            endDeleteAll()
    }
    // The question named a number, and nothing is deleted while an answer runs.
    onSelectedCountChanged: cancelDeleteMany()
    onHasLiveSelectedChanged: cancelDeleteMany()
    // An answer began or the list changed under the question; while it deletes, the
    // reply ends it.
    onCanDeleteAllChanged: if (!canDeleteAll && !deletingAll) endDeleteAll()
    onCanDeleteChosenChanged: if (!canDeleteChosen) cancelDeleteMany()
    // One already sent keeps its question for the reply.
    onBulkHeldChanged: if (bulkHeld && !hasOpenAction(confirmRowId)) cancelDelete(activeFocusByKey())
    onShownRevChanged: if (!deletingAll) endDeleteAll()
    onTotalCountChanged: if (!deletingAll) endDeleteAll()

    Keys.onEscapePressed: event => {
        event.accepted = history.handleEscape()
    }

    // A text field with the focus keeps the key for its own text.
    Shortcut {
        sequences: [StandardKey.Undo]
        context: Qt.WindowShortcut
        autoRepeat: false
        enabled: history.undoByKey
        onActivated: history.triggerUndo()
    }

    Component.onCompleted: {
        if (visible && canQuery)
            initialPending = true
        completed = true
    }

    Component.onDestruction: {
        completed = false
        deactivate()
    }

    component CenterText: Text {
        width: Math.min(implicitWidth, parent.width)
        anchors.horizontalCenter: parent.horizontalCenter
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WordWrap
        textFormat: Text.PlainText
        font.family: history.theme.sansFamily
        font.pixelSize: history.theme.bodySize
        font.weight: Font.Normal
        lineHeightMode: Text.FixedHeight
        lineHeight: history.theme.bodyLine
        color: history.theme.text
    }

    // Ahead of the search field, so that Tab goes through it first.
    AiDeleteAll {
        id: deleteAllAsk
        desktop: history.desktop
        visible: history.askAllActive
        width: history.width
        theme: history.theme
        count: history.totalCount
        onCancelRequested: byKey => history.endDeleteAll(byKey)
        onConfirmRequested: byKey => history.confirmDeleteAll(byKey)
    }

    AiWordCommit {
        id: searchWord
        editor: searchInput
        // textChanged can precede the end of preedit.
        onSettled: if (history.active) searchInput.cleanText()
    }

    // Search bar.
    Rectangle {
        id: searchBox
        objectName: "aiHistorySearch"
        y: history.searchTop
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

            function cleanText() {
                const cleaned = Logic.cleanSearch(text, history.maxSearchBytes)
                if (cleaned !== text) {
                    const pos = Math.min(cursorPosition, cleaned.length)
                    history.suppressSearch = true
                    text = cleaned
                    cursorPosition = pos
                    history.suppressSearch = false
                }
                return cleaned
            }

            onTextChanged: {
                if (history.suppressSearch || !history.active)
                    return
                history.searchEdited = true
                const query = history.searchComposing ? Logic.cleanSearch(text, history.maxSearchBytes) : cleanText()
                if (query !== history.query)
                    history.selectAllRun = null
                searchDebounce.restart()
            }
            Keys.onEscapePressed: event => {
                if (history.searchComposing) {
                    searchWord.commitWord(() => {})
                    event.accepted = !history.searchComposing
                } else {
                    event.accepted = history.handleEscape()
                }
            }
            // The field takes the key even with nothing of its own to undo.
            // A property, so that a test can stand in for a held key.
            property var undoKey: function (event) {
                if (event.matches(StandardKey.Undo) && !event.isAutoRepeat && !canUndo && history.undoByKey) {
                    history.triggerUndo()
                    event.accepted = true
                }
            }
            Keys.onPressed: event => undoKey(event)
        }

        // T.TextField draws no placeholder of its own.
        Text {
            objectName: "aiHistorySearchHint"
            visible: searchInput.text.length === 0 && !history.searchComposing
            x: searchInput.x
            y: searchInput.y
            width: searchInput.width
            height: searchInput.height
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            text: searchInput.placeholderText
            textFormat: Text.PlainText
            font: searchInput.font
            color: searchInput.placeholderTextColor
            Accessible.ignored: true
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

    // Top strip slot is reserved solely for "answering elsewhere".
    AiStrip {
        id: topStrip
        objectName: "aiHistoryTopStrip"
        visible: history.topStripVisible
        y: history.searchTop + history.theme.search + history.theme.gap
        width: history.width
        theme: history.theme
        kind: history.waitingStripSpec ? history.waitingStripSpec.kind : "info"
        iconName: history.waitingStripSpec && history.waitingStripSpec.iconName ? history.waitingStripSpec.iconName : ""
        text: history.waitingStripSpec ? history.waitingStripSpec.text : ""
        actions: history.waitingStripSpec ? history.waitingStripSpec.actions : []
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
        height: Math.max(0, history.height - history.bodyTop
            - (history.bottomReserve > 0 ? history.bottomReserve : (history.wide ? 0 : history.theme.pad)))

        Column {
            id: centerColumn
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

            CenterText {
                objectName: "aiHistoryLoadingText"
                visible: history.isLoading
                text: "Đang tải lịch sử…"
                color: history.theme.secondary
            }

            CenterText {
                objectName: "aiHistoryCenterTitle"
                visible: !history.isLoading && history.shown.search.length === 0
                text: history.shown.archived ? "Chưa có cuộc nào được lưu trữ." : "Chưa có cuộc trò chuyện nào."
                font.pixelSize: history.theme.titleSize
                font.weight: Font.DemiBold
                lineHeight: history.theme.titleLine
            }

            CenterText {
                objectName: "aiHistoryCenterText"
                visible: !history.isLoading && history.shown.search.length > 0
                text: "Không tìm thấy cuộc trò chuyện nào."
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
        // Match drawing CSS: .wide .running + .history-list { margin-bottom: 4px }
        height: Math.max(0, history.height - history.bodyTop - history.bottomReserve
            - (history.wide && history.bottomReserve === 0 && history.topStripVisible ? 4 : 0))

        ListView {
            id: historyList
            objectName: "aiHistoryList"
            anchors.fill: parent
            anchors.rightMargin: history.theme.gutter
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            currentIndex: -1
            // Up and Down belong to the rows; the view's own would take the current item along.
            keyNavigationEnabled: false
            model: rowsModel
            spacing: 0

            onContentYChanged: {
                if (!history.syncing)
                    history.closeRowMenu()
                history.maybeLoadMore()
                tabSync.restart()
            }
            onContentHeightChanged: tabSync.restart()
            onHeightChanged: {
                if (!history.syncing)
                    history.syncOpenRowMenu(null)
                history.maybeLoadMore()
                tabSync.restart()
            }

            delegate: FocusScope {
                id: slot
                objectName: "aiHistorySlot"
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
                    rowIndex: slot.index
                    chatId: slot.chatId
                    title: slot.title
                    modelName: slot.modelName
                    timeText: slot.timeText
                    rowState: slot.rowState
                    pinned: slot.pinned
                    archived: history.shown.archived
                    isCurrent: history.viewedChat !== "" && slot.chatId === history.viewedChat
                    isLive: history.liveChat !== "" && slot.chatId === history.liveChat
                    selecting: history.selectMode
                    selected: history.selectMode && Boolean(history.selectedMap[slot.chatId])
                    menuOpen: history.rowMenuOpen && history.menuRowId === slot.chatId
                    renameSpec: history.renameState && history.renameState.id === slot.chatId ? history.renameState : null
                    commitInput: history.commitInput
                    canSaveRename: history.editingRowId === slot.chatId && history.canSaveRename
                    confirming: history.confirmRowId === slot.chatId
                    tabStop: history.tabRowId === slot.chatId
                    // One tooltip at most, and none over a menu.
                    tipAllowed: !history.rowMenuOpen && !history.historyMenuOpen && history.tipRow === rowControl
                    onVisualFocusChanged: {
                        if (visualFocus)
                            history.keyRow = rowControl
                        else if (history.keyRow === rowControl)
                            history.keyRow = null
                    }
                    onHoveredChanged: {
                        if (hovered)
                            history.hoveredRow = rowControl
                        else if (history.hoveredRow === rowControl)
                            history.hoveredRow = null
                    }
                    inView: slot.y + y >= historyList.contentY - 0.5
                        && slot.y + y + height <= historyList.contentY + historyList.height + 0.5
                    onClicked: {
                        if (history.selectMode)
                            history.toggleSelected(slot.chatId)
                        else if (!renaming && !confirming)
                            history.open(slot.chatId)
                    }
                    onMoreClicked: anchor => history.openRowMenu(anchor, slot.chatId, slot.title, slot.pinned, rowControl.isLive)
                    onRenameEdited: (text, cursor, selStart, selEnd) => history.updateRename(slot.chatId, text, cursor, selStart, selEnd)
                    onRenameSaveRequested: byKey => history.commitRename(byKey)
                    onRenameCancelRequested: byKey => history.cancelRename(byKey)
                    onConfirmCancelRequested: byKey => history.cancelDelete(byKey)
                    onConfirmDeleteRequested: byKey => history.confirmDelete(byKey)
                    onStepFocus: (idx, delta) => history.stepFocusRow(idx, delta)
                    onJumpFocus: (idx, key) => history.jumpFocusRow(idx, key)
                }
            }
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

            MouseArea {
                id: thumbDrag
                anchors.fill: parent
                enabled: scrollThumb.visible
                preventStealing: true
                // Where in the thumb it was taken, as a share of its height.
                property real grab: 0.5

                function moveTo(y) {
                    const share = Math.max(0, Math.min(1,
                        (y - grab * scrollThumb.height) / Math.max(1, height - scrollThumb.height)))
                    // The view only estimates its height and origin, so both come from it: an
                    // exact height would point past the last row. The ends are asked for by name.
                    if (share <= 0)
                        historyList.positionViewAtBeginning()
                    else if (share >= 1)
                        historyList.positionViewAtEnd()
                    else
                        historyList.contentY = historyList.originY
                            + share * Math.max(0, historyList.contentHeight - historyList.height)
                }

                onPressed: mouse => {
                    const onThumb = mouse.y >= scrollThumb.y && mouse.y <= scrollThumb.y + scrollThumb.height
                    grab = onThumb ? (mouse.y - scrollThumb.y) / Math.max(1, scrollThumb.height) : 0.5
                    if (!onThumb)
                        moveTo(mouse.y)
                }
                onPositionChanged: mouse => moveTo(mouse.y)
            }

            AiScrollThumb {
                id: scrollThumb
                theme: history.theme
                view: historyList
                trailing: historyList.contentHeight - history.totalListHeight
                readonly property bool held: history.listHovered || thumbDrag.pressed
                thumbWidth: held ? history.theme.over : history.theme.thumb
                minHeight: history.theme.minimum
                thumbColor: held ? history.theme.secondary : history.theme.outline
                x: Math.round((parent.width - width) / 2)
            }
        }
    }

    // Bottom strips sit below the list with synchronous height/y so nothing ever overlaps.
    Item {
        id: bottomStrips
        objectName: "aiHistoryBottomStrips"
        visible: history.bottomStackH > 0
        anchors.bottom: parent.bottom
        anchors.bottomMargin: history.bottomStackH > 0 && !history.wide ? history.theme.pad : 0
        width: history.width
        height: history.bottomStackH

        AiStrip {
            id: nextErrorStrip
            objectName: "aiHistoryNextError"
            visible: history.nextErrorVisible
            y: 0
            width: parent.width
            theme: history.theme
            kind: "error"
            text: "Không đọc được lịch sử trên máy."
            actions: [{
                text: "Thử lại",
                run: function () { history.retryNext() }
            }]

            HoverHandler {
                id: nextErrorHover
                enabled: history.nextError
            }
        }

        AiStrip {
            id: actionErrorStrip
            objectName: "aiHistoryActionError"
            visible: history.actionErrorText !== ""
            y: history.nextErrH
            width: parent.width
            theme: history.theme
            kind: "error"
            text: history.actionErrorText
            actions: []
        }

        AiStrip {
            id: selectLiveStrip
            objectName: "aiHistorySelectLiveStrip"
            visible: history.selectLiveVisible
            y: history.nextErrH + history.actErrH + history.undoH + history.exportH
            width: parent.width
            theme: history.theme
            kind: "warning"
            text: "Dừng câu trả lời trước."
            actions: []
        }

        AiStrip {
            id: undoStrip
            objectName: "aiHistoryUndoStrip"
            visible: history.undoVisible
            y: history.nextErrH + history.actErrH
            width: parent.width
            theme: history.theme
            kind: "shelf"
            iconName: "archive"
            text: history.undoItem ? "Đã lưu trữ “" + history.undoItem.title + "”" : ""
            actions: [{
                text: "Hoàn tác",
                run: function () { history.triggerUndo() }
            }]

            HoverHandler {
                id: undoHover
                enabled: history.undoItem !== null
            }
        }

        AiExportStrip {
            id: exportStrip
            visible: history.exportVisible
            y: history.nextErrH + history.actErrH + history.undoH
            width: parent.width
            theme: history.theme
            exportState: history.exportState
            format: history.exportFormat
            // "Hoàn tác" and the paging error's "Thử lại" stand above it and would drop
            // away if it went.
            held: history.undoHeld || history.nextErrorHeld
            onCancelRequested: history.exportCancelRequested()
            onCloseRequested: history.exportCloseRequested()
            onFolderRequested: folder => history.exportFolderRequested(folder)
            onRetryRequested: history.exportRetryRequested()
        }

        AiHistoryBar {
            id: historyBar
            visible: history.selectMode
            y: history.nextErrH + history.actErrH + history.undoH + history.exportH + history.liveWarnH
            width: parent.width
            theme: history.theme
            selectedCount: history.selectedCount
            maxCount: Logic.maxSelectIds
            hasLive: history.hasLiveSelected
            loadingAll: history.selectingAll
            pending: history.bulkPending
            downloadEnabled: history.canDownload
            deleteAllowed: history.canDeleteChosen
            confirming: history.confirmManyActive
            finalFits: history.actErrH + history.liveWarnH + history.theme.shelf + history.theme.metaLine
                + history.theme.gap <= history.stripRoom
            onDownloadRequested: history.requestDownloadMany()
            onArchiveRequested: byKey => history.requestArchiveMany(byKey)
            onDeleteRequested: byKey => history.beginDeleteMany(byKey)
            onConfirmCancelRequested: byKey => history.cancelDeleteMany(byKey)
            onConfirmDeleteRequested: byKey => history.confirmDeleteMany(byKey)
        }
    }

    // The history menu's own rows, and the note under them.
    AiMenuEntry {
        id: selectEntry
        objectName: "aiHistoryMenuSelect"
        text: "Chọn nhiều…"
        icon: "checkboxOn"
        enabled: history.selectManyEnabled && !history.shown.archived
        onTriggered: {
            history.startSelecting()
            history.selectManyRequested()
        }
    }
    AiMenuEntry {
        id: showArchivedEntry
        objectName: "aiHistoryMenuArchive"
        text: "Đã lưu trữ (" + history.archivedCount + ")"
        icon: "archive"
        onTriggered: history.setArchived(true)
    }
    AiMenuEntry {
        id: downloadAllEntry
        objectName: "aiHistoryMenuDownloadAll"
        text: "Tải tất cả (.zip)…"
        icon: "download"
        enabled: history.canDownload && history.totalCount > 0
        onTriggered: history.requestDownloadAll()
    }
    AiMenuEntry { id: historyRule; separator: true }
    AiMenuEntry { id: heldEntry; text: history.bulkHeld ? "Đang tạo tệp khác." : " "; note: true }
    AiMenuEntry {
        id: deleteAllEntry
        objectName: "aiHistoryMenuDeleteAll"
        text: "Xóa toàn bộ lịch sử…"
        icon: "trash"
        danger: true
        enabled: history.canDeleteAll && !history.deletingAll
        onTriggered: history.beginDeleteAll(historyMenu.keyboard)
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
        entries: [selectEntry, showArchivedEntry, downloadAllEntry, historyRule, deleteAllEntry]
            .concat(history.historyNoteShown ? [heldEntry] : [])
    }

    // Shared row menu lent to whichever row's more button opened it.
    AiMenuEntry { id: pinEntry; text: history.menuRowPinned ? "Bỏ ghim" : "Ghim"; icon: history.menuRowPinned ? "unpin" : "pin"; onTriggered: history.requestPin(history.menuRowId, !history.menuRowPinned, rowMenu.keyboard) }
    AiMenuEntry { id: renameEntry; text: "Đổi tên"; icon: "pencil"; onTriggered: history.beginRename(history.menuRowId) }
    AiMenuEntry { id: archiveEntry; text: "Lưu trữ"; icon: "archive"; enabled: !history.menuRowLive; onTriggered: history.requestArchive(history.menuRowId, true, rowMenu.keyboard) }
    AiMenuEntry { id: unarchiveEntry; text: "Bỏ lưu trữ"; icon: "unarchive"; onTriggered: history.requestArchive(history.menuRowId, false, rowMenu.keyboard) }
    AiMenuEntry { id: downloadEntry; text: "Tải xuống…"; icon: "download"; enabled: history.canDownload; onTriggered: history.requestDownload(history.menuRowId) }
    AiMenuEntry { id: ruleEntry; separator: true }
    AiMenuEntry { id: deleteEntry; text: "Xóa…"; icon: "trash"; danger: true; enabled: !history.bulkHeld && (history.shown.archived || !history.menuRowLive); onTriggered: history.beginDelete(history.menuRowId, rowMenu.keyboard) }
    // The two notes are emptied, not taken away, when their reason ends.
    AiMenuEntry { id: busyEntry; text: history.menuRowLive ? "Dừng câu trả lời trước." : " "; note: true }
    AiMenuEntry { id: exportingEntry; text: history.bulkHeld ? "Đang tạo tệp khác." : " "; note: true }

    AiMenu {
        id: rowMenu
        objectName: "aiHistoryRowMenu"
        theme: history.theme
        panel: history.panel
        anchorItem: history
        // Nor does it get narrower while open.
        property real openWidest: 0
        onWidestChanged: openWidest = Math.max(openWidest, widest)
        menuWidth: Math.max(0, Math.max(widest, openWidest) + leftPadding + rightPadding)
        // Row menus align to the panel's right margin, not the row button inside the gutter.
        x: !live ? held.x : !panel || !anchorItem ? 0
            : Math.round(Math.max(theme.pad, panel.width - theme.pad - width))
        onAboutToShow: {
            openWidest = widest
            history.menuRequested(rowMenu)
        }
        // A note alone ends the menu; of two, each stands under what it explains.
        readonly property bool bothNotes: history.answerNoteShown && history.exportNoteShown
        whole: bothNotes
        entries: (history.shown.archived ? [renameEntry, unarchiveEntry] : [pinEntry, renameEntry, archiveEntry])
            .concat([downloadEntry], bothNotes ? [exportingEntry] : [], [ruleEntry, deleteEntry],
                    history.answerNoteShown ? [busyEntry] : [],
                    history.exportNoteShown && !bothNotes ? [exportingEntry] : [])
    }
}
