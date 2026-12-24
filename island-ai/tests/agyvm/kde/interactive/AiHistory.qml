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
    property var waitingStripSpec: null
    property bool selectManyEnabled: true
    property bool downloadEnabled: true
    property bool deleteAllEnabled: true
    // A property of its own, so that a test can stand in for an input method.
    property bool searchComposing: searchInput.inputMethodComposing
    readonly property bool listHovered: thumbHover.hovered

    readonly property int maxSearchBytes: 1024
    readonly property int undoDurationMs: 6000
    // Only "elsewhere" uses the top slot; undo and error strips sit below the list.
    readonly property bool topStripVisible: active && waitingStripSpec !== null
    readonly property int bodyTop: theme.search + theme.gap + (topStripVisible ? topStrip.implicitHeight + theme.gap : 0)
    readonly property int bottomStripCount: (nextError ? 1 : 0) + (actionErrorText !== "" ? 1 : 0) + (undoItem !== null ? 1 : 0)
    readonly property real nextErrH: nextError ? nextErrorStrip.implicitHeight : 0
    readonly property real actErrH: actionErrorText !== "" ? actionErrorStrip.implicitHeight : 0
    readonly property real undoH: undoItem !== null ? undoStrip.implicitHeight : 0
    readonly property real bottomStackH: nextErrH + actErrH + undoH + Math.max(0, bottomStripCount - 1) * theme.gap
    readonly property real bottomReserve: bottomStripCount > 0 ? bottomStackH + (!wide ? theme.pad : 0) + theme.gap : 0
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
    // no is the number of the action; its reply brings it back.
    signal renameRequested(string id, string title, int no)
    signal pinRequested(string id, bool on, int no)
    signal archiveRequested(string id, bool on, int no)
    signal deleteRequested(string id, int no)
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

    // One row at most is in work: a rename, whose text and selection live here,
    // or a delete confirmation.
    property var renameState: null
    readonly property string editingRowId: renameState ? renameState.id : ""
    readonly property string renameDraft: renameState ? renameState.text : ""
    readonly property bool canSaveRename: renameState !== null && Logic.cleanTitle(renameState.text, 80).valid
    property string confirmRowId: ""
    readonly property string workRowId: editingRowId || confirmRowId
    property var undoItem: null
    property int undoRemainingMs: 0
    property double undoStartedAt: 0
    property string actionErrorText: ""
    property var openActions: ({})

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
        return Object.values(openActions).some(info => info.id === id)
    }

    function beginAction(id, kind, extra) {
        actionErrorText = ""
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
        if (!undoHover.hovered) { undoStartedAt = Date.now(); undoTimer.interval = undoRemainingMs; undoTimer.start() }
    }

    function syncUndoHover() {
        if (!undoItem || hasOpenAction(undoItem.id)) return
        if (undoHover.hovered && undoTimer.running) {
            undoRemainingMs = Math.max(1, undoRemainingMs - Math.max(0, Date.now() - undoStartedAt))
            undoTimer.stop()
        } else if (!undoHover.hovered && !undoTimer.running && undoRemainingMs > 0) {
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

    function activeFocusByKey() { return Boolean(focused && focused.visualFocus === true) }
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

    // A confirmation needs the focus in its row; a rename also outlives the
    // search field, the header and another window.
    function endLeftWork() {
        const cur = Window.activeFocusItem, id = rowIdOf(cur)
        const inBody = Logic.isWithin(cur, history) && !Logic.isWithin(cur, searchBox)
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
        noteFocus()
    }

    function noteFocus() {
        const cur = Window.activeFocusItem
        if (!cur || !usable(cur)) return
        const id = rowIdOf(cur)
        if (undoItem && undoStrip.containsItem(cur))
            held = { id: undoItem.id, nextId: undoItem.nextId, prevId: undoItem.prevId, byKey: cur.visualFocus === true }
        else if (Logic.isWithin(cur, history))
            held = Object.assign(neighborsOf(id), { byKey: cur.visualFocus === true || id !== "" && id === editingRowId })
        else if (!Logic.isWithin(cur, rowMenu.contentItem.parent))
            held = null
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
            done = i >= 0 && focusRow(i, reason)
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

    function focusRow(index, reason) {
        let del = historyList.itemAtIndex(index)
        // No new layout for a row in view: the view may be in the middle of one.
        if (!del || !Logic.wholeInList(historyList, del.rowItem)) {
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

    function beginWork(id, confirm) {
        if (!active || !id || hasOpenAction(id)) return
        const idx = findRowIndex(id)
        if (idx < 0) return
        closeMenus()
        syncing = true
        historyList.positionViewAtIndex(idx, ListView.Contain); historyList.forceLayout()
        const t = shown.rows[idx].title
        renameState = confirm ? null : { id: id, text: t, cursor: t.length, selStart: 0, selEnd: t.length }
        confirmRowId = confirm ? id : ""
        syncKeptRow()
        focusWork()
        syncing = false
        noteFocus()
    }

    function beginRename(id) { beginWork(id, false) }
    function beginDelete(id) { beginWork(id, true) }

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
        if (!active || !id || hasOpenAction(id) || !row || !Logic.wholeInList(historyList, row)) return
        const no = beginAction(id, "delete", { byKey: byKey === undefined ? activeFocusByKey() : Boolean(byKey) })
        deleteRequested(id, no)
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

    function requestPin(id, on, byKey) {
        const no = startRowAction(id, "pin", { on: Boolean(on) }, byKey)
        if (no) pinRequested(id, Boolean(on), no)
    }

    function requestArchive(id, on, byKey) {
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
            if (info.archived === history.archived) {
                if (info.kind === "archive" && info.on && !history.archived)
                    showUndo(info.id, info.title || "", info)
                else if (info.kind === "archive" && !info.on && undone)
                    clearUndo()
                if (held && held.id === info.id) {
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
                syncUndoHover()
            if (info.kind === "delete" && confirmRowId === info.id)
                cancelWork(info.byKey)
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
    function refresh() { startLoad(Logic.loadSpec(shown, query, archived, rev)) }
    function loadNext() { startLoad({ search: shown.search, archived: shown.archived, rev: rev, kind: "next", keepPlace: true, target: 0, cursor: shown.next }) }
    function emptyInput() { searchDebounce.stop(); Qt.inputMethod.reset(); suppressSearch = true; searchInput.text = ""; suppressSearch = false }

    function deactivate() {
        closeMenus()
        held = null
        syncing = true
        clearUndo(); endWork(); actionErrorText = ""; openActions = ({})
        emptyInput(); query = ""; load = null; shown = Logic.emptyShown()
        hasError = false; nextError = false; groupHeadingCount = 0
        rowsModel.clear()
        syncing = false
    }

    function retry() {
        if (!active) return
        searchDebounce.stop(); query = Logic.cleanSearch(searchInput.text, maxSearchBytes); hasError = false; refresh()
    }

    function retryNext() { if (nextError) loadNext() }

    function applySearch(text) {
        if (!active) return
        const next = Logic.cleanSearch(text, maxSearchBytes)
        if (next === query && !hasError) return
        query = next; hasError = false; closeRowMenu(); refresh()
    }

    function clearSearch() { emptyInput(); applySearch(""); focusSearch() }
    function focusSearch() { if (active) focusItem(searchInput, Qt.TabFocusReason) }

    function applyArchivedChange() {
        if (!active) return
        closeMenus()
        // The list on screen goes away as a whole.
        const cur = Window.activeFocusItem
        const gone = cur !== null && (rowIdOf(cur) !== "" || undoStrip.containsItem(cur))
        const byKey = gone && (cur.visualFocus === true || editingRowId !== "")
        held = null
        syncing = true
        endWork()
        if (gone) focusItem(searchInput, byKey ? Qt.TabFocusReason : Qt.MouseFocusReason)
        clearUndo(); actionErrorText = ""
        syncing = false
        emptyInput(); query = ""; hasError = false
        noteFocus()
        refresh()
    }

    function setArchived(on) { if (Boolean(on) !== archived) archived = Boolean(on) }

    function handleEscape() {
        if ((searchInput.activeFocus && searchComposing) || (editingRowId !== "" && renameComposing())) return false
        if (rowMenuOpen || historyMenuOpen) closeMenus()
        else if (editingRowId !== "") cancelRename(true)
        else if (confirmRowId !== "") cancelDelete(true)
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

    function updateRowMenuAbove(anchor) {
        if (!anchor) return
        const pos = anchor.mapToItem(panel, 0, 0)
        const expectedHeight = shown.archived ? (4 * theme.control + 25) : (5 * theme.control + 25 + (menuRowLive ? (theme.metaLine + 8) : 0))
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
            endWork()
            rowsModel.clear()
            syncing = false
            closeMenus()
            heal()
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
            heal() // what had the focus went with the old list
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
        y: history.theme.search + history.theme.gap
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
            - (history.bottomStripCount > 0 ? history.bottomReserve : (history.wide ? 0 : history.theme.pad)))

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

            CenterText {
                objectName: "aiHistoryLoadingText"
                visible: history.isLoading
                text: "Đang tải lịch sử…"
                color: history.theme.secondary
            }

            CenterText {
                objectName: "aiHistoryCenterTitle"
                visible: !history.isLoading && history.shown.search.length === 0
                text: "Chưa có cuộc trò chuyện nào."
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
            - (history.wide && history.bottomStripCount === 0 && history.topStripVisible ? 4 : 0))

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
            }
            onHeightChanged: {
                if (!history.syncing)
                    history.syncOpenRowMenu(null)
                history.maybeLoadMore()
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
                    menuOpen: history.rowMenuOpen && history.menuRowId === slot.chatId
                    renameSpec: history.renameState && history.renameState.id === slot.chatId ? history.renameState : null
                    canSaveRename: history.editingRowId === slot.chatId && history.canSaveRename
                    confirming: history.confirmRowId === slot.chatId
                    inView: slot.y + y >= historyList.contentY - 0.5
                        && slot.y + y + height <= historyList.contentY + historyList.height + 0.5
                    onClicked: if (!renaming && !confirming) history.open(slot.chatId)
                    onMoreClicked: anchor => history.openRowMenu(anchor, slot.chatId, slot.title, slot.pinned, rowControl.isLive)
                    onRenameEdited: (text, cursor, selStart, selEnd) => history.updateRename(slot.chatId, text, cursor, selStart, selEnd)
                    onRenameSaveRequested: byKey => history.commitRename(byKey)
                    onRenameCancelRequested: byKey => history.cancelRename(byKey)
                    onConfirmCancelRequested: byKey => history.cancelDelete(byKey)
                    onConfirmDeleteRequested: byKey => history.confirmDelete(byKey)
                    onStepFocus: (idx, delta) => history.stepFocusRow(idx, delta)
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

    // Bottom strips sit below the list with synchronous height/y so nothing ever overlaps.
    Item {
        id: bottomStrips
        objectName: "aiHistoryBottomStrips"
        visible: history.bottomStripCount > 0
        anchors.bottom: parent.bottom
        anchors.bottomMargin: history.bottomStripCount > 0 && !history.wide ? history.theme.pad : 0
        width: history.width
        height: history.bottomStackH

        AiStrip {
            id: nextErrorStrip
            objectName: "aiHistoryNextError"
            visible: history.nextError
            y: 0
            width: parent.width
            theme: history.theme
            kind: "error"
            text: "Không đọc được lịch sử trên máy."
            actions: [{
                text: "Thử lại",
                run: function () { history.retryNext() }
            }]
        }

        AiStrip {
            id: actionErrorStrip
            objectName: "aiHistoryActionError"
            visible: history.actionErrorText !== ""
            y: history.nextErrH > 0 ? history.nextErrH + history.theme.gap : 0
            width: parent.width
            theme: history.theme
            kind: "error"
            text: history.actionErrorText
            actions: []
        }

        AiStrip {
            id: undoStrip
            objectName: "aiHistoryUndoStrip"
            visible: history.undoItem !== null
            y: history.bottomStackH - history.undoH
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
                onHoveredChanged: history.syncUndoHover()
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
                enabled: history.selectManyEnabled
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
                enabled: history.downloadEnabled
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
                enabled: history.deleteAllEnabled
                onTriggered: history.deleteAllRequested()
            }
        ]
    }

    // Shared row menu lent to whichever row's more button opened it.
    AiMenuEntry { id: pinEntry; text: history.menuRowPinned ? "Bỏ ghim" : "Ghim"; icon: history.menuRowPinned ? "unpin" : "pin"; onTriggered: history.requestPin(history.menuRowId, !history.menuRowPinned, rowMenu.keyboard) }
    AiMenuEntry { id: renameEntry; text: "Đổi tên"; icon: "pencil"; onTriggered: history.beginRename(history.menuRowId) }
    AiMenuEntry { id: archiveEntry; text: "Lưu trữ"; icon: "archive"; enabled: !history.menuRowLive; onTriggered: history.requestArchive(history.menuRowId, true, rowMenu.keyboard) }
    AiMenuEntry { id: unarchiveEntry; text: "Bỏ lưu trữ"; icon: "unarchive"; onTriggered: history.requestArchive(history.menuRowId, false, rowMenu.keyboard) }
    AiMenuEntry { id: downloadEntry; text: "Tải xuống…"; icon: "download"; enabled: history.downloadEnabled; onTriggered: history.downloadRequested(history.menuRowId) }
    AiMenuEntry { id: ruleEntry; separator: true }
    AiMenuEntry { id: deleteEntry; text: "Xóa…"; icon: "trash"; danger: true; enabled: history.shown.archived || !history.menuRowLive; onTriggered: history.beginDelete(history.menuRowId) }
    AiMenuEntry { id: busyEntry; text: "Dừng câu trả lời trước."; note: true }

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
        entries: history.shown.archived ? [renameEntry, unarchiveEntry, downloadEntry, ruleEntry, deleteEntry]
            : [pinEntry, renameEntry, archiveEntry, downloadEntry, ruleEntry, deleteEntry].concat(history.menuRowLive ? [busyEntry] : [])
    }
}
