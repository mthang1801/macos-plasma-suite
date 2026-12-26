.pragma library

// Bounds keep hostile or giant tables from creating thousands of QML items;
// anything above these limits falls back to raw selectable text with zero loss.
var MAX_TABLE_CHARS = 32768
var MAX_TABLE_ROWS = 200
var MAX_TABLE_COLS = 32
var MAX_TABLE_CELLS = 1600

var MIN_COL_W = 44
var MAX_COL_W = 240
var COMFORT_SCROLL_COL_W = 180

function escapeHtml(s) {
    return s.replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")
            .replace(/"/g, "&quot;")
            .replace(/'/g, "&#39;")
}

function escapeCodeHtml(s) {
    return escapeHtml(s).replace(/  /g, " &nbsp;")
}

function isSafeTableHtml(s) {
    if (typeof s !== "string" || s.indexOf("<") === -1)
        return true
    return !s.replace(/<\/?(?:b|i)>|<font face="monospace">|<\/font>/g, "").includes("<")
}

function isSpaceCode(code) {
    return code === 32 || code === 9 || code === 10 || code === 13
}

// Split a single Markdown table line into trimmed cell strings.
// Respects escaped pipes (\|), pipes inside closed backtick spans, optional outer pipes, and empty cells.
function splitRow(rawLine) {
    const s = rawLine.trim()
    if (s.length === 0)
        return null
    const cells = []
    let cur = ""
    let hasPipe = false
    let leadingPipe = false
    let trailingPipe = false
    let i = 0
    while (i < s.length) {
        const ch = s.charAt(i)
        if (ch === "\\" && i + 1 < s.length && s.charAt(i + 1) === "|") {
            cur += "|"
            i += 2
            continue
        }
        if (ch === "`") {
            // Consecutive backticks (``...) are not single-tick code spans.
            let run = 1
            while (i + run < s.length && s.charAt(i + run) === "`")
                run++
            if (run > 1) {
                cur += s.slice(i, i + run)
                i += run
                continue
            }
            const close = s.indexOf("`", i + 1)
            if (close > i + 1) {
                cur += "`"
                for (let j = i + 1; j < close; ++j) {
                    if (s.charAt(j) === "\\" && j + 1 < close && s.charAt(j + 1) === "|") {
                        cur += "|"
                        j++
                    } else {
                        cur += s.charAt(j)
                    }
                }
                cur += "`"
                i = close + 1
                continue
            }
            cur += "`"
            i++
            continue
        }
        if (ch === "|") {
            hasPipe = true
            if (i === 0)
                leadingPipe = true
            if (i === s.length - 1)
                trailingPipe = true
            cells.push(cur)
            cur = ""
            i++
            continue
        }
        cur += ch
        i++
    }
    cells.push(cur)
    if (!hasPipe)
        return null
    if (leadingPipe && cells.length > 0)
        cells.shift()
    if (trailingPipe && cells.length > 0 && !(leadingPipe && s.length === 1))
        cells.pop()
    for (let k = 0; k < cells.length; ++k)
        cells[k] = cells[k].trim()
    return cells
}

function parseSeparator(rawLine) {
    const cells = splitRow(rawLine)
    if (!cells || cells.length === 0)
        return null
    const aligns = []
    for (let i = 0; i < cells.length; ++i) {
        const t = cells[i]
        if (!/^:?-{1,}:?$/.test(t))
            return null
        const left = t.charCodeAt(0) === 58
        const right = t.charCodeAt(t.length - 1) === 58
        aligns.push(left && right ? "center" : (right ? "right" : "left"))
    }
    return aligns
}

// Fast 2-line check used to distinguish independent tables from broker-split continuation chunks.
function startsValidTable(raw) {
    if (typeof raw !== "string" || raw.length === 0)
        return false
    const norm = raw.replace(/\r\n?/g, "\n")
    const nl1 = norm.indexOf("\n")
    if (nl1 < 0)
        return false
    const line0 = norm.slice(0, nl1)
    const nl2 = norm.indexOf("\n", nl1 + 1)
    const line1 = nl2 < 0 ? norm.slice(nl1 + 1) : norm.slice(nl1 + 1, nl2)
    const header = splitRow(line0)
    if (!header || header.length === 0 || header.length > MAX_TABLE_COLS)
        return false
    const aligns = parseSeparator(line1)
    return aligns !== null && aligns.length === header.length
}

// Ignore emphasis markers inside closed inline code spans (mirrors broker/markdown.go).
function cutEmphasis(s, marker, strictFlank) {
    const mLen = marker.length
    if (strictFlank && s.length > 0 && isSpaceCode(s.charCodeAt(0)))
        return null
    for (let i = 0; i <= s.length - mLen; ++i) {
        if (s.charCodeAt(i) === 96) {
            let run = 1
            while (i + run < s.length && s.charCodeAt(i + run) === 96)
                run++
            if (run > 1) {
                i += run - 1
                continue
            }
            const close = s.indexOf("`", i + 1)
            if (close > i + 1) {
                i = close
                continue
            }
            continue
        }
        if (s.startsWith(marker, i)) {
            if (i === 0)
                continue
            let run = mLen
            while (i + run < s.length && s.charCodeAt(i + run) === 42)
                run++
            if (mLen === 1) {
                if (run % 2 === 0) {
                    i += run - 1
                    continue
                }
                if (run > 1)
                    i += run - 1
            } else if (mLen === 2 && run === 3) {
                // In **bold *italic***, leave the first '*' to close italic and use the last '**' for bold.
                i += 1
            }
            if (strictFlank && isSpaceCode(s.charCodeAt(i - 1)))
                continue
            const inner = s.slice(0, i)
            if (inner.trim().length === 0)
                continue
            return { inner: inner, rest: s.slice(i + mLen) }
        }
    }
    return null
}

function appendPlain(acc, text) {
    if (text.length === 0)
        return
    acc.plain += text
    acc.html += escapeCodeHtml(text)
}

function renderInline(s, allowTick, allowBold, allowItalic, acc) {
    while (s.length > 0) {
        if (!allowTick && !allowBold && !allowItalic) {
            appendPlain(acc, s)
            return
        }
        let idx = -1
        for (let i = 0; i < s.length; ++i) {
            const c = s.charCodeAt(i)
            if (c === 96 || c === 42) {
                idx = i
                break
            }
        }
        if (idx < 0) {
            appendPlain(acc, s)
            return
        }
        if (idx > 0) {
            appendPlain(acc, s.slice(0, idx))
            s = s.slice(idx)
        }
        const ch = s.charCodeAt(0)
        if (ch === 96) {
            let run = 1
            while (run < s.length && s.charCodeAt(run) === 96)
                run++
            if (run > 1) {
                appendPlain(acc, s.slice(0, run))
                s = s.slice(run)
                continue
            }
            if (allowTick) {
                const close = s.indexOf("`", 1)
                if (close > 1) {
                    const inner = s.slice(1, close)
                    acc.plain += inner
                    acc.html += "<font face=\"monospace\">" + escapeCodeHtml(inner) + "</font>"
                    acc.styled = true
                    acc.mono = true
                    s = s.slice(close + 1)
                    continue
                }
                allowTick = false
            }
            appendPlain(acc, "`")
            s = s.slice(1)
            continue
        }
        // ch === '*' (42)
        let run = 1
        while (run < s.length && s.charCodeAt(run) === 42)
            run++
        if (run >= 4) {
            appendPlain(acc, s.slice(0, run))
            s = s.slice(run)
            continue
        }
        if (run === 3 && allowBold && allowItalic) {
            const cut3 = cutEmphasis(s.slice(3), "***", true)
            if (cut3 !== null) {
                acc.html += "<b><i>"
                acc.styled = true
                renderInline(cut3.inner, allowTick, false, false, acc)
                acc.html += "</i></b>"
                s = cut3.rest
                continue
            }
        }
        if (run >= 2 && allowBold) {
            const cut2 = cutEmphasis(s.slice(2), "**", false)
            if (cut2 !== null) {
                acc.html += "<b>"
                acc.styled = true
                renderInline(cut2.inner, allowTick, false, allowItalic, acc)
                acc.html += "</b>"
                s = cut2.rest
                continue
            }
            if (run === 2)
                allowBold = false
        }
        if (allowItalic) {
            const cut1 = cutEmphasis(s.slice(1), "*", true)
            if (cut1 !== null) {
                acc.html += "<i>"
                acc.styled = true
                renderInline(cut1.inner, allowTick, allowBold, false, acc)
                acc.html += "</i>"
                s = cut1.rest
                continue
            }
            if (run === 1)
                allowItalic = false
        }
        appendPlain(acc, s.slice(0, run))
        s = s.slice(run)
    }
}

function formatCell(raw) {
    if (!raw || raw.length === 0)
        return { plain: "", html: "", styled: false, rich: false, mono: false }
    const acc = { plain: "", html: "", styled: false, rich: false, mono: false }
    renderInline(raw, true, true, true, acc)
    // Route any cell containing '<' via escaped controlled HTML so raw markup never
    // enters a switchable TextEdit regardless of binding/update order.
    const needsRich = acc.plain.indexOf("<") >= 0
    if ((acc.styled || needsRich) && !isSafeTableHtml(acc.html))
        return { plain: acc.plain, html: escapeCodeHtml(acc.plain), styled: false, rich: needsRich, mono: false }
    acc.rich = acc.styled || needsRich
    return acc
}

function parseTable(raw) {
    if (typeof raw !== "string" || raw.length === 0 || raw.length > MAX_TABLE_CHARS)
        return null
    const norm = raw.replace(/\r\n?/g, "\n")
    const lines = norm.split("\n")
    while (lines.length > 0 && lines[lines.length - 1].trim() === "")
        lines.pop()
    if (lines.length < 2)
        return null

    const rawHeader = splitRow(lines[0])
    if (!rawHeader || rawHeader.length === 0 || rawHeader.length > MAX_TABLE_COLS)
        return null
    const aligns = parseSeparator(lines[1])
    if (!aligns || aligns.length !== rawHeader.length)
        return null

    const bodyLineCount = lines.length - 2
    if (bodyLineCount > MAX_TABLE_ROWS)
        return null

    let colCount = rawHeader.length
    const rawRows = []
    for (let i = 2; i < lines.length; ++i) {
        if (lines[i].trim() === "")
            continue
        const cells = splitRow(lines[i])
        if (!cells)
            return null
        if (cells.length > colCount) {
            if (cells.length > MAX_TABLE_COLS)
                return null
            colCount = cells.length
        }
        rawRows.push(cells)
    }
    if ((rawRows.length + 1) * colCount > MAX_TABLE_CELLS)
        return null

    while (aligns.length < colCount)
        aligns.push("left")
    const headers = []
    for (let c = 0; c < colCount; ++c)
        headers.push(formatCell(c < rawHeader.length ? rawHeader[c] : ""))

    const rows = []
    for (let r = 0; r < rawRows.length; ++r) {
        const src = rawRows[r]
        const dst = []
        for (let c = 0; c < colCount; ++c)
            dst.push(formatCell(c < src.length ? src[c] : ""))
        rows.push(dst)
    }

    return {
        colCount: colCount,
        aligns: aligns,
        headers: headers,
        rows: rows
    }
}

function maxWordWidth(text, fm) {
    if (!text || text.length === 0)
        return 0
    const words = text.split(/\s+/)
    let best = 0
    for (let i = 0; i < words.length; ++i) {
        if (words[i].length === 0)
            continue
        const w = Math.ceil(fm.advanceWidth(words[i]))
        if (w > best)
            best = w
    }
    return best
}

// Compute deterministic column widths from text metrics and available width (no child-size feedback).
function computeColumns(table, availW, headerFm, bodyFm, monoFm, padX) {
    if (!table || table.colCount <= 0)
        return { widths: [], offsets: [], totalWidth: 0 }
    const n = table.colCount
    const natW = new Array(n)
    const minW = new Array(n)
    let sumNat = 0
    let sumMin = 0

    for (let c = 0; c < n; ++c) {
        const h = table.headers[c]
        const hTextW = h.plain.length > 0 ? Math.ceil(headerFm.advanceWidth(h.plain)) : 0
        const headerW = hTextW + padX * 2 + 4
        let maxBodyW = 0
        let longestWord = maxWordWidth(h.plain, headerFm)

        for (let r = 0; r < table.rows.length; ++r) {
            const cell = table.rows[r][c]
            if (cell.plain.length === 0)
                continue
            const fm = cell.mono ? monoFm : bodyFm
            const scale = cell.styled && !cell.mono ? 1.06 : 1.0
            const w = Math.ceil(fm.advanceWidth(cell.plain) * scale) + padX * 2 + 2
            if (w > maxBodyW)
                maxBodyW = w
            const ww = Math.ceil(maxWordWidth(cell.plain, fm) * scale)
            if (ww > longestWord)
                longestWord = ww
        }

        const natural = Math.max(MIN_COL_W, Math.min(MAX_COL_W, Math.max(headerW, maxBodyW)))
        const minNeed = Math.min(natural, Math.max(
            MIN_COL_W,
            Math.min(headerW, 156),
            Math.min(longestWord + padX * 2 + 2, 168),
            natural > 108 ? 96 : natural
        ))
        natW[c] = natural
        minW[c] = minNeed
        sumNat += natural
        sumMin += minNeed
    }

    const widths = new Array(n)
    const targetW = Math.floor(availW)
    if (targetW <= 0) {
        for (let c = 0; c < n; ++c)
            widths[c] = natW[c]
    } else if (sumNat <= targetW) {
        const extra = targetW - sumNat
        let used = 0
        for (let c = 0; c < n; ++c) {
            const add = c === n - 1 ? (extra - used) : Math.floor(extra * natW[c] / Math.max(1, sumNat))
            widths[c] = natW[c] + add
            used += add
        }
    } else if (sumMin <= targetW) {
        const extra = targetW - sumMin
        const flex = sumNat - sumMin
        let used = 0
        for (let c = 0; c < n; ++c) {
            const share = flex > 0 ? (natW[c] - minW[c]) / flex : 1 / n
            const add = c === n - 1 ? (extra - used) : Math.floor(extra * share)
            widths[c] = minW[c] + add
            used += add
        }
    } else {
        for (let c = 0; c < n; ++c)
            widths[c] = Math.max(minW[c], Math.min(natW[c], COMFORT_SCROLL_COL_W))
    }

    const offsets = []
    let total = 0
    for (let c = 0; c < n; ++c) {
        total += widths[c]
        if (c < n - 1)
            offsets.push(total)
    }
    return { widths: widths, offsets: offsets, totalWidth: total }
}
