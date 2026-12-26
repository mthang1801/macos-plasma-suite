import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtTest
import "drawing.js" as Drawing

Item {
    id: scene
    width: 660
    height: 540

    AiTheme {
        id: sharedTheme
    }

    Item {
        id: drawnPanel
        x: 20
        y: 20
        width: 366
        height: 350

        Rectangle {
            anchors.fill: parent
            color: sharedTheme.panel
            radius: sharedTheme.round
        }

        // Stand-in anchor for the tab header's more button (header belongs to turn 3).
        Item {
            id: moreAnchor
            x: 326
            y: 14
            width: 28
            height: 28
        }

        // Stand-in for something of the tab's header that takes the focus.
        T.Button {
            id: headerButton
            objectName: "headerStandIn"
            width: 1
            height: 1
        }

        Loader {
            id: loader
        }
    }

    DrawingCheck {
        id: drawing
        test: tc
        panel: drawnPanel
    }

    Component {
        id: historyComponent
        AiHistory {
            theme: sharedTheme
            panel: drawnPanel
            historyMenuAnchor: moreAnchor
        }
    }

    Component {
        id: hostComponent
        Item {
            width: 366
            height: 350
        }
    }

    TestCase {
        id: tc
        name: "HistoryPage"
        when: windowShown

        property var requests: []
        property var seenSerials: ({})
        property int destroyedCount: 0
        property var otherWindow: null
        property var tempHeader: null

        Component {
            id: selectHeaderComponent
            AiHeader {
                theme: sharedTheme
                historyOpen: true
            }
        }

        function cleanup() {
            if (tempHeader) {
                tempHeader.destroy()
                tempHeader = null
            }
            if (otherWindow) {
                otherWindow.destroy()
                otherWindow = null
                scene.Window.window.requestActivate()
                tryVerify(() => scene.Window.window.activeFocusItem !== null, 1000)
            }
            mouseMove(scene, 0, 0)
            loader.setSource("")
            requests = []
            seenSerials = ({})
            destroyedCount = 0
            sharedTheme.dark = false
            sharedTheme.panelWidth = 366
            drawnPanel.width = 366
            drawnPanel.height = 350
            moreAnchor.x = 326
            moreAnchor.y = 14
            moreAnchor.width = 28
            moreAnchor.height = 28
            scene.forceActiveFocus()
        }

        function utf8ByteLength(str) {
            let bytes = 0
            const s = String(str || "")
            for (let i = 0; i < s.length; ++i) {
                const c = s.charCodeAt(i)
                if (c >= 0xD800 && c <= 0xDBFF) {
                    if (i + 1 < s.length) {
                        const lo = s.charCodeAt(i + 1)
                        if (lo >= 0xDC00 && lo <= 0xDFFF) {
                            bytes += 4
                            i += 1
                            continue
                        }
                    }
                    return -1
                }
                if (c >= 0xDC00 && c <= 0xDFFF)
                    return -1
                bytes += c < 0x80 ? 1 : (c < 0x800 ? 2 : 3)
            }
            return bytes
        }

        function countDelegates(root) {
            return findAllByName(root, "aiHistoryRow").length
        }

        function hoverRow(rowItem) {
            const pt = rowItem.mapToItem(drawnPanel, 24, rowItem.height / 2)
            mouseMove(drawnPanel, pt.x, pt.y)
            waitForPolish(drawnPanel)
            tryVerify(() => rowItem.hovered, 300, "row did not hover via mouseMove")
        }

        function hoverGutter(page) {
            const gutter = findByName(page, "aiHistoryScrollGutter")
            verify(gutter !== null, "missing aiHistoryScrollGutter")
            const pt = gutter.mapToItem(drawnPanel, gutter.width / 2, gutter.height / 2)
            mouseMove(drawnPanel, pt.x, pt.y)
            waitForPolish(drawnPanel)
            tryVerify(() => page.listHovered, 300, "gutter did not hover via mouseMove")
        }

        function checkGlyph(glyph, expectedName, expectedColor, label) {
            verify(glyph !== null, label + ": missing AiGlyph")
            compare(glyph.name, expectedName, label + ": glyph name")
            if (expectedColor !== undefined)
                compare(String(glyph.color), expectedColor, label + ": glyph colour")
        }

        function findByName(root, name) {
            if (!root)
                return null
            if (root.objectName === name)
                return root
            const kids = root.children || []
            for (let i = 0; i < kids.length; ++i) {
                const found = findByName(kids[i], name)
                if (found)
                    return found
            }
            if (root.contentItem) {
                const found = findByName(root.contentItem, name)
                if (found)
                    return found
            }
            return null
        }

        function findAllByName(root, name, out) {
            const list = out || []
            if (!root)
                return list
            if (root.objectName === name)
                list.push(root)
            const kids = root.children || []
            for (let i = 0; i < kids.length; ++i)
                findAllByName(kids[i], name, list)
            return list
        }

        function findText(root, text) {
            if (!root)
                return null
            if (root.text === text && root.font !== undefined && root.color !== undefined)
                return root
            const kids = root.children || []
            for (let i = 0; i < kids.length; ++i) {
                const found = findText(kids[i], text)
                if (found)
                    return found
            }
            return null
        }

        function findMenuRows(menu) {
            const out = []
            const walk = item => {
                if (!item)
                    return
                if (item.Accessible && item.Accessible.role === Accessible.MenuItem && item.visible) {
                    out.push(item)
                    return
                }
                const kids = item.children || []
                for (let i = 0; i < kids.length; ++i)
                    walk(kids[i])
            }
            walk(menu.contentItem)
            return out
        }

        function findMenuRules(menu) {
            const out = []
            const walk = item => {
                if (!item)
                    return
                if (item.height === 1 && item.color !== undefined && item.visible && item.width > 10)
                    out.push(item)
                const kids = item.children || []
                for (let i = 0; i < kids.length; ++i)
                    walk(kids[i])
            }
            walk(menu.contentItem)
            return out
        }

        function findGlyphIn(item) {
            return findByName(item, "aiGlyph")
        }

        function makeRow(id, title, model, time, group, pinned, state) {
            return {
                ID: id,
                Title: title,
                Model: model,
                Time: time,
                Group: group,
                Pinned: Boolean(pinned),
                State: state || ""
            }
        }

        function hexId(n) {
            const s = Number(n).toString(16)
            return "0".repeat(Math.max(0, 32 - s.length)) + s
        }

        function parseHistoryVerb(req) {
            const verb = typeof req === "string" ? req : (req ? req.verb : "")
            verify(verb.startsWith("history:"), "expected history: verb, got " + verb)
            const obj = JSON.parse(verb.slice("history:".length))
            verify(obj.Search !== undefined, "missing Search in " + verb)
            verify(obj.Archived !== undefined, "missing Archived in " + verb)
            verify(obj.Cursor !== undefined, "missing Cursor in " + verb)
            return obj
        }

        function sendReply(page, req, data, err) {
            verify(req !== undefined && req !== null && typeof req.serial === "number",
                   "expected request record with numeric serial")
            page.reply(req.serial, data, err)
        }

        function historyDataset() {
            const groups = [
                { g: "pinned", label: "Đã ghim" },
                { g: "today", label: "Hôm nay" },
                { g: "yesterday", label: "Hôm qua" },
                { g: "week", label: "7 ngày trước" },
                { g: "month", label: "30 ngày trước" },
                { g: "2026-11", label: "Tháng 11/2026" }
            ]
            const s = Drawing.states["history-light-600"]
            const older = Drawing.states["history-older-light-600"]
            const rows = []
            const groupOf = i => {
                if (i === 0) return "pinned"
                if (i === 1) return "today"
                if (i >= 2 && i <= 4) return "yesterday"
                if (i === 5) return "week"
                if (i >= 6 && i <= 7) return "month"
                return "2026-11"
            }
            const titles = {
                0: s.rowTitle0.text,
                1: s.rowTitle1.text,
                2: s.rowTitle2.text,
                3: s.rowTitle3.text,
                4: s.rowTitle4.text,
                5: older.rowTitle5.text,
                6: older.rowTitle6.text,
                7: older.rowTitle7.text,
                8: older.rowTitle8.text,
                9: older.rowTitle9.text
            }
            const times = {
                0: "20:48",
                1: "14:32",
                2: "17:05",
                3: "13:45",
                4: "08:25",
                5: "09:20",
                6: "16:30",
                7: "11:21",
                8: "11:12",
                9: "10:04"
            }
            for (let i = 0; i < 21; ++i) {
                rows.push(makeRow(
                    hexId(i + 1),
                    titles[i] || ("Cuộc trò chuyện " + (i + 1)),
                    "Hydrogen",
                    times[i] || "09:00",
                    groupOf(i),
                    i === 0,
                    i === 1 ? "current" : ""
                ))
            }
            return rows
        }

        function archiveDataset() {
            return [
                makeRow(hexId(101), "Lập kế hoạch chạy bộ", "Hydrogen", "12:40", "week", false, ""),
                makeRow(hexId(102), "Tính quãng đường đi làm", "Hydrogen", "09:30", "month", false, ""),
                makeRow(hexId(103), "Sửa lỗi chính tả", "Hydrogen", "17:56", "2026-11", false, "")
            ]
        }

        function loadPage(dark, size, extra) {
            const w = Number(size)
            const h = w >= 520 ? 472 : 350
            const pad = w >= 520 ? 16 : 12
            const head = 32
            const gap = 8
            const top = pad + head + gap
            sharedTheme.dark = dark
            sharedTheme.panelWidth = w
            drawnPanel.width = w
            drawnPanel.height = h
            moreAnchor.x = w - pad - (w >= 520 ? 32 : 28)
            moreAnchor.y = w >= 520 ? 16 : 14
            moreAnchor.width = w >= 520 ? 32 : 28
            moreAnchor.height = w >= 520 ? 32 : 28

            loader.x = pad
            loader.y = top
            loader.width = w - 2 * pad
            loader.height = h - top - (w >= 520 ? pad : 0)

            const props = Object.assign({
                theme: sharedTheme,
                wide: w >= 520,
                panel: drawnPanel,
                historyMenuAnchor: moreAnchor,
                rev: 1,
                access: "open",
                phase: "ready",
                liveChat: "",
                viewedChat: hexId(2)
            }, extra || {})

            requests = []
            loader.setSource("AiHistory.qml", props)
            verify(loader.status === Loader.Ready, "AiHistory.qml failed to load: " + loader.sourceComponent)
            const page = loader.item
            verify(page !== null, "AiHistory instance is null")
            page.request.connect((serial, verb) => {
                verify(serial > 0, "serial must be positive: " + serial)
                verify(!tc.seenSerials[serial], "serial reused: " + serial)
                tc.seenSerials[serial] = true
                tc.requests.push({ serial: serial, verb: verb })
            })
            waitForPolish(drawnPanel)
            return page
        }

        function makeCases(tags) {
            const out = []
            for (const tag of tags) {
                for (const theme of ["light", "dark"]) {
                    for (const size of ["366", "600"]) {
                        out.push({
                            tag: tag + "-" + theme + "-" + size,
                            of: tag,
                            dark: theme === "dark",
                            size: size,
                            suffix: "-" + theme + "-" + size
                        })
                    }
                }
            }
            return out
        }

        function test_history_matches_drawing_data() {
            return makeCases([
                "history",
                "history-older",
                "history-search",
                "no-results",
                "history-empty",
                "loading",
                "history-error",
                "history-menu",
                "archive",
                "archive-menu"
            ])
        }

        function findColumn(root) {
            if (!root)
                return null
            if (root instanceof Column)
                return root
            const kids = root.children || []
            for (let i = 0; i < kids.length; ++i) {
                const found = findColumn(kids[i])
                if (found)
                    return found
            }
            if (root.contentItem)
                return findColumn(root.contentItem)
            return null
        }

        function waitForStackedColumn(col, centerIn, expectedCount, state) {
            verify(col !== null, state + ": missing Column")
            // Column positions its children asynchronously on polish.
            tryVerify(() => {
                const kids = []
                for (let i = 0; i < col.children.length; ++i) {
                    const c = col.children[i]
                    if (c.visible && !(c instanceof Repeater))
                        kids.push(c)
                }
                if (kids.length === 0 || (expectedCount > 0 && kids.length !== expectedCount))
                    return false
                let y = 0
                for (let i = 0; i < kids.length; ++i) {
                    if (Math.abs(kids[i].y - y) > 0.5)
                        return false
                    y += kids[i].height + (i + 1 < kids.length ? col.spacing : 0)
                }
                if (Math.abs(col.height - y) > 0.5)
                    return false
                if (centerIn && Math.abs(col.y - (centerIn.height - col.height) / 2) > 1.0)
                    return false
                return true
            }, 1000, state + ": Column did not finish laying out visible children")
        }

        function waitForCenterColumn(page, state) {
            const center = findByName(page, "aiHistoryCenter")
            verify(center !== null && center.visible, state + ": missing visible aiHistoryCenter")
            waitForStackedColumn(center.children[0], center, 0, state)
        }

        function test_history_matches_drawing(d) {
            const state = d.of + d.suffix
            const drawn = Drawing.states[state]
            const isArchived = d.of === "archive" || d.of === "archive-menu"
            const page = loadPage(d.dark, d.size, {
                archived: isArchived,
                viewedChat: hexId(2)
            })

            const searchBox = findByName(page, "aiHistorySearch")
            const searchIcon = findByName(page, "aiHistorySearchIcon")
            const searchInput = findByName(page, "aiHistorySearchInput")
            const listView = findByName(page, "aiHistoryList")
            verify(searchBox !== null, state + ": missing aiHistorySearch")
            verify(searchIcon !== null, state + ": missing aiHistorySearchIcon")
            verify(searchInput !== null, state + ": missing aiHistorySearchInput")

            // Deliver initial reply (except loading, which stays pending).
            page.refresh()
            verify(tc.requests.length >= 1, state + ": expected initial history: request")
            let verb = tc.requests[tc.requests.length - 1]
            parseHistoryVerb(verb)

            if (d.of === "history" || d.of === "history-older" || d.of === "history-menu") {
                sendReply(page, verb, {
                    Rows: historyDataset(),
                    Next: "",
                    Archived: 3,
                    Total: 21,
                    Rev: 1
                }, "")
            } else if (d.of === "history-empty") {
                sendReply(page, verb, {
                    Rows: [],
                    Next: "",
                    Archived: 0,
                    Total: 0,
                    Rev: 1
                }, "")
            } else if (d.of === "history-error") {
                sendReply(page, verb, null, "com.macosglass.IslandAI1.Error.HistoryError")
            } else if (d.of === "archive" || d.of === "archive-menu") {
                sendReply(page, verb, {
                    Rows: archiveDataset(),
                    Next: "",
                    Archived: 3,
                    Total: 24,
                    Rev: 1
                }, "")
            } else if (d.of === "history-search" || d.of === "no-results") {
                // First finish initial load, then type the search query.
                sendReply(page, verb, {
                    Rows: historyDataset(),
                    Next: "",
                    Archived: 3,
                    Total: 21,
                    Rev: 1
                }, "")
                tc.requests = []
                searchInput.forceActiveFocus()
                searchInput.text = drawn.searchText.text
                tryVerify(() => tc.requests.length === 1, 600, state + ": search request not sent")
                verb = tc.requests[0]
                const q = parseHistoryVerb(verb)
                compare(q.Search, drawn.searchText.text)
                if (d.of === "history-search") {
                    sendReply(page, verb, {
                        Rows: [makeRow(hexId(3), "Viết thư mời họp nhóm", "Hydrogen", "17:05", "yesterday", false, "")],
                        Next: "",
                        Archived: 3,
                        Total: 21,
                        Rev: 1
                    }, "")
                } else {
                    sendReply(page, verb, {
                        Rows: [],
                        Next: "",
                        Archived: 3,
                        Total: 21,
                        Rev: 1
                    }, "")
                }
            }

            waitForPolish(drawnPanel)
            if (listView && listView.visible)
                listView.forceLayout()

            const found = []
            const check = (item, name) => {
                const diff = drawing.differences(item, state, name)
                if (diff)
                    found.push(diff)
            }

            if (d.of === "history-older") {
                verify(listView !== null, state + ": missing aiHistoryList")
                // Scroll so group3 ("7 ngày trước") sits at the top of the viewport.
                const delta = Drawing.states["history-light-" + d.size].group3.y - drawn.group3.y
                listView.contentY = listView.originY + delta
                listView.forceLayout()
                waitForPolish(drawnPanel)
                hoverGutter(page)
                waitForPolish(drawnPanel)
            } else if (d.of === "history") {
                const row2 = listView ? listView.itemAtIndex(2) : null
                verify(row2 !== null, state + ": missing row2")
                hoverRow(row2.rowItem)
                verify(!page.listHovered, state + ": hovering row must not hover scroll gutter")
                waitForPolish(drawnPanel)
            } else if (d.of === "archive") {
                const row0 = listView ? listView.itemAtIndex(0) : null
                verify(row0 !== null, state + ": missing row0")
                hoverRow(row0.rowItem)
                waitForPolish(drawnPanel)
            } else if (d.of === "history-menu") {
                page.openHistoryMenu(moreAnchor)
                tryVerify(() => page.historyMenuItem && page.historyMenuItem.opened, 1000, state + ": history menu not open")
                waitForStackedColumn(findColumn(page.historyMenuItem.contentItem), null, page.historyMenuItem.entries.length, state)
                waitForPolish(drawnPanel)
            } else if (d.of === "archive-menu") {
                const row0 = listView ? listView.itemAtIndex(0) : null
                verify(row0 !== null, state + ": missing row0")
                hoverRow(row0.rowItem)
                row0.rowItem.moreClicked(row0.rowItem.moreButton)
                tryVerify(() => page.rowMenuItem && page.rowMenuItem.opened, 1000, state + ": row menu not open")
                waitForStackedColumn(findColumn(page.rowMenuItem.contentItem), null, page.rowMenuItem.entries.length, state)
                waitForPolish(drawnPanel)
            } else if (d.of === "history-error") {
                const strip = findByName(page, "aiHistoryError")
                const retryBtn = strip ? findByName(strip, "aiStripAction") : null
                if (retryBtn)
                    retryBtn.forceActiveFocus(Qt.TabFocusReason)
                tryVerify(() => strip && strip.visible && retryBtn && retryBtn.visible
                    && retryBtn.parent.width >= retryBtn.width, 1000, state + ": error strip not laid out")
                waitForPolish(strip)
            } else if (d.of === "loading" || d.of === "history-empty" || d.of === "no-results") {
                waitForCenterColumn(page, state)
            }

            // Common search bar.
            check(searchBox, "search")
            check(searchIcon, "searchIcon")
            checkGlyph(searchIcon, "search", drawn.searchIcon.fg, state + " searchIcon")
            check(searchInput, "searchText")
            if (searchInput.text === "")
                check(findByName(page, "aiHistorySearchHint"), "searchText")
            if (drawn.searchClear) {
                const clearBtn = findByName(page, "aiHistorySearchClear")
                check(clearBtn, "searchClear")
                checkGlyph(findGlyphIn(clearBtn), "close", drawn.searchClear.fg, state + " searchClear")
            }

            if (d.of === "loading") {
                check(findByName(page, "aiHistoryCenter"), "center")
                check(findByName(page, "aiHistoryLoadingText"), "centerText")
            } else if (d.of === "history-empty") {
                check(findByName(page, "aiHistoryCenter"), "center")
                const cIcon = findByName(page, "aiHistoryCenterIcon")
                check(cIcon, "centerIcon")
                checkGlyph(cIcon, "history", drawn.centerIcon.fg, state + " centerIcon")
                check(findByName(page, "aiHistoryCenterTitle"), "centerTitle")
                const cAction = findByName(page, "aiHistoryNewChatAction")
                check(cAction, "centerAction")
                checkGlyph(findGlyphIn(cAction), "plus", drawn.centerAction.fg, state + " centerAction")
            } else if (d.of === "no-results") {
                check(findByName(page, "aiHistoryCenter"), "center")
                const cIcon = findByName(page, "aiHistoryCenterIcon")
                check(cIcon, "centerIcon")
                checkGlyph(cIcon, "search", drawn.centerIcon.fg, state + " centerIcon")
                check(findByName(page, "aiHistoryCenterText"), "centerText")
                check(findByName(page, "aiHistoryClearSearchAction"), "centerAction")
            } else if (d.of === "history-error") {
                const strip = findByName(page, "aiHistoryError")
                check(strip, "strip")
                const sIcon = findByName(strip, "aiStripIcon")
                check(sIcon, "stripIcon")
                checkGlyph(sIcon, "error", drawn.stripIcon.fg, state + " stripIcon")
                check(findByName(strip, "aiStripText"), "stripText")
                check(findByName(strip, "aiStripAction"), "stripAction0")
            } else {
                const body = findByName(page, "aiHistoryBody")
                if (d.of === "history-search" && d.size === "366") {
                    // HTML omits .history-list on history-search, leaving a 12 px bottom margin.
                    verify(body !== null && body.visible && body.opacity === 1, state + " body: not visible")
                    const bRect = body.mapToItem(drawnPanel, 0, 0, body.width, body.height)
                    compare(bRect.x, drawn.body.x)
                    compare(bRect.y, drawn.body.y)
                    compare(bRect.width, drawn.body.w)
                    compare(bRect.height, 258)
                    verify(bRect.x + bRect.width <= drawnPanel.width && bRect.y + bRect.height <= drawnPanel.height,
                           state + " body: clipped")
                } else {
                    check(body, "body")
                }

                // Group headings and rows present in the drawing.
                for (let g = 0; g <= 5; ++g) {
                    const gKey = "group" + g
                    if (!drawn[gKey])
                        continue
                    let foundGroup = null
                    for (let i = 0; i < listView.count; ++i) {
                        const del = listView.itemAtIndex(i)
                        if (del && del.groupItem && del.groupItem.visible && del.groupItem.text === drawn[gKey].text) {
                            foundGroup = del.groupItem
                            break
                        }
                    }
                    if (!drawn[gKey].clipped || foundGroup !== null)
                        check(foundGroup, gKey)
                }

                for (let r = 0; r <= 20; ++r) {
                    const rKey = "row" + r
                    if (!drawn[rKey])
                        continue
                    const del = listView.itemAtIndex(r)
                    if (drawn[rKey].clipped && del === null)
                        continue
                    verify(del !== null, state + ": missing delegate " + r)
                    check(del.rowItem, rKey)
                    if (drawn["rowTitle" + r]) {
                        const titleItem = findByName(del.rowItem, "aiHistoryRowTitle")
                        if (d.of === "history-search" && r === 0) {
                            // HTML omits .summary on history-search, shrinking the text box to its words.
                            const expectedW = drawnPanel.width - 2 * sharedTheme.pad - sharedTheme.gutter - 16
                            const tRect = titleItem.mapToItem(drawnPanel, 0, 0, titleItem.width, titleItem.height)
                            verify(titleItem.visible && titleItem.opacity === 1, state + " rowTitle0: not visible")
                            compare(tRect.x, drawn.rowTitle0.x)
                            compare(tRect.y, drawn.rowTitle0.y)
                            compare(tRect.width, expectedW)
                            compare(tRect.height, drawn.rowTitle0.h)
                            compare(titleItem.text, drawn.rowTitle0.text)
                            compare(titleItem.font.pixelSize, drawn.rowTitle0.size)
                            compare(titleItem.font.weight, drawn.rowTitle0.weight)
                            compare(String(titleItem.color), drawn.rowTitle0.fg)
                            verify(!titleItem.truncated, state + " rowTitle0: clipped")
                        } else {
                            check(titleItem, "rowTitle" + r)
                        }
                    }
                    if (drawn["rowMeta" + r]) {
                        const metaItem = findByName(del.rowItem, "aiHistoryRowMeta")
                        if (d.of === "history-search" && r === 0) {
                            const expectedW = drawnPanel.width - 2 * sharedTheme.pad - sharedTheme.gutter - 16
                            const mRect = metaItem.mapToItem(drawnPanel, 0, 0, metaItem.width, metaItem.height)
                            verify(metaItem.visible && metaItem.opacity === 1, state + " rowMeta0: not visible")
                            compare(mRect.x, drawn.rowMeta0.x)
                            compare(mRect.y, drawn.rowMeta0.y)
                            compare(mRect.width, expectedW)
                            compare(mRect.height, drawn.rowMeta0.h)
                            compare(metaItem.text, drawn.rowMeta0.text)
                            compare(metaItem.font.pixelSize, drawn.rowMeta0.size)
                            compare(metaItem.font.weight, drawn.rowMeta0.weight)
                            compare(String(metaItem.color), drawn.rowMeta0.fg)
                            verify(!metaItem.truncated, state + " rowMeta0: clipped")
                        } else {
                            check(metaItem, "rowMeta" + r)
                        }
                    }
                    if (drawn["rowPin" + r]) {
                        const pinWrap = findByName(del.rowItem, "aiHistoryRowPin")
                        check(pinWrap, "rowPin" + r)
                        checkGlyph(findGlyphIn(pinWrap), "pin", drawn["rowPin" + r].fg, state + " rowPin" + r)
                    }
                    if (drawn["rowMark" + r]) {
                        const markGlyph = findByName(del.rowItem, "aiHistoryRowMark")
                        check(markGlyph, "rowMark" + r)
                        checkGlyph(markGlyph, "check", drawn["rowMark" + r].fg, state + " rowMark" + r)
                    }
                    if (drawn["rowMore" + r]) {
                        const moreBtn = del.rowItem.moreButton
                        check(moreBtn, "rowMore" + r)
                        checkGlyph(findGlyphIn(moreBtn), "more", drawn["rowMore" + r].fg, state + " rowMore" + r)
                    }
                }

                if (drawn.thumb)
                    check(findByName(body, "aiScrollThumb"), "thumb")
            }

            if (d.of === "history-menu") {
                const menu = page.historyMenuItem
                verify(menu !== null && menu.opened, state + ": history menu not open")
                check(menu, "menu")
                const mRows = findMenuRows(menu)
                compare(mRows.length, 4)
                const menuNames = ["checkboxOn", "archive", "download", "trash"]
                // Not opened by key: no row is marked, as drawn.
                compare(menu.current, -1)
                compare(drawing.differences(mRows[0], state, "menuRow0"), "")
                for (let i = 0; i < 4; ++i) {
                    check(mRows[i], "menuRow" + i)
                    const g = findGlyphIn(mRows[i])
                    check(g, "menuIcon" + i)
                    checkGlyph(g, menuNames[i], drawn["menuIcon" + i].fg, state + " menuIcon" + i)
                }
                const rules = findMenuRules(menu)
                compare(rules.length, 1)
                check(rules[0], "menuRule")
                // Menu sits 4 px below the header's more anchor.
                fuzzyCompare(menu.y - (moreAnchor.y + moreAnchor.height), 4, 0.5, state + " menu gap")
            }

            if (d.of === "archive-menu") {
                const menu = page.rowMenuItem
                verify(menu !== null && menu.opened, state + ": row menu not open")
                check(menu, "rowMenu")
                const mRows = findMenuRows(menu)
                compare(mRows.length, 4)
                const menuNames = ["pencil", "unarchive", "download", "trash"]
                // Not opened by key: no row is marked, as drawn.
                compare(menu.current, -1)
                compare(drawing.differences(mRows[0], state, "menuRow0"), "")
                for (let i = 0; i < 4; ++i) {
                    check(mRows[i], "menuRow" + i)
                    const g = findGlyphIn(mRows[i])
                    check(g, "menuIcon" + i)
                    checkGlyph(g, menuNames[i], drawn["menuIcon" + i].fg, state + " menuIcon" + i)
                }
                const rules = findMenuRules(menu)
                compare(rules.length, 1)
                check(rules[0], "menuRule")
                const row0 = listView.itemAtIndex(0)
                const moreBtn = row0.rowItem.moreButton
                const morePos = moreBtn.mapToItem(drawnPanel, 0, 0)
                fuzzyCompare(menu.y - (morePos.y + moreBtn.height), 4, 0.5, state + " rowMenu gap")
            }

            verify(found.length === 0, found.join("\n"))
        }

        function test_scroll_loads_next_page_and_keeps_position() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            verify(listView !== null)

            // 200 distinct conversations; page boundaries repeat one row to test ruling O.
            const all = []
            for (let i = 0; i < 200; ++i)
                all.push(makeRow(hexId(1000 + i), "Cuộc " + i, "Hydrogen", "10:00", "2026-11", false, ""))

            const servePage = (cursor, withDuplicateFromPrev) => {
                const start = cursor === "" ? 0 : Number(cursor.slice(1))
                const slice = all.slice(start, start + 50)
                if (withDuplicateFromPrev && start > 0)
                    slice.unshift(all[start - 1])
                const next = start + 50 < all.length ? ("c" + (start + 50)) : ""
                return { Rows: slice, Next: next, Archived: 0, Total: all.length, Rev: 1 }
            }

            const captureAnchor = () => {
                for (let i = 0; i < listView.count; ++i) {
                    const del = listView.itemAtIndex(i)
                    if (!del)
                        continue
                    const pt = del.rowItem.mapToItem(listView, 0, 0)
                    if (pt.y + del.rowItem.height > 0 && pt.y < listView.height)
                        return { id: del.rowItem.chatId, y: pt.y }
                }
                fail("no visible anchor row")
            }

            const yOfChatId = id => {
                for (let i = 0; i < listView.count; ++i) {
                    const del = listView.itemAtIndex(i)
                    if (del && del.rowItem.chatId === id)
                        return del.rowItem.mapToItem(listView, 0, 0).y
                }
                return NaN
            }

            const checkOrder = count => {
                compare(page.rowCount, count)
                const model = listView.model
                for (let i = 0; i < count; ++i)
                    compare(model.get(i).chatId, all[i].ID, "order mismatch at " + i)
            }

            // Page 1 (0..49).
            page.refresh()
            compare(tc.requests.length, 1)
            let q = parseHistoryVerb(tc.requests[0])
            compare(q.Cursor, "")
            sendReply(page, tc.requests[0], servePage("", false), "")
            waitForPolish(drawnPanel)
            checkOrder(50)

            // Scroll near bottom -> page 2 requested ONCE even across extra scroll steps.
            tc.requests = []
            listView.contentY = listView.originY + listView.contentHeight - listView.height - 20
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height - 10
            waitForPolish(drawnPanel)
            tryVerify(() => tc.requests.length === 1, 500, "scrolling down did not request page 2")
            compare(tc.requests.length, 1)
            q = parseHistoryVerb(tc.requests[0])
            compare(q.Cursor, "c50")
            const anchor12 = captureAnchor()
            sendReply(page, tc.requests[0], servePage("c50", true), "")
            waitForPolish(drawnPanel)
            checkOrder(100)
            fuzzyCompare(yOfChatId(anchor12.id), anchor12.y, 1, "anchor shifted after page 2")

            // Page 3 (150 rows total, duplicate dropped, no eviction).
            tc.requests = []
            listView.contentY = listView.originY + listView.contentHeight - listView.height - 20
            waitForPolish(drawnPanel)
            tryVerify(() => tc.requests.length === 1, 500, "scrolling down did not request page 3")
            q = parseHistoryVerb(tc.requests[0])
            compare(q.Cursor, "c100")
            const anchor23 = captureAnchor()
            sendReply(page, tc.requests[0], servePage("c100", true), "")
            waitForPolish(drawnPanel)
            checkOrder(150)
            fuzzyCompare(yOfChatId(anchor23.id), anchor23.y, 1, "anchor shifted after page 3")

            // Page 4 (200 rows total, Next empty, nothing evicted).
            tc.requests = []
            listView.contentY = listView.originY + listView.contentHeight - listView.height - 20
            waitForPolish(drawnPanel)
            tryVerify(() => tc.requests.length === 1, 500, "scrolling down did not request page 4")
            q = parseHistoryVerb(tc.requests[0])
            compare(q.Cursor, "c150")
            const anchor34 = captureAnchor()
            sendReply(page, tc.requests[0], servePage("c150", false), "")
            waitForPolish(drawnPanel)
            checkOrder(200)
            fuzzyCompare(yOfChatId(anchor34.id), anchor34.y, 1, "anchor shifted after page 4")

            // Empty Next is the end: scrolling to bottom sends no request.
            tc.requests = []
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            waitForPolish(drawnPanel)
            wait(50)
            compare(tc.requests.length, 0)

            // Scrolling back near top never sends a prev request (no eviction).
            listView.contentY = listView.originY + 20
            waitForPolish(drawnPanel)
            wait(50)
            compare(tc.requests.length, 0)
            verify(!isNaN(yOfChatId(hexId(1000))), "row 0 must stay loaded without eviction")

            // Move to middle, then bump rev -> reloads all 200 rows from start, replaces in one step.
            listView.positionViewAtIndex(120, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            const anchorRev = captureAnchor()
            tc.requests = []
            page.rev = 2
            for (let p = 0; p < 4; ++p) {
                tryVerify(() => tc.requests.length === p + 1, 500, "rev reload did not request page " + (p + 1))
                const rq = parseHistoryVerb(tc.requests[p])
                compare(rq.Cursor, p === 0 ? "" : ("c" + (p * 50)))
                // Old rows stay visible until the final page of the collection arrives.
                if (p < 3) {
                    const partial = servePage(rq.Cursor, false)
                    partial.Rev = 2
                    partial.Rows = partial.Rows.map(r => makeRow(r.ID, "Mới " + r.Title, r.Model, r.Time, r.Group, r.Pinned, r.State))
                    sendReply(page, tc.requests[p], partial, "")
                    waitForPolish(drawnPanel)
                    compare(page.rowCount, 200)
                    compare(listView.model.get(120).title, "Cuộc 120")
                } else {
                    const last = servePage(rq.Cursor, false)
                    last.Rev = 2
                    last.Rows = last.Rows.map(r => makeRow(r.ID, "Mới " + r.Title, r.Model, r.Time, r.Group, r.Pinned, r.State))
                    sendReply(page, tc.requests[p], last, "")
                }
            }
            waitForPolish(drawnPanel)
            checkOrder(200)
            compare(listView.model.get(120).title, "Mới Cuộc 120")
            fuzzyCompare(yOfChatId(anchorRev.id), anchorRev.y, 1, "anchor shifted after rev reload")

            // No polling of its own.
            tc.requests = []
            wait(400)
            compare(tc.requests.length, 0)
        }

        function test_search_waits_150ms_and_ignores_late_replies() {
            const page = loadPage(false, "366", { rev: 1 })
            const searchInput = findByName(page, "aiHistorySearchInput")
            verify(searchInput !== null)

            // Finish initial load.
            page.refresh()
            compare(tc.requests.length, 1)
            const initialVerb = tc.requests[0]
            sendReply(page, initialVerb, {
                Rows: [makeRow(hexId(1), "Ban đầu", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 1)

            // Rapid typing resets the 150 ms timer each time.
            tc.requests = []
            searchInput.text = "a"
            wait(80)
            compare(tc.requests.length, 0)
            searchInput.text = "ab"
            wait(80)
            compare(tc.requests.length, 0)
            searchInput.text = "abc"
            wait(80)
            compare(tc.requests.length, 0)
            tryVerify(() => tc.requests.length === 1, 400, "debounced search did not fire")
            const verbAbc = tc.requests[0]
            compare(parseHistoryVerb(verbAbc).Search, "abc")
            compare(parseHistoryVerb(verbAbc).Archived, false)
            compare(parseHistoryVerb(verbAbc).Cursor, "")

            // While abc is in flight, abcd then abcde only queue one waiting request (abcde replaces abcd).
            searchInput.text = "abcd"
            tryCompare(page, "query", "abcd", 1000)
            compare(tc.requests.length, 1)
            searchInput.text = "abcde"
            tryCompare(page, "query", "abcde", 1000)
            compare(tc.requests.length, 1)

            // Late reply for abc changes nothing and immediately dispatches abcde (never abcd).
            sendReply(page, verbAbc, {
                Rows: [makeRow(hexId(2), "Cũ abc", "Hydrogen", "10:01", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(tc.requests.length, 2)
            const verbAbcde = tc.requests[1]
            compare(parseHistoryVerb(verbAbcde).Search, "abcde")
            // Row from stale abc reply must not be shown.
            compare(page.rowCount, 1)
            compare(findByName(page, "aiHistoryList").itemAtIndex(0).rowItem.title, "Ban đầu")

            // Current reply for abcde applies.
            sendReply(page, verbAbcde, {
                Rows: [makeRow(hexId(3), "Đúng abcde", "Hydrogen", "10:02", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 1)
            compare(findByName(page, "aiHistoryList").itemAtIndex(0).rowItem.title, "Đúng abcde")

            // Replayed old reply after current reply is also ignored.
            sendReply(page, verbAbc, {
                Rows: [makeRow(hexId(4), "Sai lặp", "Hydrogen", "10:03", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(findByName(page, "aiHistoryList").itemAtIndex(0).rowItem.title, "Đúng abcde")

            // Switching to archived while a search is in flight ignores the non-archived reply.
            tc.requests = []
            searchInput.text = "z"
            tryVerify(() => tc.requests.length === 1, 400)
            const verbZ = tc.requests[0]
            page.setArchived(true)
            // Still only one in flight.
            compare(tc.requests.length, 1)
            sendReply(page, verbZ, {
                Rows: [makeRow(hexId(5), "Không lưu trữ", "Hydrogen", "10:04", "today", false, "")],
                Next: "",
                Archived: 1,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(tc.requests.length, 2)
            compare(parseHistoryVerb(tc.requests[1]).Archived, true)
            compare(parseHistoryVerb(tc.requests[1]).Search, "")
            sendReply(page, tc.requests[1], {
                Rows: [makeRow(hexId(6), "Đã lưu trữ Z", "Hydrogen", "10:05", "week", false, "")],
                Next: "",
                Archived: 1,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(findByName(page, "aiHistoryList").itemAtIndex(0).rowItem.title, "Đã lưu trữ Z")
        }

        function test_100_open_close_leave_no_objects() {
            const host = createTemporaryObject(hostComponent, scene, {})
            verify(host !== null)
            const startChildren = host.children.length
            const startData = host.data.length
            tc.destroyedCount = 0

            for (let i = 0; i < 100; ++i) {
                const page = historyComponent.createObject(host, {
                    x: 12,
                    y: 52,
                    width: 342,
                    height: 298,
                    theme: sharedTheme,
                    wide: false,
                    panel: host,
                    historyMenuAnchor: moreAnchor,
                    rev: 1,
                    access: "open",
                    phase: "ready"
                })
                verify(page !== null)
                page.Component.onDestruction.connect(() => { tc.destroyedCount += 1 })
                let lastSerial = 0
                page.request.connect((serial, verb) => { lastSerial = serial })
                page.refresh()
                if (lastSerial > 0) {
                    page.reply(lastSerial, {
                        Rows: [makeRow(hexId(1), "Mẫu " + i, "Hydrogen", "10:00", "today", false, "")],
                        Next: "",
                        Archived: 0,
                        Total: 1,
                        Rev: 1
                    }, "")
                }
                if (i % 10 === 0) {
                    page.openHistoryMenu(moreAnchor)
                    waitForPolish(host)
                    page.closeMenus()
                }
                page.destroy()
            }

            wait(0)
            gc()
            wait(0)
            gc()

            compare(tc.destroyedCount, 100)
            compare(host.children.length, startChildren)
            compare(host.data.length, startData)
        }

        function test_row_menu_actions_carry_target_and_follow_updates() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: hexId(1), liveChat: hexId(2) })
            const listView = findByName(page, "aiHistoryList")
            const events = []
            let no = 0
            page.pinRequested.connect((id, on, n) => { no = n; events.push(["pin", id, on]) })
            page.renameRequested.connect((id, title, n) => { no = n; events.push(["rename", id, title]) })
            page.archiveRequested.connect((id, on, n) => { no = n; events.push(["archive", id, on]) })
            page.deleteRequested.connect((id, n) => { no = n; events.push(["delete", id]) })
            page.downloadRequested.connect(id => events.push(["download", id]))

            page.refresh()
            sendReply(page, tc.requests[0], {
                Rows: [
                    makeRow(hexId(1), "Hàng một", "Hydrogen", "10:00", "today", false, "current"),
                    makeRow(hexId(2), "Hàng hai", "Hydrogen", "10:01", "today", true, "live")
                ],
                Next: "",
                Archived: 0,
                Total: 2,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)

            const clickEntry = label => {
                const rows = findMenuRows(page.rowMenuItem)
                for (let i = 0; i < rows.length; ++i) {
                    if (rows[i].text === label) {
                        rows[i].clicked()
                        return
                    }
                }
                fail("menu entry not found: " + label)
            }

            const openRow = idx => {
                const del = listView.itemAtIndex(idx)
                verify(del !== null)
                hoverRow(del.rowItem)
                del.rowItem.moreClicked(del.rowItem.moreButton)
                waitForPolish(drawnPanel)
                verify(page.rowMenuOpen)
            }

            // Pin, rename (inline), archive, download, delete (inline confirm) must carry row 1's ID, title, and pinned state.
            const checks = [
                ["Ghim", ["pin", hexId(1), true]],
                ["Đổi tên", ["rename", hexId(1), "Hàng một"]],
                ["Lưu trữ", ["archive", hexId(1), true]],
                ["Tải xuống…", ["download", hexId(1)]],
                ["Xóa…", ["delete", hexId(1)]]
            ]
            for (const c of checks) {
                events.length = 0
                openRow(0)
                clickEntry(c[0])
                if (c[0] === "Đổi tên") {
                    compare(page.editingRowId, hexId(1), "Đổi tên must open inline rename")
                    compare(events.length, 0, "Đổi tên must not emit before confirming")
                    page.commitRename()
                } else if (c[0] === "Xóa…") {
                    compare(page.confirmRowId, hexId(1), "Xóa… must open inline confirmation")
                    compare(events.length, 0, "Xóa… must not emit before confirming")
                    page.confirmDelete()
                }
                compare(events.length, 1, c[0] + ": expected 1 signal")
                compare(JSON.stringify(events[0]), JSON.stringify(c[1]), c[0] + ": wrong payload")
                // Acknowledge each mutating action so the one-action-per-row lock clears.
                if (c[0] === "Ghim")
                    page.actionSucceeded('chat-pin:{"ID":"' + hexId(1) + '","On":true,"No":' + no + '}', 1, 2)
                else if (c[0] === "Đổi tên")
                    page.actionSucceeded('chat-rename:{"ID":"' + hexId(1) + '","Title":"Hàng một","No":' + no + '}', 1, 2)
                else if (c[0] === "Lưu trữ") {
                    page.actionSucceeded('chat-archive:{"IDs":["' + hexId(1) + '"],"On":true,"No":' + no + '}', 1, 2)
                    page.clearUndo()
                } else if (c[0] === "Xóa…")
                    page.actionSucceeded('chat-delete:{"IDs":["' + hexId(1) + '"],"No":' + no + '}', 1, 2)
                page.cancelRename()
                page.cancelDelete()
            }

            // Opening menu for row 2 while row 1's menu is open closes and reopens cleanly.
            let showCount = 0
            page.rowMenuItem.aboutToShow.connect(() => { showCount += 1 })
            openRow(0)
            const beforeSwitch = showCount
            const del1 = listView.itemAtIndex(1)
            page.openRowMenu(del1.rowItem.moreButton, hexId(2), "Hàng hai", true, true)
            waitForPolish(drawnPanel)
            verify(showCount > beforeSwitch, "switching rowMenu to another row skipped onAboutToShow")
            compare(findMenuRows(page.rowMenuItem)[0].text, "Bỏ ghim")
            events.length = 0
            clickEntry("Đổi tên")
            compare(page.editingRowId, hexId(2))
            page.commitRename()
            compare(JSON.stringify(events[0]), JSON.stringify(["rename", hexId(2), "Hàng hai"]))
            page.cancelRename()

            // Row update while menu is open refreshes menuRowTitle/Pinned/Live.
            openRow(0)
            tc.requests = []
            page.rev = 2
            sendReply(page, tc.requests[0], {
                Rows: [
                    makeRow(hexId(1), "Tên mới", "Hydrogen", "10:00", "pinned", true, "current"),
                    makeRow(hexId(2), "Hàng hai", "Hydrogen", "10:01", "today", false, "")
                ],
                Next: "",
                Archived: 0,
                Total: 2,
                Rev: 2
            }, "")
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen)
            compare(findMenuRows(page.rowMenuItem)[0].text, "Bỏ ghim")
            events.length = 0
            clickEntry("Đổi tên")
            compare(page.editingRowId, hexId(1))
            page.commitRename()
            compare(JSON.stringify(events[0]), JSON.stringify(["rename", hexId(1), "Tên mới"]))
            page.cancelRename()

            // liveChat set while the menu is open only disables entries (ruling VVVV); the
            // note comes with the next opening.
            openRow(0)
            page.liveChat = hexId(1)
            waitForPolish(drawnPanel)
            compare(findMenuRows(page.rowMenuItem).filter(e => e.Accessible.name === "Lưu trữ")[0].enabled, false)
            verify(findText(page.rowMenuItem.contentItem, "Dừng câu trả lời trước.") === null,
                   "a note came under the pointer")
            page.closeMenus()
            openRow(0)
            verify(findText(page.rowMenuItem.contentItem, "Dừng câu trả lời trước.") !== null,
                   "the next opening has no reason for archive being off")
            page.closeMenus()

            // Clearing viewedChat and liveChat clears row flags immediately without a reload.
            const r0 = listView.itemAtIndex(0).rowItem
            verify(r0.isCurrent)
            verify(r0.isLive)
            page.viewedChat = ""
            page.liveChat = ""
            waitForPolish(drawnPanel)
            verify(!r0.isCurrent, "isCurrent stayed true after viewedChat cleared")
            verify(!r0.isLive, "isLive stayed true after liveChat cleared")
        }

        function test_rev_reload_and_autofill_edge_cases() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            verify(listView !== null)

            // 1. Auto-fill viewport when loaded rows don't fill it and Next is non-empty.
            page.refresh()
            sendReply(page, tc.requests[0], {
                Rows: [makeRow(hexId(1), "Một", "Hydrogen", "10:00", "today", false, ""),
                       makeRow(hexId(2), "Hai", "Hydrogen", "09:59", "today", false, "")],
                Next: "c2",
                Archived: 0,
                Total: 4,
                Rev: 1
            }, "")
            tryVerify(() => tc.requests.length === 2, 500, "short page with Next did not auto-load next page")
            compare(parseHistoryVerb(tc.requests[1]).Cursor, "c2")

            // 2. A page that brings nothing new must not trigger endless requests.
            sendReply(page, tc.requests[1], {
                Rows: [makeRow(hexId(1), "Một", "Hydrogen", "10:00", "today", false, "")],
                Next: "c4",
                Archived: 0,
                Total: 4,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            wait(100)
            compare(tc.requests.length, 2, "unproductive page caused repeated requests")

            // 3. Load 20 rows, scroll 40 px so row0 is partially off-screen, delete row0 on rev reload.
            tc.requests = []
            const twenty = []
            for (let i = 0; i < 20; ++i)
                twenty.push(makeRow(hexId(100 + i), "Hàng " + i, "Hydrogen", "10:00", "2026-11", false, ""))
            page.rev = 2
            compare(tc.requests.length, 1)
            sendReply(page, tc.requests[0], { Rows: twenty, Next: "", Archived: 0, Total: 20, Rev: 2 }, "")
            waitForPolish(drawnPanel)

            listView.contentY = listView.originY + 40
            waitForPolish(drawnPanel)
            const row1Before = listView.itemAtIndex(1).rowItem.mapToItem(listView, 0, 0).y
            tc.requests = []
            page.rev = 3
            sendReply(page, tc.requests[0], { Rows: twenty.slice(1), Next: "", Archived: 0, Total: 19, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            const minY = listView.originY
            const maxY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
            verify(listView.contentY >= minY - 0.5 && listView.contentY <= maxY + 0.5,
                   "contentY not clamped after deleting row0: " + listView.contentY)
            const row1After = listView.itemAtIndex(0).rowItem.mapToItem(listView, 0, 0).y
            verify(row1After >= 0 && row1After <= 40,
                   "row1 jumped/clipped after deleting row0: before=" + row1Before + " after=" + row1After)
            // First row's heading must remain unclipped at the top.
            const g0 = listView.itemAtIndex(0).groupItem
            verify(g0.visible && g0.mapToItem(listView, 0, 0).y >= 0,
                   "surviving row heading clipped after deleting row0")

            // 4. Shrinking list below previous contentY clamps contentY.
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            waitForPolish(drawnPanel)
            tc.requests = []
            page.rev = 4
            sendReply(page, tc.requests[0], { Rows: twenty.slice(0, 2), Next: "", Archived: 0, Total: 2, Rev: 4 }, "")
            waitForPolish(drawnPanel)
            compare(listView.contentY, listView.originY)

            // 5. Newer rev during multi-page refresh starts over and keeps old rows visible until done.
            const hundred = []
            for (let i = 0; i < 100; ++i)
                hundred.push(makeRow(hexId(200 + i), "Cũ " + i, "Hydrogen", "10:00", "2026-11", false, ""))
            tc.requests = []
            page.rev = 5
            sendReply(page, tc.requests[0], { Rows: hundred.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 5 }, "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height - 10
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], { Rows: hundred.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 5 }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 100)

            tc.requests = []
            page.rev = 6
            compare(tc.requests.length, 1)
            const rev6p1 = tc.requests[0]
            page.rev = 7
            sendReply(page, rev6p1, { Rows: hundred.slice(0, 50).map(r => makeRow(r.ID, "V6 " + r.Title, r.Model, r.Time, r.Group, r.Pinned, r.State)), Next: "c50", Archived: 0, Total: 100, Rev: 6 }, "")
            waitForPolish(drawnPanel)
            compare(tc.requests.length, 2)
            compare(parseHistoryVerb(tc.requests[1]).Cursor, "")
            compare(listView.model.get(0).title, "Cũ 0")
            sendReply(page, tc.requests[1], { Rows: hundred.slice(0, 50).map(r => makeRow(r.ID, "V7 " + r.Title, r.Model, r.Time, r.Group, r.Pinned, r.State)), Next: "c50", Archived: 0, Total: 100, Rev: 7 }, "")
            waitForPolish(drawnPanel)
            compare(listView.model.get(0).title, "Cũ 0")
            compare(tc.requests.length, 3)
            compare(parseHistoryVerb(tc.requests[2]).Cursor, "c50")
            sendReply(page, tc.requests[2], { Rows: hundred.slice(50, 100).map(r => makeRow(r.ID, "V7 " + r.Title, r.Model, r.Time, r.Group, r.Pinned, r.State)), Next: "", Archived: 0, Total: 100, Rev: 7 }, "")
            waitForPolish(drawnPanel)
            compare(listView.model.get(0).title, "V7 Cũ 0")

            // 6. Search or archive during rev collection starts over and keeps old rows visible.
            tc.requests = []
            page.rev = 8
            const rev8p1 = tc.requests[0]
            page.setArchived(true)
            sendReply(page, rev8p1, { Rows: hundred.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 8 }, "")
            waitForPolish(drawnPanel)
            compare(tc.requests.length, 2)
            compare(parseHistoryVerb(tc.requests[1]).Archived, true)
            compare(listView.model.get(0).title, "V7 Cũ 0")
            sendReply(page, tc.requests[1], { Rows: [makeRow(hexId(900), "Lưu trữ", "Hydrogen", "10:00", "week", false, "")], Next: "", Archived: 1, Total: 101, Rev: 8 }, "")
            waitForPolish(drawnPanel)
            compare(listView.model.get(0).title, "Lưu trữ")
        }

        function test_empty_archive_hides_new_chat_and_menu_closes() {
            // Empty archive hides "Bắt đầu cuộc mới" (Ruling VV).
            const emptyArch = loadPage(false, "366", { rev: 1, archived: true })
            emptyArch.refresh()
            sendReply(emptyArch, tc.requests[0], { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            verify(findByName(emptyArch, "aiHistoryCenterTitle").visible)
            verify(!findByName(emptyArch, "aiHistoryNewChatAction").visible,
                   "empty archive must hide new chat button")

            // Menu key + Esc restores visible focus to moreBtn (Finding 6).
            const page = loadPage(false, "366", { rev: 1, viewedChat: "", liveChat: hexId(11) })
            const listView = findByName(page, "aiHistoryList")
            const rows = []
            for (let i = 0; i < 20; ++i)
                rows.push(makeRow(hexId(10 + i), "Hàng " + i, i === 1 ? "VeryLongModelNameThatMustClipCleanlyWithoutOverflow" : "Hydrogen", "10:00", "2026-11", i === 0, i === 1 ? "live" : ""))
            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            const row0 = listView.itemAtIndex(0).rowItem
            row0.forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(drawnPanel)
            keyClick(Qt.Key_Menu)
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen, "Menu key did not open rowMenu")
            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "Esc did not close rowMenu")
            verify(row0.moreButton.visible, "moreBtn hidden after Esc from rowMenu")
            verify(row0.moreButton.activeFocus, "moreBtn lost activeFocus after Esc")
            verify(row0.moreButton.visualFocus, "moreBtn lost visualFocus after Esc")

            // Accessible.name omits time when isLive; pin wrapper is Accessible.ignored.
            const pinWrap = findByName(row0, "aiHistoryRowPin")
            verify(pinWrap.Accessible.ignored, "aiHistoryRowPin should be Accessible.ignored")
            const row1 = listView.itemAtIndex(1).rowItem
            verify(row1.Accessible.name.indexOf("10:00") < 0,
                   "live row Accessible.name should omit timeText: " + row1.Accessible.name)
            const liveLabel = findByName(row1, "aiHistoryRowLive")
            verify(liveLabel !== null && liveLabel.parent.clip, "liveMeta must clip long model names")
            const rightSide = findByName(row1, "aiHistoryRowMore").parent
            verify(liveLabel.parent.width <= (rightSide.visible ? rightSide.x : row1.contentItem.width),
                   "liveMeta overlaps right icons")

            // Menus close on scroll, hide, canQuery=false, row disappearing, and error (Finding 7).
            const openR0Menu = () => {
                mouseMove(scene, 0, 0)
                waitForPolish(drawnPanel)
                hoverRow(listView.itemAtIndex(0).rowItem)
                listView.itemAtIndex(0).rowItem.moreClicked(listView.itemAtIndex(0).rowItem.moreButton)
                waitForPolish(drawnPanel)
                verify(page.rowMenuOpen)
            }
            openR0Menu()
            listView.contentY = listView.originY + 20
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "rowMenu stayed open after user scroll")
            listView.contentY = listView.originY
            waitForPolish(drawnPanel)

            openR0Menu()
            tc.requests = []
            page.visible = false
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "rowMenu stayed open when page hidden")
            compare(page.rowCount, 0, "rows were not cleared when hidden")
            wait(1)
            page.visible = true
            tryVerify(() => tc.requests.length === 1, 500)
            sendReply(page, tc.requests[0], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            page.openHistoryMenu(moreAnchor)
            waitForPolish(drawnPanel)
            verify(page.historyMenuOpen)
            tc.requests = []
            page.phase = "login"
            waitForPolish(drawnPanel)
            verify(!page.historyMenuOpen, "historyMenu stayed open when canQuery became false")
            compare(page.rowCount, 0, "rows were not cleared on sign-out")
            wait(1)
            page.phase = "ready"
            tryVerify(() => tc.requests.length === 1, 500)
            sendReply(page, tc.requests[0], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            openR0Menu()
            tc.requests = []
            page.rev = 2
            sendReply(page, tc.requests[0], { Rows: rows.slice(1), Next: "", Archived: 0, Total: 19, Rev: 2 }, "")
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "rowMenu stayed open when row disappeared")

            page.openHistoryMenu(moreAnchor)
            waitForPolish(drawnPanel)
            verify(page.historyMenuOpen)
            tc.requests = []
            page.rev = 3
            sendReply(page, tc.requests[0], null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            verify(!page.historyMenuOpen, "historyMenu stayed open on error")

            // clearBtn activates on Return and Enter keys (Finding 11a).
            page.retry()
            sendReply(page, tc.requests[tc.requests.length - 1], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            const searchInput = findByName(page, "aiHistorySearchInput")
            const clearBtn = findByName(page, "aiHistorySearchClear")
            searchInput.text = "abc"
            waitForPolish(drawnPanel)
            clearBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            waitForPolish(drawnPanel)
            compare(searchInput.text, "", "clearBtn did not activate on Return")
            searchInput.text = "def"
            waitForPolish(drawnPanel)
            clearBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Enter)
            waitForPolish(drawnPanel)
            compare(searchInput.text, "", "clearBtn did not activate on Enter")
        }

        function test_search_utf8_cap_state_and_esc_order() {
            const page = loadPage(false, "366", { rev: 1 })
            const searchInput = findByName(page, "aiHistorySearchInput")
            let closedCount = 0
            page.close.connect(() => { closedCount += 1 })

            page.refresh()
            sendReply(page, tc.requests[0], {
                Rows: [makeRow(hexId(1), "Hàng 1", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)

            // 1. Vietnamese text > 1024 UTF-8 bytes and NUL are stripped and capped on char border.
            tc.requests = []
            const vnLong = "a\u0000" + "ế".repeat(350) // 1 + 1050 bytes
            searchInput.text = vnLong
            tryVerify(() => tc.requests.length === 1, 400)
            const sentVn = parseHistoryVerb(tc.requests[0]).Search
            verify(sentVn.indexOf("\u0000") < 0, "NUL leaked into Search")
            const vnBytes = utf8ByteLength(sentVn)
            verify(vnBytes > 0 && vnBytes <= 1024, "UTF-8 bytes out of range: " + vnBytes)
            compare(vnBytes, 1024) // 1 + 341 * 3 = 1024
            sendReply(page, tc.requests[0], { Rows: [], Next: "", Archived: 0, Total: 1, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // Surrogate pair crossing byte 1024 is not split.
            tc.requests = []
            const emojiLong = "a".repeat(1022) + "😀"
            searchInput.text = emojiLong
            tryVerify(() => tc.requests.length === 1, 400)
            const sentEmoji = parseHistoryVerb(tc.requests[0]).Search
            const emojiBytes = utf8ByteLength(sentEmoji)
            verify(emojiBytes === 1022, "surrogate pair split or wrong cap: " + emojiBytes)
            sendReply(page, tc.requests[0], { Rows: [], Next: "", Archived: 0, Total: 1, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // 2. Clearing search from no-results does not flash empty/new-chat before reply arrives.
            tc.requests = []
            page.clearSearch()
            waitForPolish(drawnPanel)
            verify(findByName(page, "aiHistoryCenterText").visible,
                   "clearing from no-results flashed away from no-results before reply")
            verify(!findByName(page, "aiHistoryCenterTitle").visible,
                   "clearing from no-results flashed empty title before reply")
            verify(!findByName(page, "aiHistoryNewChatAction").visible,
                   "clearing from no-results flashed new-chat button before reply")
            tryVerify(() => tc.requests.length === 1, 400)
            sendReply(page, tc.requests[0], {
                Rows: [makeRow(hexId(1), "Hàng 1", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)

            // 3. After a search error, editing or clearing search hides errorStrip immediately.
            tc.requests = []
            searchInput.text = "loi"
            tryVerify(() => tc.requests.length === 1, 400)
            sendReply(page, tc.requests[0], null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            verify(findByName(page, "aiHistoryError").visible)
            page.clearSearch()
            waitForPolish(drawnPanel)
            verify(!findByName(page, "aiHistoryError").visible,
                   "errorStrip stayed visible after clearing search")
            sendReply(page, tc.requests[tc.requests.length - 1], { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // 4. External archived property write triggers reload.
            tc.requests = []
            page.archived = true
            tryVerify(() => tc.requests.length === 1, 400, "external archived change did not reload")
            compare(parseHistoryVerb(tc.requests[0]).Archived, true)
            sendReply(page, tc.requests[0], { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // 5. Esc order: menu -> search text -> archive -> page.
            page.openHistoryMenu(moreAnchor)
            waitForPolish(drawnPanel)
            verify(page.historyMenuOpen)
            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            verify(!page.historyMenuOpen)
            verify(page.archived)
            compare(closedCount, 0)

            searchInput.forceActiveFocus(Qt.TabFocusReason)
            searchInput.text = "tim"
            waitForPolish(drawnPanel)
            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            compare(searchInput.text, "")
            verify(page.archived, "Esc cleared archive instead of just search text")
            compare(closedCount, 0)

            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            verify(!page.archived, "Esc on empty search in archive did not exit archive")
            compare(closedCount, 0)

            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            compare(closedCount, 1, "Esc on empty search in main history did not close page")
        }

        function test_1000_rows_delegates_and_responsiveness() {
            const total = 1000
            const all = []
            for (let i = 0; i < total; ++i)
                all.push(makeRow(hexId(5000 + i), "Hội thoại dài " + i, "Hydrogen", "12:34", "2026-11", i === 0, ""))

            const tOpenStart = Date.now()
            const page = loadPage(false, "366", { rev: 1, viewedChat: hexId(5001) })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[tc.requests.length - 1], {
                Rows: all.slice(0, 50),
                Next: "c50",
                Archived: 0,
                Total: total,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            const openMs = Date.now() - tOpenStart

            const tLoadStart = Date.now()
            for (let p = 1; p < 20; ++p) {
                const start = p * 50
                const next = start + 50 < total ? ("c" + (start + 50)) : ""
                listView.contentY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
                waitForPolish(drawnPanel)
                sendReply(page, tc.requests[tc.requests.length - 1], {
                    Rows: all.slice(start, start + 50),
                    Next: next,
                    Archived: 0,
                    Total: total,
                    Rev: 1
                }, "")
            }
            waitForPolish(drawnPanel)
            const loadAllMs = Date.now() - tLoadStart

            compare(page.rowCount, 1000)
            const delegates = countDelegates(listView)
            const tScrollStart = Date.now()
            const maxY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
            for (let step = 0; step < 50; ++step) {
                listView.contentY = listView.originY + (maxY * step) / 49
                waitForPolish(drawnPanel)
            }
            const scrollMs = Date.now() - tScrollStart
            waitForPolish(drawnPanel)
            listView.forceLayout()
            const delegatesAfter = countDelegates(listView)
            const maxDelegates = Math.max(delegates, delegatesAfter)
            console.info("PERF 1000 rows: open=" + openMs + "ms, load20=" + loadAllMs + "ms, 50 scroll steps=" + scrollMs
                         + "ms, delegates=" + delegates + " (after scroll=" + delegatesAfter
                         + "), totalListHeight=" + page.totalListHeight + ", maxY=" + maxY)
            verify(maxDelegates <= 25, "too many live delegates for 1000 rows: " + maxDelegates)
            verify(openMs < 5000, "open took too long: " + openMs + "ms")
            verify(scrollMs < 5000, "50 scroll steps took too long: " + scrollMs + "ms")
            wait(20)
        }

        function makeManyRows(count, prefix, startNum) {
            const base = startNum || 1000
            const tag = prefix || "Cuộc "
            const out = []
            for (let i = 0; i < count; ++i)
                out.push(makeRow(hexId(base + i), tag + i, "Hydrogen", "10:00", "2026-11", false, ""))
            return out
        }

        function test_inactive_cancels_clears_and_reloads_fresh() {
            const rows = makeManyRows(100, "Cũ ", 2000)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            const searchInput = findByName(page, "aiHistorySearchInput")

            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], { Rows: rows.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 100)

            // 1. Sign out mid-refresh: no further requests, rows/search/menus cleared, late error ignored.
            searchInput.text = "tim"
            wait(200)
            const searchReq = tc.requests[tc.requests.length - 1]
            sendReply(page, searchReq, { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            page.openHistoryMenu(moreAnchor)
            waitForPolish(drawnPanel)

            tc.requests = []
            page.rev = 2
            compare(tc.requests.length, 1)
            const midReq = tc.requests[0]
            page.phase = "login"
            waitForPolish(drawnPanel)
            verify(!page.historyMenuOpen, "historyMenu stayed open on sign-out")
            compare(page.rowCount, 0, "rows were not cleared on sign-out")
            compare(searchInput.text, "", "search text was not cleared on sign-out")

            // Late error while signed out must be ignored and must not stick errorStrip on re-sign-in.
            sendReply(page, midReq, null, "com.macosglass.IslandAI1.Error.InvalidAction")
            waitForPolish(drawnPanel)
            compare(tc.requests.length, 1, "sign-out emitted extra history: request after late reply")

            // Rev bump while signed out emits nothing.
            tc.requests = []
            page.rev = 3
            wait(50)
            compare(tc.requests.length, 0, "rev bump while signed out emitted request")

            // Re-sign-in loads first page from the start without errorStrip.
            wait(1)
            page.phase = "ready"
            tryVerify(() => tc.requests.length === 1, 500, "re-sign-in did not reload")
            verify(!findByName(page, "aiHistoryError").visible, "re-sign-in stuck on errorStrip")
            compare(parseHistoryVerb(tc.requests[0]).Search, "")
            compare(parseHistoryVerb(tc.requests[0]).Cursor, "")
            const fresh = makeManyRows(20, "Mới ", 3000)
            sendReply(page, tc.requests[0], { Rows: fresh, Next: "", Archived: 0, Total: 20, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 20)
            compare(listView.model.get(0).title, "Mới 0")

            // 2. Sign out and back in at the SAME rev must not keep showing old rows.
            page.phase = "login"
            waitForPolish(drawnPanel)
            compare(page.rowCount, 0, "rows kept on sign-out at same rev")
            tc.requests = []
            wait(1)
            page.phase = "ready"
            tryVerify(() => tc.requests.length === 1, 500, "re-sign-in at same rev did not reload")
            sendReply(page, tc.requests[0], { Rows: makeManyRows(5, "Khác ", 4000), Next: "", Archived: 0, Total: 5, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 5)
            compare(listView.model.get(0).title, "Khác 0")

            // 3. Hide mid-refresh cancels refresh, clears rows, ignores rev bump, and reloads on show.
            tc.requests = []
            page.rev = 4
            const hideReq = tc.requests[0]
            page.visible = false
            waitForPolish(drawnPanel)
            compare(page.rowCount, 0, "rows were not cleared on hide")
            sendReply(page, hideReq, { Rows: makeManyRows(50, "Ẩn ", 5000), Next: "c50", Archived: 0, Total: 100, Rev: 4 }, "")
            wait(50)
            compare(tc.requests.length, 1, "hidden page continued fetching refresh pages")
            tc.requests = []
            page.rev = 5
            wait(50)
            compare(tc.requests.length, 0, "hidden page reloaded on rev bump")
            page.visible = true
            tryVerify(() => tc.requests.length === 1, 500, "showing page did not reload")
            compare(parseHistoryVerb(tc.requests[0]).Cursor, "")
        }

        function test_rev_during_switch_scroll_and_error_states() {
            const rows = makeManyRows(200, "Mục ", 6000)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            const searchInput = findByName(page, "aiHistorySearchInput")

            // Load 200 rows and scroll down to bottom area.
            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 200, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            for (let p = 1; p < 4; ++p) {
                listView.contentY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
                tryVerify(() => tc.requests.length === p + 1, 500)
                sendReply(page, tc.requests[p], {
                    Rows: rows.slice(p * 50, (p + 1) * 50),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 200,
                    Rev: 1
                }, "")
                waitForPolish(drawnPanel)
            }
            listView.positionViewAtIndex(150, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)

            // 1. Rev bump during archive switch must restart archive from page 1 at top (no multi-page hijack).
            const archRows = makeManyRows(200, "LT ", 7000)
            tc.requests = []
            page.setArchived(true)
            compare(tc.requests.length, 1)
            const archReq1 = tc.requests[0]
            page.rev = 2
            sendReply(page, archReq1, { Rows: archRows.slice(0, 50), Next: "a50", Archived: 200, Total: 400, Rev: 1 }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            compare(parseHistoryVerb(tc.requests[1]).Archived, true)
            compare(parseHistoryVerb(tc.requests[1]).Cursor, "")
            sendReply(page, tc.requests[1], { Rows: archRows.slice(0, 50), Next: "a50", Archived: 200, Total: 400, Rev: 2 }, "")
            waitForPolish(drawnPanel)
            wait(50)
            compare(tc.requests.length, 2, "rev bump during archive switch hijacked reset into multi-page refresh")
            compare(page.rowCount, 50)
            fuzzyCompare(listView.contentY, listView.originY, 1,
                         "archive switch after rev bump did not land at top: " + listView.contentY + " vs " + listView.originY)

            // 2. Rev bump during search restarts that search from page 1 without keepPlace.
            tc.requests = []
            page.setArchived(false)
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 200, Total: 400, Rev: 2 }, "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + 300
            waitForPolish(drawnPanel)
            tc.requests = []
            searchInput.text = "tim"
            tryVerify(() => tc.requests.length === 1, 500)
            const searchReq1 = tc.requests[0]
            page.rev = 3
            sendReply(page, searchReq1, { Rows: makeManyRows(60, "KQ ", 8000).slice(0, 50), Next: "s50", Archived: 200, Total: 400, Rev: 2 }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            compare(parseHistoryVerb(tc.requests[1]).Search, "tim")
            compare(parseHistoryVerb(tc.requests[1]).Cursor, "")
            sendReply(page, tc.requests[1], { Rows: makeManyRows(60, "KQ ", 8000).slice(0, 50), Next: "s50", Archived: 200, Total: 400, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            fuzzyCompare(listView.contentY, listView.originY, 1,
                         "search after rev bump did not land at top")

            // 3. Scrolling during multi-page rev reload keeps the NEW scroll position (read right before replacing).
            page.clearSearch()
            tryVerify(() => tc.requests.length === 3, 500)
            sendReply(page, tc.requests[2], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 200, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            for (let p = 1; p < 4; ++p) {
                listView.contentY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
                tryVerify(() => tc.requests.length === 3 + p, 500)
                sendReply(page, tc.requests[2 + p], {
                    Rows: rows.slice(p * 50, (p + 1) * 50),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 200,
                    Rev: 3
                }, "")
                waitForPolish(drawnPanel)
            }
            listView.positionViewAtIndex(10, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            tc.requests = []
            page.rev = 4
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 200, Rev: 4 }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            // User scrolls from idx 10 to idx 150 while refresh is in flight.
            listView.positionViewAtIndex(150, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            const idAt150 = rows[150].ID
            const yBefore = listView.itemAtIndex(150).rowItem.mapToItem(listView, 0, 0).y
            for (let p = 1; p < 4; ++p) {
                sendReply(page, tc.requests[p], {
                    Rows: rows.slice(p * 50, (p + 1) * 50),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 200,
                    Rev: 4
                }, "")
                waitForPolish(drawnPanel)
            }
            const del150 = listView.itemAtIndex(150)
            verify(del150 !== null && del150.rowItem.chatId === idAt150,
                   "scrolling during multi-page refresh snapped back away from row 150")
            fuzzyCompare(del150.rowItem.mapToItem(listView, 0, 0).y, yBefore, 1,
                         "row 150 shifted after multi-page refresh")

            // 4. Error in a further (next) page keeps loaded rows and offers retry for that page only.
            tc.requests = []
            page.rev = 5
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 200, Rev: 5 }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            // Complete refresh up to 200, then test fresh page with Next.
            for (let p = 1; p < 4; ++p) {
                sendReply(page, tc.requests[p], {
                    Rows: rows.slice(p * 50, (p + 1) * 50),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 200,
                    Rev: 5
                }, "")
                waitForPolish(drawnPanel)
            }
            const page2 = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const lv2 = findByName(page2, "aiHistoryList")
            page2.refresh()
            sendReply(page2, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            lv2.contentY = lv2.originY + lv2.contentHeight - lv2.height
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page2, tc.requests[1], null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            compare(page2.rowCount, 50, "next-page error must keep loaded rows")
            verify(!findByName(page2, "aiHistoryError").visible, "next-page error must not show full-page errorStrip")
            const nextErr = findByName(page2, "aiHistoryNextError")
            verify(nextErr !== null && nextErr.visible, "next-page error must show retry for that page")
            const nextRetry = findByName(nextErr, "aiStripAction")
            verify(nextRetry !== null)
            nextRetry.clicked()
            tryVerify(() => tc.requests.length === 3, 500)
            compare(parseHistoryVerb(tc.requests[2]).Cursor, "c50", "retryNext must request failed page cursor")
            sendReply(page2, tc.requests[2], { Rows: rows.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            compare(page2.rowCount, 100)
            verify(!findByName(page2, "aiHistoryNextError").visible)

            // 5. Malformed reset clears rows; rev bump keeps error until success; archive switch shows spinner, not empty.
            tc.requests = []
            page2.rev = 2
            sendReply(page2, tc.requests[0], { notRows: true }, "")
            waitForPolish(drawnPanel)
            compare(page2.rowCount, 0, "malformed refresh reply did not clear rows")
            verify(findByName(page2, "aiHistoryError").visible)
            tc.requests = []
            page2.rev = 3
            waitForPolish(drawnPanel)
            verify(findByName(page2, "aiHistoryError").visible, "rev bump after error cleared errorStrip early")
            page2.setArchived(true)
            waitForPolish(drawnPanel)
            verify(!findByName(page2, "aiHistoryCenterTitle").visible,
                   "switching archive after error flashed empty state")
            verify(findByName(page2, "aiHistoryLoadingText").visible,
                   "switching archive after error did not show loading")
        }

        function test_pin_unpin_keeps_viewport_place() {
            const rows = makeManyRows(160, "Hàng ", 9000)
            rows[0] = makeRow(hexId(9000), "Hàng 0", "Hydrogen", "10:00", "pinned", true, "")
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")

            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 160, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            for (let p = 1; p < 4; ++p) {
                listView.contentY = listView.originY + Math.max(0, listView.contentHeight - listView.height)
                tryVerify(() => tc.requests.length === p + 1, 500)
                sendReply(page, tc.requests[p], {
                    Rows: rows.slice(p * 50, Math.min(160, (p + 1) * 50)),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 160,
                    Rev: 1
                }, "")
                waitForPolish(drawnPanel)
            }

            // 1. At top: unpin row 0 -> moves to index 140; viewport must stay at top (index 0).
            listView.positionViewAtBeginning()
            listView.forceLayout()
            waitForPolish(drawnPanel)
            const unpinned = rows.slice(1, 141).concat([makeRow(hexId(9000), "Hàng 0", "Hydrogen", "10:00", "2026-11", false, "")]).concat(rows.slice(141))
            tc.requests = []
            page.rev = 2
            for (let p = 0; p < 4; ++p) {
                sendReply(page, tc.requests[p], {
                    Rows: unpinned.slice(p * 50, Math.min(160, (p + 1) * 50)),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 160,
                    Rev: 2
                }, "")
                waitForPolish(drawnPanel)
            }
            fuzzyCompare(listView.contentY, listView.originY, 1,
                         "unpinning row 0 at top teleported viewport: " + listView.contentY + " vs " + listView.originY)

            // 2. Scrolled to index 140: pin row at index 140 -> moves to index 0; viewport must stay near index 140.
            listView.positionViewAtIndex(140, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            const stayRowId = unpinned[141].ID
            const stayYBefore = listView.itemAtIndex(141).rowItem.mapToItem(listView, 0, 0).y
            const pinnedAgain = [makeRow(unpinned[140].ID, unpinned[140].Title, "Hydrogen", "10:00", "pinned", true, "")]
                .concat(unpinned.slice(0, 140)).concat(unpinned.slice(141))
            tc.requests = []
            page.rev = 3
            for (let p = 0; p < 4; ++p) {
                sendReply(page, tc.requests[p], {
                    Rows: pinnedAgain.slice(p * 50, Math.min(160, (p + 1) * 50)),
                    Next: p < 3 ? ("c" + ((p + 1) * 50)) : "",
                    Archived: 0,
                    Total: 160,
                    Rev: 3
                }, "")
                waitForPolish(drawnPanel)
            }
            const stayDel = listView.itemAtIndex(141)
            verify(stayDel !== null && stayDel.rowItem.chatId === stayRowId,
                   "pinning top visible row at index 140 teleported viewport")
            fuzzyCompare(stayDel.rowItem.mapToItem(listView, 0, 0).y, stayYBefore, 1,
                         "viewport shifted when pinning row 140")
        }

        function test_row_menu_follows_shown_archive_and_visible_row() {
            const rows = [makeRow(hexId(1), "Đã ghim", "Hydrogen", "10:00", "pinned", true, "")]
                .concat(makeManyRows(19, "Thường ", 10))
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            const archiveEvents = []
            page.archiveRequested.connect((id, on) => archiveEvents.push([id, on]))

            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // 1. Switching archive mode (before reply arrives) must keep displayed rows & menu in main mode.
            page.setArchived(true)
            waitForPolish(drawnPanel)
            const r0 = listView.itemAtIndex(0).rowItem
            verify(r0.showPin, "displayed pinned row lost pin icon while archive switch was still loading")
            hoverRow(r0)
            r0.moreClicked(r0.moreButton)
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen)
            verify(findText(page.rowMenuItem.contentItem, "Bỏ lưu trữ") === null,
                   "rowMenu offered 'Bỏ lưu trữ' on non-archived row while archive switch was loading")
            const mRows = findMenuRows(page.rowMenuItem)
            let clickedArchive = false
            for (let i = 0; i < mRows.length; ++i) {
                if (mRows[i].text === "Lưu trữ") {
                    mRows[i].clicked()
                    clickedArchive = true
                    break
                }
            }
            verify(clickedArchive, "expected 'Lưu trữ' entry on non-archived row")
            compare(JSON.stringify(archiveEvents), JSON.stringify([[hexId(1), true]]))

            // Reply for archive switch finishes cleanly.
            sendReply(page, tc.requests[tc.requests.length - 1], { Rows: rows, Next: "", Archived: 20, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            page.setArchived(false)
            sendReply(page, tc.requests[tc.requests.length - 1], { Rows: rows, Next: "", Archived: 0, Total: 20, Rev: 1 }, "")
            waitForPolish(drawnPanel)

            // 2. Pushing target row off-screen during rev refresh closes rowMenu.
            const target = listView.itemAtIndex(0).rowItem
            hoverRow(target)
            target.moreClicked(target.moreButton)
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen)
            tc.requests = []
            page.rev = 2
            const movedDown = makeManyRows(10, "Mới ", 500).concat(rows)
            sendReply(page, tc.requests[0], { Rows: movedDown, Next: "", Archived: 0, Total: 30, Rev: 2 }, "")
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "rowMenu stayed open after its row moved off-screen")

            // 3. Moving target row from bottom to top closes rowMenu (row is no longer at same place).
            listView.positionViewAtIndex(20, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            let bottomIdx = -1
            for (let i = 20; i < 30; ++i) {
                const del = listView.itemAtIndex(i)
                if (del && del.rowItem.mapToItem(listView, 0, 0).y + del.rowItem.height <= listView.height)
                    bottomIdx = i
            }
            verify(bottomIdx >= 0)
            const bottomRow = listView.itemAtIndex(bottomIdx).rowItem
            const bottomId = bottomRow.chatId
            hoverRow(bottomRow)
            bottomRow.moreClicked(bottomRow.moreButton)
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen)
            verify(page.rowMenuItem.above, "expected menu above for bottom row")
            const movedTop = [makeRow(bottomId, "Đầu", "Hydrogen", "10:00", "pinned", true, "")]
                .concat(movedDown.filter(r => r.ID !== bottomId))
            tc.requests = []
            page.rev = 3
            sendReply(page, tc.requests[0], { Rows: movedTop, Next: "", Archived: 0, Total: 30, Rev: 3 }, "")
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "rowMenu stayed open after its row jumped from bottom to top")
        }

        function test_duplicate_ids_within_single_page_deduped() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], {
                Rows: [makeRow(hexId(1), "A1", "Hydrogen", "10:00", "today", false, "")],
                Next: "c1",
                Archived: 0,
                Total: 3,
                Rev: 1
            }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], {
                Rows: [
                    makeRow(hexId(2), "B1", "Hydrogen", "10:00", "today", false, ""),
                    makeRow(hexId(2), "B2", "Hydrogen", "10:00", "today", false, "")
                ],
                Next: "",
                Archived: 0,
                Total: 2,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 2, "duplicate ID inside single next page was not deduped")
        }

        function test_refresh_restarts_on_mixed_rev_at_most_twice() {
            const rows = makeManyRows(100, "R ", 12000)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50), Next: "c50", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], { Rows: rows.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 100)

            // Start rev reload; page 2 disagrees twice -> restarts twice; 3rd mismatch takes what came.
            tc.requests = []
            page.rev = 2
            // Attempt 0: page 1 rev 2, page 2 rev 3 -> restart #1.
            sendReply(page, tc.requests[0], { Rows: rows.slice(0, 50).map(r => makeRow(r.ID, "A0 " + r.Title, r.Model, r.Time, r.Group, false, "")), Next: "c50", Archived: 0, Total: 100, Rev: 2 }, "")
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], { Rows: rows.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 3 }, "")
            tryVerify(() => tc.requests.length === 3, 500, "mixed Rev on page 2 did not restart refresh (#1)")
            compare(parseHistoryVerb(tc.requests[2]).Cursor, "")
            compare(listView.model.get(0).title, "R 0", "mixed-rev snapshot must not commit")

            // Attempt 1: page 1 rev 3, page 2 rev 4 -> restart #2.
            sendReply(page, tc.requests[2], { Rows: rows.slice(0, 50).map(r => makeRow(r.ID, "A1 " + r.Title, r.Model, r.Time, r.Group, false, "")), Next: "c50", Archived: 0, Total: 100, Rev: 3 }, "")
            tryVerify(() => tc.requests.length === 4, 500)
            sendReply(page, tc.requests[3], { Rows: rows.slice(50, 100), Next: "", Archived: 0, Total: 100, Rev: 4 }, "")
            tryVerify(() => tc.requests.length === 5, 500, "mixed Rev on page 2 did not restart refresh (#2)")
            compare(parseHistoryVerb(tc.requests[4]).Cursor, "")

            // Attempt 2: page 1 rev 4, page 2 rev 5 -> cap reached, takes what came.
            sendReply(page, tc.requests[4], { Rows: rows.slice(0, 50).map(r => makeRow(r.ID, "A2 " + r.Title, r.Model, r.Time, r.Group, false, "")), Next: "c50", Archived: 0, Total: 100, Rev: 4 }, "")
            tryVerify(() => tc.requests.length === 6, 500)
            sendReply(page, tc.requests[5], { Rows: rows.slice(50, 100).map(r => makeRow(r.ID, "B2 " + r.Title, r.Model, r.Time, r.Group, false, "")), Next: "", Archived: 0, Total: 100, Rev: 5 }, "")
            waitForPolish(drawnPanel)
            wait(50)
            compare(tc.requests.length, 6, "refresh restarted more than twice")
            compare(listView.model.get(0).title, "A2 R 0")
            compare(listView.model.get(50).title, "B2 R 50")
        }

        function test_new_chat_button_uses_visual_focus() {
            const page = loadPage(false, "366", { rev: 1, archived: false })
            page.refresh()
            sendReply(page, tc.requests[0], { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 1 }, "")
            waitForPolish(drawnPanel)
            const btn = findByName(page, "aiHistoryNewChatAction")
            verify(btn !== null && btn.visible)
            btn.forceActiveFocus(Qt.MouseFocusReason)
            waitForPolish(drawnPanel)
            verify(btn.activeFocus && !btn.visualFocus)
            compare(btn.background.border.width, 0, "new chat button showed focus ring on pointer click")
            scene.forceActiveFocus()
            waitForPolish(drawnPanel)
            btn.forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(drawnPanel)
            verify(btn.visualFocus)
            compare(btn.background.border.width, sharedTheme.focus, "new chat button hid focus ring on Tab focus")
        }

        function test_serial_numbers_unique_and_mismatched_ignored() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            page.refresh()
            compare(tc.requests.length, 1)
            const r1 = tc.requests[0]
            // Reply with a different serial must be ignored.
            page.reply(r1.serial + 99, {
                Rows: [makeRow(hexId(99), "Sai serial", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 0)
            verify(page.busy)

            // Valid reply applies and clears busy.
            sendReply(page, r1, {
                Rows: [makeRow(hexId(1), "Đúng serial", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 1)
            verify(!page.busy)

            // Re-issuing the exact same verb produces a fresh serial; replaying old serial is ignored.
            page.rev = 2
            compare(tc.requests.length, 2)
            const r2 = tc.requests[1]
            compare(r2.verb, r1.verb)
            verify(r2.serial !== r1.serial, "serial must not repeat for identical verb")
            sendReply(page, r1, {
                Rows: [makeRow(hexId(88), "Cũ lặp", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 1
            }, "")
            waitForPolish(drawnPanel)
            verify(page.busy)
            sendReply(page, r2, {
                Rows: [makeRow(hexId(2), "Mới", "Hydrogen", "10:00", "today", false, "")],
                Next: "",
                Archived: 0,
                Total: 1,
                Rev: 2
            }, "")
            waitForPolish(drawnPanel)
            compare(page.shown.rows[0].id, hexId(2))

            // Hide + show resets state; serials keep rising without reuse.
            page.visible = false
            waitForPolish(drawnPanel)
            wait(1)
            page.visible = true
            tryVerify(() => tc.requests.length === 3, 500)
            const r3 = tc.requests[2]
            verify(r3.serial > r2.serial, "serial must keep rising after hide/show")
        }

        // Index and row control of the lowest row that is wholly in the view.
        function lowestWholeRow(page) {
            const listView = findByName(page, "aiHistoryList")
            let found = null
            for (let i = 0; i < page.rowCount; ++i) {
                const del = listView.itemAtIndex(i)
                if (!del)
                    continue
                const y = del.rowItem.mapToItem(listView, 0, 0).y
                if (y >= 0 && y + del.rowItem.height <= listView.height)
                    found = { index: i, row: del.rowItem }
            }
            return found
        }

        function openMenuOn(page, row) {
            page.openRowMenu(row.moreButton, row.chatId, row.title, row.pinned, row.isLive)
            waitForPolish(drawnPanel)
            verify(page.rowMenuOpen, "row menu did not open")
        }

        function pageReply(rows, next, rev, archived, total) {
            return { Rows: rows, Next: next || "", Archived: archived || 0,
                     Total: total === undefined ? rows.length : total, Rev: rev || 1 }
        }

        function checkInside(page, item, label) {
            const at = item.mapToItem(page, 0, 0)
            verify(at.y >= 0 && at.y + item.height <= page.height,
                   label + " is outside the page: y=" + at.y + " h=" + item.height + " page=" + page.height)
        }

        function test_further_page_error_strip_stays_in_view() {
            const rows = makeManyRows(50, "Hàng ", 100)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(rows, "c50"), "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            tryVerify(() => tc.requests.length === 2, 500)
            openMenuOn(page, lowestWholeRow(page).row)

            sendReply(page, tc.requests[1], null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            const strip = findByName(page, "aiHistoryNextError")
            verify(strip !== null && strip.visible, "no retry for the further page")
            checkInside(page, strip, "further page error")
            checkInside(page, findByName(strip, "aiStripAction"), "Thử lại")
            verify(listView.mapToItem(page, 0, listView.height).y <= strip.mapToItem(page, 0, 0).y,
                   "the list does not end above the strip")
            verify(!page.rowMenuOpen, "menu stayed on a button the shorter list no longer shows")
            compare(tc.requests.length, 2, "a failed page was asked for again by itself")

            findByName(strip, "aiStripAction").clicked()
            compare(tc.requests.length, 3)
            compare(parseHistoryVerb(tc.requests[2]).Cursor, "c50")
            sendReply(page, tc.requests[2], pageReply(makeManyRows(5, "Sau ", 200), "", 1, 0, 55), "")
            waitForPolish(drawnPanel)
            compare(page.rowCount, 55)
            verify(!strip.visible)
        }

        function test_refresh_while_the_question_changes() {
            const main = makeManyRows(10, "Chính ", 100)
            const kept = makeManyRows(3, "Cất ", 200)
            const found = makeManyRows(2, "Khớp ", 300)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const searchInput = findByName(page, "aiHistorySearchInput")
            let answered = 0
            const answerAll = () => {
                for (let guard = 0; page.busy && guard < 10; ++guard) {
                    const req = tc.requests[answered++]
                    const q = parseHistoryVerb(req)
                    sendReply(page, req, pageReply(q.Search ? found : q.Archived ? kept : main), "")
                    waitForPolish(drawnPanel)
                }
                verify(!page.busy)
            }
            page.refresh()
            answerAll()

            page.setArchived(true)
            page.refresh()
            answerAll()
            compare(page.pageTitle, "Đã lưu trữ")
            compare(page.shown.archived, true, "refresh() during the switch brought the other list back")
            compare(page.rowCount, 3)

            page.setArchived(false)
            answerAll()
            searchInput.text = "khớp"
            tryVerify(() => page.busy, 500)
            page.refresh()
            answerAll()
            compare(page.shown.search, "khớp", "refresh() during a search brought the old rows back")
            compare(page.rowCount, 2)
        }

        function test_sign_out_forgets_everything_of_the_profile() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(makeManyRows(5, "Riêng ", 100), "", 1, 12, 40), "")
            waitForPolish(drawnPanel)
            compare(page.archivedCount, 12)
            compare(page.totalCount, 40)
            // An outside write would cut the tie to what is shown.
            for (const name of ["archivedCount", "totalCount"]) {
                let refused = false
                try {
                    page[name] = 1
                } catch (error) {
                    refused = true
                }
                verify(refused, name + " can be written")
            }
            openMenuOn(page, lowestWholeRow(page).row)

            page.phase = "login"
            waitForPolish(drawnPanel)
            compare(page.archivedCount, 0, "archive count of the signed-out profile is still held")
            compare(page.totalCount, 0, "total of the signed-out profile is still held")
            compare(page.menuRowId, "")
            compare(page.menuRowTitle, "", "a title of the signed-out profile is still held")

            tc.requests = []
            wait(1)
            page.phase = "ready"
            tryVerify(() => tc.requests.length === 1, 500)
            page.openHistoryMenu(moreAnchor)
            waitForPolish(drawnPanel)
            compare(findMenuRows(page.historyMenuItem)[1].text, "Đã lưu trữ (0)")
            page.closeMenus()

            // Within one profile a failed reload forgets the rows, not the counts.
            sendReply(page, tc.requests[0], pageReply(makeManyRows(2, "Khác ", 200), "", 1, 3, 5), "")
            page.rev = 2
            sendReply(page, tc.requests[1], null, "com.macosglass.IslandAI1.Error.HistoryError")
            compare(page.archivedCount, 3)
            compare(page.totalCount, 5)
        }

        function test_row_menu_closes_when_its_delegate_is_replaced() {
            const rows = makeManyRows(100, "Cũ ", 100)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(rows.slice(0, 50), "c50", 1, 0, 100), "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], pageReply(rows.slice(50), "", 1, 0, 100), "")
            waitForPolish(drawnPanel)
            listView.positionViewAtIndex(60, ListView.Beginning)
            listView.forceLayout()
            waitForPolish(drawnPanel)
            const row = listView.itemAtIndex(61).rowItem
            const id = row.chatId
            const button = row.moreButton
            const yBefore = row.mapToItem(listView, 0, 0).y
            openMenuOn(page, row)

            page.rev = 2
            const next = makeManyRows(61, "Mới ", 900).concat(rows.slice(61))
            sendReply(page, tc.requests[2], pageReply(next.slice(0, 50), "c50", 2, 0, 100), "")
            sendReply(page, tc.requests[3], pageReply(next.slice(50), "", 2, 0, 100), "")
            const now = listView.itemAtIndex(61).rowItem
            compare(now.chatId, id)
            fuzzyCompare(now.mapToItem(listView, 0, 0).y, yBefore, 1)
            verify(now.moreButton !== button, "precondition: the delegate was replaced")
            verify(!page.rowMenuOpen, "menu stayed tied to the replaced button")
            compare(page.menuRowId, "")
        }

        function test_row_menu_closes_when_its_button_is_not_whole() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(makeManyRows(20, "Hàng ", 100)), "")
            waitForPolish(drawnPanel)

            // Cut at the bottom by a smaller panel.
            const low = lowestWholeRow(page).row
            const bottom = low.mapToItem(listView, 0, 0).y + low.height
            openMenuOn(page, low)
            loader.height -= listView.height - bottom + 30
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "menu stayed on a button the smaller panel cuts off")
        }

        function test_row_menu_scrolls_a_cut_button_into_view_first() {
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(makeManyRows(20, "Hàng ", 100)), "")
            waitForPolish(drawnPanel)
            const checkWhole = (row, label) => {
                verify(page.rowMenuOpen, label + ": no menu")
                compare(page.rowMenuItem.anchorItem, row.moreButton)
                const y = row.moreButton.mapToItem(listView, 0, 0).y
                verify(y >= -0.5 && y + row.moreButton.height <= listView.height + 0.5,
                       label + ": menu opened on a cut button, y=" + y)
            }

            const top = listView.itemAtIndex(5).rowItem
            listView.contentY += top.mapToItem(listView, 0, 0).y + 36
            waitForPolish(drawnPanel)
            top.moreClicked(top.moreButton)
            waitForPolish(drawnPanel)
            checkWhole(top, "cut at the top")
            page.closeMenus()

            listView.positionViewAtIndex(12, ListView.Beginning)
            listView.forceLayout()
            const low = listView.itemAtIndex(12).rowItem
            listView.contentY += low.mapToItem(listView, 0, 0).y - (listView.height - 24)
            waitForPolish(drawnPanel)
            low.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Menu)
            waitForPolish(drawnPanel)
            checkWhole(low, "cut at the bottom, Menu key")
            keyClick(Qt.Key_Escape)
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen)
            verify(low.moreButton.activeFocus && low.moreButton.visualFocus, "Esc lost the button")
        }

        function test_row_menu_closes_when_the_list_is_replaced_from_the_top() {
            const rows = makeManyRows(10, "Hàng ", 100)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            const searchInput = findByName(page, "aiHistorySearchInput")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(rows), "")
            waitForPolish(drawnPanel)

            // A search whose answer puts the same row elsewhere.
            searchInput.text = "hàng"
            tryVerify(() => tc.requests.length === 2, 500)
            const row = listView.itemAtIndex(2).rowItem
            openMenuOn(page, row)
            sendReply(page, tc.requests[1], pageReply([rows[2], rows[5]]), "")
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "menu stayed open while a search replaced the list")
            compare(page.menuRowId, "")

            // An archive switch whose answer holds the same row: its menu has other entries.
            page.setArchived(true)
            openMenuOn(page, listView.itemAtIndex(0).rowItem)
            sendReply(page, tc.requests[2], pageReply([rows[2], rows[5]]), "")
            waitForPolish(drawnPanel)
            verify(!page.rowMenuOpen, "menu stayed open, now with the entries of the archive")
            compare(page.menuRowId, "")
        }

        function test_reload_that_replaces_every_visible_row_goes_to_top() {
            const rows = makeManyRows(100, "Cũ ", 100)
            const page = loadPage(false, "366", { rev: 1, viewedChat: "" })
            const listView = findByName(page, "aiHistoryList")
            page.refresh()
            sendReply(page, tc.requests[0], pageReply(rows.slice(0, 50), "c50", 1, 0, 100), "")
            waitForPolish(drawnPanel)
            listView.contentY = listView.originY + listView.contentHeight - listView.height
            tryVerify(() => tc.requests.length === 2, 500)
            sendReply(page, tc.requests[1], pageReply(rows.slice(50), "", 1, 0, 100), "")
            waitForPolish(drawnPanel)
            // Scrolling back up leaves ListView with an estimated, shifted origin.
            listView.positionViewAtIndex(30, ListView.Beginning)
            listView.forceLayout()
            for (let i = 0; i < 10; ++i) {
                listView.contentY -= 67
                listView.forceLayout()
            }
            waitForPolish(drawnPanel)
            page.rev = 2
            sendReply(page, tc.requests[2], pageReply(makeManyRows(10, "Mới ", 900), "", 2), "")
            waitForPolish(drawnPanel)
            const first = listView.itemAtIndex(0)
            verify(first !== null)
            fuzzyCompare(first.mapToItem(listView, 0, 0).y, 0, 1, "the list is not at its top")
        }

        function test_seeded_random_broker_and_user_data() {
            // Odd seeds page by 6; even seeds page by 50, so that reloads replace delegates.
            return Array.from({ length: 24 }, (v, i) => ({ tag: "seed-" + (i + 1), seed: i + 1 }))
        }

        function test_seeded_random_broker_and_user(d) {
            let rngState = d.seed >>> 0
            const rand = () => {
                rngState = (rngState + 0x6D2B79F5) >>> 0
                let t = Math.imul(rngState ^ (rngState >>> 15), 1 | rngState)
                t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
                return ((t ^ (t >>> 14)) >>> 0) / 4294967296
            }
            const randInt = n => Math.floor(rand() * n)
            let curStep = 0
            // verify() formats its message even when it passes, so test first.
            const check = (cond, msg) => {
                if (!cond)
                    fail("seed=" + d.seed + " step=" + curStep + ": " + msg)
            }

            const wide = d.seed % 2 === 0
            const pageSize = wide ? 50 : 6
            const groups = ["today", "yesterday", "week", "month", "2026-11"]
            const words = ["họp", "lỗi", "báo cáo", "kế hoạch", "chạy", "đọc"]
            let storeSeq = 0
            let storeRev = 1
            let store = []

            const addItem = (archivedFlag, title) => {
                storeSeq += 1
                store.push({
                    id: hexId(storeSeq),
                    title: (title || "Mục " + words[randInt(words.length)]) + " " + storeSeq,
                    group: groups[randInt(groups.length)],
                    pinned: !title && rand() < 0.2,
                    archived: Boolean(archivedFlag),
                    seq: storeSeq
                })
            }
            // Each profile has its own size, so that counts carried over would show.
            const newProfile = () => {
                store = []
                const size = (wide ? 110 : 16) + randInt(wide ? 60 : 16)
                for (let i = 0; i < size; ++i)
                    addItem(i % 5 === 0)
            }
            newProfile()

            const sortedMatches = (snap, search, archivedFlag) => {
                const q = String(search || "").toLowerCase()
                const arch = Boolean(archivedFlag)
                const out = snap.filter(it => it.archived === arch && (!q || it.title.toLowerCase().indexOf(q) >= 0))
                out.sort((a, b) => !arch && a.pinned !== b.pinned ? (a.pinned ? -1 : 1) : b.seq - a.seq)
                return out
            }

            const page = loadPage(false, "366", { rev: storeRev, viewedChat: "", phase: "ready", visible: true })
            const listView = findByName(page, "aiHistoryList")
            const searchInput = findByName(page, "aiHistorySearchInput")
            const errorStrips = [findByName(page, "aiHistoryError"), findByName(page, "aiHistoryNextError")]

            let activeOpen = null
            let latePool = []
            let lostOpen = false
            let stepReqs = 0
            // What the page was last asked to search for, and the counts this sign-in was told.
            let applied = ""
            let toldTotals = ({})
            let toldArchived = ({})

            page.activeChanged.connect(() => {
                if (page.active)
                    return
                if (activeOpen)
                    latePool.push(activeOpen)
                activeOpen = null
                lostOpen = false
                applied = ""
                toldTotals = ({})
                toldArchived = ({})
            })
            page.archivedChanged.connect(() => { applied = "" })
            page.request.connect((serial, verb) => {
                check(page.active, "emitted request while inactive: " + verb)
                check(activeOpen === null, "more than one open request: open=" + (activeOpen ? activeOpen.serial : 0) + " new=" + serial)
                check(++stepReqs <= 30, "too many requests in one step")
                activeOpen = { serial: serial, parsed: parseHistoryVerb(verb), rev: storeRev }
            })

            const answerOpen = mode => {
                if (!activeOpen)
                    return
                const req = activeOpen
                activeOpen = null
                if (mode === "error") {
                    page.reply(req.serial, null, "com.macosglass.IslandAI1.Error.HistoryError")
                } else if (mode === "malformed") {
                    page.reply(req.serial, { bad: true }, "")
                } else {
                    const arch = req.parsed.Archived
                    const matched = sortedMatches(store, req.parsed.Search, arch)
                    const start = req.parsed.Cursor === "" ? 0 : Number(req.parsed.Cursor.slice(1))
                    const rows = matched.slice(start, start + pageSize).map(it => makeRow(it.id, it.title, "Hydrogen",
                        "10:00", !arch && it.pinned ? "pinned" : it.group, it.pinned, ""))
                    if (mode === "dup" && rows.length > 0)
                        rows.splice(1, 0, rows[0])
                    const archCount = store.filter(it => it.archived).length
                    toldTotals[store.length] = true
                    toldArchived[archCount] = true
                    page.reply(req.serial, {
                        Rows: rows,
                        Next: start + pageSize < matched.length ? "o" + (start + pageSize) : "",
                        Archived: archCount,
                        Total: store.length,
                        Rev: mode === "mixedRev" ? req.rev + 1 : storeRev
                    }, "")
                }
                waitForPolish(drawnPanel)
            }

            const settleBroker = () => {
                for (let guard = 0; activeOpen && !lostOpen; ++guard) {
                    check(guard < 30, "broker settle did not terminate")
                    answerOpen(rand() < 0.06 ? "mixedRev" : rand() < 0.12 ? "dup" : "ok")
                }
            }

            const rowIndex = id => page.shown.rows.findIndex(r => r.id === id)

            // Where an open menu was put and what it offered.
            let opened = null
            const entryList = () => findMenuRows(page.rowMenuItem).map(r => r.text === "Bỏ ghim" ? "Ghim" : r.text).join("|")

            const checkInvariants = exactRows => {
                check(!(page.load === null && activeOpen !== null && !lostOpen), "broker has an open request while the page is idle")
                if (page.rowMenuOpen) {
                    const idx = rowIndex(page.menuRowId)
                    check(page.active && idx >= 0, "row menu open without its row")
                    const del = listView.itemAtIndex(idx)
                    const button = page.rowMenuItem.anchorItem
                    check(del !== null && del.rowItem.moreButton === button, "menu and row came apart")
                    const y = button.mapToItem(listView, 0, 0).y
                    check(y >= -0.5 && y + button.height <= listView.height + 0.5, "menu on a button that is not whole: y=" + y)
                    check(page.menuRowTitle === page.shown.rows[idx].title, "menu holds another title than its row")
                    check(opened !== null && opened.id === page.menuRowId, "a menu the user did not open")
                    check(Math.abs(del.rowItem.mapToItem(listView, 0, 0).y - opened.rowY) <= 1
                          && Math.abs(page.rowMenuItem.y - opened.y) <= 1,
                          "open menu or its row moved: menu " + opened.y + " -> " + page.rowMenuItem.y)
                    check(entryList() === opened.entries, "entries changed under the menu: " + opened.entries + " -> " + entryList())
                }
                for (const strip of errorStrips) {
                    if (!strip.visible)
                        continue
                    const y = strip.mapToItem(page, 0, 0).y
                    check(y >= 0 && strip.height > 0 && y + strip.height <= page.height,
                          "error outside the view: y=" + y + " h=" + strip.height + " page=" + page.height)
                }
                if (!page.active) {
                    check(page.rowCount === 0 && page.load === null, "rows or load held while inactive")
                    check(!page.historyMenuOpen && !page.rowMenuOpen, "menu open while inactive")
                    check(page.archivedCount === 0 && page.totalCount === 0, "counts held while inactive: "
                          + page.archivedCount + "/" + page.totalCount)
                    check(page.menuRowId === "" && page.menuRowTitle === "" && page.shown.rows.length === 0,
                          "something of the profile held while inactive")
                    return
                }
                check(page.totalCount === 0 || toldTotals[page.totalCount] === true, "total from another sign-in: " + page.totalCount)
                check(page.archivedCount === 0 || toldArchived[page.archivedCount] === true, "archive count from another sign-in")
                if (page.hasError)
                    check(page.rowCount === 0 && !page.rowMenuOpen && !page.historyMenuOpen, "rows or menu in the error state")
                if (page.busy || lostOpen)
                    return
                check(page.shown.loaded || page.hasError, "nothing loading, nothing shown, no error")
                if (!page.shown.loaded)
                    return
                check(page.shown.archived === page.archived && page.pageTitle === (page.shown.archived ? "Đã lưu trữ" : "Lịch sử"),
                      "title " + page.pageTitle + " over rows with archived=" + page.shown.archived)
                check(page.shown.search === applied, "rows of search '" + page.shown.search + "' under search '" + applied + "'")
                check(listView.model.count === page.shown.rows.length, "model count != shown.rows.length")
                if (!exactRows)
                    return
                const expected = sortedMatches(store, page.shown.search, page.shown.archived)
                const got = page.shown.rows
                check(got.length <= expected.length, "shown more rows than the store: " + got.length + " > " + expected.length)
                for (let i = 0; i < got.length; ++i) {
                    if (got[i].id !== expected[i].id || got[i].title !== expected[i].title
                            || got[i].pinned !== expected[i].pinned || listView.model.get(i).chatId !== got[i].id)
                        check(false, "row " + i + " is " + got[i].title + ", store has " + expected[i].title)
                }
            }

            const scrollable = () => page.active && page.rowCount > 0
            const maxY = () => listView.originY + Math.max(0, listView.contentHeight - listView.height)

            const openSomeMenu = () => {
                const whole = []
                for (let i = 0; i < page.rowCount; ++i) {
                    const del = listView.itemAtIndex(i)
                    if (!del)
                        continue
                    const y = del.rowItem.mapToItem(listView, 0, 0).y
                    if (y >= 0 && y + del.rowItem.height <= listView.height)
                        whole.push(del.rowItem)
                }
                if (whole.length === 0)
                    return -1
                const row = whole[rand() < 0.5 ? whole.length - 1 : randInt(whole.length)]
                page.openRowMenu(row.moreButton, row.chatId, row.title, row.pinned, row.isLive)
                waitForPolish(drawnPanel)
                // The same row again closes its menu.
                opened = !page.rowMenuOpen ? null : { id: row.chatId, y: page.rowMenuItem.y,
                    rowY: row.mapToItem(listView, 0, 0).y, entries: entryList() }
                return rowIndex(row.chatId)
            }

            const search = text => {
                searchInput.text = text
                // The user keeps going before the debounce ends.
                if (rand() < 0.3)
                    page.refresh()
                applied = text
                page.applySearch(text)
            }

            const changeStore = () => {
                storeRev += 1
                page.rev = storeRev
            }

            const actions = [
                () => { addItem(rand() < 0.25); changeStore() },
                () => { store.splice(randInt(store.length), 1); changeStore() },
                () => {
                    const i = randInt(store.length)
                    store[i] = Object.assign({}, store[i], { title: "Đổi " + words[randInt(words.length)] + " " + (++storeSeq) })
                    changeStore()
                },
                () => {
                    const i = randInt(store.length)
                    store[i] = Object.assign({}, store[i], { pinned: !store[i].pinned })
                    changeStore()
                },
                () => {
                    const i = randInt(store.length)
                    store[i] = Object.assign({}, store[i], { archived: !store[i].archived })
                    changeStore()
                },
                () => {
                    if (scrollable()) {
                        const choice = randInt(3)
                        listView.contentY = choice === 0 ? listView.originY : choice === 1 ? maxY()
                            : listView.originY + rand() * (maxY() - listView.originY)
                        waitForPolish(drawnPanel)
                    }
                },
                () => {
                    if (!page.active)
                        return
                    if (rand() < 0.4) {
                        applied = ""
                        page.clearSearch()
                    } else {
                        search(rand() < 0.7 ? words[randInt(words.length)] : "khongco")
                    }
                },
                () => page.setArchived(!page.archived),
                () => { page.visible = !page.visible },
                () => {
                    if (page.phase === "ready") {
                        page.phase = "login"
                        newProfile()
                        storeRev += 1
                        page.rev = storeRev
                    } else {
                        wait(1)
                        page.phase = "ready"
                    }
                },
                () => {
                    if (page.hasError)
                        page.retry()
                    else if (page.nextError)
                        page.retryNext()
                    else if (scrollable())
                        openSomeMenu()
                },
                () => {
                    if (latePool.length > 0) {
                        const stale = latePool.shift()
                        page.reply(stale.serial, { Rows: [makeRow(hexId(999999), "Cũ sai", "Hydrogen", "10:00", "today", false, "")],
                                                   Next: "", Archived: 7777, Total: 9999, Rev: stale.rev }, "")
                    }
                },
                () => page.refresh(),
                // Every chat above an open menu is replaced, so its row stays where it is.
                () => {
                    if (!page.active)
                        return
                    settleBroker()
                    if (wide && rand() < 0.5) {
                        // Far down the whole list: only there are delegates released and made anew.
                        page.setArchived(false)
                        applied = ""
                        page.clearSearch()
                        settleBroker()
                        if (scrollable()) {
                            listView.contentY = maxY()
                            waitForPolish(drawnPanel)
                            settleBroker()
                        }
                    }
                    if (!scrollable())
                        return
                    if (rand() < 0.7) {
                        listView.positionViewAtIndex(randInt(page.rowCount), ListView.Beginning)
                        listView.forceLayout()
                        waitForPolish(drawnPanel)
                        settleBroker()
                    }
                    const at = openSomeMenu()
                    if (at < 0)
                        return
                    const above = page.shown.rows.slice(0, at).map(r => r.id)
                    store = store.filter(it => above.indexOf(it.id) < 0)
                    for (let i = 0; i < above.length; ++i)
                        addItem(page.shown.archived, "Mới " + applied)
                    changeStore()
                },
                // A menu opened while the answer to a new question is still on its way.
                () => {
                    if (!page.active)
                        return
                    settleBroker()
                    const toArchive = rand() < 0.5
                    if (toArchive)
                        page.setArchived(!page.archived)
                    else
                        search(rand() < 0.5 ? words[randInt(words.length)] : "")
                    const at = openSomeMenu()
                    // The chat was moved there meanwhile, so the answer holds its row too.
                    if (toArchive && at >= 0 && page.busy) {
                        const id = page.shown.rows[at].id
                        store = store.map(it => it.id === id ? Object.assign({}, it, { archived: page.archived }) : it)
                        changeStore()
                    }
                },
                // A further page fails while the user is at the bottom.
                () => {
                    if (!scrollable() || page.busy || page.shown.next === "")
                        return
                    listView.contentY = maxY()
                    waitForPolish(drawnPanel)
                    if (activeOpen && activeOpen.parsed.Cursor !== "") {
                        openSomeMenu()
                        answerOpen("error")
                    }
                }
            ]

            page.refresh()
            settleBroker()
            checkInvariants(true)

            for (curStep = 1; curStep <= 100; ++curStep) {
                stepReqs = 0
                actions[randInt(actions.length)]()

                // Sometimes an error, a malformed reply, a stale replay or a lost reply.
                let hadFault = false
                if (activeOpen && rand() < 0.14) {
                    const f = randInt(4)
                    if (f === 0) {
                        answerOpen("error")
                        hadFault = true
                    } else if (f === 1) {
                        answerOpen("malformed")
                        hadFault = true
                    } else if (f === 2) {
                        if (latePool.length > 0)
                            page.reply(latePool[0].serial, { Rows: [], Next: "", Archived: 0, Total: 0, Rev: latePool[0].rev }, "")
                        answerOpen("ok")
                    } else {
                        lostOpen = true
                        hadFault = true
                    }
                }

                // Sometimes the reply is still on its way when the user acts again.
                if (rand() >= 0.25)
                    settleBroker()

                waitForPolish(drawnPanel)
                checkInvariants(!hadFault)

                // A lost reply is recovered from by hiding and showing the page.
                if (lostOpen) {
                    page.visible = false
                    checkInvariants(false)
                    wait(1)
                    page.visible = true
                    settleBroker()
                    checkInvariants(true)
                }
            }
        }

        // ---- who has the focus ----

        function listData(page, rows) {
            return { Rows: rows, Next: "", Archived: 1, Total: rows.length + 1, Rev: page.rev }
        }

        function plainRows(count) {
            const out = []
            for (let i = 1; i <= count; ++i)
                out.push(makeRow(hexId(i), "Cuộc " + i, "Hydrogen", "10:00", "today", false, ""))
            return out
        }

        // A page with its list on screen and the search field focused; what it
        // asks the tab to do is written down.
        function openPage(count, extra) {
            const page = loadPage(false, "366", Object.assign({ viewedChat: "" }, extra || {}))
            page.refresh()
            sendReply(page, requests.shift(), listData(page, plainRows(count)), "")
            waitForPolish(drawnPanel)
            page.focusSearch()
            return page
        }

        // Requests are written down as the tab sends them on.
        function watchPage(page) {
            const log = { deleted: [], opened: [], sent: [] }
            const send = (verb, data) => log.sent.push(verb + ':' + JSON.stringify(data))
            page.deleteRequested.connect((id, no) => {
                log.deleted.push(id)
                send('chat-delete', { IDs: [id], No: no })
            })
            page.pinRequested.connect((id, on, no) => send('chat-pin', { ID: id, On: on, No: no }))
            page.renameRequested.connect((id, title, no) => send('chat-rename', { ID: id, Title: title, No: no }))
            page.archiveRequested.connect((id, on, no) => send('chat-archive', { IDs: [id], On: on, No: no }))
            page.open.connect(id => log.opened.push(id))
            return log
        }

        function reload(page, rows) {
            requests = []
            page.rev += 1
            compare(requests.length, 1, "a new rev must ask for the list once")
            sendReply(page, requests.shift(), listData(page, rows), "")
            waitForPolish(drawnPanel)
            wait(0)
        }

        function listOf(page) {
            return findByName(page, "aiHistoryList")
        }

        function rowOf(page, n) {
            const slot = listOf(page).itemAtIndex(page.findRowIndex(hexId(n)))
            return slot ? slot.rowItem : null
        }

        function focused() {
            return scene.Window.window.activeFocusItem
        }

        function describe(item) {
            if (!item)
                return "nothing"
            let row = item
            while (row && row.objectName !== "aiHistoryRow")
                row = row.parent
            return (item.objectName || String(item).split("(")[0]) + (row ? "@" + row.title : "")
                    + (item.visible ? "" : " hidden") + (item.enabled ? "" : " disabled")
        }

        // Somewhere a key press means something.
        function isUsable(page, item) {
            if (!item || !item.visible || !item.enabled)
                return false
            const list = listOf(page)
            if (item === list || item === list.contentItem || item.rowItem !== undefined
                    || item === scene.Window.window.contentItem)
                return false
            for (let p = page; p; p = p.parent)
                if (p === item)
                    return false
            return true
        }

        function stripButton(page, name) {
            const strip = findByName(page, name)
            const all = findAllByName(strip, "aiStripAction")
            return all.length ? all[0] : null
        }

        function test_another_row_takes_the_focus_and_a_reload_leaves_it_there() {
            const page = openPage(5)
            const log = watchPage(page)
            page.beginDelete(hexId(2))
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryConfirmDelete@Cuộc 2")

            rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
            reload(page, [makeRow(hexId(9), "Mới", "Hydrogen", "11:00", "today", false, "")].concat(plainRows(5)))
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")
            keyClick(Qt.Key_Return)
            compare(JSON.stringify(log.deleted), "[]", "Return on another row must not delete")
            compare(JSON.stringify(log.opened), JSON.stringify([hexId(1)]))
            compare(page.confirmRowId, "")
        }

        function test_no_row_change_moves_the_focus_into_the_row_in_work_data() {
            const rows = []
            for (const from of ["search", "header"])
                for (const change of ["insertAbove", "insertBelow", "workToTop", "workToEnd", "otherAcross",
                                      "removeAbove", "removeBelow", "removeWork", "removeAll"])
                    rows.push({ tag: from + "-" + change, from: from, change: change })
            return rows
        }

        function test_no_row_change_moves_the_focus_into_the_row_in_work(d) {
            const page = openPage(5)
            page.beginRename(hexId(3))
            const input = findByName(rowOf(page, 3), "aiHistoryRenameInput")
            input.text = "Đang gõ"
            const outside = d.from === "search" ? findByName(page, "aiHistorySearchInput") : headerButton
            outside.forceActiveFocus(Qt.TabFocusReason)
            compare(page.editingRowId, hexId(3), "the search field and the header keep a rename")

            const extra = makeRow(hexId(9), "Mới", "Hydrogen", "11:00", "today", false, "")
            let r = plainRows(5)
            if (d.change === "insertAbove")
                r.unshift(extra)
            else if (d.change === "insertBelow")
                r.push(extra)
            else if (d.change === "workToTop")
                r.unshift(r.splice(2, 1)[0])
            else if (d.change === "workToEnd")
                r.push(r.splice(2, 1)[0])
            else if (d.change === "otherAcross")
                r.unshift(r.splice(4, 1)[0])
            else if (d.change === "removeAbove")
                r.splice(0, 2)
            else if (d.change === "removeBelow")
                r.splice(3, 2)
            else if (d.change === "removeWork")
                r.splice(2, 1)
            else
                r = []
            reload(page, r)

            verify(outside.activeFocus, "focus left " + d.from + ": " + describe(focused()))
            const gone = d.change === "removeWork" || d.change === "removeAll"
            compare(page.editingRowId, gone ? "" : hexId(3))
            if (!gone)
                compare(findByName(rowOf(page, 3), "aiHistoryRenameInput").text, "Đang gõ")
        }

        function test_up_and_down_stay_in_the_rename_field() {
            const page = openPage(5)
            page.beginRename(hexId(3))
            const input = findByName(rowOf(page, 3), "aiHistoryRenameInput")
            for (const key of [Qt.Key_Down, Qt.Key_Up, Qt.Key_Up]) {
                keyClick(key)
                verify(input.activeFocus, "focus left the rename field: " + describe(focused()))
            }
            compare(listOf(page).currentIndex, 2)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Down)
            compare(describe(focused()), "aiHistoryRenameSave@Cuộc 3")
        }

        function test_leaving_the_row_ends_its_work_data() {
            const rows = []
            for (const kind of ["rename", "confirm"])
                for (const to of ["search", "header", "window", "otherRow", "otherMore", "otherMenu", "undo", "topStrip"])
                    rows.push({ tag: kind + "-" + to, kind: kind, to: to })
            return rows
        }

        function test_leaving_the_row_ends_its_work(d) {
            const page = openPage(3, d.to === "topStrip"
                                  ? { waitingStripSpec: { kind: "info", text: "Đang trả lời", actions: [{ text: "Dừng" }] } } : {})
            const log = watchPage(page)
            if (d.to === "undo")
                page.showUndo(hexId(99), "Đã cất")
            if (d.kind === "rename") {
                page.beginRename(hexId(2))
                findByName(rowOf(page, 2), "aiHistoryRenameInput").text = "Tên gõ dở"
            } else {
                page.beginDelete(hexId(2))
            }
            waitForPolish(drawnPanel)
            if (d.to === "search") {
                findByName(page, "aiHistorySearchInput").forceActiveFocus(Qt.TabFocusReason)
            } else if (d.to === "header") {
                headerButton.forceActiveFocus(Qt.TabFocusReason)
            } else if (d.to === "window") {
                otherWindow = Qt.createQmlObject("import QtQuick; Window { width: 40; height: 40 }", scene)
                otherWindow.show()
                otherWindow.requestActivate()
                tryVerify(() => focused() === null, 1000)
            } else if (d.to === "otherRow") {
                rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
            } else if (d.to === "otherMore") {
                rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Tab)
                compare(describe(focused()), "aiHistoryRowMore@Cuộc 1")
            } else if (d.to === "otherMenu") {
                const row = rowOf(page, 1)
                mouseClick(row, 40, row.height / 2, Qt.RightButton)
                tryCompare(page, "rowMenuOpen", true)
            } else {
                stripButton(page, d.to === "undo" ? "aiHistoryUndoStrip" : "aiHistoryTopStrip")
                        .forceActiveFocus(Qt.TabFocusReason)
            }
            wait(0)
            const kept = d.kind === "rename" && (d.to === "search" || d.to === "header" || d.to === "window")
            compare(d.kind === "rename" ? page.editingRowId : page.confirmRowId, kept ? hexId(2) : "")
            compare(log.sent.length, 0, "ending the work must not do anything")
            if (otherWindow) {
                otherWindow.destroy()
                otherWindow = null
                scene.Window.window.requestActivate()
                tryVerify(() => focused() !== null, 1000)
                wait(0)
                verify(isUsable(page, focused()), "back in the window: " + describe(focused()))
            }
        }

        function test_a_reply_takes_the_focus_from_nothing_that_is_still_there_data() {
            const rows = []
            for (const act of ["rename", "pin", "archive", "delete", "undo"])
                for (const where of ["search", "row", "header"])
                    for (const ok of [true, false])
                        rows.push({ tag: act + "-" + where + (ok ? "-done" : "-refused"), act: act, where: where, ok: ok })
            return rows
        }

        function test_a_reply_takes_the_focus_from_nothing_that_is_still_there(d) {
            const page = openPage(5)
            const log = watchPage(page)
            if (d.act === "rename") {
                page.beginRename(hexId(3))
                findByName(rowOf(page, 3), "aiHistoryRenameInput").text = "Tên mới"
                keyClick(Qt.Key_Return)
            } else if (d.act === "pin") {
                page.requestPin(hexId(3), true)
            } else if (d.act === "archive") {
                page.requestArchive(hexId(3), true)
            } else if (d.act === "delete") {
                page.beginDelete(hexId(3))
                keyClick(Qt.Key_Tab)
                keyClick(Qt.Key_Return)
            } else {
                page.showUndo(hexId(99), "Đã cất")
                stripButton(page, "aiHistoryUndoStrip").forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
            }
            compare(log.sent.length, 1)
            const there = d.where === "search" ? findByName(page, "aiHistorySearchInput")
                        : d.where === "header" ? headerButton : rowOf(page, 1)
            there.forceActiveFocus(Qt.TabFocusReason)
            if (d.where === "search") {
                there.text = "Cu"
                page.searchIme = { preeditText: "nay" }
            }
            const req = log.sent[0]
            let after = plainRows(5)
            if (d.ok) {
                if (d.act === "archive" || d.act === "delete")
                    after.splice(2, 1)
                page.actionSucceeded(req, page.rev, page.rev + 1)
            } else {
                page.actionFailed(req, "com.macosglass.IslandAI1.Error.ChatBusy")
            }
            verify(there.activeFocus, "the reply moved the focus to " + describe(focused()))
            requests = requests.slice(-1)
            if (d.ok)
                page.rev += 1
            sendReply(page, requests[requests.length - 1], listData(page, after), "")
            waitForPolish(drawnPanel)
            wait(0)
            verify(there.activeFocus, "the reload moved the focus to " + describe(focused()))
        }

        function test_a_hidden_button_never_keeps_the_focus_data() {
            return [{ tag: "menu-of-another-row" }, { tag: "undo-expires" }, { tag: "top-strip-goes" }]
        }

        function test_a_hidden_button_never_keeps_the_focus(d) {
            const page = openPage(3, { waitingStripSpec: { kind: "info", text: "Đang trả lời", actions: [{ text: "Dừng" }] } })
            const log = watchPage(page)
            if (d.tag === "undo-expires")
                page.showUndo(hexId(99), "Đã cất")
            page.beginRename(hexId(1))
            waitForPolish(drawnPanel)
            if (d.tag === "menu-of-another-row") {
                const row = rowOf(page, 2)
                hoverRow(row)
                mouseClick(row.moreButton)
                tryCompare(page, "rowMenuOpen", true)
                const pin = findMenuRows(page.rowMenuItem)[0]
                mouseClick(pin)
                compare(log.sent.length, 1)
                mouseMove(scene, 0, 0)
            } else if (d.tag === "undo-expires") {
                stripButton(page, "aiHistoryUndoStrip").forceActiveFocus(Qt.TabFocusReason)
                findByName(page, "aiHistoryUndoStrip")
                page.clearUndo()
            } else {
                stripButton(page, "aiHistoryTopStrip").forceActiveFocus(Qt.TabFocusReason)
                page.waitingStripSpec = null
            }
            wait(1)
            verify(isUsable(page, focused()), "focus is on " + describe(focused()))
        }

        function test_a_late_rename_reply_leaves_a_new_rename_alone() {
            const page = openPage(3)
            const log = watchPage(page)
            page.beginRename(hexId(1))
            keyClick(Qt.Key_Return)
            page.visible = false
            wait(1)
            page.visible = true
            sendReply(page, requests.pop(), listData(page, plainRows(3)), "")
            waitForPolish(drawnPanel)
            page.beginRename(hexId(1))
            const input = findByName(rowOf(page, 1), "aiHistoryRenameInput")
            input.text = "Tên thứ hai"
            rowOf(page, 1).renameIme = { preeditText: "nay" }
            page.actionSucceeded(log.sent[0], 1, 2)
            compare(page.editingRowId, hexId(1))
            compare(input.text, "Tên thứ hai")
            verify(input.activeFocus, "focus is on " + describe(focused()))
        }

        function test_a_refusal_of_another_list_is_not_shown() {
            const page = openPage(3)
            const log = watchPage(page)
            page.requestPin(hexId(1), true)
            page.setArchived(true)
            page.actionFailed(log.sent[0], "com.macosglass.IslandAI1.Error.ChatBusy")
            compare(page.actionErrorText, "")
        }

        function test_a_reload_does_not_scroll_back_to_the_focused_row() {
            const page = openPage(30)
            const list = listOf(page)
            rowOf(page, 3).forceActiveFocus(Qt.MouseFocusReason)
            list.contentY = list.originY + rowOf(page, 3).parent.y + 26
            waitForPolish(drawnPanel)
            const at = list.contentY - list.originY
            reload(page, plainRows(30))
            compare(list.contentY - list.originY, at)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
        }

        function test_scrolling_the_focused_row_away_does_not_scroll_back() {
            const page = openPage(30)
            const list = listOf(page)
            rowOf(page, 3).forceActiveFocus(Qt.TabFocusReason)
            const end = list.originY + list.contentHeight - list.height
            list.contentY = end
            list.forceLayout()
            waitForPolish(drawnPanel)
            wait(0)
            compare(list.contentY, list.originY + list.contentHeight - list.height)
            verify(isUsable(page, focused()), "focus is on " + describe(focused()))
        }

        function test_a_page_shown_again_has_the_focus_at_once_data() {
            return ["row", "more", "rename", "confirm", "rowMenu", "headerMenu", "undo", "search"]
                    .map(tag => ({ tag: tag }))
        }

        function test_a_page_shown_again_has_the_focus_at_once(d) {
            const page = openPage(3)
            if (d.tag === "row") {
                rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            } else if (d.tag === "more") {
                rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Tab)
                compare(describe(focused()), "aiHistoryRowMore@Cuộc 2")
            } else if (d.tag === "rename") {
                page.beginRename(hexId(2))
            } else if (d.tag === "confirm") {
                page.beginDelete(hexId(2))
            } else if (d.tag === "rowMenu") {
                const row = rowOf(page, 2)
                mouseClick(row, 40, row.height / 2, Qt.RightButton)
                tryCompare(page, "rowMenuOpen", true)
            } else if (d.tag === "headerMenu") {
                page.openHistoryMenu(moreAnchor)
                tryCompare(page, "historyMenuOpen", true)
            } else if (d.tag === "undo") {
                page.showUndo(hexId(99), "Đã cất")
                stripButton(page, "aiHistoryUndoStrip").forceActiveFocus(Qt.TabFocusReason)
            }
            page.visible = false
            wait(1)
            page.visible = true
            verify(isUsable(page, focused()), "focus is on " + describe(focused()))
            wait(1)
            verify(isUsable(page, focused()), "a turn later: " + describe(focused()))
        }

        function test_a_row_in_work_out_of_sight_data() {
            return [{ tag: "confirm-scroll" }, { tag: "confirm-reload" }, { tag: "rename-scroll" },
                    { tag: "rename-reload" }]
        }

        function test_a_row_in_work_out_of_sight(d) {
            const page = openPage(60)
            const log = watchPage(page)
            const list = listOf(page)
            const confirming = d.tag.startsWith("confirm")
            let input = null
            if (confirming) {
                page.beginDelete(hexId(2))
                keyClick(Qt.Key_Tab)
                compare(describe(focused()), "aiHistoryConfirmDelete@Cuộc 2")
            } else {
                page.beginRename(hexId(2))
                input = findByName(rowOf(page, 2), "aiHistoryRenameInput")
                input.text = "Đang gõ"
                rowOf(page, 2).renameIme = { preeditText: "nay" }
            }
            if (d.tag.endsWith("scroll")) {
                list.contentY = list.originY + list.contentHeight - list.height
                list.forceLayout()
                waitForPolish(drawnPanel)
            } else {
                const above = []
                for (let i = 61; i <= 100; ++i)
                    above.push(makeRow(hexId(i), "Mới " + i, "Hydrogen", "11:00", "today", false, ""))
                list.contentY = list.originY
                reload(page, above.concat(plainRows(60)))
            }
            wait(1)
            verify(list.itemAtIndex(page.findRowIndex(hexId(2))) === null, "the row must be out of the cache")
            if (confirming) {
                compare(page.confirmRowId, hexId(2))
                compare(describe(focused()), "aiHistoryConfirmCancel@Cuộc 2")
                keyClick(Qt.Key_Return)
                compare(log.deleted.length, 0)
                compare(page.confirmRowId, "")
            } else {
                compare(page.handleEscape(), false, "Esc belongs to the composed word")
                compare(page.editingRowId, hexId(2))
                compare(page.renameDraft, "Đang gõ")
                verify(input.activeFocus, "focus is on " + describe(focused()))
            }
        }

        function test_a_confirmation_ends_when_the_focus_cannot_stay() {
            const page = openPage(3)
            const log = watchPage(page)
            page.beginDelete(hexId(2))
            keyClick(Qt.Key_Tab)
            rowOf(page, 2).visible = false
            wait(1)
            verify(isUsable(page, focused()), "focus is on " + describe(focused()))
            compare(page.confirmRowId, "", "a confirmation is open while the focus is elsewhere")
        }

        function test_the_undo_strip_ends_when_the_undo_is_accepted_data() {
            return [{ tag: "done", ok: true }, { tag: "refused", ok: false }]
        }

        function test_the_undo_strip_ends_when_the_undo_is_accepted(d) {
            const page = openPage(3)
            const log = watchPage(page)
            page.showUndo(hexId(99), "Đã cất")
            const button = stripButton(page, "aiHistoryUndoStrip")
            button.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(log.sent.length, 1)
            // No list answers in this test: a lost reload must not leave the strip.
            if (d.ok)
                page.actionSucceeded(log.sent[0], page.rev, page.rev + 1)
            else
                page.actionFailed(log.sent[0], "com.macosglass.IslandAI1.Error.ChatBusy")
            wait(1)
            compare(page.undoItem === null, d.ok)
            verify(isUsable(page, focused()), "focus is on " + describe(focused()))
        }

        function test_a_row_button_is_enabled_only_while_visible() {
            const page = openPage(3)
            const row = rowOf(page, 2)
            const same = what => compare(row.moreButton.enabled, row.moreButton.visible, what)
            same("at rest")
            hoverRow(row)
            verify(row.moreButton.visible)
            same("hovered")
            mouseMove(scene, 0, 0)
            tryCompare(row.moreButton, "visible", false)
            same("left")
            rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            same("focused by key")
        }

        function test_the_error_state_ends_the_work() {
            const page = openPage(3)
            page.beginRename(hexId(2))
            findByName(page, "aiHistorySearchInput").forceActiveFocus(Qt.TabFocusReason)
            requests = []
            page.rev += 1
            sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            compare(page.editingRowId, "")
            verify(findByName(page, "aiHistorySearchInput").activeFocus)
        }

        function pressAll() {
            keyClick(Qt.Key_Return)
            keyClick(Qt.Key_Enter)
            keyClick(Qt.Key_Space)
        }

        function test_delete_is_sent_only_from_a_visible_focused_button() {
            const page = openPage(30)
            const log = watchPage(page)
            const list = listOf(page)
            const search = findByName(page, "aiHistorySearchInput")
            const confirm = () => {
                list.positionViewAtBeginning()
                list.forceLayout()
                page.beginDelete(hexId(2))
                compare(describe(focused()), "aiHistoryConfirmCancel@Cuộc 2")
            }
            const toDelete = () => {
                confirm()
                keyClick(Qt.Key_Tab)
                compare(describe(focused()), "aiHistoryConfirmDelete@Cuộc 2")
            }
            const scrollAway = () => {
                list.contentY = list.originY + list.contentHeight - list.height
                list.forceLayout()
                waitForPolish(drawnPanel)
                wait(0)
            }
            const none = what => compare(log.deleted.length, 0, what + " deleted")

            for (const key of [Qt.Key_Return, Qt.Key_Enter, Qt.Key_Space]) {
                confirm()
                keyClick(key)
                none("Hủy")
                compare(page.confirmRowId, "")
                pressAll()
                none("the row after Hủy")
                page.closeMenus()
            }
            for (const place of [search, headerButton, rowOf(page, 1), rowOf(page, 3)]) {
                confirm()
                place.forceActiveFocus(Qt.TabFocusReason)
                pressAll()
                none(describe(place))
                // What Space typed must not become a search of its own later on.
                search.text = ""
                page.closeMenus()
            }

            toDelete()
            scrollAway()
            pressAll()
            none("a button scrolled out of view")
            page.cancelDelete()

            toDelete()
            keyPress(Qt.Key_Space)
            scrollAway()
            keyRelease(Qt.Key_Space)
            none("a press ended out of view")
            page.cancelDelete()

            confirm()
            keyClick(Qt.Key_Tab)
            scrollAway()
            keyPress(Qt.Key_Space)
            list.positionViewAtBeginning()
            list.forceLayout()
            waitForPolish(drawnPanel)
            keyRelease(Qt.Key_Space)
            none("a press begun out of view")
            page.cancelDelete()

            toDelete()
            const above = []
            for (let i = 31; i <= 45; ++i)
                above.push(makeRow(hexId(i), "Mới " + i, "Hydrogen", "11:00", "today", false, ""))
            list.contentY = list.originY
            reload(page, above.concat(plainRows(30)))
            const button = findByName(rowOf(page, 2), "aiHistoryConfirmDelete")
            if (button && button.mapToItem(list, 0, 0).y + button.height > list.height)
                pressAll()
            none("a button a reload moved out of view")
            page.cancelDelete()
            reload(page, plainRows(30))

            // Return chooses the menu entry; the key that follows meets Hủy.
            list.positionViewAtBeginning()
            list.forceLayout()
            rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true)
            for (let i = 0; i < 4; ++i)
                keyClick(Qt.Key_Down)
            keyPress(Qt.Key_Space)
            keyRelease(Qt.Key_Space)
            compare(describe(focused()), "aiHistoryConfirmCancel@Cuộc 2")
            none("the menu")
            page.cancelDelete()

            toDelete()
            keyClick(Qt.Key_Return)
            compare(log.deleted.length, 1)
            pressAll()
            compare(log.deleted.length, 1, "a delete on its way is not sent again")
            page.actionFailed(log.sent[0], "com.macosglass.IslandAI1.Error.ChatBusy")
            compare(page.confirmRowId, "")
            compare(describe(focused()), "aiHistoryRow@Cuộc 2")
            pressAll()
            compare(log.deleted.length, 1, "a key after a refusal")
        }

        function test_the_search_field_shows_its_hint() {
            const page = openPage(3)
            const input = findByName(page, "aiHistorySearchInput")
            const hint = findByName(page, "aiHistorySearchHint")
            verify(hint !== null, "the hint must be an item of its own")
            verify(hint.visible && hint.width > 0 && hint.height > 0 && hint.opacity > 0)
            compare(hint.text, "Tìm theo tiêu đề…")
            page.searchIme = { preeditText: "nay" }
            compare(hint.visible, false, "a composed word hides the hint")
            page.searchIme = { preeditText: "" }
            compare(hint.visible, true)
            input.text = "a"
            compare(hint.visible, false, "text hides the hint")
            input.text = ""
            compare(hint.visible, true)
        }

        // ---- random users of the row actions ----

        function test_random_row_actions_data() {
            return Array.from({ length: 16 }, (v, i) => ({ tag: "seed-" + (i + 1), seed: i + 1 }))
        }

        function test_random_row_actions(d) {
            let state = d.seed >>> 0
            const rand = () => {
                state = (state + 0x6D2B79F5) >>> 0
                let t = Math.imul(state ^ (state >>> 15), 1 | state)
                t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
                return ((t ^ (t >>> 14)) >>> 0) / 4294967296
            }
            const pick = list => list[Math.floor(rand() * list.length)]
            let step = 0
            const trace = []
            const check = (cond, msg) => {
                if (!cond)
                    fail("seed=" + d.seed + " step=" + step + " [" + trace.slice(-6).join(", ") + "]: " + msg)
            }

            let seq = 0
            const item = () => ({ id: hexId(++seq), title: "Cuộc " + seq, pinned: false, archived: false })
            let store = []
            for (let i = 4 + Math.floor(rand() * 40); i > 0; --i)
                store.push(item())
            const listed = archived => store.filter(it => it.archived === archived)
                    .sort((a, b) => Number(b.pinned && !archived) - Number(a.pinned && !archived))
            const answerList = fail => {
                const req = requests.pop()
                requests = []
                if (!req)
                    return
                const q = parseHistoryVerb(req)
                const rows = listed(q.Archived).filter(it => it.title.indexOf(q.Search) >= 0)
                        .map(it => makeRow(it.id, it.title, "Hydrogen", "10:00", it.pinned ? "pinned" : "today", it.pinned, ""))
                sendReply(page, req, fail ? null : { Rows: rows, Next: "", Archived: listed(true).length, Total: store.length, Rev: page.rev },
                          fail ? "com.macosglass.IslandAI1.Error.HistoryError" : "")
            }

            // The page is closed and opened again while requests stay on their way.
            let page = null, log = null, list = null, search = null, opened = 0
            const pending = []
            let answered = 0
            // The confirmation a key or click of this step is aimed at.
            let armed = ""
            const open = () => {
                loader.setSource("")
                wait(1)
                page = loadPage(false, "366", { viewedChat: "" })
                log = watchPage(page)
                list = listOf(page)
                search = findByName(page, "aiHistorySearchInput")
                ++opened
                page.deleteRequested.connect(id => check(id === armed, "delete of " + id + " that nobody pressed"))
                page.refresh()
                answerList(false)
                waitForPolish(drawnPanel)
                page.focusSearch()
            }

            const rowUnder = it => {
                while (it && it.objectName !== "aiHistoryRow")
                    it = it.parent
                return it
            }
            const wholly = it => {
                const y = it.mapToItem(list, 0, 0).y
                return y >= -0.5 && y + it.height <= list.height + 0.5
            }
            const aim = it => {
                armed = it && it.objectName === "aiHistoryConfirmDelete" && it.visible && it.enabled && wholly(it)
                        ? rowUnder(it).chatId : ""
            }
            const key = k => {
                aim(focused())
                keyClick(k)
            }
            const click = (it, button) => {
                if (!it || !it.visible || !it.enabled || it.width <= 0)
                    return
                const at = it.mapToItem(drawnPanel, it.width / 2, it.height / 2)
                if (at.x < 0 || at.y < 0 || at.x >= drawnPanel.width || at.y >= drawnPanel.height)
                    return
                aim(it)
                mouseClick(it, it.objectName === "aiHistoryRow" ? 40 : it.width / 2, it.height / 2, button || Qt.LeftButton)
            }
            const rowItems = () => {
                const out = []
                for (let i = 0; i < page.rowCount; ++i) {
                    const slot = list.itemAtIndex(i)
                    if (slot && wholly(slot.rowItem))
                        out.push(slot.rowItem)
                }
                return out
            }
            const controls = () => {
                const out = []
                const walk = it => {
                    if (!it || !it.visible)
                        return
                    // Rows outside the Tab order are still there for the pointer.
                    if (it.enabled && (it.activeFocusOnTab || it.objectName.indexOf("aiHistoryRow") === 0))
                        out.push(it)
                    for (const kid of it.children)
                        walk(kid)
                }
                walk(page)
                return out
            }

            // A reply leaves the focus alone while what has it stays.
            const deliver = how => {
                // A menu that has just closed still has its button to hide.
                wait(1)
                const before = focused()
                let went = false
                const note = () => { if (!before.visible || !before.enabled) went = true }
                if (before) {
                    before.visibleChanged.connect(note)
                    before.enabledChanged.connect(note)
                }
                how()
                waitForPolish(drawnPanel)
                wait(1)
                let stays = false
                try {
                    before.visibleChanged.disconnect(note)
                    before.enabledChanged.disconnect(note)
                    stays = !went && isUsable(page, before)
                } catch (e) {
                    // It went with its row.
                }
                if (stays)
                    check(focused() === before, "a reply moved the focus from " + describe(before) + " to " + describe(focused()))
            }
            // What a reply to an action may touch.
            const snapshot = () => ({
                rename: page.editingRowId, draft: page.renameDraft, confirm: page.confirmRowId,
                undo: page.undoItem ? page.undoItem.id : "", error: page.actionErrorText,
                rowMenu: page.rowMenuOpen ? page.menuRowId : "", headerMenu: String(page.historyMenuOpen),
                locked: store.concat(gone).map(it => it.id).filter(id => page.hasOpenAction(id)).sort().join()
            })
            const gone = []
            const answerAction = () => deliver(() => {
                const sent = pending.shift()
                if (!sent)
                    return
                ++answered
                const at = sent.req.indexOf(":")
                const kind = sent.req.slice(0, at), data = JSON.parse(sent.req.slice(at + 1))
                const id = data.ID !== undefined ? data.ID : data.IDs[0]
                const outcome = rand()
                const ok = outcome >= 0.2
                const refusal = outcome < 0.1 ? "com.macosglass.IslandAI1.Error.ChatBusy" : "org.freedesktop.DBus.Error.NoReply"
                if (ok) {
                    const it = store.find(x => x.id === id)
                    if (it && kind === "chat-delete") {
                        store = store.filter(x => x.id !== id)
                        gone.push(it)
                    } else if (it && kind === "chat-pin") {
                        it.pinned = data.On
                    } else if (it && kind === "chat-archive") {
                        it.archived = data.On
                    } else if (it) {
                        it.title = data.Title
                    }
                }
                const before = snapshot()
                if (ok)
                    page.actionSucceeded(sent.req, page.rev, page.rev + 1)
                else
                    page.actionFailed(sent.req, refusal)
                const after = snapshot()
                const may = {}
                if (sent.opened === opened) {
                    may.locked = before.locked.split(",").filter(x => x !== id).join()
                    if (ok && kind === "chat-rename" && before.rename === id)
                        may.rename = may.draft = ""
                    if (kind === "chat-delete" && before.confirm === id)
                        may.confirm = ""
                    if (ok && kind === "chat-archive")
                        may.undo = data.On ? id : ""
                    if (ok && kind === "chat-delete" && before.undo === id)
                        may.undo = ""
                    if (!ok && refusal === "com.macosglass.IslandAI1.Error.ChatBusy")
                        may.error = "Dừng câu trả lời trước."
                }
                // A strip that appears takes room: a menu goes when its row no longer fits.
                if (before.rowMenu !== "" && after.rowMenu === "") {
                    const slot = list.itemAtIndex(page.findRowIndex(before.rowMenu))
                    if (!slot || !wholly(slot.rowItem))
                        may.rowMenu = ""
                }
                for (const field in before)
                    check(after[field] === before[field] || after[field] === may[field],
                          "the reply to " + sent.req + (sent.opened === opened ? "" : " of a closed page")
                          + " changed " + field + " from '" + before[field] + "' to '" + after[field] + "'")
                if (ok)
                    page.rev += 1
            })
            const collect = () => {
                while (log.sent.length)
                    pending.push({ req: log.sent.shift(), opened: opened })
            }

            const actions = {
                tab: () => key(rand() < 0.3 ? Qt.Key_Backtab : Qt.Key_Tab),
                enter: () => key(pick([Qt.Key_Return, Qt.Key_Enter, Qt.Key_Space])),
                escape: () => key(Qt.Key_Escape),
                arrow: () => key(pick([Qt.Key_Up, Qt.Key_Down])),
                menu: () => {
                    key(Qt.Key_Menu)
                    for (let i = Math.floor(rand() * 5); page.rowMenuOpen && i > 0; --i)
                        key(Qt.Key_Down)
                    if (page.rowMenuOpen && rand() < 0.85)
                        key(Qt.Key_Return)
                },
                rightClick: () => {
                    const rows = rowItems()
                    if (!rows.length)
                        return
                    click(pick(rows), Qt.RightButton)
                    if (page.rowMenuOpen && rand() < 0.8) {
                        const entries = findMenuRows(page.rowMenuItem).filter(r => r.enabled)
                        aim(null)
                        mouseClick(pick(entries))
                    }
                },
                click: () => click(pick(controls())),
                type: () => {
                    const it = focused()
                    if (it === search) {
                        search.text = pick(["", "", "Cuộc", "1", "khongco"])
                        page.applySearch(search.text)
                    } else if (it && it.objectName === "aiHistoryRenameInput") {
                        it.text = pick(["", "Tên " + (++seq), it.text + "a"])
                    }
                },
                compose: () => {
                    const row = rowUnder(focused())
                    if (focused() === search)
                        page.searchIme = { preeditText: page.searchComposing ? "" : "nay" }
                    else if (row && row.renaming)
                        row.renameIme = { preeditText: row.composing ? "" : "nay" }
                },
                scroll: () => {
                    if (page.rowCount > 0)
                        list.contentY = list.originY + rand() * Math.max(0, list.contentHeight - list.height)
                },
                change: () => deliver(() => {
                    const what = rand()
                    const i = Math.floor(rand() * store.length)
                    if (what < 0.35 || store.length === 0)
                        store.splice(i, 0, item())
                    else if (what < 0.65)
                        store.splice(i, 1)
                    else
                        store.splice(Math.floor(rand() * store.length), 0, store.splice(i, 1)[0])
                    page.rev += 1
                }),
                answerList: () => deliver(() => answerList(rand() < 0.08)),
                answerAction: answerAction,
                // Starts a rename or a confirmation, or goes on with the one in work.
                work: () => {
                    if (page.editingRowId === "" && page.confirmRowId === "") {
                        const rows = rowItems()
                        if (!rows.length)
                            return
                        if (rand() < 0.5)
                            page.beginRename(pick(rows).chatId)
                        else
                            page.beginDelete(pick(rows).chatId)
                    } else {
                        if (rand() < 0.6)
                            key(Qt.Key_Tab)
                        key(pick([Qt.Key_Return, Qt.Key_Space]))
                    }
                },
                header: () => headerButton.forceActiveFocus(Qt.TabFocusReason),
                archive: () => {
                    headerButton.forceActiveFocus(Qt.TabFocusReason)
                    page.setArchived(!page.archived)
                },
                expire: () => {
                    if (page.undoItem !== null)
                        page.clearUndo()
                },
                hide: () => {
                    collect()
                    page.visible = false
                    wait(1)
                    page.visible = true
                    check(isUsable(page, focused()), "shown again with the focus on " + describe(focused()))
                },
                reopen: () => {
                    collect()
                    open()
                },
                // The row in work goes far out of sight.
                away: () => {
                    if (page.editingRowId === "" && page.confirmRowId === "")
                        return
                    list.contentY = list.originY + (rand() < 0.5 ? 0 : Math.max(0, list.contentHeight - list.height))
                    list.forceLayout()
                },
                // The shown conversation is deleted by a late call.
                shownGone: () => deliver(() => {
                    const i = Math.floor(rand() * store.length)
                    if (i >= store.length)
                        return
                    page.viewedChat = store[i].id
                    gone.push(store.splice(i, 1)[0])
                    page.viewedChat = ""
                    page.rev += 1
                })
            }
            const names = ["tab", "tab", "tab", "enter", "enter", "enter", "escape", "arrow", "menu", "menu",
                           "rightClick", "rightClick", "click", "click", "click", "type", "type", "compose", "scroll",
                           "change", "change", "answerList", "answerList", "answerList", "answerAction", "answerAction",
                           "answerAction", "work", "work", "work", "away", "away", "shownGone", "reopen", "header",
                           "archive", "expire", "hide"]

            open()
            for (step = 1; step <= 40; ++step) {
                const name = names[Math.floor(rand() * (rand() < 0.93 ? names.length - 1 : names.length))]
                trace.push(name)
                armed = ""
                actions[name]()
                collect()
                if (rand() < 0.5)
                    deliver(() => answerList(false))
                waitForPolish(drawnPanel)
                wait(1)

                let inWork = 0
                for (let i = 0; i < page.rowCount; ++i) {
                    const slot = list.itemAtIndex(i)
                    if (slot && (slot.rowItem.renaming || slot.rowItem.confirming))
                        ++inWork
                }
                check(inWork <= 1 && !(page.editingRowId !== "" && page.confirmRowId !== ""),
                      "more than one row in work")
                if (page.visible) {
                    check(focused() === headerButton || isUsable(page, focused()),
                          "focus is on " + describe(focused()))
                    const at = rowUnder(focused())
                    check(page.confirmRowId === "" || (at !== null && at.chatId === page.confirmRowId),
                          "a confirmation is open while the focus is on " + describe(focused()))
                }
            }
            page.closeMenus()
        }

        // ---- selection mode ----

        function watchBulk(page) {
            const log = watchPage(page)
            log.archiveMany = []
            log.deleteMany = []
            log.downloadMany = []
            page.archiveManyRequested.connect((ids, no) => {
                const req = "chat-archive:" + JSON.stringify({ IDs: ids, On: true, No: no })
                log.archiveMany.push({ ids: ids.slice(), no: no, req: req })
                log.sent.push(req)
            })
            page.deleteManyRequested.connect((ids, no) => {
                const req = "chat-delete:" + JSON.stringify({ IDs: ids, No: no })
                log.deleteMany.push({ ids: ids.slice(), no: no, req: req })
                log.sent.push(req)
            })
            page.downloadManyRequested.connect(ids => {
                log.downloadMany.push(ids.slice())
            })
            return log
        }

        function makeHeaderFor(page, dark, size) {
            const w = Number(size)
            const pad = w >= 520 ? 16 : 12
            if (tempHeader) {
                tempHeader.destroy()
                tempHeader = null
            }
            const hdr = selectHeaderComponent.createObject(drawnPanel, {
                x: pad,
                y: pad,
                width: w - 2 * pad,
                theme: sharedTheme,
                title: Qt.binding(() => page.pageTitle),
                historyOpen: true,
                historyArchived: Qt.binding(() => page.archived),
                historySelecting: Qt.binding(() => page.selecting),
                historySelectAllEnabled: Qt.binding(() => page.selectAllEnabled),
                historyMenuOpen: Qt.binding(() => page.historyMenuOpen)
            })
            verify(hdr !== null, "failed to create AiHeader")
            hdr.selectCloseClicked.connect(() => page.endSelecting(false))
            hdr.selectAllClicked.connect(() => page.toggleAll())
            tempHeader = hdr
            return hdr
        }

        function enterSelectionByMenu(page) {
            page.openHistoryMenu(moreAnchor)
            tryVerify(() => page.historyMenuOpen, 1000, "history menu did not open")
            const entry = findByName(page.historyMenuItem.contentItem, "aiHistoryMenuSelect")
            verify(entry !== null, "missing aiHistoryMenuSelect")
            // The menu lays its rows out a frame after it has them.
            menuPlaces(page.historyMenuItem)
            mouseClick(entry)
            tryVerify(() => page.selecting === true, 1000, "Chọn nhiều… did not enter selection mode")
            waitForPolish(drawnPanel)
        }

        function makeBulkRows(count, start) {
            const rows = []
            const from = start || 1
            for (let i = 0; i < count; ++i) {
                const n = from + i
                rows.push(makeRow(hexId(n), "Cuộc " + n, "Hydrogen", "10:00", "today", false, ""))
            }
            return rows
        }

        function test_download_states_match_drawing_data() {
            return makeCases(["select-none", "select-many", "delete-many",
                              "zip-progress", "zip-done", "download-failed", "delete-all"])
        }

        function test_download_states_match_drawing(d) {
            const state = d.of === "delete-many" ? withFinalLine(d.of + d.suffix) : d.of + d.suffix
            const drawn = Drawing.states[state]
            if (d.of === "zip-progress" || d.of === "zip-done" || d.of === "download-failed"
                    || d.of === "delete-all") {
                matchDownloadState(d, state, drawn)
                return
            }
            const page = loadPage(d.dark, d.size, { viewedChat: hexId(2) })
            const hdr = makeHeaderFor(page, d.dark, d.size)
            page.refresh()
            verify(requests.length >= 1, state + ": expected initial request")
            sendReply(page, requests.shift(), {
                Rows: historyDataset(),
                Next: "",
                Archived: 3,
                Total: 21,
                Rev: 1
            }, "")
            tryVerify(() => page.rowCount === 21, 1000, state + ": rows did not load")
            waitForPolish(drawnPanel)

            enterSelectionByMenu(page)
            const listView = listOf(page)
            verify(listView !== null, state + ": missing list")

            if (d.of === "select-many" || d.of === "delete-many") {
                const delta = Drawing.states["select-none-light-" + d.size].group2.y - drawn.group2.y
                listView.contentY = listView.originY + delta
                listView.forceLayout()
                waitForPolish(drawnPanel)
                for (const idx of [2, 3, 4]) {
                    const slot = listView.itemAtIndex(idx)
                    verify(slot !== null, state + ": missing row " + idx)
                    mouseClick(slot.rowItem)
                }
                tryVerify(() => page.selectedCount === 3, 1000, state + ": expected 3 selected")
                if (d.of === "delete-many") {
                    const delBtn = findByName(page, "aiHistoryBarDelete")
                    verify(delBtn !== null, state + ": missing aiHistoryBarDelete")
                    mouseClick(delBtn)
                    tryVerify(() => page.confirmingMany === true, 1000, state + ": delete confirmation did not open")
                    const cancelBtn = findByName(page, "aiHistoryBarConfirmCancel")
                    tryVerify(() => cancelBtn && cancelBtn.activeFocus, 1000, state + ": Hủy must have focus")
                }
            }

            waitForPolish(drawnPanel)
            listView.forceLayout()
            const closeBtn = findByName(hdr, "aiHeaderSelectClose")
            const selectAllBtn = findByName(hdr, "aiHeaderSelectAll")
            tryVerify(() => closeBtn && closeBtn.visible && selectAllBtn && selectAllBtn.visible
                && selectAllBtn.x > 100 && Math.abs(closeBtn.y - (hdr.height - closeBtn.height) / 2) <= 1,
                1000, state + ": header buttons did not lay out (close=" + (closeBtn ? closeBtn.x + "," + closeBtn.y : "null")
                + " all=" + (selectAllBtn ? selectAllBtn.x + "," + selectAllBtn.y : "null") + ")")
            waitForPolish(drawnPanel)

            const found = []
            const check = (item, name) => {
                const diff = drawing.differences(item, state, name)
                if (diff)
                    found.push(diff)
            }

            check(hdr, "head")
            check(closeBtn, "close")
            if (closeBtn)
                checkGlyph(findGlyphIn(closeBtn), "close", drawn.close.fg, state + " close")
            check(findByName(hdr, "aiHeaderBrand"), "title")
            check(findByName(hdr, "aiHeaderTitle"), "titleText")
            check(selectAllBtn, "selectAll")

            check(findByName(page, "aiHistorySearch"), "search")
            check(findByName(page, "aiHistorySearchIcon"), "searchIcon")
            check(findByName(page, "aiHistorySearchHint"), "searchText")
            check(findByName(page, "aiHistoryBody"), "body")

            for (let i = 0; i < 6; ++i) {
                const gName = "group" + i
                if (!drawn[gName] || drawn[gName].clipped)
                    continue
                const matches = findAllByName(listView, "aiHistoryGroup").filter(g => g.visible && g.text === drawn[gName].text)
                if (matches.length !== 1)
                    found.push(state + " " + gName + ": found " + matches.length)
                else
                    check(matches[0], gName)
            }

            for (let i = 0; i < 21; ++i) {
                const rName = "row" + i
                if (!drawn[rName] || drawn[rName].clipped)
                    continue
                const slot = listView.itemAtIndex(i)
                verify(slot !== null, state + ": missing delegate " + i)
                const row = slot.rowItem
                check(row, rName)
                check(findByName(row, "aiHistoryRowBox"), "rowBox" + i)
                const boxGlyph = findGlyphIn(findByName(row, "aiHistoryRowBox"))
                const wantChecked = d.of !== "select-none" && i >= 2 && i <= 4
                checkGlyph(boxGlyph, wantChecked ? "checkboxOn" : "checkboxOff", drawn["rowBox" + i].fg, state + " rowBox" + i)
                check(findByName(row, "aiHistoryRowTitle"), "rowTitle" + i)
                check(findByName(row, "aiHistoryRowMeta"), "rowMeta" + i)
                if (drawn["rowPin" + i])
                    check(findByName(row, "aiHistoryRowPin"), "rowPin" + i)
                if (drawn["rowOpen" + i])
                    check(findByName(row, "aiHistoryRowOpen"), "rowOpen" + i)
            }

            check(findByName(page, "aiScrollThumb"), "thumb")
            check(findByName(page, "aiHistoryBar"), "shelf")
            if (d.of === "delete-many") {
                check(findByName(page, "aiHistoryBarConfirmText"), "shelfText")
                check(findByName(page, "aiHistoryBarConfirmCancel"), "shelfAction0")
                check(findByName(page, "aiHistoryBarConfirmDelete"), "shelfAction1")
            } else {
                const a0 = findByName(page, "aiHistoryBarDownload")
                const a1 = findByName(page, "aiHistoryBarArchive")
                const a2 = findByName(page, "aiHistoryBarDelete")
                check(a0, "shelfAction0")
                check(a1, "shelfAction1")
                check(a2, "shelfAction2")
                if (a0) checkGlyph(findGlyphIn(a0), "download", drawn.shelfAction0.fg, state + " shelfAction0")
                if (a1) checkGlyph(findGlyphIn(a1), "archive", drawn.shelfAction1.fg, state + " shelfAction1")
                if (a2) checkGlyph(findGlyphIn(a2), "trash", drawn.shelfAction2.fg, state + " shelfAction2")
            }

            compare(found.join("\n"), "", state)
        }

        // 2026-12-25-island-ai-small-ui-design.md, change 3: while the bar asks, a second
        // line makes it taller by one small line. The drawing has one line.
        function withFinalLine(state) {
            const drawn = Drawing.states[state], now = Object.assign({}, drawn), line = sharedTheme.metaLine
            const move = (name, dy, dh) => now[name] = Object.assign({}, drawn[name], { y: drawn[name].y + dy, h: drawn[name].h + dh })
            move("body", 0, -line)
            move("shelf", -line, line)
            move("shelfText", -line, 0)
            move("shelfAction0", -line / 2, 0)
            move("shelfAction1", -line / 2, 0)
            // The thumb stands for the shorter list: its place goes with the height of the
            // list, its length with the square of it, never under the shortest.
            const by = now.body.h / drawn.body.h, thumb = drawn.thumb
            now.thumb = Object.assign({}, thumb, { y: drawn.body.y + Math.round((thumb.y - drawn.body.y) * by),
                                                   h: Math.max(sharedTheme.minimum, Math.round(thumb.h * by * by)) })
            for (const key in drawn)
                if (/^(row|group)\d+$/.test(key) && drawn[key].y + drawn[key].h > now.body.y + now.body.h)
                    now[key] = Object.assign({}, drawn[key], { clipped: true })
            const name = state + " with the final line"
            Drawing.states[name] = now
            return name
        }

        function test_selection_survives_paging_and_search() {
            const page = loadPage(false, "366", { viewedChat: hexId(2) })
            const log = watchBulk(page)
            page.refresh()
            const p1 = makeBulkRows(20, 1)
            const p2 = makeBulkRows(10, 21)
            sendReply(page, requests.shift(), { Rows: p1, Next: "cur2", Archived: 0, Total: 30, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 20, 1000)

            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            compare(page.selectedCount, 1)

            // Load page 2 by scrolling to bottom.
            const list = listOf(page)
            list.contentY = Math.max(list.originY, list.originY + list.contentHeight - list.height)
            tryVerify(() => requests.length >= 1, 1000, "next page not requested")
            sendReply(page, requests.shift(), { Rows: p2, Next: "", Archived: 0, Total: 30, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 30, 1000)
            compare(page.selectedCount, 1)
            list.positionViewAtIndex(25, ListView.Contain)
            list.forceLayout()
            mouseClick(rowOf(page, 26))
            compare(page.selectedCount, 2)

            // Search hides both selected rows, count stays 2.
            const search = findByName(page, "aiHistorySearchInput")
            search.text = "Cuộc 3"
            tryVerify(() => requests.length >= 1, 1000, "search not requested")
            sendReply(page, requests.shift(), { Rows: [makeRow(hexId(3), "Cuộc 3", "Hydrogen", "10:00", "today", false, "")], Next: "", Archived: 0, Total: 30, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 1, 1000)
            compare(page.selectedCount, 2)
            compare(rowOf(page, 3).selected, false)
            mouseClick(rowOf(page, 3))
            compare(page.selectedCount, 3)

            // Reload while searching keeps all 3.
            requests = []
            page.rev += 1
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), { Rows: [makeRow(hexId(3), "Cuộc 3", "Hydrogen", "10:00", "today", false, "")], Next: "", Archived: 0, Total: 30, Rev: 2 }, "")
            tryVerify(() => page.rowCount === 1, 1000)
            compare(page.selectedCount, 3)

            // Clear search and verify all 3 remain checked.
            page.clearSearch()
            tryVerify(() => requests.length >= 1, 1000)
            sendReply(page, requests.shift(), { Rows: p1.concat(p2), Next: "", Archived: 0, Total: 30, Rev: 2 }, "")
            tryVerify(() => page.rowCount === 30, 1000)
            compare(page.selectedCount, 3)
            list.positionViewAtBeginning()
            list.forceLayout()
            compare(rowOf(page, 1).selected, true)
            compare(rowOf(page, 3).selected, true)

            mouseClick(findByName(page, "aiHistoryBarDownload"))
            compare(log.downloadMany.length, 1)
            compare(log.downloadMany[0].slice().sort(), [hexId(1), hexId(3), hexId(26)].sort())
            verify(page.selecting, "downloadManyRequested must not exit selection mode")
        }

        function test_live_chat_in_selection_locks_archive_and_delete() {
            const page = openPage(4, { liveChat: hexId(2) })
            const log = watchBulk(page)
            enterSelectionByMenu(page)

            const dl = findByName(page, "aiHistoryBarDownload")
            const arch = findByName(page, "aiHistoryBarArchive")
            const del = findByName(page, "aiHistoryBarDelete")
            mouseClick(rowOf(page, 1))
            compare(dl.enabled, true)
            compare(arch.enabled, true)
            compare(del.enabled, true)
            compare(findByName(page, "aiHistorySelectLiveStrip").visible, false)

            // Selecting the live chat locks archive and delete, shows strip, keeps zip on.
            mouseClick(rowOf(page, 2))
            compare(page.hasLiveSelected, true)
            compare(dl.enabled, true)
            compare(arch.enabled, false)
            compare(del.enabled, false)
            const strip = findByName(page, "aiHistorySelectLiveStrip")
            verify(strip.visible, "live warning strip must show")
            compare(findByName(strip, "aiStripText").text, "Dừng câu trả lời trước.")
            mouseClick(dl)
            compare(log.downloadMany.length, 1)
            compare(log.downloadMany[0].slice().sort(), [hexId(1), hexId(2)].sort())
            page.requestArchiveMany(false)
            page.beginDeleteMany(false)
            compare(log.archiveMany.length, 0)
            compare(page.confirmingMany, false)

            // Live chat starting on an already-selected row dismisses confirmation.
            mouseClick(rowOf(page, 2))
            compare(strip.visible, false)
            mouseClick(del)
            compare(page.confirmingMany, true)
            page.liveChat = hexId(1)
            compare(page.confirmingMany, false)
            compare(arch.enabled, false)
            compare(del.enabled, false)
            verify(strip.visible)
            page.liveChat = ""
            compare(strip.visible, false)
            compare(arch.enabled, true)
            compare(del.enabled, true)
        }

        function test_esc_leaves_selection_first() {
            const page = openPage(5)
            let closed = 0
            page.close.connect(() => { closed += 1 })
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(rowOf(page, 2))
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            compare(page.confirmingMany, true)
            verify(findByName(page, "aiHistoryBarConfirmCancel").activeFocus)

            keyClick(Qt.Key_Escape)
            compare(page.confirmingMany, false)
            compare(page.selecting, true)
            compare(page.selectedCount, 2)
            compare(closed, 0)

            keyClick(Qt.Key_Escape)
            compare(page.selecting, false)
            compare(page.selectedCount, 0)
            compare(closed, 0)

            keyClick(Qt.Key_Escape)
            compare(closed, 1)

            // Selection mode exits before clearing search; IME composing blocks Escape.
            enterSelectionByMenu(page)
            const search = findByName(page, "aiHistorySearchInput")
            search.forceActiveFocus(Qt.TabFocusReason)
            search.text = "Cuộc"
            page.searchIme = { preeditText: "nay" }
            keyClick(Qt.Key_Escape)
            compare(page.selecting, true)
            page.searchIme = { preeditText: "" }
            keyClick(Qt.Key_Escape)
            compare(page.selecting, false)
            compare(search.text, "Cuộc")
        }

        function test_choose_all_over_several_pages() {
            const page = loadPage(false, "366", { viewedChat: hexId(2) })
            page.refresh()
            const p1 = makeBulkRows(2, 1)
            const p2 = makeBulkRows(2, 3)
            const p3 = makeBulkRows(2, 5)
            sendReply(page, requests.shift(), { Rows: p1, Next: "c2", Archived: 0, Total: 6, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 2, 1000)

            enterSelectionByMenu(page)
            const dl = findByName(page, "aiHistoryBarDownload")
            const arch = findByName(page, "aiHistoryBarArchive")
            const del = findByName(page, "aiHistoryBarDelete")

            // toggleAll loads pages 2 and 3, locking bar buttons while loading.
            page.toggleAll()
            compare(page.selectingAll, true)
            compare(page.selectedCount, 2)
            compare(dl.enabled, false)
            compare(arch.enabled, false)
            compare(del.enabled, false)
            tryVerify(() => requests.length === 1, 1000)
            compare(parseHistoryVerb(requests[0]).Cursor, "c2")
            sendReply(page, requests.shift(), { Rows: p2, Next: "c3", Archived: 0, Total: 6, Rev: 1 }, "")
            tryVerify(() => requests.length === 1, 1000)
            compare(page.selectingAll, true)
            compare(page.selectedCount, 4)
            compare(dl.enabled, false)
            compare(parseHistoryVerb(requests[0]).Cursor, "c3")
            sendReply(page, requests.shift(), { Rows: p3, Next: "", Archived: 0, Total: 6, Rev: 1 }, "")
            tryVerify(() => !page.selectingAll, 1000)
            compare(page.selectedCount, 6)
            compare(dl.enabled, true)
            compare(arch.enabled, true)
            compare(del.enabled, true)

            // Pressing again chooses none.
            page.toggleAll()
            compare(page.selectedCount, 0)
            compare(dl.enabled, false)

            // Failed page stops loading and keeps what was already chosen.
            page.endSelecting(false)
            page.visible = false
            requests = []
            page.visible = true
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), { Rows: p1, Next: "c2", Archived: 0, Total: 6, Rev: 2 }, "")
            tryVerify(() => page.rowCount === 2, 1000)
            enterSelectionByMenu(page)
            page.toggleAll()
            compare(page.selectingAll, true)
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            tryVerify(() => !page.selectingAll, 1000)
            compare(page.selectedCount, 2)
            compare(dl.enabled, true)

            // Changing search while loading stops it and keeps what was chosen.
            page.retryNext()
            tryVerify(() => requests.length === 1, 1000)
            // Restart toggleAll with pending next load.
            page.toggleAll()
            compare(page.selectingAll, true)
            const search = findByName(page, "aiHistorySearchInput")
            search.text = "Cuộc 5"
            compare(page.selectingAll, false)
            sendReply(page, requests.shift(), { Rows: p2, Next: "c3", Archived: 0, Total: 6, Rev: 2 }, "")
            compare(page.selectedCount, 2)
        }

        function test_selection_drops_vanished_row() {
            const page = openPage(4)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(rowOf(page, 2))
            mouseClick(rowOf(page, 3))
            compare(page.selectedCount, 3)

            // Confirming delete, then row 2 vanishes on reload: dropped and confirm closed.
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            compare(page.confirmingMany, true)
            reload(page, [
                makeRow(hexId(1), "Cuộc 1", "Hydrogen", "10:00", "today", false, ""),
                makeRow(hexId(3), "Cuộc 3", "Hydrogen", "10:00", "today", false, ""),
                makeRow(hexId(4), "Cuộc 4", "Hydrogen", "10:00", "today", false, "")
            ])
            compare(page.confirmingMany, false)
            compare(page.selectedCount, 2)
            compare(rowOf(page, 1).selected, true)
            compare(rowOf(page, 3).selected, true)

            // Failed full reload keeps existing selection.
            requests = []
            page.rev += 1
            sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            tryVerify(() => page.hasError, 1000)
            compare(page.selectedCount, 2)
        }

        function test_selection_1000_limit() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const log = watchBulk(page)
            page.refresh()
            const rows1001 = makeBulkRows(1001, 1)
            sendReply(page, requests.shift(), { Rows: rows1001, Next: "", Archived: 0, Total: 1001, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 1001, 1000)

            enterSelectionByMenu(page)
            page.toggleAll()
            compare(page.selectedCount, 1001)
            const dl = findByName(page, "aiHistoryBarDownload")
            const arch = findByName(page, "aiHistoryBarArchive")
            const del = findByName(page, "aiHistoryBarDelete")
            compare(dl.enabled, false)
            compare(arch.enabled, false)
            compare(del.enabled, false)
            page.requestDownloadMany()
            page.requestArchiveMany(false)
            page.beginDeleteMany(false)
            compare(log.downloadMany.length, 0)
            compare(log.archiveMany.length, 0)
            compare(page.confirmingMany, false)

            // Dropping to 1000 re-enables all three buttons.
            page.toggleSelected(hexId(1001))
            compare(page.selectedCount, 1000)
            compare(dl.enabled, true)
            compare(arch.enabled, true)
            compare(del.enabled, true)
        }

        function test_selection_keyboard_and_focus() {
            const page = openPage(5)
            const log = watchBulk(page)
            // Initial focus stays on the row that had it.
            rowOf(page, 3).forceActiveFocus(Qt.TabFocusReason)
            page.startSelecting()
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")

            // Rows are checkboxes; Space, Return and click toggle; never open/menu/rename/pin.
            compare(rowOf(page, 3).Accessible.role, Accessible.CheckBox)
            compare(rowOf(page, 3).Accessible.checked, false)
            keyClick(Qt.Key_Space)
            compare(rowOf(page, 3).selected, true)
            compare(rowOf(page, 3).Accessible.checked, true)
            keyClick(Qt.Key_Return)
            compare(rowOf(page, 3).selected, false)
            keyClick(Qt.Key_Enter)
            compare(rowOf(page, 3).selected, true)
            compare(log.opened.length, 0)
            keyClick(Qt.Key_Menu)
            compare(page.rowMenuOpen, false)
            page.beginRename(hexId(3))
            compare(page.editingRowId, "")
            page.requestPin(hexId(3), true, true)
            compare(log.sent.length, 0)
            mouseClick(rowOf(page, 3), 20, 20, Qt.RightButton)
            compare(page.rowMenuOpen, false)

            // Entering with no focused row focuses the first row.
            page.endSelecting(true)
            headerButton.forceActiveFocus(Qt.TabFocusReason)
            page.startSelecting()
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")

            // Delete confirmation focus starts on Hủy; HHH guards Xóa.
            keyClick(Qt.Key_Space)
            compare(page.selectedCount, 1)
            const del = findByName(page, "aiHistoryBarDelete")
            del.forceActiveFocus(Qt.TabFocusReason)
            keyPress(Qt.Key_Space)
            keyRelease(Qt.Key_Space)
            const cancelBtn = findByName(page, "aiHistoryBarConfirmCancel")
            const confirmDelBtn = findByName(page, "aiHistoryBarConfirmDelete")
            verify(page.confirmingMany)
            verify(cancelBtn.activeFocus)

            // Leaving confirmation to another row ends it without deleting.
            rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            compare(page.confirmingMany, false)
            compare(log.deleteMany.length, 0)

            // Key released on confirm Xóa without beginning on it does not delete.
            page.beginDeleteMany(true)
            keyClick(Qt.Key_Tab)
            verify(confirmDelBtn.activeFocus)
            keyRelease(Qt.Key_Space)
            compare(log.deleteMany.length, 0)

            // Fresh press on confirm Xóa deletes.
            keyClick(Qt.Key_Return)
            compare(log.deleteMany.length, 1)
        }

        function test_selection_refused_and_accepted_actions() {
            const page = openPage(5)
            const log = watchBulk(page)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(rowOf(page, 2))
            compare(page.selectedCount, 2)

            const cases = [
                { err: "com.macosglass.IslandAI1.Error.ChatBusy", text: "Dừng câu trả lời trước." },
                { err: "com.macosglass.IslandAI1.Error.NoRoom", text: "Lịch sử đã đầy 50 MB." },
                { err: "com.macosglass.IslandAI1.Error.HistoryError", text: "Không lưu được lịch sử." },
                { err: "", text: "" }
            ]
            for (const c of cases) {
                page.requestArchiveMany(true)
                const sent = log.archiveMany[log.archiveMany.length - 1]
                verify(sent.no > 0)
                // Wrong action number is ignored.
                const wrong = "chat-archive:" + JSON.stringify({ IDs: sent.ids, On: true, No: sent.no + 999 })
                page.actionFailed(wrong, "com.macosglass.IslandAI1.Error.NoRoom")
                compare(page.actionErrorText, "")
                page.actionFailed(sent.req, c.err)
                compare(page.selecting, true)
                compare(page.selectedCount, 2)
                compare(page.actionErrorText, c.text)
                if (requests.length)
                    sendReply(page, requests.shift(), listData(page, plainRows(5)), "")
            }

            // A late reply from an earlier selection session does not end a new one.
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            page.requestArchiveMany(true)
            const oldArch = log.archiveMany[log.archiveMany.length - 1]
            page.endSelecting(false)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 3))
            page.actionSucceeded(oldArch.req, 3, 4)
            compare(page.selecting, true)
            compare(page.selectedCount, 1)

            // Accepted archive-many ends selection with no undo strip.
            const before = log.archiveMany.length
            page.requestArchiveMany(true)
            compare(log.archiveMany.length, before + 1, "no new request was sent")
            const arch = log.archiveMany[log.archiveMany.length - 1]
            page.actionSucceeded(arch.req, 1, 2)
            compare(page.selecting, false)
            compare(page.selectedCount, 0)
            compare(page.undoItem, null)

            // Accepted delete-many ends selection with no undo strip.
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            page.beginDeleteMany(true)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
            const del = log.deleteMany[log.deleteMany.length - 1]
            page.actionFailed(del.req, "com.macosglass.IslandAI1.Error.ChatBusy")
            compare(page.confirmingMany, false)
            compare(page.selecting, true)
            compare(page.actionErrorText, "Dừng câu trả lời trước.")
            page.beginDeleteMany(true)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
            const del2 = log.deleteMany[log.deleteMany.length - 1]
            page.actionSucceeded(del2.req, 2, 3)
            compare(page.selecting, false)
            compare(page.selectedCount, 0)
            compare(page.undoItem, null)
        }

        function test_closing_page_or_tab_in_selection() {
            const page = openPage(5)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            compare(page.selecting, true)
            compare(page.confirmingMany, true)
            compare(page.selectedCount, 1)

            // Hiding tab/page clears selection mode and confirmation.
            page.visible = false
            compare(page.selecting, false)
            compare(page.confirmingMany, false)
            compare(page.selectedCount, 0)
            page.visible = true
            tryVerify(() => requests.length >= 1, 1000)
            sendReply(page, requests.shift(), listData(page, plainRows(5)), "")
            tryVerify(() => page.rowCount === 5, 1000)
            compare(page.selecting, false)

            // Sign-out clears selection mode.
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 2))
            page.phase = "login"
            compare(page.selecting, false)
            compare(page.selectedCount, 0)

            // Closing loader destroys cleanly.
            loader.setSource("")
            compare(loader.item, null)
        }

        function chooseForDelete(page, numbers) {
            for (const n of numbers)
                page.toggleSelected(hexId(n))
            const del = findByName(page, "aiHistoryBarDelete")
            del.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            keyClick(Qt.Key_Tab)
        }

        function test_double_click_on_delete_does_not_delete() {
            const page = openPage(5)
            const log = watchBulk(page)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            waitForPolish(drawnPanel)
            const del = findByName(page, "aiHistoryBarDelete")
            const confirm = findByName(page, "aiHistoryBarConfirmDelete")
            const bar = findByName(page, "aiHistoryBar")
            mouseClick(del, del.width - 24, del.height / 2)
            tryVerify(() => page.confirmingMany && confirm.visible && confirm.x >= 0, 1000)
            waitForPolish(drawnPanel)
            const second = confirm.mapToItem(del, confirm.width / 2, confirm.height / 2)
            verify(del.contains(second), "the second click of the test must be where the first one can be")
            mouseClick(confirm)
            compare(log.deleteMany.length, 0, "a double click must not delete")
            compare(page.confirmingMany, true)
            tryVerify(() => !confirm.guarded, 3000)
            mouseClick(confirm)
            compare(log.deleteMany.length, 1)
        }

        function test_focus_after_deleting_chosen_rows_data() {
            return [
                { tag: "middle", chosen: [2, 3, 4], from: 3, left: [1, 5], want: 5, reloadFirst: false },
                { tag: "last", chosen: [3, 4, 5], from: 4, left: [1, 2], want: 2, reloadFirst: false },
                { tag: "reload-before-reply", chosen: [2, 3, 4], from: 3, left: [1, 5], want: 5, reloadFirst: true },
                { tag: "own-row-kept", chosen: [2, 3], from: 4, left: [1, 4, 5], want: 4, reloadFirst: false }
            ]
        }

        function test_focus_after_deleting_chosen_rows(d) {
            const page = openPage(5)
            const log = watchBulk(page)
            rowOf(page, d.from).forceActiveFocus(Qt.TabFocusReason)
            page.startSelecting()
            chooseForDelete(page, d.chosen)
            keyClick(Qt.Key_Return)
            compare(log.deleteMany.length, 1)
            const rows = d.left.map(n => makeRow(hexId(n), "Cuộc " + n, "Hydrogen", "10:00", "today", false, ""))
            if (d.reloadFirst) {
                reload(page, rows)
                page.actionSucceeded(log.deleteMany[0].req, 1, 2)
            } else {
                page.actionSucceeded(log.deleteMany[0].req, 1, 2)
                reload(page, rows)
            }
            compare(page.selecting, false)
            tryVerify(() => describe(focused()) === "aiHistoryRow@Cuộc " + d.want, 1000,
                      "focus is on " + describe(focused()))
        }

        function test_late_bulk_success_drops_its_ids_from_a_new_selection() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const log = watchBulk(page)
            page.refresh()
            sendReply(page, requests.shift(), { Rows: makeBulkRows(20, 1), Next: "c2", Archived: 0, Total: 40, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 20, 1000)
            enterSelectionByMenu(page)
            chooseForDelete(page, [1])
            keyClick(Qt.Key_Return)
            compare(log.deleteMany.length, 1)
            page.endSelecting(false)
            enterSelectionByMenu(page)
            page.toggleSelected(hexId(1))
            page.toggleSelected(hexId(2))
            page.actionSucceeded(log.deleteMany[0].req, 1, 2)
            compare(page.selecting, true)
            compare(page.selectedCount, 1)
        }

        function test_choose_all_during_a_reload() {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            const p1 = makeBulkRows(20, 1)
            sendReply(page, requests.shift(), { Rows: p1, Next: "c2", Archived: 0, Total: 30, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 20, 1000)
            enterSelectionByMenu(page)
            requests = []
            page.rev += 1
            compare(requests.length, 1)
            compare(page.selectAllEnabled, false, "the list is being read again")
            sendReply(page, requests.shift(), { Rows: p1, Next: "c2", Archived: 0, Total: 30, Rev: 2 }, "")
            page.toggleAll()
            tryVerify(() => requests.length === 1, 1000, "the next page was not asked for")
            compare(parseHistoryVerb(requests[0]).Cursor, "c2")
            sendReply(page, requests.shift(), { Rows: makeBulkRows(10, 21), Next: "", Archived: 0, Total: 30, Rev: 2 }, "")
            tryVerify(() => !page.selectingAll, 1000)
            compare(page.selectedCount, 30)
        }

        function test_choose_all_again_chooses_none_when_pages_were_dropped() {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            const first = { Rows: makeBulkRows(20, 1), Next: "c2", Archived: 0, Total: 30, Rev: 1 }
            const second = { Rows: makeBulkRows(10, 21), Next: "", Archived: 0, Total: 30, Rev: 1 }
            sendReply(page, requests.shift(), first, "")
            tryVerify(() => page.rowCount === 20, 1000)
            enterSelectionByMenu(page)
            page.toggleAll()
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), second, "")
            tryVerify(() => page.selectedCount === 30 && !page.selectingAll, 1000)
            // A search and its end leave only the first page on screen.
            const search = findByName(page, "aiHistorySearchInput")
            search.text = "Cuộc 7"
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), { Rows: makeBulkRows(1, 7), Next: "", Archived: 0, Total: 30, Rev: 1 }, "")
            page.clearSearch()
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), first, "")
            tryVerify(() => page.rowCount === 20, 1000)
            compare(page.selectedCount, 30)
            page.toggleAll()
            tryVerify(() => requests.length === 1, 1000)
            sendReply(page, requests.shift(), second, "")
            tryVerify(() => !page.selectingAll, 1000)
            compare(page.selectedCount, 0)
        }

        function test_header_close_returns_to_the_row_data() {
            return [{ tag: "mouse", byKey: false }, { tag: "keyboard", byKey: true }]
        }

        function test_header_close_returns_to_the_row(d) {
            const page = openPage(5)
            const hdr = makeHeaderFor(page, false, "366")
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 3))
            const close = findByName(hdr, "aiHeaderSelectClose")
            tryVerify(() => close.visible && close.width > 0
                && Math.abs(close.y - (hdr.height - close.height) / 2) <= 1, 1000)
            waitForPolish(hdr)
            waitForRendering(hdr)
            if (d.byKey) {
                close.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Return)
            } else {
                mouseClick(close)
            }
            compare(page.selecting, false)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
        }

        function test_screen_reader_can_toggle_a_row() {
            const page = openPage(3)
            enterSelectionByMenu(page)
            rowOf(page, 2).Accessible.toggleAction()
            compare(rowOf(page, 2).selected, true)
            rowOf(page, 2).Accessible.toggleAction()
            compare(rowOf(page, 2).selected, false)
        }

        // ---- downloads and delete all ----

        function exportOf(state, done, total, name) {
            return { State: state, Done: done === undefined ? 0 : done, Total: total === undefined ? 24 : total,
                     Name: name || "island-ai-2026-12-23.zip", Folder: "/home/u/Downloads" }
        }

        function watchExport(page) {
            const log = { cancel: 0, close: 0, retry: 0, folders: [], deleteAll: [] }
            page.exportCancelRequested.connect(() => { log.cancel += 1 })
            page.exportCloseRequested.connect(() => { log.close += 1 })
            page.exportRetryRequested.connect(() => { log.retry += 1 })
            page.exportFolderRequested.connect(folder => { log.folders.push(folder) })
            page.deleteAllRequested.connect(no => {
                log.deleteAll.push({ no: no, req: "chat-delete-all:" + JSON.stringify({ No: no }) })
            })
            return log
        }

        function stripPart(page, name) {
            const strip = findByName(page, "aiExportStrip")
            verify(strip !== null, "missing aiExportStrip")
            return name ? findByName(strip, name) : strip
        }

        function menuEntry(page, name) {
            page.openHistoryMenu(moreAnchor)
            tryVerify(() => page.historyMenuOpen, 1000, "history menu did not open")
            const entry = findByName(page.historyMenuItem.contentItem, name)
            verify(entry !== null, "missing " + name)
            return entry
        }

        function entryEnabled(page, name) {
            const on = menuEntry(page, name).enabled
            page.closeMenus()
            tryVerify(() => !page.historyMenuOpen, 1000)
            return on
        }

        function askDeleteAll(page) {
            mouseClick(menuEntry(page, "aiHistoryMenuDeleteAll"))
            tryVerify(() => page.confirmingAll === true, 1000, "Xóa toàn bộ lịch sử… did not ask")
            waitForPolish(drawnPanel)
        }

        function matchDownloadState(d, state, drawn) {
            const page = loadPage(d.dark, d.size, { viewedChat: hexId(2) })
            const hdr = makeHeaderFor(page, d.dark, d.size)
            page.refresh()
            sendReply(page, requests.shift(), { Rows: historyDataset(), Next: "", Archived: 3, Total: 24, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 21, 1000, state + ": rows did not load")
            waitForPolish(drawnPanel)
            if (d.of === "zip-progress")
                page.exportState = exportOf("running", 12)
            else if (d.of === "zip-done")
                page.exportState = exportOf("done", 24)
            else if (d.of === "download-failed")
                page.exportState = exportOf("failed", 3)
            else
                askDeleteAll(page)
            const listView = listOf(page)
            tryVerify(() => {
                const back = findByName(hdr, "aiHeaderBack")
                return back.visible && Math.abs(back.y - (hdr.height - back.height) / 2) <= 1
                    && findByName(hdr, "aiHeaderMore").x > 100
            }, 1000, state + ": header did not lay out")
            waitForPolish(drawnPanel)
            listView.forceLayout()

            const found = []
            const check = (item, name) => {
                const diff = drawing.differences(item, state, name)
                if (diff)
                    found.push(diff)
            }
            check(hdr, "head")
            check(findByName(hdr, "aiHeaderBack"), "back")
            check(findByName(hdr, "aiHeaderTitle"), "titleText")
            check(findByName(hdr, "aiHeaderMore"), "more")
            check(findByName(page, "aiHistorySearch"), "search")
            check(findByName(page, "aiHistorySearchIcon"), "searchIcon")
            check(findByName(page, "aiHistorySearchHint"), "searchText")
            check(findByName(page, "aiHistoryBody"), "body")
            for (let i = 0; i < 6; ++i) {
                const gName = "group" + i
                if (!drawn[gName] || drawn[gName].clipped)
                    continue
                const matches = findAllByName(listView, "aiHistoryGroup").filter(g => g.visible && g.text === drawn[gName].text)
                if (matches.length !== 1)
                    found.push(state + " " + gName + ": found " + matches.length)
                else
                    check(matches[0], gName)
            }
            for (let i = 0; i < 21; ++i) {
                if (!drawn["row" + i] || drawn["row" + i].clipped)
                    continue
                const slot = listView.itemAtIndex(i)
                verify(slot !== null, state + ": missing delegate " + i)
                check(slot.rowItem, "row" + i)
                check(findByName(slot.rowItem, "aiHistoryRowTitle"), "rowTitle" + i)
                check(findByName(slot.rowItem, "aiHistoryRowMeta"), "rowMeta" + i)
            }
            check(findByName(page, "aiScrollThumb"), "thumb")

            if (d.of === "delete-all") {
                check(findByName(page, "aiDeleteAll"), "dialog")
                const icon = findByName(page, "aiDeleteAllIcon")
                check(icon, "dialogIcon")
                checkGlyph(icon, "warning", drawn.dialogIcon.fg, state + " dialogIcon")
                check(findByName(page, "aiDeleteAllTitle"), "dialogTitle")
                check(findByName(page, "aiDeleteAllText"), "dialogText")
                check(findByName(page, "aiDeleteAllCancel"), "dialogAction0")
                check(findByName(page, "aiDeleteAllConfirm"), "dialogAction1")
            } else {
                check(stripPart(page), "shelf")
                const icon = stripPart(page, "aiExportStripIcon")
                check(icon, "shelfIcon")
                checkGlyph(icon, d.of === "zip-progress" ? "download" : d.of === "zip-done" ? "check" : "error",
                           drawn.shelfIcon.fg, state + " shelfIcon")
                check(stripPart(page, "aiExportStripText"), "shelfText")
                if (d.of === "zip-done")
                    check(stripPart(page, "aiExportStripMeta"), "shelfMeta")
                else
                    compare(stripPart(page, "aiExportStripMeta").visible, false)
                check(stripPart(page, "aiExportStripAction"), "shelfAction0")
            }
            compare(found.join("\n"), "", state)
        }

        function test_export_progress_blocks_another_download_and_deletion() {
            const page = openPage(5)
            const log = watchExport(page)
            const bulk = watchBulk(page)
            verify(entryEnabled(page, "aiHistoryMenuDownloadAll"))

            // A single .md in work shows nothing, but no other download starts.
            page.exportFormat = "md"
            page.exportState = exportOf("running", 0, 1, "Cuộc 1.md")
            compare(stripPart(page).visible, false)
            compare(entryEnabled(page, "aiHistoryMenuDownloadAll"), false)

            page.exportFormat = "zip"
            page.exportState = exportOf("running", 12)
            const strip = stripPart(page)
            compare(strip.visible, true)
            compare(stripPart(page, "aiExportStripText").text, "Đang tạo tệp zip… 12/24")
            compare(strip.Accessible.role, Accessible.ProgressBar)
            compare(strip.Accessible.name, "Đang tạo tệp zip… 12/24")
            compare(strip.value, 12)
            compare(strip.minimumValue, 0)
            compare(strip.maximumValue, 24)
            const bar = stripPart(page, "aiExportProgressDone")
            fuzzyCompare(bar.width, strip.width / 2, 0.5)
            compare(entryEnabled(page, "aiHistoryMenuDownloadAll"), false)

            const row = rowOf(page, 1)
            page.openRowMenu(row.moreButton, hexId(1), "Cuộc 1", false, false)
            tryVerify(() => page.rowMenuOpen, 1000)
            const texts = page.rowMenuItem.entries.filter(e => e.text === "Tải xuống…")
            compare(texts.length, 1)
            compare(texts[0].enabled, false)
            page.closeMenus()

            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            compare(findByName(page, "aiHistoryBarDownload").enabled, false)
            compare(findByName(page, "aiHistoryBarArchive").enabled, true)
            compare(findByName(page, "aiHistoryBarDelete").enabled, false)
            page.requestDownloadMany()
            compare(bulk.downloadMany.length, 0)
            page.exportState = null
            compare(findByName(page, "aiHistoryBarDownload").enabled, true)
            compare(log.close, 0)
        }

        function test_export_cancel_is_asked_once() {
            const page = openPage(5)
            const log = watchExport(page)
            page.exportState = exportOf("running", 1)
            const cancel = stripPart(page, "aiExportStripAction")
            compare(cancel.text, "Hủy")
            cancel.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(log.cancel, 1)
            compare(cancel.enabled, false)
            tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
            page.exportState = exportOf("running", 2)
            compare(cancel.enabled, false)
            mouseClick(cancel)
            compare(log.cancel, 1)
            page.exportState = null
            compare(stripPart(page).visible, false)
            page.exportState = exportOf("running", 0)
            compare(cancel.enabled, true)
        }

        function test_export_done_is_closed_by_opening_the_folder() {
            const page = openPage(5)
            const log = watchExport(page)
            const req = watchPage(page)
            page.exportState = exportOf("done", 24)
            compare(stripPart(page, "aiExportStripText").text, "Đã lưu island-ai-2026-12-23.zip")
            compare(stripPart(page, "aiExportStripMeta").text, "Không gồm tệp đính kèm.")
            const open = stripPart(page, "aiExportStripAction")
            compare(open.text, "Mở thư mục")
            open.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(log.folders, ["/home/u/Downloads"])
            compare(log.close, 1)
            compare(stripPart(page).visible, false)
            tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
            // The same state again, then another action: nothing more is asked.
            page.exportState = exportOf("done", 24)
            compare(stripPart(page).visible, false)
            page.requestPin(hexId(1), true, false)
            compare(req.sent.length, 1)
            compare(log.close, 1)
        }

        function test_export_result_goes_with_the_next_action_data() {
            const out = []
            for (const state of ["done", "failed"])
                for (const action of ["pin", "archive", "delete", "rename", "select", "download", "downloadAll", "deleteAll"])
                    out.push({ tag: state + "-" + action, state: state, action: action })
            return out
        }

        function test_export_result_goes_with_the_next_action(d) {
            const page = openPage(5)
            const log = watchExport(page)
            page.exportState = exportOf(d.state, 24)
            compare(stripPart(page).visible, true)
            // A search is not an action.
            page.applySearch("x")
            page.applySearch("")
            requests = []
            compare(log.close, 0)
            if (d.action === "pin")
                page.requestPin(hexId(1), true, false)
            else if (d.action === "archive")
                page.requestArchive(hexId(1), true, false)
            else if (d.action === "delete") {
                page.beginDelete(hexId(1))
                page.confirmDelete(true)
            } else if (d.action === "rename") {
                page.beginRename(hexId(1))
                page.commitRename(true)
            } else if (d.action === "select")
                page.startSelecting()
            else if (d.action === "download" || d.action === "downloadAll") {
                const entries = d.action === "download" ? null : menuEntry(page, "aiHistoryMenuDownloadAll")
                if (entries)
                    mouseClick(entries)
                else {
                    page.openRowMenu(rowOf(page, 1).moreButton, hexId(1), "Cuộc 1", false, false)
                    tryVerify(() => page.rowMenuOpen, 1000)
                    const menu = page.rowMenuItem
                    menu.activate(menu.entries.findIndex(e => e.text === "Tải xuống…"))
                }
            } else
                askDeleteAll(page)
            compare(log.close, 1)
            compare(stripPart(page).visible, false)
        }

        function test_export_result_closes_with_the_page_data() {
            return [
                { tag: "done-hidden", state: "done", how: "hide", asks: 1 },
                { tag: "failed-hidden", state: "failed", how: "hide", asks: 1 },
                { tag: "done-destroyed", state: "done", how: "destroy", asks: 1 },
                { tag: "done-sign-out", state: "done", how: "login", asks: 1 },
                { tag: "running-hidden", state: "running", how: "hide", asks: 0 },
                { tag: "running-destroyed", state: "running", how: "destroy", asks: 0 }
            ]
        }

        function test_export_result_closes_with_the_page(d) {
            const page = openPage(5)
            const log = watchExport(page)
            page.exportState = exportOf(d.state, 12)
            if (d.how === "hide")
                page.visible = false
            else if (d.how === "login")
                page.phase = "login"
            else
                loader.setSource("")
            tryVerify(() => log.close === d.asks, 1000, "asked " + log.close + " times")
            wait(0)
            compare(log.close, d.asks)
        }

        function test_export_failed_offers_another_try() {
            const page = openPage(5)
            const log = watchExport(page)
            page.exportState = exportOf("failed", 3)
            compare(stripPart(page, "aiExportStripText").text,
                    "Không lưu được tệp. Kiểm tra dung lượng hoặc chọn thư mục khác.")
            const retry = stripPart(page, "aiExportStripAction")
            compare(retry.text, "Thử lại")
            mouseClick(retry)
            compare(log.retry, 1)
            compare(log.close, 0)
            compare(stripPart(page).visible, true)
            // A dialog that was cancelled leaves it; the new export replaces it.
            page.exportState = null
            page.exportState = exportOf("running", 0)
            compare(stripPart(page, "aiExportStripAction").text, "Hủy")
        }

        function test_export_md_result_is_shown_like_the_zip() {
            const page = openPage(5)
            page.exportFormat = "md"
            page.exportState = exportOf("done", 1, 1, "Cuộc 1.md")
            compare(stripPart(page).visible, true)
            compare(stripPart(page, "aiExportStripText").text, "Đã lưu Cuộc 1.md")
            page.exportState = exportOf("failed", 0, 1, "Cuộc 1.md")
            compare(stripPart(page).visible, true)
        }

        function test_export_name_is_cut_in_the_middle() {
            const page = openPage(5)
            page.exportState = exportOf("done", 24, 24, "bao-cao-" + "rat-dai-".repeat(20) + "2026.zip")
            const words = stripPart(page, "aiExportStripText")
            const open = stripPart(page, "aiExportStripAction")
            compare(words.elide, Text.ElideMiddle)
            verify(words.truncated, "a long name must be cut")
            compare(words.lineCount, 1)
            verify(words.mapToItem(open, words.width, 0).x <= 0, "the name must not reach under the button")
        }

        function test_export_name_stays_on_one_line() {
            const page = openPage(5)
            page.exportState = exportOf("done", 1, 1, "a\nb\u2028c.zip")
            compare(stripPart(page, "aiExportStripText").text, "Đã lưu a b c.zip")
            compare(stripPart(page, "aiExportStripText").lineCount, 1)
        }

        function test_export_end_is_announced_once() {
            const page = openPage(5)
            const said = []
            stripPart(page).announce = text => said.push(text)
            page.exportState = exportOf("running", 1)
            page.exportState = exportOf("running", 2)
            compare(said.length, 0)
            page.exportState = exportOf("done", 24)
            page.exportState = exportOf("done", 24)
            compare(said, ["Đã lưu island-ai-2026-12-23.zip. Không gồm tệp đính kèm."])
            page.exportState = null
            page.exportState = exportOf("failed", 3)
            page.exportState = exportOf("failed", 3)
            compare(said.length, 2)
            compare(said[1], "Không lưu được tệp. Kiểm tra dung lượng hoặc chọn thư mục khác.")
        }

        Component {
            id: stripComponent
            AiExportStrip {
                theme: sharedTheme
                width: 342
            }
        }

        function damagedExport(count, name) {
            return Object.assign(exportOf("done", 24, 24, name), { Damaged: count })
        }

        function test_a_saved_strip_closes_itself_data() {
            return [{ tag: "saved", state: "done", damaged: 0, closes: true },
                    { tag: "running", state: "running", damaged: 0, closes: false },
                    { tag: "failed", state: "failed", damaged: 0, closes: false },
                    { tag: "damaged", state: "done", damaged: 1, closes: false }]
        }

        function test_a_saved_strip_closes_itself(d) {
            const page = openPage(5)
            const log = watchExport(page)
            const strip = stripPart(page)
            const state = () => Object.assign(exportOf(d.state, 24), d.damaged ? { Damaged: d.damaged } : {})
            compare(strip.savedDurationMs, 6000)
            strip.savedDurationMs = 200
            page.exportState = state()
            compare(strip.visible, true)
            if (!d.closes) {
                wait(500)
                compare(strip.visible, true)
                compare(log.close, 0)
                return
            }
            wait(50)
            compare(strip.visible, true, "gone before its time")
            tryVerify(() => !strip.visible, 1000)
            compare(log.close, 1)
            // The next poll says the same again.
            page.exportState = state()
            wait(400)
            compare(strip.visible, false)
            compare(log.close, 1)
            // A later one has its own time.
            page.exportState = exportOf("running", 1)
            page.exportState = state()
            compare(strip.visible, true)
            wait(50)
            compare(strip.visible, true, "gone before its time")
            tryVerify(() => !strip.visible, 1000)
            compare(log.close, 2)
        }

        // The benchmark of the design: gone 6 seconds after it appears, within half a second.
        function test_a_saved_strip_is_gone_after_six_seconds() {
            const page = openPage(5)
            const strip = stripPart(page)
            const start = Date.now()
            page.exportState = exportOf("done", 24)
            tryVerify(() => !strip.visible, 8000)
            const took = Date.now() - start
            console.info("PERF saved strip gone after " + took + "ms")
            verify(took >= 5500 && took <= 6500, "gone after " + took + " ms")
        }

        function test_the_saved_strip_waits_data() {
            return [{ tag: "pointer-on-the-strip" }, { tag: "pointer-on-the-button" }, { tag: "focus-by-key" },
                    { tag: "no-room" }]
        }

        function test_the_saved_strip_waits(d) {
            const page = openPage(5)
            const log = watchExport(page)
            const strip = stripPart(page)
            const button = stripPart(page, "aiExportStripAction")
            const height = loader.height
            strip.savedDurationMs = 1000
            page.exportState = exportOf("done", 24)
            waitForPolish(drawnPanel)
            wait(600)
            compare(log.close, 0)
            if (d.tag === "pointer-on-the-strip")
                mouseMove(strip, 40, strip.height / 2)
            else if (d.tag === "pointer-on-the-button")
                mouseMove(button, button.width / 2, button.height / 2)
            else if (d.tag === "focus-by-key")
                button.forceActiveFocus(Qt.TabFocusReason)
            else
                loader.height = 100
            if (d.tag === "no-room")
                compare(strip.visible, false)
            wait(1200)
            compare(log.close, 0, "it closed while it had to wait")
            compare(strip.shows, true)
            if (d.tag === "focus-by-key")
                page.focusSearch()
            else if (d.tag === "no-room")
                loader.height = height
            else
                mouseMove(scene, 0, 0)
            // What was left of the time goes on: not all of it anew, not none.
            const start = Date.now()
            wait(100)
            compare(log.close, 0, "closed at once")
            tryVerify(() => log.close === 1, 1500)
            const took = Date.now() - start
            verify(took < 800, "the time began anew: " + took + " ms")
        }

        // The time left never grows, whatever the wall clock does while it counts.
        function test_the_saved_strip_waits_though_the_clock_is_set_back() {
            const page = openPage(5)
            const log = watchExport(page)
            const strip = stripPart(page)
            strip.savedDurationMs = 400
            page.exportState = exportOf("done", 24)
            waitForPolish(drawnPanel)
            // As if the clock was set back by an hour since the count began.
            strip.savedSince += 3600000
            mouseMove(strip, 40, strip.height / 2)
            verify(strip.savedLeftMs <= 400, "the time left grew to " + strip.savedLeftMs + " ms")
            mouseMove(scene, 0, 0)
            tryVerify(() => log.close === 1, 1500)
        }

        // The stack hangs from the bottom: a download strip that goes would take
        // "Hoàn tác" away from under the pointer.
        function test_the_saved_strip_waits_while_the_undo_is_in_use_data() {
            return [{ tag: "pointer" }, { tag: "focus-by-key" }]
        }

        function test_the_saved_strip_waits_while_the_undo_is_in_use(d) {
            const page = openPage(5)
            const log = watchExport(page)
            const strip = stripPart(page)
            strip.savedDurationMs = 400
            page.showUndo(hexId(99), "Đã cất")
            page.exportState = exportOf("done", 24)
            waitForPolish(drawnPanel)
            const undo = findByName(page, "aiHistoryUndoStrip")
            compare(undo.visible, true)
            compare(strip.visible, true)
            const button = undo.actionAt(0)
            if (d.tag === "pointer")
                mouseMove(button, button.width / 2, button.height / 2)
            else
                button.forceActiveFocus(Qt.TabFocusReason)
            tryCompare(page, "undoHeld", true, 500)
            const at = button.mapToItem(page, 0, 0).y
            wait(800)
            compare(log.close, 0, "the download strip left under the hand")
            compare(button.mapToItem(page, 0, 0).y, at, "Hoàn tác moved")
            if (d.tag === "pointer")
                mouseMove(scene, 0, 0)
            else
                page.focusSearch()
            tryCompare(page, "undoHeld", false, 500)
            tryVerify(() => log.close === 1, 1500)
        }

        // The paging error's "Thử lại" stands above it too.
        function test_the_saved_strip_waits_while_the_paging_error_is_in_use_data() {
            return [{ tag: "pointer" }, { tag: "focus-by-key" }, { tag: "pressed" }]
        }

        function test_the_saved_strip_waits_while_the_paging_error_is_in_use(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            const asked = watchBulk(page)
            page.refresh()
            answer(page, makeBulkRows(20, 1), 40, 0, "c2")
            requests = []
            const list = listOf(page)
            list.contentY = Math.max(list.originY, list.originY + list.contentHeight - list.height)
            tryVerify(() => requests.length >= 1, 1000)
            sendReply(page, requests.pop(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            const log = watchExport(page)
            const strip = stripPart(page)
            strip.savedDurationMs = 400
            page.exportState = exportOf("done", 24)
            waitForPolish(drawnPanel)
            const failed = findByName(page, "aiHistoryNextError")
            compare(failed.visible, true)
            compare(strip.visible, true)
            const button = failed.actionAt(0)
            if (d.tag === "focus-by-key")
                button.forceActiveFocus(Qt.TabFocusReason)
            else
                mouseMove(button, button.width / 2, button.height / 2)
            const at = button.mapToItem(page, 0, 0).y
            wait(800)
            compare(log.close, 0, "the download strip left under the hand")
            compare(button.mapToItem(page, 0, 0).y, at, "Thử lại moved")
            if (d.tag === "focus-by-key") {
                page.focusSearch()
            } else if (d.tag === "pointer") {
                mouseMove(scene, 0, 0)
            } else {
                // The error goes and the pointer stays where it was.
                mouseClick(button)
                sendReply(page, requests.pop(), pageReply(makeManyRows(5, "Sau ", 200), "", 1, 0, 25), "")
                waitForPolish(drawnPanel)
                compare(failed.visible, false)
            }
            tryVerify(() => log.close === 1, 1500)
        }

        // A file that was saved while there was no room has not been told yet.
        function test_a_strip_never_seen_keeps_all_of_its_time() {
            const page = openPage(5)
            const log = watchExport(page)
            const strip = stripPart(page)
            const height = loader.height
            strip.savedDurationMs = 400
            loader.height = 100
            page.exportState = exportOf("done", 24)
            wait(700)
            compare(log.close, 0)
            loader.height = height
            tryCompare(strip, "visible", true, 500)
            wait(200)
            compare(log.close, 0)
            tryVerify(() => log.close === 1, 1000)
        }

        // The panel that is closed shows nothing, though its items stay visible.
        function test_the_saved_strip_waits_for_its_window() {
            otherWindow = Qt.createQmlObject("import QtQuick; Window { width: 360; height: 200 }", scene)
            // Out from under where the pointer of the test rests.
            const strip = createTemporaryObject(stripComponent, otherWindow.contentItem,
                { y: 100, savedDurationMs: 400, exportState: exportOf("done", 24) })
            let closed = 0
            strip.closeRequested.connect(() => { closed += 1 })
            wait(700)
            compare(closed, 0, "it closed in a window nobody sees")
            otherWindow.visible = true
            wait(200)
            compare(closed, 0, "it closed before its time")
            tryVerify(() => closed === 1, 1000)
        }

        function test_a_damaged_download_is_told_data() {
            const out = []
            for (const size of ["366", "600"])
                out.push({ tag: "md-" + size, size: size, format: "md", name: "Cuộc 1.md", damaged: 1,
                           says: "Cuộc này bị hỏng một phần, có thể thiếu tin nhắn." },
                         { tag: "zip-" + size, size: size, format: "zip", name: "island-ai-2026-12-23.zip", damaged: 2,
                           says: "2 cuộc bị hỏng một phần, có thể thiếu tin nhắn." })
            return out
        }

        function test_a_damaged_download_is_told(d) {
            const page = loadPage(false, d.size, { viewedChat: "" })
            page.refresh()
            sendReply(page, requests.shift(), listData(page, plainRows(5)), "")
            waitForPolish(drawnPanel)
            const log = watchExport(page)
            const strip = stripPart(page)
            const said = []
            strip.announce = text => said.push(text)
            strip.savedDurationMs = 100
            page.exportFormat = d.format
            page.exportState = damagedExport(d.damaged, d.name)
            page.exportState = damagedExport(d.damaged, d.name)
            waitForPolish(drawnPanel)
            compare(strip.damagedCount, d.damaged)
            compare(strip.visible, true)
            const harm = stripPart(page, "aiExportStripDamaged")
            const meta = stripPart(page, "aiExportStripMeta")
            const button = stripPart(page, "aiExportStripAction")
            verify(harm !== null, "missing aiExportStripDamaged")
            compare(harm.visible, true)
            compare(harm.text, d.says)
            compare(harm.truncated, false)
            compare(harm.font.pixelSize, sharedTheme.metaSize)
            compare(String(harm.color), String(sharedTheme.warning))
            compare(meta.visible, true)
            compare(meta.text, "Không gồm tệp đính kèm.")
            compare(meta.truncated, false)
            verify(harm.mapToItem(strip, 0, 0).y >= meta.mapToItem(strip, 0, meta.height).y, "it covers the line above")
            verify(harm.mapToItem(strip, 0, harm.height).y <= strip.height, "it leaves the strip")
            verify(harm.mapToItem(button, harm.width, 0).x <= 0, "it reaches under the button")
            verify(harm.contentWidth <= harm.width + 0.5)
            compare(said, ["Đã lưu " + d.name + ". Không gồm tệp đính kèm. " + d.says])
            compare(checkStack(page), ["aiExportStrip"])
            // It never closes itself.
            wait(400)
            compare(strip.visible, true)
            compare(log.close, 0)
            const tall = strip.height
            // Nothing of it stays for a whole one.
            page.exportState = exportOf("running", 1)
            page.exportState = exportOf("done", 24, 24, d.name)
            compare(strip.damagedCount, 0)
            compare(harm.visible, false)
            verify(strip.height < tall)
            compare(said[1], "Đã lưu " + d.name + ". Không gồm tệp đính kèm.")
        }

        // A name says what was written, while the format may still be of the export before.
        function test_a_damaged_download_is_worded_by_what_was_written() {
            const page = openPage(5)
            const strip = stripPart(page)
            const said = []
            strip.announce = text => said.push(text)
            page.exportFormat = "md"
            page.exportState = damagedExport(1, "a.zip")
            compare(said, ["Đã lưu a.zip. Không gồm tệp đính kèm. 1 cuộc bị hỏng một phần, có thể thiếu tin nhắn."])
        }

        function test_deleting_several_says_it_is_final_data() {
            return [{ tag: "366", size: "366" }, { tag: "600", size: "600" }]
        }

        function test_deleting_several_says_it_is_final(d) {
            const page = loadPage(false, d.size, { viewedChat: "" })
            page.refresh()
            sendReply(page, requests.shift(), listData(page, plainRows(5)), "")
            waitForPolish(drawnPanel)
            page.focusSearch()
            const bar = findByName(page, "aiHistoryBar")
            const note = findByName(page, "aiHistoryBarFinal")
            verify(note !== null, "missing aiHistoryBarFinal")
            // One row, asked about in the row itself, is as before.
            page.beginDelete(hexId(1), false)
            compare(note.visible, false)
            page.cancelDelete()

            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(rowOf(page, 2))
            waitForPolish(drawnPanel)
            const shelf = sharedTheme.shelf
            compare(bar.height, shelf)
            compare(note.visible, false)
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            compare(page.confirmingMany, true)
            waitForPolish(drawnPanel)
            compare(bar.height, shelf + sharedTheme.metaLine)
            const question = findByName(page, "aiHistoryBarConfirmText")
            compare(note.visible, true)
            compare(note.text, "Không thể hoàn tác.")
            compare(note.font.pixelSize, sharedTheme.metaSize)
            compare(String(note.color), String(sharedTheme.secondary))
            compare(question.truncated, false)
            compare(note.truncated, false)
            compare(note.x, question.x)
            verify(question.y >= 0 && note.y >= question.y + question.height && note.y + note.height <= bar.height,
                   "the lines leave the bar or cover each other: " + question.y + " " + note.y + " " + bar.height)
            for (const name of ["aiHistoryBarConfirmCancel", "aiHistoryBarConfirmDelete"]) {
                const button = findByName(page, name)
                fuzzyCompare(button.mapToItem(bar, 0, button.height / 2).y, bar.height / 2, 0.5, name)
                verify(button.mapToItem(bar, button.width, 0).x <= bar.width, name)
                verify(note.x + note.width <= button.mapToItem(bar, 0, 0).x, "the line reaches under " + name)
            }
            compare(checkStack(page), ["aiHistoryBar"])
            keyClick(Qt.Key_Escape)
            compare(page.confirmingMany, false)
            compare(bar.height, shelf)
            compare(note.visible, false)
        }

        function test_the_final_line_goes_first_on_a_low_page() {
            const page = openPage(5)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            mouseClick(rowOf(page, 2))
            waitForPolish(drawnPanel)
            const bar = findByName(page, "aiHistoryBar")
            const note = findByName(page, "aiHistoryBarFinal")
            verify(note !== null, "missing aiHistoryBarFinal")
            // Room for the search field, one row and the bar of one line.
            const low = page.bodyTop + sharedTheme.pad + sharedTheme.item + sharedTheme.shelf + sharedTheme.gap
            loader.height = low
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            compare(page.confirmingMany, true)
            waitForPolish(drawnPanel)
            compare(note.visible, false)
            compare(bar.height, sharedTheme.shelf)
            for (const name of ["aiHistoryBarConfirmText", "aiHistoryBarConfirmCancel", "aiHistoryBarConfirmDelete"]) {
                const item = findByName(page, name)
                compare(item.visible, true, name)
                verify(item.mapToItem(bar, 0, 0).y >= 0 && item.mapToItem(bar, 0, item.height).y <= bar.height, name)
            }
            compare(checkStack(page), ["aiHistoryBar"])
            loader.height = low + sharedTheme.metaLine - 1
            compare(note.visible, false)
            loader.height = low + sharedTheme.metaLine
            compare(note.visible, true)
            compare(bar.height, sharedTheme.shelf + sharedTheme.metaLine)
            compare(checkStack(page), ["aiHistoryBar"])
        }

        // Every strip on screen, from the top; none may reach into another or into the list.
        function checkStack(page) {
            waitForPolish(drawnPanel)
            const boxes = []
            for (const name of ["aiHistoryNextError", "aiHistoryActionError", "aiHistoryUndoStrip",
                                "aiExportStrip", "aiHistorySelectLiveStrip", "aiHistoryBar"]) {
                const item = findByName(page, name)
                if (item && item.visible)
                    boxes.push({ name: name, top: item.mapToItem(page, 0, 0).y, height: item.height })
            }
            boxes.sort((a, b) => a.top - b.top)
            const body = findByName(page, "aiHistoryBody")
            let edge = body.visible ? body.y + body.height : page.bodyTop
            for (const box of boxes) {
                verify(box.top >= edge - 0.5, box.name + " at " + box.top + " covers what ends at " + edge)
                edge = box.top + box.height
            }
            verify(edge <= page.height + 0.5, "the strips leave the page: " + edge + " > " + page.height)
            return boxes.map(b => b.name)
        }

        function test_strips_stand_together_and_export_gives_way() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const log = watchBulk(page)
            page.refresh()
            sendReply(page, requests.shift(), { Rows: makeBulkRows(20, 1), Next: "c2", Archived: 0, Total: 40, Rev: 1 }, "")
            tryVerify(() => page.rowCount === 20, 1000)
            page.requestArchive(hexId(1), true, false)
            page.actionSucceeded(log.sent[log.sent.length - 1], 1, 2)
            page.requestPin(hexId(2), true, false)
            page.actionFailed(log.sent[log.sent.length - 1] || "", "")
            page.exportState = exportOf("running", 12)
            compare(checkStack(page), ["aiHistoryUndoStrip", "aiExportStrip"])

            // A refused action beside them: still room for a row.
            page.requestArchive(hexId(3), true, false)
            page.actionFailed(log.sent[log.sent.length - 1], "com.macosglass.IslandAI1.Error.ChatBusy")
            compare(checkStack(page), ["aiHistoryActionError", "aiHistoryUndoStrip", "aiExportStrip"])
            verify(findByName(page, "aiHistoryBody").height >= sharedTheme.item)
            // The reloads the refused actions asked for have to end before a further page is asked for.
            while (requests.length)
                sendReply(page, requests.shift(), { Rows: makeBulkRows(20, 1), Next: "c2", Archived: 0, Total: 40, Rev: 1 }, "")

            // And a page that did not come: the download strip is the one to wait.
            requests = []
            const list = listOf(page)
            list.contentY = Math.max(list.originY, list.originY + list.contentHeight - list.height)
            tryVerify(() => requests.length >= 1, 1000)
            sendReply(page, requests.pop(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            compare(checkStack(page), ["aiHistoryNextError", "aiHistoryActionError", "aiHistoryUndoStrip"])
            page.retryNext()
            compare(checkStack(page), ["aiHistoryActionError", "aiHistoryUndoStrip", "aiExportStrip"])
        }

        function test_export_strip_stands_above_the_selection_bar() {
            const page = openPage(5, { liveChat: hexId(2) })
            page.exportState = exportOf("running", 12)
            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 2))
            compare(checkStack(page), ["aiExportStrip", "aiHistorySelectLiveStrip", "aiHistoryBar"])
        }

        // A zip that leaves out what is deleted while it is written must not be the only copy.
        function bulkDelete(page) {
            return findByName(page, "aiHistoryBarDelete")
        }

        function test_no_bulk_deletion_while_an_export_is_written_data() {
            return [{ tag: "running", how: "running" }, { tag: "asked", how: "asked" }, { tag: "dialog", how: "dialog" }]
        }

        function test_no_bulk_deletion_while_an_export_is_written(d) {
            const page = openPage(5)
            const log = watchExport(page)
            const bulk = watchBulk(page)
            setExport(page, d.how, true)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)

            // Nor one conversation, by its own menu or chosen by itself.
            const row = rowOf(page, 1)
            page.openRowMenu(row.moreButton, hexId(1), "Cuộc 1", false, false)
            tryVerify(() => page.rowMenuOpen, 1000)
            compare(offered(page, "Xóa…"), false)
            page.closeMenus()

            enterSelectionByMenu(page)
            mouseClick(rowOf(page, 1))
            compare(bulkDelete(page).enabled, false)
            mouseClick(rowOf(page, 2))
            compare(bulkDelete(page).enabled, false)
            compare(findByName(page, "aiHistoryBarArchive").enabled, true)
            page.beginDeleteMany()
            compare(page.confirmingMany, false)

            setExport(page, d.how, false)
            compare(bulkDelete(page).enabled, true)
            page.endSelecting()
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), true)
            compare(log.deleteAll.length, 0)
        }

        function test_an_export_that_starts_takes_back_the_question_about_all_data() {
            return [{ tag: "running", how: "running" }, { tag: "asked", how: "asked" }, { tag: "dialog", how: "dialog" }]
        }

        function test_an_export_that_starts_takes_back_the_question_about_all(d) {
            const page = openPage(5)
            const log = watchExport(page)
            askDeleteAll(page)
            const confirm = findByName(page, "aiDeleteAllConfirm")
            tryVerify(() => !confirm.guarded, 3000)
            // Pressed before, let go after.
            mousePress(confirm)
            setExport(page, d.how, true)
            compare(page.confirmingAll, false)
            mouseRelease(confirm)
            page.confirmDeleteAll()
            compare(log.deleteAll.length, 0)
            tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
        }

        function test_an_export_that_starts_takes_back_the_question_about_several_data() {
            return [{ tag: "running", how: "running", chosen: 2 }, { tag: "asked", how: "asked", chosen: 2 },
                    { tag: "dialog", how: "dialog", chosen: 2 }, { tag: "one", how: "running", chosen: 1 }]
        }

        function test_an_export_that_starts_takes_back_the_question_about_several(d) {
            const page = openPage(5)
            const bulk = watchBulk(page)
            enterSelectionByMenu(page)
            for (let n = 1; n <= d.chosen; ++n)
                mouseClick(rowOf(page, n))
            bulkDelete(page).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(page.confirmingMany, true)
            const confirm = findByName(page, "aiHistoryBarConfirmDelete")
            tryVerify(() => !confirm.guarded, 3000)
            mousePress(confirm)
            setExport(page, d.how, true)
            mouseRelease(confirm)
            compare(page.confirmingMany, false)
            page.confirmDeleteMany()
            compare(bulk.deleteMany.length, 0)
            compare(page.selectedCount, d.chosen, "the choice stays")
            tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
        }

        function test_delete_all_is_off_without_need_or_while_answering() {
            const page = openPage(3)
            verify(entryEnabled(page, "aiHistoryMenuDeleteAll"))
            page.liveChat = hexId(1)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)
            page.liveChat = ""
            // A new conversation that is being opened has no ID yet.
            for (const phase of ["connecting", "streaming"]) {
                page.phase = phase
                compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false, phase)
            }
            page.phase = "ready"
            verify(entryEnabled(page, "aiHistoryMenuDeleteAll"))
            requests = []
            page.rev += 1
            sendReply(page, requests.shift(), { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 2 }, "")
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)
        }

        function test_delete_all_asks_first() {
            const page = openPage(5)
            const log = watchExport(page)
            let closed = 0
            page.close.connect(() => { closed += 1 })
            rowOf(page, 3).forceActiveFocus(Qt.TabFocusReason)
            askDeleteAll(page)
            const cancel = findByName(page, "aiDeleteAllCancel")
            const confirm = findByName(page, "aiDeleteAllConfirm")
            tryVerify(() => cancel.activeFocus, 1000, "focus is on " + describe(focused()))
            compare(findByName(page, "aiDeleteAllTitle").text, "Xóa tất cả 6 cuộc trò chuyện?")
            compare(page.rowCount, 5)
            verify(findByName(page, "aiHistoryBody").visible)
            verify(findByName(page, "aiHistorySearch").y >= findByName(page, "aiDeleteAll").height)

            keyClick(Qt.Key_Escape)
            compare(page.confirmingAll, false)
            compare(closed, 0)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")

            askDeleteAll(page)
            mouseClick(cancel)
            compare(page.confirmingAll, false)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
            compare(log.deleteAll.length, 0)
        }

        function test_delete_all_ends_when_left_data() {
            return ["search", "row", "header", "answer", "hidden", "archive", "select", "nothing-left"]
                .map(tag => ({ tag: tag }))
        }

        function test_delete_all_ends_when_left(d) {
            const page = openPage(5)
            const log = watchExport(page)
            askDeleteAll(page)
            if (d.tag === "search")
                findByName(page, "aiHistorySearchInput").forceActiveFocus(Qt.TabFocusReason)
            else if (d.tag === "row")
                rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            else if (d.tag === "header")
                headerButton.forceActiveFocus(Qt.TabFocusReason)
            else if (d.tag === "answer")
                page.liveChat = hexId(1)
            else if (d.tag === "hidden")
                page.visible = false
            else if (d.tag === "archive")
                page.archived = true
            else if (d.tag === "select")
                page.startSelecting()
            else {
                requests = []
                page.rev += 1
                sendReply(page, requests.shift(), { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 2 }, "")
            }
            compare(page.confirmingAll, false)
            compare(log.deleteAll.length, 0)
            if (d.tag === "row")
                compare(describe(focused()), "aiHistoryRow@Cuộc 2")
            else if (d.tag === "answer" || d.tag === "nothing-left" || d.tag === "archive")
                tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
        }

        function test_delete_all_is_not_hit_by_a_double_click() {
            const page = openPage(5)
            const log = watchExport(page)
            askDeleteAll(page)
            const confirm = findByName(page, "aiDeleteAllConfirm")
            mouseClick(confirm)
            compare(log.deleteAll.length, 0)
            compare(page.confirmingAll, true)
            tryVerify(() => !confirm.guarded, 3000)
            mouseClick(confirm)
            compare(log.deleteAll.length, 1)
            verify(log.deleteAll[0].no > 0)
            mouseClick(confirm)
            compare(log.deleteAll.length, 1, "one question, one deletion")
        }

        function test_delete_all_takes_a_press_that_began_on_it() {
            const page = openPage(5)
            const log = watchExport(page)
            askDeleteAll(page)
            const cancel = findByName(page, "aiDeleteAllCancel")
            const confirm = findByName(page, "aiDeleteAllConfirm")
            tryVerify(() => cancel.activeFocus, 1000)
            tryVerify(() => !confirm.guarded, 3000)
            mousePress(cancel)
            mouseMove(confirm)
            mouseRelease(confirm)
            compare(log.deleteAll.length, 0)
            tryVerify(() => page.confirmingAll, 1000)
            cancel.forceActiveFocus(Qt.TabFocusReason)
            keyPress(Qt.Key_Space)
            keyClick(Qt.Key_Tab)
            verify(confirm.activeFocus)
            keyRelease(Qt.Key_Space)
            compare(log.deleteAll.length, 0)
            keyClick(Qt.Key_Return)
            compare(log.deleteAll.length, 1)
        }

        function test_delete_all_replies() {
            const page = openPage(5)
            const log = watchExport(page)
            const send = () => {
                askDeleteAll(page)
                tryVerify(() => findByName(page, "aiDeleteAllCancel").activeFocus, 1000)
                keyClick(Qt.Key_Tab)
                keyClick(Qt.Key_Return)
                return log.deleteAll[log.deleteAll.length - 1]
            }
            const cases = [
                { err: "com.macosglass.IslandAI1.Error.ChatBusy", text: "Dừng câu trả lời trước." },
                { err: "com.macosglass.IslandAI1.Error.HistoryError", text: "Không lưu được lịch sử." },
                { err: "", text: "" }
            ]
            for (const c of cases) {
                const sent = send()
                page.actionFailed("chat-delete-all:" + JSON.stringify({ No: sent.no + 999 }), "com.macosglass.IslandAI1.Error.NoRoom")
                compare(page.confirmingAll, true)
                compare(page.actionErrorText, "")
                page.actionFailed(sent.req, c.err)
                compare(page.confirmingAll, false)
                compare(page.actionErrorText, c.text)
                tryVerify(() => isUsable(page, focused()), 1000, "focus is on " + describe(focused()))
                while (requests.length)
                    sendReply(page, requests.shift(), listData(page, plainRows(5)), "")
            }

            const sent = send()
            requests = []
            page.actionSucceeded(sent.req, 1, 1)
            compare(page.confirmingAll, false)
            compare(requests.length, 1)
            sendReply(page, requests.shift(), { Rows: [], Next: "", Archived: 0, Total: 0, Rev: 2 }, "")
            tryVerify(() => page.rowCount === 0, 1000)
            compare(findByName(page, "aiHistoryCenterTitle").visible, true)
            compare(page.undoItem, null)
            compare(describe(focused()), "aiHistorySearchInput")
        }

        // ---- choosing by hand, the question, and room for the strips ----

        function searchFor(page, text) {
            findByName(page, "aiHistorySearchInput").text = text
            tryVerify(() => requests.length === 1, 1000, "the search was not asked for")
        }

        function answer(page, rows, total, archived, next) {
            sendReply(page, requests.shift(), pageReply(rows, next, page.rev, archived, total), "")
            waitForPolish(drawnPanel)
        }

        function test_a_toggle_by_hand_ends_choose_all_data() {
            return [{ tag: "reload" }, { tag: "next-page" }]
        }

        function test_a_toggle_by_hand_ends_choose_all(d) {
            const page = openPage(0)
            reload(page, [])
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            enterSelectionByMenu(page)
            requests = []
            page.toggleAll()
            compare(page.selectingAll, true)
            compare(requests.length, 1)
            if (d.tag === "reload")
                page.rev += 1
            mouseClick(rowOf(page, 1))
            compare(page.selectedCount, 19)
            compare(page.selectingAll, false)
            answer(page, makeBulkRows(10, 21), 30, 0, "")
            if (d.tag === "reload")
                answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            compare(page.selectedCount, 19)
            compare(rowOf(page, 1).selected, false)
        }

        function test_a_second_press_leaves_a_running_choose_all_alone() {
            const page = openPage(0)
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            enterSelectionByMenu(page)
            requests = []
            page.toggleAll()
            page.toggleAll()
            compare(page.selectingAll, true)
            compare(requests.length, 1)
            answer(page, makeBulkRows(10, 21), 30, 0, "")
            compare(page.selectedCount, 30)
        }

        function test_the_archive_ends_choose_all() {
            const page = openPage(0)
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            enterSelectionByMenu(page)
            requests = []
            page.toggleAll()
            page.archived = true
            compare(page.selectingAll, false)
            page.archived = false
            while (requests.length)
                answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            compare(page.selecting, false)
            compare(page.selectedCount, 0)
            compare(requests.length, 0)
        }

        function test_an_archived_row_is_not_chosen_again_by_choose_all() {
            const page = openPage(0)
            const log = watchBulk(page)
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            page.requestArchive(hexId(1), true, false)
            enterSelectionByMenu(page)
            requests = []
            page.toggleAll()
            compare(page.selectedCount, 0, "not while the row is on its way out")
            page.actionSucceeded(log.sent[0], 1, 1)
            compare(page.selectAllEnabled, false)
            answer(page, makeBulkRows(20, 2), 29, 1, "c2")
            page.toggleAll()
            answer(page, makeBulkRows(9, 22), 29, 1, "")
            compare(page.selectingAll, false)
            compare(page.selectedCount, 29)
        }

        function test_the_question_ends_when_the_selection_changes() {
            const page = openPage(5)
            const log = watchBulk(page)
            page.requestArchive(hexId(1), true, false)
            enterSelectionByMenu(page)
            for (const n of [1, 2, 3])
                page.toggleSelected(hexId(n))
            page.beginDeleteMany(false)
            compare(page.confirmingMany, true)
            page.actionSucceeded(log.sent[0], 1, 2)
            compare(page.selectedCount, 2)
            compare(page.confirmingMany, false)
            compare(log.deleteMany.length, 0)
        }

        function test_no_selecting_while_archived_rows_are_still_shown() {
            const page = openPage(3)
            page.archived = true
            answer(page, archiveDataset(), 6, 3, "")
            page.archived = false
            compare(requests.length, 1)
            compare(entryEnabled(page, "aiHistoryMenuSelect"), false)
            page.startSelecting()
            compare(page.selecting, false)
            answer(page, plainRows(3), 6, 3, "")
            compare(entryEnabled(page, "aiHistoryMenuSelect"), true)
        }

        function test_choose_all_waits_for_the_result_of_the_search() {
            const page = openPage(5)
            enterSelectionByMenu(page)
            compare(page.selectAllEnabled, true)
            findByName(page, "aiHistorySearchInput").text = "Cuộc 1"
            compare(page.selectAllEnabled, false, "before the debounce")
            page.toggleAll()
            compare(page.selectedCount, 0)
            tryVerify(() => requests.length === 1, 1000)
            compare(page.selectAllEnabled, false, "before the reply")
            answer(page, plainRows(1), 6, 0, "")
            compare(page.selectAllEnabled, true)
            page.clearSearch()
            compare(page.selectAllEnabled, false, "after clearing")
        }

        function test_a_late_refusal_leaves_the_focus_in_the_search_field_data() {
            return [{ tag: "refused", err: "com.macosglass.IslandAI1.Error.ChatBusy" }, { tag: "lost", err: "" }]
        }

        function test_a_late_refusal_leaves_the_focus_in_the_search_field(d) {
            const page = openPage(5)
            const log = watchBulk(page)
            enterSelectionByMenu(page)
            chooseForDelete(page, [1, 2])
            keyClick(Qt.Key_Return)
            compare(log.deleteMany.length, 1)
            const search = findByName(page, "aiHistorySearchInput")
            search.forceActiveFocus(Qt.MouseFocusReason)
            compare(page.confirmingMany, false)
            page.actionFailed(log.deleteMany[0].req, d.err)
            compare(describe(focused()), "aiHistorySearchInput")
        }

        function test_an_empty_main_list_leaves_nothing_chosen_data() {
            return [{ tag: "nothing-left", total: 0, archived: 0 }, { tag: "only-archived", total: 2, archived: 2 }]
        }

        function test_an_empty_main_list_leaves_nothing_chosen(d) {
            const page = openPage(5)
            const log = watchBulk(page)
            searchFor(page, "Cuộc 1")
            answer(page, plainRows(1), 1, 0, "")
            enterSelectionByMenu(page)
            chooseForDelete(page, [1])
            keyClick(Qt.Key_Return)
            requests = []
            page.actionFailed(log.deleteMany[0].req, "")
            answer(page, [], d.total, d.archived, "")
            compare(page.selectedCount, 0)
            compare(findByName(page, "aiHistoryBarDelete").enabled, false)
            compare(findByName(page, "aiHistoryBarDownload").enabled, false)
        }

        function test_the_unfiltered_list_drops_what_a_lost_reply_deleted() {
            const page = openPage(3)
            const log = watchBulk(page)
            searchFor(page, "Cuộc")
            answer(page, plainRows(3), 3, 0, "")
            enterSelectionByMenu(page)
            chooseForDelete(page, [1, 2])
            keyClick(Qt.Key_Return)
            requests = []
            page.actionFailed(log.deleteMany[0].req, "")
            answer(page, plainRows(3).slice(2), 1, 0, "")
            page.clearSearch()
            answer(page, plainRows(3).slice(2), 1, 0, "")
            compare(page.selectedCount, 0)
        }

        function test_delete_all_from_a_search_ends_on_the_empty_page_data() {
            return [{ tag: "same-rev", newRev: 1 }, { tag: "new-rev", newRev: 2 }]
        }

        function test_delete_all_from_a_search_ends_on_the_empty_page(d) {
            const page = openPage(5)
            const log = watchExport(page)
            searchFor(page, "Cuộc 1")
            answer(page, plainRows(1), 6, 0, "")
            askDeleteAll(page)
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Return)
            requests = []
            page.actionSucceeded(log.deleteAll[0].req, 1, d.newRev)
            page.rev = d.newRev
            compare(requests.length, 1)
            compare(parseHistoryVerb(requests[0]).Search, "")
            compare(page.searchText, "")
            answer(page, [], 0, 0, "")
            compare(findByName(page, "aiHistoryCenterTitle").visible, true)
            compare(findByName(page, "aiHistoryCenterText").visible, false)
        }

        function undoTimerRuns(page) {
            for (let i = 0; i < page.resources.length; ++i)
                if (page.resources[i].objectName === "aiHistoryUndoTimer")
                    return page.resources[i].running
            fail("missing aiHistoryUndoTimer")
        }

        // A page with an archive to undo and a further page that did not come.
        function openWithUndoAndPageError(log, page) {
            page.refresh()
            answer(page, makeBulkRows(20, 1), 40, 0, "c2")
            page.requestArchive(hexId(1), true, false)
            page.actionSucceeded(log.sent[log.sent.length - 1], 1, 2)
            requests = []
            const list = listOf(page)
            list.contentY = Math.max(list.originY, list.originY + list.contentHeight - list.height)
            tryVerify(() => requests.length >= 1, 1000)
            sendReply(page, requests.pop(), null, "com.macosglass.IslandAI1.Error.HistoryError")
        }

        function test_the_paging_error_waits_for_the_question_about_all() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const log = watchBulk(page)
            openWithUndoAndPageError(log, page)
            compare(checkStack(page), ["aiHistoryNextError", "aiHistoryUndoStrip"])
            askDeleteAll(page)
            compare(checkStack(page), ["aiHistoryUndoStrip"])
            verify(findByName(page, "aiHistoryBody").height >= sharedTheme.item, "no room for a row")
            keyClick(Qt.Key_Escape)
            compare(checkStack(page), ["aiHistoryNextError", "aiHistoryUndoStrip"])
        }

        function test_the_undo_strip_waits_last_and_keeps_its_time() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const log = watchBulk(page)
            openWithUndoAndPageError(log, page)
            loader.height = 262
            askDeleteAll(page)
            compare(checkStack(page), [])
            verify(findByName(page, "aiHistoryBody").height >= sharedTheme.item, "no room for a row")
            verify(page.undoItem !== null)
            verify(undoTimerRuns(page), "the undo lost its time")
            keyClick(Qt.Key_Escape)
            compare(checkStack(page), ["aiHistoryNextError", "aiHistoryUndoStrip"])
        }

        function test_selecting_keeps_the_undo_above_the_bar_data() {
            return [{ tag: "before", late: false }, { tag: "late-reply", late: true }]
        }

        function test_selecting_keeps_the_undo_above_the_bar(d) {
            const page = openPage(5, { liveChat: hexId(2) })
            const log = watchBulk(page)
            page.requestArchive(hexId(1), true, false)
            if (!d.late)
                page.actionSucceeded(log.sent[0], 1, 1)
            enterSelectionByMenu(page)
            if (d.late)
                page.actionSucceeded(log.sent[0], 1, 1)
            verify(page.undoItem !== null, "the undo is gone")
            verify(undoTimerRuns(page), "the undo lost its time")
            compare(checkStack(page), ["aiHistoryUndoStrip", "aiHistoryBar"])
            mouseClick(rowOf(page, 2))
            compare(checkStack(page), ["aiHistoryUndoStrip", "aiHistorySelectLiveStrip", "aiHistoryBar"])
            verify(findByName(page, "aiHistoryBody").height >= sharedTheme.item, "no room for a row")
            mouseClick(stripButton(page, "aiHistoryUndoStrip"))
            compare(log.sent.length, 2)
            page.actionSucceeded(log.sent[1], 1, 1)
            compare(page.undoItem, null)
            compare(page.selecting, true)
        }

        function test_a_held_key_presses_a_header_button_once() {
            const page = openPage(3)
            const hdr = makeHeaderFor(page, false, "366")
            enterSelectionByMenu(page)
            const all = findByName(hdr, "aiHeaderSelectAll")
            all.pressKey({ isAutoRepeat: false })
            compare(page.selectedCount, 3)
            all.pressKey({ isAutoRepeat: true })
            compare(page.selectedCount, 3)
            all.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(page.selectedCount, 0)
            keyClick(Qt.Key_Enter)
            compare(page.selectedCount, 3)
        }

        // Rows 1..20 of 30, row 1 then archived with the undo strip up, in the mode.
        function openArchivedOne() {
            const page = openPage(0)
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            const log = watchBulk(page)
            page.requestArchive(hexId(1), true, false)
            page.actionSucceeded(log.sent[0], 1, 1)
            answer(page, makeBulkRows(20, 2), 30, 1, "c2")
            enterSelectionByMenu(page)
            requests = []
            return { page: page, log: log }
        }

        // Answers until the page asks no more: page 1 with first, then the rest.
        function answerPages(page, first, rest) {
            for (let i = 0; i < 10 && requests.length; ++i) {
                if (parseHistoryVerb(requests[0]).Cursor === "c2")
                    answer(page, rest, 30, 0, "")
                else
                    answer(page, first, 30, 0, "c2")
            }
            compare(requests.length, 0)
        }

        function test_choose_all_never_takes_a_row_that_undo_brought_back_data() {
            return [{ tag: "into-the-window", later: false }, { tag: "into-a-later-page", later: true }]
        }

        function test_choose_all_never_takes_a_row_that_undo_brought_back(d) {
            const t = openArchivedOne()
            const page = t.page
            page.toggleAll()
            compare(page.selectingAll, true)
            page.triggerUndo()
            page.actionSucceeded(t.log.sent[1], 1, 1)
            if (d.later)
                answerPages(page, makeBulkRows(20, 2), [makeBulkRows(1, 1)[0]].concat(makeBulkRows(9, 22)))
            else
                answerPages(page, makeBulkRows(20, 1), makeBulkRows(10, 21))
            compare(page.selectingAll, false)
            compare(Boolean(page.selectedMap[hexId(1)]), false)
            compare(page.selectedCount, 20)
        }

        function test_no_choose_all_while_undo_is_on_its_way() {
            const t = openArchivedOne()
            const page = t.page
            page.triggerUndo()
            compare(page.selectAllEnabled, false)
            page.toggleAll()
            compare(page.selectedCount, 0)
            page.actionSucceeded(t.log.sent[1], 1, 1)
            compare(page.selectAllEnabled, false, "the list without the row is still shown")
            answerPages(page, makeBulkRows(20, 1), makeBulkRows(10, 21))
            compare(page.selectAllEnabled, true)
        }

        function test_a_reload_ends_choose_all_and_keeps_the_chosen() {
            const t = openArchivedOne()
            const page = t.page
            page.toggleAll()
            page.rev += 1
            compare(page.selectAllEnabled, false)
            const fresh = [makeBulkRows(1, 99)[0]].concat(makeBulkRows(19, 2))
            answerPages(page, fresh, makeBulkRows(10, 21))
            compare(page.selectingAll, false)
            compare(Boolean(page.selectedMap[hexId(99)]), false)
            compare(page.selectedCount, 20)
            compare(page.selectAllEnabled, true)
        }

        function test_a_later_page_of_another_revision_ends_choose_all() {
            const page = openPage(0)
            page.rev += 1
            answer(page, makeBulkRows(20, 1), 30, 0, "c2")
            enterSelectionByMenu(page)
            requests = []
            page.toggleAll()
            sendReply(page, requests.shift(), pageReply(makeBulkRows(10, 21), "", page.rev + 1, 0, 30), "")
            compare(page.selectingAll, false)
            compare(page.selectedCount, 20, "a list of two revisions gives nothing more")
            compare(requests.length, 1, "and is read again")
            compare(parseHistoryVerb(requests[0]).Cursor, "")
        }

        function test_a_list_older_than_known_offers_neither() {
            const page = openPage(3)
            page.rev = 3
            sendReply(page, requests.shift(), pageReply(plainRows(3), "", 2, 1, 4), "")
            waitForPolish(drawnPanel)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)
            enterSelectionByMenu(page)
            compare(page.selectAllEnabled, false)
        }

        function test_delete_all_needs_a_current_list_data() {
            return [{ tag: "reload-on-its-way", fails: false }, { tag: "reload-failed", fails: true }]
        }

        function test_delete_all_needs_a_current_list(d) {
            const page = openPage(3)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), true)
            page.rev += 1
            if (d.fails)
                sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            compare(page.totalCount, 4)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)
            page.beginDeleteAll(true)
            compare(page.confirmingAll, false)
            if (d.fails)
                page.retry()
            answer(page, plainRows(3), 4, 1, "")
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), true)
        }

        function test_the_question_about_all_ends_when_the_list_changes_data() {
            return [{ tag: "new-revision", how: "rev", open: false }, { tag: "another-number", how: "total", open: false },
                    { tag: "same-list-again", how: "same", open: true }, { tag: "newer-reply", how: "newer", open: false }]
        }

        function test_the_question_about_all_ends_when_the_list_changes(d) {
            const page = openPage(3)
            let sent = 0
            page.deleteAllRequested.connect(() => { sent += 1 })
            askDeleteAll(page)
            if (d.how === "rev") {
                page.rev += 1
            } else if (d.how === "newer") {
                // The list learns of the change before the poll does.
                page.refresh()
                sendReply(page, requests.shift(), pageReply(plainRows(3), "", page.rev + 1, 1, 4), "")
            } else {
                page.refresh()
                answer(page, plainRows(3), d.how === "total" ? 5 : 4, 1, "")
            }
            compare(page.confirmingAll, d.open)
            page.confirmDeleteAll(true)
            compare(sent, d.open ? 1 : 0)
        }

        function test_a_newer_reply_in_a_reload_ends_the_question_about_all_data() {
            return [{ tag: "first-page" }, { tag: "later-page" }, { tag: "replaced-reload" }]
        }

        function test_a_newer_reply_in_a_reload_ends_the_question_about_all(d) {
            const page = openPage(3)
            let sent = 0
            page.deleteAllRequested.connect(() => { sent += 1 })
            const rows = plainRows(3)
            const reply = (some, next, rev) => sendReply(page, requests.shift(), pageReply(some, next, rev, 1, 4), "")
            askDeleteAll(page)
            page.refresh()
            if (d.tag === "later-page") {
                reply([rows[0]], "c2", page.rev)
                compare(page.confirmingAll, true, "nothing newer yet")
                reply([rows[1]], "c3", page.rev + 1)
            } else {
                if (d.tag === "replaced-reload")
                    page.refresh()
                reply([rows[0]], "c2", page.rev + 1)
            }
            compare(requests.length, 1, "the reload goes on")
            compare(page.confirmingAll, false)
            page.confirmDeleteAll(true)
            compare(sent, 0)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), false)
            reply(rows, "", page.rev + 1)
            compare(entryEnabled(page, "aiHistoryMenuDeleteAll"), true)
        }

        function test_a_newer_reply_in_a_reload_withholds_choose_all() {
            const page = openPage(3)
            const rows = plainRows(3)
            const reply = (some, next, rev) => sendReply(page, requests.shift(), pageReply(some, next, rev, 1, 4), "")
            enterSelectionByMenu(page)
            compare(page.selectAllEnabled, true)
            page.refresh()
            reply([rows[0]], "c2", page.rev + 1)
            compare(page.selectAllEnabled, false)
            page.toggleAll()
            compare(page.selectedCount, 0)
            reply([rows[1], rows[2]], "", page.rev + 1)
            compare(page.selectAllEnabled, true)
        }

        function test_optional_strips_leave_room_for_an_empty_search() {
            const page = openPage(3, { liveChat: hexId(2) })
            const log = watchPage(page)
            page.requestArchive(hexId(1), true, false)
            page.actionSucceeded(log.sent[0], 1, 1)
            answer(page, plainRows(3).slice(1), 4, 1, "")
            enterSelectionByMenu(page)
            page.toggleSelected(hexId(2))
            page.exportState = { State: "running", Done: 1, Total: 3, Name: "a.zip", Folder: "/tmp" }
            const search = findByName(page, "aiHistorySearchInput")
            search.text = "không có"
            tryVerify(() => requests.length === 1, 1000)
            answer(page, [], 4, 1, "")
            const action = findByName(page, "aiHistoryClearSearchAction")
            tryVerify(() => action.visible, 1000)
            waitForPolish(drawnPanel)
            const top = item => item.mapToItem(page, 0, 0).y
            const icon = findByName(page, "aiHistoryCenterIcon")
            const strips = findByName(page, "aiHistoryBottomStrips")
            const box = findByName(page, "aiHistorySearch")
            verify(top(icon) >= top(box) + box.height, "the icon is under the search field: " + top(icon))
            verify(top(action) + action.height <= top(strips),
                   "the button ends at " + (top(action) + action.height) + ", the strips begin at " + top(strips))
            // Nothing is lost: the download waits, and comes back with the rows.
            compare(findByName(page, "aiExportStrip").visible, false)
            page.clearSearch()
        }

        function test_every_chat_of_an_open_bulk_action_is_left_alone() {
            const page = openPage(5)
            const log = watchBulk(page)
            enterSelectionByMenu(page)
            chooseForDelete(page, [1, 2])
            keyClick(Qt.Key_Return)
            compare(log.deleteMany.length, 1)
            page.endSelecting(false)
            const second = log.deleteMany[0].ids[1]
            page.beginRename(second)
            compare(page.editingRowId, "")
            page.beginDelete(second)
            compare(page.confirmRowId, "")
            page.requestPin(second, true, false)
            compare(log.sent.length, 1)
        }

        function test_download_all_is_off_without_a_conversation() {
            const page = openPage(3)
            let asked = 0
            page.downloadAllRequested.connect(() => { asked += 1 })
            compare(entryEnabled(page, "aiHistoryMenuDownloadAll"), true)
            page.rev += 1
            answer(page, [], 0, 0, "")
            compare(entryEnabled(page, "aiHistoryMenuDownloadAll"), false)
            page.requestDownloadAll()
            compare(asked, 0)
        }

        function whollyShown(page, item) {
            const list = listOf(page)
            const y = item.mapToItem(list, 0, 0).y
            return y >= -0.5 && y + item.height <= list.height + 0.5
        }

        function scrollBy(page, dy) {
            listOf(page).contentY += dy
            listOf(page).forceLayout()
            waitForPolish(drawnPanel)
            wait(1)
        }

        function test_the_list_is_one_tab_stop() {
            const page = openPage(50)
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryRowMore@Cuộc 1")
            keyClick(Qt.Key_Tab)
            verify(describe(focused()).indexOf("aiHistoryRow") < 0, "Tab stays in the list: " + describe(focused()))
            keyClick(Qt.Key_Backtab)
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")

            // The stop is the row that had the focus last.
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
            keyClick(Qt.Key_Backtab)
            compare(describe(focused()), "aiHistorySearchInput")
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
        }

        function test_a_hovered_row_adds_no_tab_stop() {
            const page = openPage(5)
            hoverRow(rowOf(page, 3))
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryRowMore@Cuộc 1")
            keyClick(Qt.Key_Tab)
            verify(describe(focused()).indexOf("aiHistoryRow") < 0, "Tab stays in the list: " + describe(focused()))
        }

        function test_arrows_move_inside_the_list() {
            const page = openPage(5)
            rowOf(page, 2).forceActiveFocus(Qt.MouseFocusReason)
            keyClick(Qt.Key_Right)
            compare(describe(focused()), "aiHistoryRowMore@Cuộc 2")
            verify(focused().visualFocus, "no ring on the button")
            keyClick(Qt.Key_Down)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
            keyClick(Qt.Key_Right)
            compare(describe(focused()), "aiHistoryRowMore@Cuộc 3")
            keyClick(Qt.Key_Left)
            compare(describe(focused()), "aiHistoryRow@Cuộc 3")
            verify(focused().visualFocus, "no ring on the row")
        }

        function test_the_tab_stop_is_a_row_in_view() {
            const page = openPage(50)
            rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            page.focusSearch()
            scrollBy(page, 600)
            const at = listOf(page).contentY
            keyClick(Qt.Key_Tab)
            const row = focused()
            compare(row.objectName, "aiHistoryRow", describe(row))
            verify(whollyShown(page, row), "a row out of view: " + describe(row))
            compare(listOf(page).contentY, at, "Tab into the list moved it")
        }

        function test_what_gets_the_focus_is_brought_into_view_data() {
            return [{ tag: "more" }, { tag: "field" }]
        }

        function test_what_gets_the_focus_is_brought_into_view(d) {
            const page = openPage(30)
            if (d.tag === "more") {
                rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            } else {
                page.beginRename(hexId(2))
                page.focusSearch()
            }
            scrollBy(page, 150)
            verify(!whollyShown(page, rowOf(page, 2)), "the row is still in view")
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), (d.tag === "more" ? "aiHistoryRowMore" : "aiHistoryRenameInput") + "@Cuộc 2")
            verify(whollyShown(page, rowOf(page, 2)), "the focus is out of view")
        }

        function test_selecting_has_one_tab_stop_and_arrows() {
            const page = openPage(20)
            rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
            page.startSelecting()
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")
            keyClick(Qt.Key_Space)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Space)
            compare(page.selectedCount, 2)
            keyClick(Qt.Key_Right)
            compare(describe(focused()), "aiHistoryRow@Cuộc 2")
            keyClick(Qt.Key_Tab)
            verify(describe(focused()).indexOf("aiHistoryBar") === 0, "Tab goes to " + describe(focused()))
            keyClick(Qt.Key_Backtab)
            compare(describe(focused()), "aiHistoryRow@Cuộc 2")
        }

        function test_home_end_and_page_keys_move_the_focus() {
            const page = openPage(50)
            const list = listOf(page)
            keyClick(Qt.Key_Tab)
            compare(describe(focused()), "aiHistoryRow@Cuộc 1")
            const reaches = (key, n) => {
                keyClick(key)
                compare(describe(focused()), "aiHistoryRow@Cuộc " + n)
                verify(focused().visualFocus, "no ring on " + n)
                verify(whollyShown(page, focused()), "out of view: " + n)
            }
            // Four rows are wholly in view.
            reaches(Qt.Key_PageDown, 5)
            reaches(Qt.Key_PageDown, 9)
            // Up mirrors down: the row before the first one in view, at the bottom.
            reaches(Qt.Key_PageUp, 8)
            reaches(Qt.Key_End, 50)
            reaches(Qt.Key_PageDown, 50)
            reaches(Qt.Key_Home, 1)
            compare(list.contentY, list.originY, "Home leaves the heading above out of view")
            reaches(Qt.Key_PageUp, 1)

            keyClick(Qt.Key_Right)
            compare(describe(focused()), "aiHistoryRowMore@Cuộc 1")
            reaches(Qt.Key_End, 50)

            page.startSelecting()
            reaches(Qt.Key_Home, 1)
        }

        function test_page_keys_leave_a_row_in_work_alone() {
            const page = openPage(20)
            page.beginDelete(hexId(2))
            for (const key of [Qt.Key_Home, Qt.Key_End, Qt.Key_PageUp, Qt.Key_PageDown]) {
                keyClick(key)
                compare(describe(focused()), "aiHistoryConfirmCancel@Cuộc 2")
                compare(page.confirmRowId, hexId(2))
            }
        }

        function test_end_asks_only_for_what_scrolling_asks_for() {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            answer(page, plainRows(50), 80, 0, "c2")
            compare(requests.length, 0)
            page.focusSearch()
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_End)
            compare(describe(focused()), "aiHistoryRow@Cuộc 50")
            keyClick(Qt.Key_End)
            compare(requests.length, 1, "the next page is asked for once")
            compare(parseHistoryVerb(requests[0]).Cursor, "c2")
        }

        function test_the_scroll_thumb_can_be_dragged() {
            const page = openPage(50)
            const list = listOf(page)
            const gutter = findByName(page, "aiHistoryScrollGutter")
            const thumb = findByName(gutter, "aiScrollThumb")
            const end = () => list.originY + list.contentHeight - list.height
            const x = gutter.width / 2
            verify(thumb.visible)

            const from = thumb.y + thumb.height / 2
            mousePress(gutter, x, from)
            compare(list.contentY, list.originY, "a press on the thumb scrolled")
            mouseMove(gutter, x, from + (gutter.height - thumb.height) / 2, -1, Qt.LeftButton)
            fuzzyCompare(thumb.y, (gutter.height - thumb.height) / 2, 2)
            mouseMove(gutter, x, gutter.height + 40, -1, Qt.LeftButton)
            waitForPolish(drawnPanel)
            fuzzyCompare(list.contentY, end(), 1)
            verify(whollyShown(page, rowOf(page, 50)), "the last row is not in view")
            compare(thumb.width, sharedTheme.over)
            mouseMove(gutter, x, -40, -1, Qt.LeftButton)
            compare(list.contentY, list.originY)
            mouseRelease(gutter, x, 0)

            // A press beside the thumb brings it there.
            mouseClick(gutter, x, gutter.height / 2)
            fuzzyCompare(thumb.y + thumb.height / 2, gutter.height / 2, 2)
        }

        function test_the_undo_time_stands_still_while_the_focus_is_on_the_strip() {
            const page = openPage(5)
            page.showUndo(hexId(99), "Đã cất")
            verify(undoTimerRuns(page))
            const button = stripButton(page, "aiHistoryUndoStrip")
            button.forceActiveFocus(Qt.TabFocusReason)
            verify(!undoTimerRuns(page), "the time runs under the focus")
            rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
            verify(undoTimerRuns(page), "the time does not go on")

            // The pointer leaving does not start it while the focus is still there.
            const strip = findByName(page, "aiHistoryUndoStrip")
            button.forceActiveFocus(Qt.TabFocusReason)
            mouseMove(strip, 12, strip.height / 2)
            mouseMove(scene, 0, 0)
            verify(!undoTimerRuns(page), "the pointer started the time again")

            // A new strip under the focus does not start either.
            page.showUndo(hexId(98), "Cất nữa")
            verify(!undoTimerRuns(page), "a new strip ran under the focus")
        }

        function archiveSecond(page, log) {
            page.requestArchive(hexId(2), true, true)
            page.actionSucceeded(log.sent[0], 1, 2)
            verify(page.undoItem !== null)
        }

        function ctrlZ() {
            keyClick(Qt.Key_Z, Qt.ControlModifier)
        }

        function test_ctrl_z_runs_the_undo_data() {
            return [{ tag: "row" }, { tag: "more" }, { tag: "search" }, { tag: "header" }, { tag: "strip" }]
        }

        function test_ctrl_z_runs_the_undo(d) {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            if (d.tag === "row" || d.tag === "more") {
                rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
                if (d.tag === "more")
                    keyClick(Qt.Key_Right)
            } else if (d.tag === "search") {
                page.focusSearch()
            } else if (d.tag === "header") {
                headerButton.forceActiveFocus(Qt.TabFocusReason)
            } else {
                stripButton(page, "aiHistoryUndoStrip").forceActiveFocus(Qt.TabFocusReason)
            }
            ctrlZ()
            compare(log.sent.length, 2, "nothing was undone")
            verify(log.sent[1].indexOf('chat-archive:{"IDs":["' + hexId(2) + '"],"On":false') === 0, log.sent[1])
            ctrlZ()
            compare(log.sent.length, 2, "undone twice")
        }

        function test_ctrl_z_belongs_to_a_field_with_something_to_undo_data() {
            return [{ tag: "search" }, { tag: "rename" }]
        }

        function test_ctrl_z_stays_off_while_a_name_is_edited() {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            page.beginRename(hexId(3))
            // Also from the search field, which has nothing of its own to undo.
            page.focusSearch()
            compare(page.editingRowId, hexId(3))
            ctrlZ()
            compare(log.sent.length, 1)
        }

        function test_ctrl_z_belongs_to_a_field_with_something_to_undo(d) {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            let field = findByName(page, "aiHistorySearchInput")
            if (d.tag === "rename") {
                page.beginRename(hexId(3))
                field = findByName(rowOf(page, 3), "aiHistoryRenameInput")
            } else {
                page.focusSearch()
            }
            const before = field.text
            keyClick(Qt.Key_End)
            keyClick(Qt.Key_A)
            compare(field.text, before + "a")
            ctrlZ()
            compare(field.text, before, "the field did not take it back")
            compare(log.sent.length, 1, "the conversation came back too")
        }

        function test_ctrl_z_does_nothing_without_the_strip() {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            page.clearUndo()
            rowOf(page, 1).forceActiveFocus(Qt.TabFocusReason)
            ctrlZ()
            compare(log.sent.length, 1)
        }

        function test_archiving_moves_the_list_only_for_a_key_data() {
            // cut: the strip leaves a part of the next row in sight; hidden: none of it.
            return [{ tag: "pointer-cut", height: 312, lands: 5 }, { tag: "pointer-hidden", height: 298, lands: 3 },
                    { tag: "key", height: 298, lands: 5 }]
        }

        function test_archiving_moves_the_list_only_for_a_key(d) {
            const page = openPage(8)
            loader.height = d.height
            waitForPolish(drawnPanel)
            const log = watchPage(page)
            const list = listOf(page)
            // The fourth row is the last one wholly in view.
            const row = rowOf(page, 4)
            if (d.tag !== "key") {
                hoverRow(row)
                mouseClick(row.moreButton)
                tryCompare(page, "rowMenuOpen", true)
                const entry = findMenuRows(page.rowMenuItem)[2]
                compare(entry.Accessible.name, "Lưu trữ")
                mouseClick(entry)
            } else {
                row.forceActiveFocus(Qt.TabFocusReason)
                keyClick(Qt.Key_Menu)
                tryCompare(page, "rowMenuOpen", true)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Down)
                keyClick(Qt.Key_Return)
            }
            tryCompare(page, "rowMenuOpen", false)
            compare(log.sent.length, 1)
            compare(list.contentY, list.originY, "moved before the reply")
            page.actionSucceeded(log.sent[0], 1, 2)
            reload(page, plainRows(8).filter(r => r.ID !== hexId(4)))
            verify(page.undoItem !== null)
            compare(describe(focused()), "aiHistoryRow@Cuộc " + d.lands)
            if (d.tag !== "key") {
                compare(list.contentY, list.originY, "the list moved under the pointer")
            } else {
                verify(whollyShown(page, rowOf(page, 5)), "the focus is out of view")
                verify(list.contentY > list.originY)
            }
        }

        function test_a_first_load_that_fails_offers_to_try_again_data() {
            return [{ tag: "empty-search" }, { tag: "typed" }, { tag: "header" }]
        }

        function test_a_first_load_that_fails_offers_to_try_again(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            const search = findByName(page, "aiHistorySearchInput")
            page.focusSearch()
            if (d.tag === "typed")
                search.text = "a"
            else if (d.tag === "header")
                headerButton.forceActiveFocus(Qt.TabFocusReason)
            sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            if (d.tag !== "empty-search") {
                compare(focused(), d.tag === "typed" ? search : headerButton)
                return
            }
            const retry = stripButton(page, "aiHistoryError")
            compare(focused(), retry, "the focus is on " + describe(focused()))
            compare(retry.focusReason, Qt.TabFocusReason)

            // Trying again in vain ends on the same button.
            requests = []
            keyClick(Qt.Key_Return)
            compare(requests.length, 1)
            sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
            waitForPolish(drawnPanel)
            compare(focused(), stripButton(page, "aiHistoryError"))
        }

        function test_a_title_written_leftwards_stays_at_the_left_data() {
            return [{ tag: "arabic", title: "مرحبا بالعالم" }, { tag: "hebrew", title: "שלום עולם" }]
        }

        function test_a_title_written_leftwards_stays_at_the_left(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            answer(page, [makeRow(hexId(1), d.title, "Hydrogen", "10:00", "today", false, "")], 1, 0, "")
            const row = rowOf(page, 1)
            const title = findByName(row, "aiHistoryRowTitle")
            compare(title.effectiveHorizontalAlignment, Text.AlignLeft)
            page.beginRename(hexId(1))
            const field = findByName(row, "aiHistoryRenameInput")
            compare(field.effectiveHorizontalAlignment, TextInput.AlignLeft)
        }

        readonly property string longTitle: "Viết thư mời họp nhóm để thống nhất kế hoạch triển khai dự án trong quý tới"

        function rowTip() {
            const tip = findByName(scene.Window.window.contentItem, "aiHistoryRowTip")
            return tip && tip.visible ? tip : null
        }

        function openWithALongTitle() {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            answer(page, [makeRow(hexId(1), longTitle, "Hydrogen", "10:00", "today", false, ""),
                          makeRow(hexId(2), "Ngắn", "Hydrogen", "10:00", "today", false, "")], 2, 0, "")
            page.focusSearch()
            return page
        }

        function test_a_shortened_title_is_shown_whole_data() {
            return [{ tag: "pointer" }, { tag: "key" }]
        }

        function test_a_shortened_title_is_shown_whole(d) {
            const page = openWithALongTitle()
            const row = rowOf(page, 1)
            verify(findByName(row, "aiHistoryRowTitle").truncated)
            if (d.tag === "pointer")
                hoverRow(row)
            else
                keyClick(Qt.Key_Tab)
            wait(200)
            compare(rowTip(), null, "shown at once")
            tryVerify(() => rowTip() !== null, 1500, "no tooltip")
            const tip = rowTip()
            compare(tip.text, longTitle)
            verify(!tip.truncated, "cut in the tooltip too")
            const at = tip.mapToItem(drawnPanel, 0, 0)
            verify(at.x >= 0 && at.x + tip.width <= drawnPanel.width, "outside the panel: " + at.x)

            if (d.tag === "pointer") {
                mouseMove(scene, 0, 0)
            } else {
                keyClick(Qt.Key_Down)
            }
            tryVerify(() => rowTip() === null, 1500, "the tooltip stays")

            // A title that fits has none.
            if (d.tag === "pointer")
                hoverRow(rowOf(page, 2))
            wait(600)
            compare(rowTip(), null)
        }

        // Inside the card's margins, which are the page's edges.
        function test_a_title_tooltip_may_use_the_width_of_the_card_data() {
            return [{ tag: "one-line", fits: true }, { tag: "longer-than-the-card", fits: false }]
        }
        function test_a_title_tooltip_may_use_the_width_of_the_card(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            const words = createTemporaryQmlObject("import QtQuick; FontMetrics {}", drawnPanel)
            words.font.family = sharedTheme.sansFamily
            words.font.pixelSize = sharedTheme.metaSize
            // Wider with its padding than the row has room for between its own edges.
            let title = "Họp nhóm"
            while (words.advanceWidth(title) + 16 <= loader.width - 16)
                title += " n"
            if (d.fits)
                verify(words.advanceWidth(title) + 16 <= loader.width, "the card is too narrow for this title")
            else
                title += " " + longTitle
            page.refresh()
            answer(page, [makeRow(hexId(1), title, "Hydrogen", "10:00", "today", false, "")], 1, 0, "")
            page.focusSearch()
            keyClick(Qt.Key_Tab)
            tryVerify(() => rowTip() !== null, 1500, "no tooltip")
            const tip = rowTip()
            const at = tip.mapToItem(drawnPanel, 0, 0)
            verify(at.x - 8 >= loader.x - 0.5, "past the left margin: " + at.x)
            verify(at.x + tip.width + 8 <= loader.x + loader.width + 0.5, "past the right margin")
            compare(tip.lineCount === 1, d.fits, "lines: " + tip.lineCount)
        }

        function test_the_title_tooltip_takes_no_key() {
            const page = openWithALongTitle()
            let closed = 0
            page.close.connect(() => closed += 1)
            keyClick(Qt.Key_Tab)
            tryVerify(() => rowTip() !== null, 1500)
            keyClick(Qt.Key_Escape)
            compare(closed, 1)

            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true)
            tryVerify(() => rowTip() === null, 1500, "the tooltip lies over the menu")
        }

        readonly property string exportNote: "Đang tạo tệp khác."
        readonly property string answerNote: "Dừng câu trả lời trước."
        readonly property var running: ({ State: "running", Done: 1, Total: 3, Name: "a.zip", Folder: "/tmp" })

        function menuSays(page, text) {
            return findText(page.rowMenuItem.contentItem, text) !== null
        }

        function openMenuOfRow(page, n) {
            rowOf(page, n).forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Menu)
            tryCompare(page, "rowMenuOpen", true)
            waitForPolish(drawnPanel)
        }

        // Where the menu and each of its entries are.
        function menuPlaces(menu) {
            wait(50) // the menu lays its entries out a frame later
            verify(menu.opened, "the menu closed")
            const out = [[menu.x, menu.y, menu.width, menu.height].join()]
            for (const row of findMenuRows(menu)) {
                const at = row.mapToItem(drawnPanel, 0, 0)
                out.push([row.Accessible.name, at.x, at.y, row.width, row.height].join())
            }
            return out
        }

        function downloadOffered(page) {
            return findMenuRows(page.rowMenuItem).filter(e => e.Accessible.name === "Tải xuống…")[0].enabled
        }

        // As the broker tells of it, or as the tab does while one is only asked for.
        function setExport(page, how, on) {
            if (how === "dialog")
                page.saveAsking = on
            else if (how === "asked")
                page.downloadEnabled = !on
            else
                page.exportState = on ? running : null
        }

        function exportMenuCases() {
            return [{ tag: "running", how: "running", row: 2 }, { tag: "asked", how: "asked", row: 2 },
                    { tag: "archive", how: "running", row: 2, archived: true },
                    // No strip here: it would cover the button, and the menu closes then.
                    { tag: "above", how: "asked", row: 4 },
                    // There the note is the widest entry of the menu.
                    { tag: "wide-archive", how: "running", row: 2, archived: true, size: "600" },
                    { tag: "answering", how: "running", row: 3, live: true }]
        }

        function openForExport(d) {
            const page = loadPage(false, d.size || "366", { viewedChat: "", liveChat: d.live ? hexId(d.row) : "" })
            page.refresh()
            answer(page, plainRows(6), 7, 1, "")
            if (d.archived) {
                page.setArchived(true)
                answer(page, plainRows(6), 9, 6, "")
            }
            return page
        }

        function test_an_export_that_begins_under_the_row_menu_moves_nothing_data() {
            return exportMenuCases()
        }

        function test_an_export_that_begins_under_the_row_menu_moves_nothing(d) {
            const page = openForExport(d)
            openMenuOfRow(page, d.row)
            const places = menuPlaces(page.rowMenuItem)
            verify(!menuSays(page, exportNote), "a note while nothing is made")

            setExport(page, d.how, true)
            compare(menuPlaces(page.rowMenuItem), places)
            compare(downloadOffered(page), false)
            verify(!menuSays(page, exportNote), "a note came under the pointer")
            setExport(page, d.how, false)
            compare(menuPlaces(page.rowMenuItem), places)
            compare(downloadOffered(page), true)

            // The next opening has the reason.
            setExport(page, d.how, true)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false)
            openMenuOfRow(page, d.row)
            verify(menuSays(page, exportNote), "no reason for the download being off")
            compare(downloadOffered(page), false)
        }

        function test_an_export_that_ends_under_the_row_menu_leaves_its_room_data() {
            return exportMenuCases()
        }

        function test_an_export_that_ends_under_the_row_menu_leaves_its_room(d) {
            const page = openForExport(d)
            setExport(page, d.how, true)
            openMenuOfRow(page, d.row)
            verify(menuSays(page, exportNote), "no reason for the download being off")
            compare(menuSays(page, answerNote), d.live === true)
            const places = menuPlaces(page.rowMenuItem)

            setExport(page, d.how, false)
            compare(menuPlaces(page.rowMenuItem), places)
            compare(downloadOffered(page), true)
            verify(!menuSays(page, exportNote), "the note stays")
            // The room is there for it.
            setExport(page, d.how, true)
            compare(menuPlaces(page.rowMenuItem), places)
            verify(menuSays(page, exportNote))
        }

        function deletesWhileHeldCases() {
            const out = []
            for (const how of ["running", "asked", "dialog"])
                for (const archived of [false, true])
                    out.push({ tag: how + (archived ? "-archive" : ""), how: how, archived: archived, row: 2 })
            return out
        }

        function test_one_conversation_is_not_deleted_while_a_file_is_made_data() {
            return deletesWhileHeldCases()
        }

        // What is deleted before the file is written is in no file.
        function test_one_conversation_is_not_deleted_while_a_file_is_made(d) {
            const page = openForExport(d)
            setExport(page, d.how, true)
            openMenuOfRow(page, d.row)
            compare(offered(page, "Xóa…"), false)
            verify(menuSays(page, exportNote), "no reason for the deletion being off")
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false)

            setExport(page, d.how, false)
            openMenuOfRow(page, d.row)
            compare(offered(page, "Xóa…"), true)
            verify(!menuSays(page, exportNote))
        }

        function test_a_row_question_ends_when_a_file_begins_data() {
            return deletesWhileHeldCases()
        }

        function test_a_row_question_ends_when_a_file_begins(d) {
            const page = openForExport(d)
            const log = watchPage(page)
            rowOf(page, d.row).forceActiveFocus(Qt.TabFocusReason)
            page.beginDelete(hexId(d.row), true)
            compare(page.confirmRowId, hexId(d.row))

            setExport(page, d.how, true)
            compare(page.confirmRowId, "")
            compare(describe(focused()), "aiHistoryRow@Cuộc " + d.row)
            page.confirmDelete(true)
            compare(log.deleted, [])

            // Nor does a question asked meanwhile send anything.
            page.beginDelete(hexId(d.row), true)
            page.confirmDelete(true)
            compare(log.deleted, [])
        }

        // One that is on its way keeps its question until the reply.
        function test_a_deletion_under_way_keeps_its_question_when_a_file_begins() {
            const page = openPage(3)
            const log = watchPage(page)
            rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
            page.beginDelete(hexId(2), true)
            page.confirmDelete(true)
            compare(log.deleted, [hexId(2)])
            page.exportState = running
            compare(page.confirmRowId, hexId(2))
        }

        readonly property string runOne: "1".repeat(32)
        readonly property string runTwo: "2".repeat(32)

        function runReply(rows, run, rev, next) {
            return { Rows: rows, Next: next || "", Archived: 0, Total: rows.length + (next ? 5 : 0), Rev: rev || 1, Run: run }
        }

        // A page whose list came from the first run of the broker, and the deletions it asks for.
        function openRunPage() {
            const page = loadPage(false, "366", { viewedChat: "", run: runOne })
            page.refresh()
            sendReply(page, requests.shift(), runReply(plainRows(5), runOne), "")
            waitForPolish(drawnPanel)
            const sent = []
            page.deleteRequested.connect((id, no, run) => sent.push(["row", run]))
            page.deleteManyRequested.connect((ids, no, run) => sent.push(["several", run]))
            page.deleteAllRequested.connect((no, run) => sent.push(["all", run]))
            return { page: page, sent: sent }
        }

        function askDeletion(page, kind) {
            if (kind === "row") {
                rowOf(page, 2).forceActiveFocus(Qt.TabFocusReason)
                page.beginDelete(hexId(2), true)
                compare(page.confirmRowId, hexId(2))
            } else if (kind === "several") {
                enterSelectionByMenu(page)
                mouseClick(rowOf(page, 2))
                mouseClick(rowOf(page, 3))
                page.beginDeleteMany(true)
                compare(page.confirmingMany, true)
            } else {
                page.beginDeleteAll(true)
                compare(page.confirmingAll, true)
            }
        }

        function confirmDeletion(page, kind) {
            if (kind === "row")
                page.confirmDelete(true)
            else if (kind === "several")
                page.confirmDeleteMany(true)
            else
                page.confirmDeleteAll(true)
        }

        function questionOpen(page, kind) {
            return kind === "row" ? page.confirmRowId !== "" : kind === "several" ? page.confirmingMany : page.confirmingAll
        }

        function deletionKinds() {
            return [{ tag: "row" }, { tag: "several" }, { tag: "all" }]
        }

        function test_a_deletion_names_the_run_of_the_list_on_screen_data() {
            return deletionKinds()
        }

        function test_a_deletion_names_the_run_of_the_list_on_screen(d) {
            const t = openRunPage()
            askDeletion(t.page, d.tag)
            confirmDeletion(t.page, d.tag)
            compare(t.sent, [[d.tag, runOne]])
        }

        // The tab has heard of another broker; the list on screen is still of the first.
        function test_a_deletion_asked_of_an_old_list_names_its_run_data() {
            return [{ tag: "row" }, { tag: "several" }]
        }

        function test_a_deletion_asked_of_an_old_list_names_its_run(d) {
            const t = openRunPage()
            askDeletion(t.page, d.tag)
            t.page.run = runTwo
            confirmDeletion(t.page, d.tag)
            compare(t.sent, [[d.tag, runOne]])
        }

        function test_the_list_is_asked_again_when_the_run_changes() {
            const t = openRunPage()
            requests = []
            t.page.run = runTwo
            compare(requests.length, 1)
            // Rev starts over in a new run: the same number says nothing.
            compare(t.page.canDeleteAll, false)
            sendReply(t.page, requests.shift(), runReply(plainRows(5), runTwo), "")
            compare(t.page.canDeleteAll, true)
        }

        function test_a_list_of_another_run_takes_the_question_back_data() {
            return deletionKinds()
        }

        function test_a_list_of_another_run_takes_the_question_back(d) {
            const t = openRunPage()
            askDeletion(t.page, d.tag)
            requests = []
            t.page.run = runTwo
            if (requests.length === 0)
                t.page.refresh()
            sendReply(t.page, requests.shift(), runReply(plainRows(5), runTwo), "")
            waitForPolish(drawnPanel)
            compare(questionOpen(t.page, d.tag), false)
            confirmDeletion(t.page, d.tag)
            compare(t.sent, [])
        }

        function test_a_further_page_of_another_run_is_no_list_of_now() {
            const page = loadPage(false, "366", { viewedChat: "", run: runOne })
            page.refresh()
            sendReply(page, requests.shift(), runReply(plainRows(20), runOne, 1, "c2"), "")
            waitForPolish(drawnPanel)
            compare(page.canDeleteAll, true)
            requests = []
            page.loadNext()
            sendReply(page, requests.shift(), runReply(makeBulkRows(5, 30), runTwo, 1), "")
            compare(page.canDeleteAll, false)
            compare(requests.length, 1, "the list is not asked again")
        }

        // A reload of several pages that another run answers halfway starts over.
        function test_a_reload_over_two_runs_starts_over() {
            const page = loadPage(false, "366", { viewedChat: "", run: runOne })
            page.refresh()
            sendReply(page, requests.shift(), runReply(plainRows(20), runOne, 1, "c2"), "")
            waitForPolish(drawnPanel)
            page.loadNext()
            sendReply(page, requests.pop(), runReply(makeBulkRows(5, 30), runOne, 1), "")
            requests = []
            page.refresh()
            sendReply(page, requests.shift(), runReply(plainRows(20), runOne, 1, "c2"), "")
            sendReply(page, requests.shift(), runReply(makeBulkRows(5, 30), runTwo, 1), "")
            compare(requests.length, 1)
            compare(parseHistoryVerb(requests[0]).Cursor, "", "not from the start")
        }

        function test_a_refused_action_says_so_data() {
            return [{ tag: "refused", error: "com.macosglass.IslandAI1.Error.InvalidAction" }, { tag: "other-run", error: "com.macosglass.IslandAI1.Error.OtherRun" }]
        }

        function test_a_refused_action_says_so(d) {
            const page = openPage(3)
            const log = watchPage(page)
            page.requestPin(hexId(1), true)
            page.actionFailed(log.sent[0], d.error)
            compare(page.actionErrorText, "Chưa thực hiện được. Hãy thử lại.")
        }

        function test_an_export_moves_nothing_in_the_history_menu() {
            const page = openPage(3)
            page.openHistoryMenu(moreAnchor)
            tryCompare(page, "historyMenuOpen", true)
            const places = menuPlaces(page.historyMenuItem)
            page.exportState = running
            compare(menuPlaces(page.historyMenuItem), places)
            page.exportState = null
            compare(menuPlaces(page.historyMenuItem), places)
        }

        // The one that is seen: an entry also holds its words where they are hidden.
        function shownNote(item) {
            if (item.text === exportNote && item.visible && item.color !== undefined)
                return item
            for (const child of item.children || []) {
                const found = shownNote(child)
                if (found)
                    return found
            }
            return null
        }

        function historyMenuNote(page) {
            page.openHistoryMenu(moreAnchor)
            tryCompare(page, "historyMenuOpen", true)
            menuPlaces(page.historyMenuItem)
            return shownNote(page.historyMenuItem.contentItem)
        }

        function test_the_history_menu_says_why_it_is_off_during_an_export_data() {
            return [{ tag: "running", how: "running" }, { tag: "asked", how: "asked" }, { tag: "dialog", how: "dialog" }]
        }

        function test_the_history_menu_says_why_it_is_off_during_an_export(d) {
            const page = openPage(3)
            compare(historyMenuNote(page), null)
            const bare = page.historyMenuItem.height
            page.closeMenus()
            tryCompare(page, "historyMenuOpen", false)

            setExport(page, d.how, true)
            const note = historyMenuNote(page)
            verify(note !== null, "no reason given")
            const told = page.historyMenuItem.height
            verify(told > bare, "no room for the reason")
            verify(note.mapToItem(drawnPanel, 0, note.height).y <= drawnPanel.height, "the reason is out of view")
            // Emptied, not taken away, when the export ends under the open menu.
            const places = menuPlaces(page.historyMenuItem)
            setExport(page, d.how, false)
            compare(shownNote(page.historyMenuItem.contentItem), null)
            compare(page.historyMenuItem.height, told)
            compare(menuPlaces(page.historyMenuItem).length, places.length)
            page.closeMenus()
            tryCompare(page, "historyMenuOpen", false)

            compare(historyMenuNote(page), null)
            compare(page.historyMenuItem.height, bare)
        }

        function test_the_menu_of_the_answering_conversation_gives_both_reasons_data() {
            return [{ tag: "600", size: "600", row: 1 }, { tag: "366", size: "366", row: 1 },
                    { tag: "366-lower", size: "366", row: 3 }]
        }

        // Each reason stands under the entries it explains, and both are in view.
        function test_the_menu_of_the_answering_conversation_gives_both_reasons(d) {
            const page = loadPage(false, d.size, { viewedChat: "", liveChat: hexId(d.row) })
            page.refresh()
            answer(page, plainRows(6), 6, 0, "")
            page.exportState = running
            waitForPolish(drawnPanel)
            openMenuOfRow(page, d.row)
            wait(50)
            const menu = page.rowMenuItem
            const rows = findMenuRows(menu)
            const top = name => rows.filter(e => e.Accessible.name === name)[0].mapToItem(menu.contentItem, 0, 0).y
            const bottom = name => top(name) + rows.filter(e => e.Accessible.name === name)[0].height
            const note = text => findText(menu.contentItem, text)
            verify(note(exportNote) !== null, "no reason for the file")
            verify(note(answerNote) !== null, "no reason for the answer")
            const made = note(exportNote).mapToItem(menu.contentItem, 0, 0).y
            const answering = note(answerNote).mapToItem(menu.contentItem, 0, 0).y
            verify(made >= bottom("Tải xuống…") && made < top("Xóa…"), "the file's reason is elsewhere: " + made)
            verify(answering >= bottom("Xóa…"), "the answer's reason is elsewhere: " + answering)
            verify(menu.height >= menu.implicitHeight - 0.5, "the menu scrolls: " + menu.height + " of " + menu.implicitHeight)
            verify(menu.y >= 4 && menu.y + menu.height <= drawnPanel.height - 4, "out of the panel: " + menu.y)
        }

        // The menu that lies over its own button must not take the second click of a double click.
        function test_a_menu_over_its_button_waits_before_it_takes_a_click_data() {
            return [{ tag: "over-366", size: "366", row: 1, over: true },
                    { tag: "over-366-keys", size: "366", row: 1, over: true, keys: true },
                    { tag: "beside-366", size: "366", row: 3, over: false },
                    { tag: "beside-600", size: "600", row: 1, over: false }]
        }

        function test_a_menu_over_its_button_waits_before_it_takes_a_click(d) {
            const page = loadPage(false, d.size, { viewedChat: "", liveChat: hexId(d.row) })
            page.refresh()
            answer(page, plainRows(6), 6, 0, "")
            page.exportState = running
            waitForPolish(drawnPanel)
            let pins = 0
            page.pinRequested.connect(() => ++pins)
            openMenuOfRow(page, d.row)
            wait(50)
            const menu = page.rowMenuItem
            const pin = findMenuRows(menu).filter(e => e.Accessible.name === "Ghim")[0]
            const button = menu.anchorItem
            const from = button.mapToItem(drawnPanel, button.width / 2, button.height / 2)
            const inMenu = from.x > menu.x && from.x < menu.x + menu.width && from.y > menu.y && from.y < menu.y + menu.height
            compare(inMenu, d.over, "the case")
            const guard = menu.coverGuard
            compare(guard.running, true)
            guard.interval = 60000
            guard.restart()
            mouseClick(pin)
            compare(pins, d.over ? 0 : 1)
            compare(page.rowMenuOpen, d.over)
            if (!d.over)
                return
            if (d.keys)
                keyClick(Qt.Key_Return) // keys are not held back
            else {
                guard.stop()
                mouseClick(pin)
            }
            compare(pins, 1, "taken")
        }

        function test_the_wait_of_a_menu_over_its_button_is_a_double_click_long() {
            const page = openPage(3)
            openMenuOfRow(page, 1)
            const guard = page.rowMenuItem.coverGuard
            compare(guard.interval, Qt.styleHints.mouseDoubleClickInterval)
            tryCompare(guard, "running", false, 3000)
        }

        function offered(page, name) {
            return findMenuRows(page.rowMenuItem).filter(e => e.Accessible.name === name)[0].enabled
        }

        // Which of the two is on as the menu opens. At 366 the menu of the first row
        // opens below its button and has room for one note; that of the fourth opens above.
        function answerMenuCases() {
            const out = []
            for (const place of [{ name: "below", size: "366", row: 1, above: false },
                                 { name: "above", size: "366", row: 4, above: true },
                                 { name: "wide", size: "600", row: 2, above: false }])
                for (const start of [{ name: "neither", answer: false, made: false },
                                     { name: "answer", answer: true, made: false },
                                     { name: "export", answer: false, made: true },
                                     { name: "both", answer: true, made: true }])
                    out.push({ tag: place.name + "-" + start.name, size: place.size, row: place.row,
                               above: place.above, answer: start.answer, made: start.made })
            return out
        }

        function test_an_answer_that_begins_or_ends_moves_nothing_in_the_row_menu_data() {
            return answerMenuCases()
        }

        function test_an_answer_that_begins_or_ends_moves_nothing_in_the_row_menu(d) {
            const page = openForExport({ size: d.size })
            const set = (answer, made) => {
                page.liveChat = answer ? hexId(d.row) : ""
                page.downloadEnabled = !made
                waitForPolish(drawnPanel)
            }
            set(d.answer, d.made)
            openMenuOfRow(page, d.row)
            compare(page.rowMenuItem.above, d.above)
            const answerRoom = d.answer
            const places = menuPlaces(page.rowMenuItem)

            for (const now of [[d.answer, d.made], [!d.answer, d.made], [!d.answer, !d.made],
                               [d.answer, !d.made], [d.answer, d.made]]) {
                set(now[0], now[1])
                const state = " answer " + now[0] + " export " + now[1]
                compare(menuPlaces(page.rowMenuItem), places, "moved:" + state)
                compare(offered(page, "Lưu trữ"), !now[0], "archive:" + state)
                compare(offered(page, "Xóa…"), !now[0] && !now[1], "delete:" + state)
                compare(downloadOffered(page), !now[1], "download:" + state)
                compare(menuSays(page, answerNote), answerRoom && now[0], "answer note:" + state)
                compare(menuSays(page, exportNote), d.made && now[1], "export note:" + state)
            }

            // The next opening has the reason that holds then.
            set(!d.answer, false)
            keyClick(Qt.Key_Escape)
            tryCompare(page, "rowMenuOpen", false)
            openMenuOfRow(page, d.row)
            compare(menuSays(page, answerNote), !d.answer)
        }

        function test_an_empty_archive_says_so() {
            const page = openPage(3)
            const title = findByName(page, "aiHistoryCenterTitle")
            page.setArchived(true)
            answer(page, [], 3, 0, "")
            verify(title.visible)
            compare(title.text, "Chưa có cuộc nào được lưu trữ.")
            verify(!findByName(page, "aiHistoryNewChatAction").visible)

            page.setArchived(false)
            answer(page, [], 0, 0, "")
            compare(title.text, "Chưa có cuộc trò chuyện nào.")
            verify(findByName(page, "aiHistoryNewChatAction").visible)
        }

        // With no row wholly in view, the neighbour is shown as before.
        function test_a_row_that_left_still_has_a_successor_in_a_short_list() {
            const page = openPage(8)
            loader.height = 88
            waitForPolish(drawnPanel)
            page.land({ id: hexId(99), nextId: hexId(8), prevId: "", byKey: false })
            compare(describe(focused()), "aiHistoryRow@Cuộc 8")
        }

        // Month headings every per rows: where the view can only estimate its rows.
        function monthRows(count, per) {
            const out = []
            for (let i = 0; i < count; ++i) {
                const g = Math.floor(i / per)
                const month = g % 12 + 1
                out.push(makeRow(hexId(i + 1), "Cuộc " + (i + 1), "Hydrogen", "10:00",
                                 (2026 - Math.floor(g / 12)) + "-" + (month < 10 ? "0" : "") + month, false, ""))
            }
            return out
        }

        // Where the view has no delegate, it shows nothing.
        function emptyPlaces(list) {
            const out = []
            for (let y = 1; y < list.height; y += 8)
                if (list.itemAt(10, list.contentY + y) === null)
                    out.push(y)
            return out
        }

        function test_dragging_the_thumb_back_from_the_end_keeps_the_list_filled_data() {
            return [{ tag: "300-by-10", count: 300, per: 10 }, { tag: "300-by-30", count: 300, per: 30 },
                    { tag: "1000-by-10", count: 1000, per: 10 }, { tag: "100-by-7", count: 100, per: 7 }]
        }

        function test_dragging_the_thumb_back_from_the_end_keeps_the_list_filled(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            page.refresh()
            answer(page, monthRows(d.count, d.per), d.count, 0, "")
            const list = listOf(page)
            const gutter = findByName(page, "aiHistoryScrollGutter")
            const thumb = findByName(gutter, "aiScrollThumb")
            const x = gutter.width / 2
            const end = gutter.height - thumb.height / 2
            const to = y => {
                mouseMove(gutter, x, y, -1, Qt.LeftButton)
                waitForPolish(drawnPanel)
            }

            mousePress(gutter, x, thumb.height / 2)
            to(gutter.height + 40)
            to(end - 1)
            compare(emptyPlaces(list), [], "one pixel back from the end")
            mouseRelease(gutter, x, end - 1)
            wait(100)
            compare(emptyPlaces(list), [], "after the release")
            page.focusSearch()
            keyClick(Qt.Key_Tab)
            compare(focused().objectName, "aiHistoryRow", "Tab passed the list by: " + describe(focused()))

            // And from anywhere to anywhere.
            mousePress(gutter, x, thumb.y + thumb.height / 2)
            for (let i = 0; i < 150; ++i) {
                const y = thumb.height / 2 + ((i * 37) % 101) / 100 * (gutter.height - thumb.height)
                to(i % 10 === 0 ? gutter.height + 40 : y)
                compare(emptyPlaces(list), [], "at " + y + ", move " + i)
            }
            for (let y = end; y > end - 40; --y) {
                to(y)
                compare(emptyPlaces(list), [], "near the end, at " + y)
            }
            mouseRelease(gutter, x, end - 40)
        }

        function test_the_title_tooltip_lets_the_pointer_through_data() {
            return [{ tag: "click" }, { tag: "wheel" }]
        }

        function test_the_title_tooltip_lets_the_pointer_through(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            const rows = []
            for (let i = 1; i <= 12; ++i)
                rows.push(makeRow(hexId(i), longTitle + " " + i, "Hydrogen", "10:00", "today", false, ""))
            page.refresh()
            answer(page, rows, 12, 0, "")
            const list = listOf(page)
            const opened = []
            page.open.connect(id => opened.push(id))
            page.focusSearch()
            keyClick(Qt.Key_Tab)
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(describe(focused()), "aiHistoryRow@" + longTitle + " 3")
            tryVerify(() => rowTip() !== null, 1500, "no tooltip")
            const above = rowOf(page, 2)
            const tip = rowTip()
            const at = tip.mapToItem(drawnPanel, tip.width / 2, tip.height / 2)
            const onRow = above.mapFromItem(drawnPanel, at.x, at.y)
            verify(above.contains(onRow), "the tooltip is not over the row above")

            if (d.tag === "wheel") {
                const before = list.contentY
                mouseWheel(drawnPanel, at.x, at.y, 0, -120)
                tryVerify(() => list.contentY > before, 1000, "the wheel did not scroll")
            } else {
                mouseClick(drawnPanel, at.x, at.y)
                compare(JSON.stringify(opened), JSON.stringify([hexId(2)]))
            }
        }

        function test_a_reload_that_fails_again_leaves_the_typist_alone_data() {
            return [{ tag: "error-shown" }, { tag: "composing" }, { tag: "typed-and-emptied" }]
        }

        function test_a_reload_that_fails_again_leaves_the_typist_alone(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            const search = findByName(page, "aiHistorySearchInput")
            const fail = () => {
                sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
                waitForPolish(drawnPanel)
            }
            page.refresh()
            page.focusSearch()
            if (d.tag === "error-shown") {
                fail()
                // Back into the field, and a newer list is told of.
                mouseClick(search)
                verify(search.activeFocus)
                page.rev += 1
            } else if (d.tag === "composing") {
                page.searchIme = { preeditText: "nay" }
            } else {
                search.text = "a"
                tryVerify(() => requests.length === 1 && page.query === "a", 1000)
                search.text = ""
                tryVerify(() => page.query === "", 1000)
                while (requests.length > 1)
                    requests.shift()
                // The first answer is still awaited; the question asked last goes after it.
                sendReply(page, requests.shift(), null, "com.macosglass.IslandAI1.Error.HistoryError")
                compare(requests.length, 1)
            }
            fail()
            verify(findByName(page, "aiHistoryError").visible)
            compare(describe(focused()), "aiHistorySearchInput")
        }

        function test_a_refused_undo_by_pointer_does_not_keep_the_strip() {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            const button = stripButton(page, "aiHistoryUndoStrip")
            mouseClick(button)
            compare(log.sent.length, 2)
            mouseMove(scene, 0, 0)
            page.actionFailed(log.sent[1], "com.macosglass.IslandAI1.Error.HistoryError")
            verify(page.undoItem !== null)
            tryVerify(() => undoTimerRuns(page), 500, "the time stands still after a click")
        }

        function test_a_held_ctrl_z_stops_at_the_typing() {
            const page = openPage(5)
            const log = watchPage(page)
            archiveSecond(page, log)
            page.focusSearch()
            const search = findByName(page, "aiHistorySearchInput")
            const key = held => ({ isAutoRepeat: held, accepted: false, matches: what => what === StandardKey.Undo })
            search.undoKey(key(true))
            compare(log.sent.length, 1, "the held key undid the archive")
            search.undoKey(key(false))
            compare(log.sent.length, 2)
        }

        function tips(page) {
            return findAllByName(scene.Window.window.contentItem, "aiHistoryRowTip").filter(t => t.visible)
                    .map(t => t.text)
        }

        function openWithLongTitles() {
            const page = loadPage(false, "366", { viewedChat: "" })
            const rows = []
            for (let i = 1; i <= 5; ++i)
                rows.push(makeRow(hexId(i), longTitle + " " + i, "Hydrogen", "10:00", "today", false, ""))
            page.refresh()
            answer(page, rows, 5, 0, "")
            page.focusSearch()
            return page
        }

        function test_no_title_tooltip_while_a_menu_is_open_data() {
            return [{ tag: "row-menu" }, { tag: "history-menu" }]
        }

        function test_no_title_tooltip_while_a_menu_is_open(d) {
            const page = openWithLongTitles()
            keyClick(Qt.Key_Tab)
            hoverRow(rowOf(page, 3))
            tryVerify(() => tips(page).length > 0, 1500)
            if (d.tag === "row-menu") {
                keyClick(Qt.Key_Menu)
                tryCompare(page, "rowMenuOpen", true)
            } else {
                page.openHistoryMenu(moreAnchor)
                tryCompare(page, "historyMenuOpen", true)
            }
            wait(600)
            compare(tips(page), [])
        }

        function test_one_title_tooltip_at_a_time() {
            const page = openWithLongTitles()
            keyClick(Qt.Key_Tab)
            tryVerify(() => tips(page).length === 1, 1500)
            hoverRow(rowOf(page, 3))
            wait(600)
            compare(tips(page), [longTitle + " 3"])
            // The pointer gone, the focused row has its own again.
            mouseMove(scene, 0, 0)
            wait(600)
            compare(tips(page), [longTitle + " 1"])
        }

        // The last input decides which of the pointed and the focused row has the tooltip.
        function test_a_resting_pointer_leaves_the_keys_their_tooltips_data() {
            return [{ tag: "on-a-short-title", short: true }, { tag: "on-a-shortened-title", short: false }]
        }

        function test_a_resting_pointer_leaves_the_keys_their_tooltips(d) {
            const page = loadPage(false, "366", { viewedChat: "" })
            const title = i => d.short && i === 2 ? "Ngắn" : longTitle + " " + i
            const rows = []
            for (let i = 1; i <= 12; ++i)
                rows.push(makeRow(hexId(i), title(i), "Hydrogen", "10:00", "today", false, ""))
            page.refresh()
            answer(page, rows, 12, 0, "")
            const list = listOf(page)
            page.focusSearch()
            hoverRow(rowOf(page, 2))
            keyClick(Qt.Key_Tab)
            // Far enough for other rows to slide under the pointer.
            for (let i = 1; i <= 8; ++i) {
                if (i > 1)
                    keyClick(Qt.Key_Down)
                compare(describe(focused()), "aiHistoryRow@" + title(i))
                wait(600)
                compare(tips(page), title(i) === "Ngắn" ? [] : [title(i)], "on row " + i)
            }
            verify(list.contentY > list.originY, "the list did not scroll")
        }

        function test_a_pointer_that_moves_again_takes_the_tooltip_back() {
            const page = openWithLongTitles()
            hoverRow(rowOf(page, 3))
            keyClick(Qt.Key_Tab)
            wait(600)
            compare(tips(page), [longTitle + " 1"])
            // Within the row it rested on.
            const row = rowOf(page, 3)
            const at = row.mapToItem(drawnPanel, 60, row.height / 2)
            mouseMove(drawnPanel, at.x, at.y)
            wait(600)
            compare(tips(page), [longTitle + " 3"])
            keyClick(Qt.Key_Down)
            wait(600)
            compare(tips(page), [longTitle + " 2"])
        }

        // A question shows the ring on its safe button however it was opened, as drawn;
        // where the focus goes afterwards has one only when that was done by key.
        function askByMouse(page, what) {
            if (what === "one") {
                const row = rowOf(page, 2)
                hoverRow(row)
                mouseClick(row.moreButton)
                tryCompare(page, "rowMenuOpen", true)
                wait(50) // the menu lays its entries out a frame later
                mouseClick(findMenuRows(page.rowMenuItem).filter(e => e.Accessible.name === "Xóa…")[0])
                tryCompare(page, "confirmRowId", hexId(2))
                return "aiHistoryConfirm"
            }
            if (what === "all") {
                askDeleteAll(page)
                return "aiDeleteAll"
            }
            page.startSelecting()
            waitForPolish(drawnPanel)
            mouseClick(rowOf(page, 2))
            mouseClick(findByName(page, "aiHistoryBarDelete"))
            tryCompare(page, "confirmingMany", true)
            return "aiHistoryBarConfirm"
        }

        function asking(page) {
            return page.confirmRowId !== "" || page.confirmingAll || page.confirmingMany
        }

        function test_a_question_opened_by_mouse_shows_the_ring_data() {
            const out = []
            for (const what of ["one", "all", "many"])
                for (const end of ["cancel", "confirm", "outside", "enter"])
                    out.push({ tag: what + "-" + end, what: what, end: end })
            // The question moves with its row before it goes.
            out.push({ tag: "one-reload-outside", what: "one", end: "outside", reload: true })
            return out
        }

        function test_a_question_opened_by_mouse_shows_the_ring(d) {
            const page = openPage(5)
            const log = watchPage(page)
            page.deleteAllRequested.connect(no => log.sent.push('chat-delete-all:' + JSON.stringify({ No: no })))
            page.deleteManyRequested.connect((ids, no) => log.sent.push('chat-delete:' + JSON.stringify({ IDs: ids, No: no })))
            // A row to go back to.
            rowOf(page, 3).forceActiveFocus(Qt.MouseFocusReason)
            const prefix = askByMouse(page, d.what)
            tryVerify(() => focused() && focused().objectName === prefix + "Cancel", 1000, describe(focused()))
            compare(focused().visualFocus, true, "no ring on the safe button")
            compare(focused().background.border.width, sharedTheme.focus)
            if (d.reload) {
                reload(page, [makeRow(hexId(9), "Mới", "Hydrogen", "11:00", "today", false, "")].concat(plainRows(5)))
                compare(focused().objectName, prefix + "Cancel")
            }

            if (d.end === "cancel") {
                mouseClick(focused())
            } else if (d.end === "enter") {
                keyClick(Qt.Key_Return)
            } else if (d.end === "confirm") {
                const button = findByName(d.what === "one" ? rowOf(page, 2) : page,
                                          d.what === "all" ? "aiDeleteAllConfirm" : prefix + "Delete")
                tryVerify(() => !button.guarded, 2000) // only the two that destroy many are
                mouseClick(button)
                compare(log.sent.length, 1)
                page.actionSucceeded(log.sent[0], 1, 2)
            } else if (d.what === "one") {
                reload(page, plainRows(5).filter((r, i) => i !== 1))
            } else if (d.what === "all") {
                page.rev += 1
                answer(page, plainRows(3), 3, 0, "")
            } else {
                page.liveChat = hexId(2)
            }
            waitForPolish(drawnPanel)
            tryVerify(() => !asking(page), 1000, "the question stays")
            tryVerify(() => focused() && focused().objectName !== prefix + "Cancel", 1000)
            compare(focused().visualFocus === true, d.end === "enter", "the ring on " + describe(focused()))
        }

        // PageUp and PageDown go on from what was wholly in view: no row is passed unseen.
        function test_paging_shows_every_row_data() {
            return [{ tag: "366", size: "366" }, { tag: "600", size: "600" }]
        }

        function test_paging_shows_every_row(d) {
            const page = loadPage(false, d.size, { viewedChat: "" })
            const rows = historyDataset()
            page.refresh()
            answer(page, rows, rows.length, 0, "")
            const list = listOf(page)
            page.focusSearch()
            keyClick(Qt.Key_Tab)
            const inView = () => {
                const out = []
                for (let i = 0; i < rows.length; ++i) {
                    const slot = list.itemAtIndex(i)
                    if (slot && whollyShown(page, slot.rowItem))
                        out.push(i)
                }
                return out
            }
            for (const key of [Qt.Key_PageDown, Qt.Key_PageUp]) {
                const down = key === Qt.Key_PageDown
                const seen = ({})
                for (let step = 0; step < rows.length; ++step) {
                    for (const i of inView())
                        seen[i] = true
                    keyClick(key)
                    waitForPolish(drawnPanel)
                    verify(whollyShown(page, focused()), "the focus is out of view: " + describe(focused()))
                }
                const unseen = []
                for (let i = 0; i < rows.length; ++i)
                    if (!seen[i])
                        unseen.push(i + 1)
                compare(unseen, [], (down ? "PageDown" : "PageUp") + " passed rows")
                compare(focused().chatId, rows[down ? rows.length - 1 : 0].ID, "stopped short of the end")
            }
            compare(list.contentY, list.originY, "PageUp leaves the top out of view")
        }
    }
}
