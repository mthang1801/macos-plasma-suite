.pragma library
.import QtQuick 2.15 as Quick
.import "AiBus.js" as Bus

var serialSeq = 0
var maxSelectIds = 1000

function nextSerial() {
    serialSeq += 1
    return serialSeq
}

// The chosen conversations are the keys of a map, so they outlive their rows.
function withToggled(map, id) {
    const next = Object.assign({}, map)
    if (next[id])
        delete next[id]
    else
        next[id] = true
    return next
}

function withRows(map, rows) {
    const next = Object.assign({}, map)
    for (let i = 0; i < rows.length; ++i)
        next[rows[i].id] = true
    return next
}

function without(map, ids) {
    const next = Object.assign({}, map)
    for (let i = 0; i < ids.length; ++i)
        delete next[ids[i]]
    return next
}

function allChosen(map, rows) {
    return rows.every(row => map[row.id] === true)
}

// Where the focus of row id goes once the rows of gone have left the list.
function survivors(rows, id, gone) {
    const at = Math.max(0, rows.findIndex(row => row.id === id))
    const stays = row => !gone[row.id]
    const next = rows.slice(at + 1).find(stays), prev = rows.slice(0, at).reverse().find(stays)
    return { id: gone[id] ? "" : id, nextId: next ? next.id : "", prevId: prev ? prev.id : "" }
}

// The counts belong to the profile, not to a question: a failed reload keeps them.
function emptyShown(counts) {
    return {
        archivedCount: counts ? counts.archivedCount : 0,
        totalCount: counts ? counts.totalCount : 0,
        loaded: false,
        search: "",
        archived: false,
        // The broker run the list is of; none for one of two runs.
        run: "",
        rows: [],
        idMap: ({}),
        next: "",
        seenCursors: ({}),
        stalled: false
    }
}

function cleanSearch(raw, maxBytes) {
    const s = String(raw || "")
    let bytes = 0
    let out = ""
    for (let i = 0; i < s.length; ++i) {
        const c = s.charCodeAt(i)
        if (c === 0)
            continue
        if (c >= 0xD800 && c <= 0xDBFF) {
            if (i + 1 < s.length) {
                const lo = s.charCodeAt(i + 1)
                if (lo >= 0xDC00 && lo <= 0xDFFF) {
                    if (bytes + 4 > maxBytes)
                        break
                    out += s.charAt(i) + s.charAt(i + 1)
                    bytes += 4
                    i += 1
                    continue
                }
            }
            continue
        }
        if (c >= 0xDC00 && c <= 0xDFFF)
            continue
        const step = c < 0x80 ? 1 : (c < 0x800 ? 2 : 3)
        if (bytes + step > maxBytes)
            break
        out += s.charAt(i)
        bytes += step
    }
    return out
}

// Trims and checks 1..maxRunes code points, rejecting control/bidi/line breaks to match store.Rename.
function cleanTitle(raw, maxRunes) {
    const s = String(raw || "")
    let out = ""
    for (let i = 0; i < s.length; ++i) {
        let code = s.charCodeAt(i)
        let ch = s.charAt(i)
        if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
            const lo = s.charCodeAt(i + 1)
            if (lo >= 0xDC00 && lo <= 0xDFFF) {
                code = 0x10000 + ((code - 0xD800) << 10) + (lo - 0xDC00)
                ch += s.charAt(i + 1)
                i += 1
            } else {
                continue
            }
        } else if (code >= 0xDC00 && code <= 0xDFFF) {
            continue
        }
        if (code === 0x09) {
            out += " "
            continue
        }
        if (code < 0x20 || code === 0x7F || (code >= 0x80 && code <= 0x9F))
            continue
        if (code === 0x2028 || code === 0x2029 || (code >= 0x202A && code <= 0x202E)
                || (code >= 0x2066 && code <= 0x2069) || code === 0x200E || code === 0x200F || code === 0x061C)
            continue
        out += ch
    }
    // Match Go strings.TrimSpace (does not trim U+FEFF unlike JS String.trim).
    out = out.replace(/^[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]+|[ \u00a0\u1680\u2000-\u200a\u202f\u205f\u3000]+$/g, "")
    if (out.length === 0)
        return { text: "", valid: false }
    let count = 0
    for (let i = 0; i < out.length; ++i) {
        const c = out.charCodeAt(i)
        if (c >= 0xD800 && c <= 0xDBFF && i + 1 < out.length)
            i += 1
        count += 1
    }
    return { text: out, valid: count >= 1 && count <= maxRunes }
}

// The page's own number at the end of an action request.
function actionNo(req) {
    const m = /[{,]"No":(\d+)\}$/.exec(String(req || ""))
    return m ? Number(m[1]) : 0
}

// Broker refusals use approved texts only; lost replies show no strip.
function actionErrorText(errName) {
    const e = String(errName || "")
    if (e === Bus.errorPrefix + "ChatBusy")
        return "Dừng câu trả lời trước."
    if (e === Bus.errorPrefix + "NoRoom")
        return "Lịch sử đã đầy 50 MB."
    // Refused as asked: nothing was wrong with the store.
    if (e === Bus.errorPrefix + "InvalidAction" || e === Bus.errorPrefix + "OtherRun")
        return "Chưa thực hiện được. Hãy thử lại."
    if (e.indexOf(Bus.errorPrefix) === 0)
        return "Không lưu được lịch sử."
    return ""
}

function groupLabel(group) {
    if (group === "pinned")
        return "Đã ghim"
    if (group === "today")
        return "Hôm nay"
    if (group === "yesterday")
        return "Hôm qua"
    if (group === "week")
        return "7 ngày trước"
    if (group === "month")
        return "30 ngày trước"
    const m = /^(\d{4})-(\d{2})$/.exec(String(group || ""))
    if (m)
        return "Tháng " + m[2] + "/" + m[1]
    return String(group || "")
}

function formatVerb(search, archived, cursor, maxBytes) {
    return "history:" + JSON.stringify({
        Search: cleanSearch(search, maxBytes),
        Archived: Boolean(archived),
        Cursor: String(cursor || "")
    })
}

function normalizeRows(rawRows) {
    const out = []
    if (!Array.isArray(rawRows))
        return out
    for (let i = 0; i < rawRows.length; ++i) {
        const r = rawRows[i]
        if (!r || typeof r.ID !== "string" || r.ID.length === 0)
            continue
        out.push({
            id: r.ID,
            title: String(r.Title || ""),
            model: String(r.Model || ""),
            time: String(r.Time || ""),
            group: String(r.Group || ""),
            pinned: r.Pinned === true,
            state: String(r.State || "")
        })
    }
    return out
}

function dedupeRows(list, excluded) {
    const seen = ({})
    const out = []
    for (let i = 0; i < list.length; ++i) {
        const r = list[i]
        if ((excluded && excluded[r.id]) || seen[r.id])
            continue
        seen[r.id] = true
        out.push(r)
    }
    return { rows: out, idMap: seen }
}

function buildViewItems(rows, gap, prevGroupLabel) {
    const items = []
    let prev = prevGroupLabel === undefined ? null : prevGroupLabel
    let groups = 0
    for (let i = 0; i < rows.length; ++i) {
        const r = rows[i]
        const label = groupLabel(r.group)
        const showGroup = (prev === null || label !== prev)
        if (showGroup)
            groups += 1
        prev = label
        items.push({
            chatId: r.id,
            title: r.title,
            modelName: r.model,
            timeText: r.time,
            groupKey: r.group,
            groupText: label,
            showGroup: showGroup,
            topGap: (prevGroupLabel === undefined && i === 0) ? 0 : gap,
            pinned: r.pinned,
            rowState: r.state
        })
    }
    return { items: items, groupCount: groups }
}

// Stay at top when at top; otherwise hold the visible row with the smallest displacement.
function chooseAnchor(rows, place) {
    if (!place || place.atTop || !place.anchors || place.anchors.length === 0)
        return null
    const indexById = ({})
    for (let i = 0; i < rows.length; ++i)
        indexById[rows[i].id] = i
    let best = null
    let bestDist = Infinity
    for (let i = 0; i < place.anchors.length; ++i) {
        const a = place.anchors[i]
        const idx = indexById[a.id]
        if (idx === undefined)
            continue
        const dist = Math.abs(idx - a.index)
        if (dist < bestDist) {
            bestDist = dist
            best = { index: idx, offset: a.offset }
        }
    }
    return best
}

function makeLoad(spec, cursor, maxBytes) {
    const cur = String(cursor || "")
    const seen = ({})
    if (cur === "")
        seen[""] = true
    return {
        serial: nextSerial(),
        verb: formatVerb(spec.search, spec.archived, cur, maxBytes),
        search: spec.search,
        archived: Boolean(spec.archived),
        kind: spec.kind,
        keepPlace: Boolean(spec.keepPlace),
        target: spec.target || 0,
        cursor: cur,
        accum: [],
        idMap: ({}),
        seenCursors: seen,
        firstRev: null,
        firstRun: null,
        revRestarts: spec.revRestarts || 0,
        next: null
    }
}

// Never opens a second request: queues at most one replacement while busy.
function requestLoad(load, spec, maxBytes) {
    if (!load)
        return { emit: true, load: makeLoad(spec, spec.cursor || "", maxBytes) }
    if (spec.kind === "next")
        return { emit: false, load: load }
    const copy = Object.assign({}, load)
    copy.next = {
        search: spec.search,
        archived: Boolean(spec.archived),
        kind: spec.kind,
        keepPlace: Boolean(spec.keepPlace),
        target: spec.target || 0,
        cursor: spec.cursor || "",
        revRestarts: 0
    }
    return { emit: false, load: copy }
}

// Page 1 of the question asked now: in place when the rows shown answer it,
// from the top otherwise.
function loadSpec(shown, search, archived) {
    const same = shown.rows.length > 0 && shown.search === search && shown.archived === archived
    return {
        search: search,
        archived: archived,
        kind: same ? "refresh" : "reset",
        keepPlace: same,
        target: same ? shown.rows.length : 0
    }
}

function withCounts(next, data, old) {
    next.archivedCount = typeof data.Archived === "number" ? data.Archived : old.archivedCount
    next.totalCount = typeof data.Total === "number" ? data.Total : old.totalCount
    return next
}

function applyReply(load, shown, serial, data, error, maxBytes) {
    if (!load || serial !== load.serial)
        return { ignored: true, load: load, shown: shown, emit: false, mode: "none", added: [] }

    if (load.next) {
        const nextLoad = makeLoad(load.next, load.next.cursor || "", maxBytes)
        return { ignored: false, load: nextLoad, shown: shown, emit: true, mode: "none", added: [] }
    }

    const bad = (error && String(error).length > 0) || !data || !Array.isArray(data.Rows)
    if (bad) {
        return {
            ignored: false,
            load: null,
            shown: load.kind === "next" ? shown : emptyShown(shown),
            emit: false,
            mode: load.kind === "next" ? "error-next" : "error-full",
            added: []
        }
    }

    const pageRows = normalizeRows(data.Rows)
    const pageNext = String(data.Next || "")
    const hasRev = typeof data.Rev === "number" && isFinite(data.Rev)
    // Rev starts over with each run, so two pages are of one list only if both agree.
    const run = String(data.Run || "")

    if (load.kind === "reset") {
        const deduped = dedupeRows(pageRows, null)
        return {
            ignored: false,
            load: null,
            shown: withCounts({
                loaded: true,
                rev: data.Rev,
                run: run,
                search: load.search,
                archived: load.archived,
                rows: deduped.rows,
                idMap: deduped.idMap,
                next: pageNext,
                seenCursors: { "": true },
                stalled: pageNext !== "" && deduped.rows.length === 0
            }, data, shown),
            emit: false,
            mode: "apply-reset",
            added: []
        }
    }

    if (load.kind === "next") {
        const deduped = dedupeRows(pageRows, shown.idMap)
        const seen = Object.assign({}, shown.seenCursors)
        seen[load.cursor] = true
        const stalled = deduped.rows.length === 0
            || pageNext === load.cursor
            || (pageNext !== "" && Boolean(seen[pageNext]))
        const sameRun = run === shown.run
        return {
            ignored: false,
            load: null,
            shown: withCounts({
                loaded: true,
                // Pages of two revisions make no list of now.
                rev: sameRun && data.Rev === shown.rev ? shown.rev : -1,
                run: sameRun ? run : "",
                search: shown.search,
                archived: shown.archived,
                rows: shown.rows.concat(deduped.rows),
                idMap: Object.assign({}, shown.idMap, deduped.idMap),
                next: pageNext,
                seenCursors: seen,
                stalled: stalled
            }, data, shown),
            emit: false,
            mode: "apply-next",
            added: deduped.rows
        }
    }

    // Restart a multi-page reload on a differing Rev or run, at most twice.
    if ((load.firstRev !== null && hasRev && data.Rev !== load.firstRev
            || load.firstRun !== null && run !== load.firstRun) && load.revRestarts < 2) {
        const restarted = makeLoad({
            search: load.search,
            archived: load.archived,
            kind: "refresh",
            keepPlace: true,
            target: load.target,
            revRestarts: load.revRestarts + 1
        }, "", maxBytes)
        return { ignored: false, load: restarted, shown: shown, emit: true, mode: "none", added: [] }
    }

    const firstRev = load.firstRev !== null ? load.firstRev : (hasRev ? data.Rev : null)
    const firstRun = load.firstRun !== null ? load.firstRun : run
    const deduped = dedupeRows(pageRows, load.idMap)
    const accum = load.accum.concat(deduped.rows)
    const idMap = Object.assign({}, load.idMap, deduped.idMap)
    const seen = Object.assign({}, load.seenCursors)
    seen[load.cursor] = true
    const stop = pageNext === "" || deduped.rows.length === 0 || Boolean(seen[pageNext])
    if (!stop && accum.length < load.target) {
        const cont = Object.assign({}, load, {
            serial: nextSerial(),
            verb: formatVerb(load.search, load.archived, pageNext, maxBytes),
            cursor: pageNext,
            accum: accum,
            idMap: idMap,
            seenCursors: seen,
            firstRev: firstRev,
            firstRun: firstRun
        })
        return { ignored: false, load: cont, shown: shown, emit: true, mode: "none", added: [] }
    }

    const oneList = (load.firstRev === null || data.Rev === load.firstRev) && run === firstRun
    return {
        ignored: false,
        load: null,
        shown: withCounts({
            loaded: true,
            rev: oneList ? data.Rev : -1,
            run: oneList ? run : "",
            search: load.search,
            archived: load.archived,
            rows: accum,
            idMap: idMap,
            next: pageNext,
            seenCursors: seen,
            stalled: pageNext !== "" && (deduped.rows.length === 0 || Boolean(seen[pageNext]) || accum.length === 0)
        }, data, shown),
        emit: false,
        mode: "apply-refresh",
        added: []
    }
}

function isWithin(item, frame) {
    for (let p = item; p; p = p.parent)
        if (p === frame)
            return true
    return false
}

// Where the rows of the list are in its view.
function wholeInList(list, item) {
    const top = item.mapToItem(list, 0, 0).y
    return top >= -0.5 && top + item.height <= list.height + 0.5
}

function rowInSight(list, index) {
    const del = list.itemAtIndex(index)
    if (!del)
        return false
    const top = del.rowItem.mapToItem(list, 0, 0).y
    return top + del.rowItem.height > 0 && top < list.height
}

function nearestInView(list, index) {
    let best = -1
    for (let i = 0; i < list.count; ++i) {
        const del = list.itemAtIndex(i)
        if (del && wholeInList(list, del.rowItem) && (best < 0 || Math.abs(i - index) < Math.abs(best - index)))
            best = i
    }
    return best
}

// The first row wholly in view, else the first one in sight.
function firstRowInView(list) {
    let partly = ""
    for (let i = Math.max(0, list.indexAt(0, list.contentY)); i < list.count; ++i) {
        const del = list.itemAtIndex(i)
        if (!del)
            break
        if (wholeInList(list, del.rowItem))
            return del.rowItem.chatId
        if (partly === "" && rowInSight(list, i))
            partly = del.rowItem.chatId
    }
    return partly
}

// The numbers of the first and last row wholly in view; -1 where none is.
function wholeRows(list) {
    let first = -1, last = -1
    for (let i = 0; i < list.count; ++i) {
        const del = list.itemAtIndex(i)
        if (del && wholeInList(list, del.rowItem)) {
            if (first < 0)
                first = i
            last = i
        }
    }
    return { first: first, last: last }
}

function capturePlace(list, menuRowId) {
    const atTop = list.contentY <= list.originY + 1, anchors = []
    let menuPos = null
    for (let i = 0; i < list.count; ++i) {
        const del = list.itemAtIndex(i)
        if (!del || !del.rowItem)
            continue
        const top = del.rowItem.mapToItem(list, 0, 0).y
        if (top + del.rowItem.height > 0 && top < list.height) {
            anchors.push({ id: del.rowItem.chatId, index: i, offset: top })
            if (menuRowId !== "" && del.rowItem.chatId === menuRowId)
                menuPos = top
        }
    }
    return { atTop: atTop, anchors: anchors, menuPos: menuPos }
}

// Holds a row that was in view; goes to the top when there is none.
function restorePlace(list, rows, place) {
    list.forceLayout()
    const chosen = chooseAnchor(rows, place)
    if (chosen) {
        list.positionViewAtIndex(chosen.index, Quick.ListView.Beginning)
        list.forceLayout()
        const del = list.itemAtIndex(chosen.index)
        if (del) {
            const y = del.y + del.rowItem.mapToItem(del, 0, 0).y - chosen.offset
            list.contentY = Math.max(list.originY, Math.min(list.originY + Math.max(0, list.contentHeight - list.height), y))
            return
        }
    }
    list.positionViewAtBeginning()
    list.forceLayout()
    list.contentY = list.originY
}
