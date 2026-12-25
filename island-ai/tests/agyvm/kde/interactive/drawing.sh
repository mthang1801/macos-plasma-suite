#!/bin/bash
# drawing.sh: measures the approved drawing in headless Firefox and writes
# drawing.js into island-ai/ui. Needs no network.
#
# Names in drawing.js. Selectors are inside .ap-panel; N counts from 0 in
# document order. An element that a state does not have is left out.
#
#   panel                        .ap-panel
#   head                         .ap-head
#   title titleIcon titleText    .ap-head>b, its svg, its text
#   history new gear             head button with .icon-history, .icon-plus, .icon-gear
#   back more close selectAll    head button with .icon-back, .icon-more, .icon-close, .accent
#   body viewport thumb          .ap-body, .viewport, .thumb
#   notice noticeIcon noticeText .notice, its svg, its text
#   center centerIcon centerTitle centerText centerAction   .center and its parts
#   questionN                    .ap-question
#   geminiN geminiIconN status   .gemini, its svg, .status   (N counts answers)
#   geminiTextN                  "Gemini", where .status is beside it
#   replyN                       .reply of answer N
#   lead list listItemN tail     .lead, ul, li, .tail
#   code codeBar codeLang codeCopy codeText   .code, .bar, its text, .bar .action, pre
#   actionsN copyN usefulN notUsefulN timeN   .answer-actions and its parts, answer N
#   tip                          the tooltip (::after of .answer-action)
#   dock composer draft tools    .dock, .ap-input, .draft, .ap-tools
#   add model review mic send    .ap-tools>.add .model .review .mic .send
#   modelIcon reviewIcon         caret or lock of the two pickers
#   record recordState recordIcon recordTime recordCancel recordDone   .record and its parts
#   meter meterBarN              .meter, .meter i
#   attachments attachmentN      div.strip, .file
#   attachmentIconN attachmentNameN attachmentMetaN attachmentRemoveN
#   dialog                       .dialog, or .message with .dialog-title
#   dialogTitle dialogIcon dialogText dialogActionN
#   strip                        .running, or .message without .dialog-title
#   stripIcon stripText stripActionN
#   menu                         .popup except .row-menu (the @ list included)
#   rowMenu                      .popup.row-menu
#   menuRowN menuIconN menuCheck .popup .row, its left svg, its check mark
#   menuRowTextN                 the name in a row, where .location is beside it
#   locationN menuLabelN menuRule menuNote   .location, .section-label, .rule, .menu-note
#   effortN effortReset          .efforts .action, .reset
#   search searchIcon searchText searchClear   .search and its parts
#   groupN rowN                  .group, .history-row
#   rowTitleN rowMetaN rowLiveN  b, .meta and .live of row N (rows in view only)
#   rowMetaTextN                 the text of .meta, where .live is beside it
#   rowPinN rowMarkN rowMoreN rowBoxN rowOpenN   .pin .mark .row-button .box >span.meta
#   renameField renameText renameHint renameSave renameCancel   the renaming row
#   confirmText confirmActionN   .history-row.confirm
#   shelf shelfIcon shelfText shelfMeta shelfActionN   .shelf and its parts
#
# An element with a second text that has its own name has no text itself: each
# of the two is an entry. searchText is as wide as a field that fills .search.
#
# Fields: x y w h (relative to the panel); fg = computed color; bg = own
# background where it floats or differs from the parent's, else under = the
# background seen through it; text size weight; radius; line and lineWidth = inset box shadow
# (outline or focus ring); clipped = cut off by a scroll area or by the panel;
# lines = lines of text, when more than one (x and w are then those of the room
# the text wraps in); byLabel = a longer text widens it and a shorter one narrows
# it; elided = the drawing itself ends the text with an ellipsis.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
source_html=$here/../../../../../docs/specs/assets/2026-12-23-island-ai-v2.html

# The outer run owns the temporary folder and waits for the inner one, so that
# the folder goes only when nothing writes into it any more.
if [[ ${1:-} != --inside ]]; then
    [[ -r $source_html ]] || { echo "drawing.sh: cannot read $source_html" >&2; exit 1; }
    for tool in firefox python3 setsid; do
        command -v "$tool" >/dev/null || { echo "drawing.sh: $tool is missing" >&2; exit 1; }
    done
    tmp=
    inner=
    # The inner run, or its process group, which Firefox and the server share.
    running() { kill -0 "$inner" 2>/dev/null || kill -0 -- "-$inner" 2>/dev/null; }
    stop() {
        kill -s "$1" -- "-$inner" 2>/dev/null || true
        kill -s "$1" "$inner" 2>/dev/null || true
        for ((i = 0; i < 100; i++)); do
            running || return 0
            sleep 0.05
        done
        return 1
    }
    cleanup() {
        trap '' HUP INT TERM
        [[ -z $inner ]] || ! running || stop TERM || stop KILL || true
        [[ -z $tmp ]] || rm -r -- "$tmp"
    }
    trap cleanup EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    tmp=$(mktemp -d)
    # Loopback is Firefox's only network, and nothing outlives the namespace.
    isolate=()
    command -v bwrap >/dev/null && isolate=(bwrap --dev-bind / / --unshare-net --unshare-pid
                                            --proc /proc --die-with-parent)
    setsid "${isolate[@]}" "$here/drawing.sh" --inside "$tmp" &
    inner=$!
    wait "$inner"
    exit
fi
tmp=$2
# Firefox keeps a startup lock in TMPDIR and leaves it there when stopped early.
export TMPDIR=$tmp
mkdir "$tmp/profile" "$tmp/home"
cat >"$tmp/profile/user.js" <<'PREFS'
user_pref("layout.css.devPixelsPerPx", "1.0");
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("app.update.disabledForTesting", true);
PREFS

cat >"$tmp/measure.js" <<'JS'
(async () => {
"use strict"
const round = v => Math.round(v * 100) / 100
const style = el => getComputedStyle(el)
const camel = s => s.replace(/-([a-z])/g, (_, c) => c.toUpperCase())

function hex(colour) {
    let m, r, g, b, a
    if ((m = /^rgba?\(([^)]*)\)$/.exec(colour))) {
        [r, g, b, a = 1] = m[1].split(",").map(Number)
    } else if ((m = /^color\(srgb ([^)]*)\)$/.exec(colour))) {
        [r, g, b, a = 1] = m[1].split(/[ /]+/).filter(Boolean).map(Number)
        r *= 255; g *= 255; b *= 255
    } else {
        throw new Error("unknown colour " + colour)
    }
    if (a === 0)
        return null
    const two = v => Math.round(v).toString(16).padStart(2, "0")
    return "#" + (a < 1 ? two(a * 255) : "") + two(r) + two(g) + two(b)
}

// The colour seen behind an element's own content.
function backdrop(el) {
    for (; el; el = el.parentElement) {
        const c = hex(style(el).backgroundColor)
        if (c && c.length === 7)
            return c
        if (c)
            throw new Error("translucent background on " + el.className)
    }
    throw new Error("no opaque background")
}

function insetShadow(el) {
    const shadows = style(el).boxShadow.split(/,(?![^(]*\))/)
    for (const s of shadows) {
        const m = /^\s*((?:rgba?|color)\([^)]*\)) 0px 0px 0px ([\d.]+)px inset\s*$/.exec(s)
        if (m)
            return { line: hex(m[1]), lineWidth: Number(m[2]) }
    }
    return null
}

const directText = el => Array.from(el.childNodes)
    .filter(n => n.nodeType === Node.TEXT_NODE && n.textContent.trim() !== "")

function words(el, text) {
    return style(el).whiteSpace.startsWith("pre") ? text : text.replace(/\s+/g, " ").trim()
}

const clips = el => style(el).overflowX !== "visible" || style(el).overflowY !== "visible"

function isCut(box, from, panel) {
    for (let a = from; ; a = a.parentElement) {
        if (a === panel || clips(a)) {
            const r = a.getBoundingClientRect()
            if (box.left < r.left - 0.5 || box.top < r.top - 0.5
                    || box.right > r.right + 0.5 || box.bottom > r.bottom + 0.5)
                return true
        }
        if (a === panel)
            return false
    }
}

function measure(panel) {
    const origin = panel.getBoundingClientRect()
    const out = {}
    const put = (name, entry) => {
        if (out[name])
            throw new Error(panel.closest(".sample").id + ": two elements named " + name)
        out[name] = entry
    }
    function describe(el, box, clippedFrom, own, text) {
        const s = style(el)
        const e = { x: round(box.left - origin.left), y: round(box.top - origin.top),
                    w: round(box.right - box.left), h: round(box.bottom - box.top),
                    fg: hex(s.color) }
        const bg = own ? hex(s.backgroundColor) : null
        const floats = s.position === "absolute" || s.position === "fixed"
        if (bg && (el === panel || floats || bg !== backdrop(el.parentElement)))
            e.bg = bg
        else
            e.under = backdrop(el)
        if (text) {
            e.text = text
            e.size = parseFloat(s.fontSize)
            e.weight = Number(s.fontWeight)
        }
        if (own) {
            let radius = parseFloat(s.borderTopLeftRadius)
            if (s.borderTopLeftRadius.endsWith("%"))
                radius = round(e.w * radius / 100)
            if (radius)
                e.radius = radius
            Object.assign(e, insetShadow(el) || {})
        }
        if (clippedFrom && isCut(box, clippedFrom, panel))
            e.clipped = true
        return e
    }
    // Bare inline text is taken as high as its line, like a block of text.
    function boxOf(el) {
        const r = el.getBoundingClientRect()
        if (style(el).display !== "inline" || hex(style(el).backgroundColor))
            return r
        const height = el.getClientRects().length * parseFloat(style(el).lineHeight)
        const middle = (r.top + r.bottom) / 2
        return { left: r.left, right: r.right, top: middle - height / 2, bottom: middle + height / 2 }
    }
    function textNodes(el) {
        const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT)
        const nodes = []
        while (walker.nextNode())
            if (walker.currentNode.textContent.trim())
                nodes.push(walker.currentNode)
        return nodes
    }
    function lineRects(nodes) {
        const range = document.createRange()
        return nodes.flatMap(node => {
            range.selectNodeContents(node)
            return Array.from(range.getClientRects()).filter(r => r.width > 0)
        })
    }
    // From the first and last line, so that empty lines between them count.
    function lineCount(el, nodes) {
        const middles = lineRects(nodes).map(r => (r.top + r.bottom) / 2)
        if (middles.length === 0)
            return 1
        return Math.round((Math.max(...middles) - Math.min(...middles)) / parseFloat(style(el).lineHeight)) + 1
    }
    // Whether a longer label widens the element and a shorter one narrows it.
    function followsLabel(measure, read, write) {
        const before = measure(), label = read()
        write(label.map(t => t + "MM"))
        const wider = measure() > before + 0.5
        write(label.map(t => t.slice(0, -2)))
        const narrower = measure() < before - 0.5
        write(label)
        return wider && narrower
    }
    const sizedByLabel = (el, nodes) => followsLabel(
        () => el.getBoundingClientRect().width,
        () => nodes.map(n => n.textContent),
        texts => nodes.forEach((n, i) => n.textContent = texts[i]))
    function textFacts(e, el, nodes, byLabel) {
        const lines = lineCount(el, nodes)
        if (lines > 1)
            e.lines = lines
        if (byLabel)
            e.byLabel = true
        const cut = p => style(p).textOverflow === "ellipsis" && p.scrollWidth > p.clientWidth
        if (nodes.some(n => cut(n.parentElement)))
            e.elided = true
    }
    // The room a bare text has: the box it gets once it is an element.
    function roomOf(el, nodes) {
        if (nodes.length !== 1)
            throw new Error(panel.closest(".sample").id + ": a wrapped text in several parts")
        const lines = () => JSON.stringify(lineRects(nodes).map(r => [r.left, r.top, r.width]))
        const before = lines()
        const wrap = document.createElement("x-text")
        wrap.style.display = "block"
        el.insertBefore(wrap, nodes[0])
        wrap.appendChild(nodes[0])
        const room = wrap.getBoundingClientRect()
        if (lines() !== before)
            throw new Error(panel.closest(".sample").id + ": wrapping moved " + nodes[0].textContent)
        wrap.replaceWith(nodes[0])
        return room
    }
    // An element's border box. label: false, true (all its text) or "own"
    // (only the text that is not inside a child).
    function add(name, el, label) {
        if (!el || el.getClientRects().length === 0)
            return
        const text = !label ? "" : words(el, label === "own"
            ? directText(el).map(n => n.textContent).join("") : el.textContent)
        const e = describe(el, boxOf(el), el === panel ? null : el.parentElement, true, text)
        if (text) {
            const nodes = label === "own" ? directText(el) : textNodes(el)
            textFacts(e, el, nodes, sizedByLabel(el, nodes))
        }
        put(name, e)
    }
    // An element's own text: its lines, as high as their line boxes. One line is
    // as wide as it paints; a wrapped text is as wide as the room it wraps in.
    function addText(name, el) {
        const nodes = el ? directText(el) : []
        if (nodes.length === 0)
            return
        const range = document.createRange()
        range.setStart(nodes[0], 0)
        range.setEnd(nodes[nodes.length - 1], nodes[nodes.length - 1].length)
        const rects = Array.from(range.getClientRects()).filter(r => r.width > 0)
        if (rects.length === 0)
            return
        const lines = new Set(rects.map(r => Math.round(r.top))).size
        const height = lines * parseFloat(style(el).lineHeight)
        const middle = (Math.min(...rects.map(r => r.top)) + Math.max(...rects.map(r => r.bottom))) / 2
        const room = lines > 1 ? roomOf(el, nodes) : null
        const box = { left: room ? room.left : Math.min(...rects.map(r => r.left)),
                      right: room ? room.right : Math.max(...rects.map(r => r.right)),
                      top: middle - height / 2, bottom: middle + height / 2 }
        const e = describe(el, box, el, false, words(el, nodes.map(n => n.textContent).join("")))
        textFacts(e, el, nodes, !room)
        put(name, e)
    }
    const one = (selector, root = panel) => {
        const found = root.querySelectorAll(selector)
        if (found.length > 1)
            throw new Error(panel.closest(".sample").id + ": " + found.length + " of " + selector)
        return found[0] || null
    }
    const all = (selector, root = panel) => Array.from(root.querySelectorAll(selector))
    const icon = el => el ? el.querySelector(":scope > svg") : null

    add("panel", panel)

    const head = one(":scope > .ap-head")
    add("head", head)
    const title = one(":scope > b", head)
    add("title", title, true)
    add("titleIcon", icon(title))
    const span = one(":scope > span", title)
    if (span)
        add("titleText", span, true)
    else
        addText("titleText", title)
    const headNames = { history: "history", plus: "new", gear: "gear", back: "back", more: "more", close: "close" }
    for (const button of all(":scope > .tool, :scope > .action", head)) {
        const svg = icon(button)
        const name = svg ? headNames[svg.classList[0].slice(5)]
                         : (button.classList.contains("accent") ? "selectAll" : undefined)
        if (!name)
            throw new Error("unknown head button " + button.outerHTML.slice(0, 80))
        add(name, button, true)
    }

    add("body", one(":scope > .ap-body"))
    add("viewport", one(".viewport"))
    add("thumb", one(".thumb"))

    const notice = one(".notice")
    add("notice", notice, true)
    add("noticeIcon", icon(notice))
    if (notice)
        addText("noticeText", notice)

    const center = one(".center")
    if (center) {
        add("center", center)
        add("centerIcon", icon(center))
        add("centerTitle", one(":scope > b", center), true)
        add("centerText", one(":scope > .muted", center), true)
        addText("centerText", center)
        add("centerAction", one(":scope > .action", center), true)
    }

    let answer = -1, question = 0, item = 0
    for (const el of all(":scope > .ap-body *")) {
        if (el.matches(".ap-question")) {
            add("question" + question++, el, true)
        } else if (el.matches(".gemini")) {
            answer++
            const status = one(".status", el)
            add("gemini" + answer, el, status ? false : "own")
            add("geminiIcon" + answer, icon(el))
            if (status)
                addText("geminiText" + answer, el)
            add("status", status, true)
        } else if (el.matches(".reply")) {
            add("reply" + answer, el, true)
        } else if (el.matches(".lead")) {
            add("lead", el, true)
        } else if (el.matches("ul")) {
            add("list", el)
        } else if (el.matches("li")) {
            add("listItem" + item++, el, true)
        } else if (el.matches(".code")) {
            add("code", el)
            const bar = one(".bar", el)
            add("codeBar", bar)
            addText("codeLang", bar)
            add("codeCopy", one(".action", bar), true)
            add("codeText", one("pre", el), true)
        } else if (el.matches(".tail")) {
            add("tail", el, true)
        } else if (el.matches(".answer-actions")) {
            add("actions" + answer, el)
            const buttons = all(".answer-action", el)
            add("copy" + answer, buttons[0])
            add("useful" + answer, buttons[1])
            add("notUseful" + answer, buttons[2])
            add("time" + answer, one(".answer-time", el), true)
            for (const button of buttons) {
                const after = getComputedStyle(button, "::after")
                if (after.display === "none")
                    continue
                const label = JSON.stringify(button.getAttribute("aria-label"))
                const text = (after.content.replace("attr(aria-label)", label).match(/"(?:[^"\\]|\\.)*"/g) || [])
                    .map(JSON.parse).join("")
                const px = name => parseFloat(after[name]) || 0
                const base = el.getBoundingClientRect()
                const left = base.left + px("left"), top = base.top + px("top")
                const box = { left: left, top: top,
                              right: left + px("width") + px("paddingLeft") + px("paddingRight"),
                              bottom: top + px("height") + px("paddingTop") + px("paddingBottom") }
                const e = describe(button, box, el, false, text)
                delete e.under
                if (followsLabel(() => parseFloat(getComputedStyle(button, "::after").width),
                                 () => [button.getAttribute("aria-label")],
                                 ([t]) => button.setAttribute("aria-label", t)))
                    e.byLabel = true
                Object.assign(e, { fg: hex(after.color), bg: hex(after.backgroundColor),
                                   size: parseFloat(after.fontSize), weight: Number(after.fontWeight),
                                   radius: parseFloat(after.borderTopLeftRadius) })
                put("tip", e)
            }
        }
    }

    add("dock", one(":scope > .dock"))
    const composer = one(".ap-input")
    add("composer", composer)
    add("draft", one(".draft", panel), true)
    add("tools", one(".ap-tools"))
    for (const name of ["add", "model", "review", "mic", "send"])
        add(name, one(".ap-tools > ." + name), name === "model" || name === "review")
    add("modelIcon", icon(one(".ap-tools > .model")))
    add("reviewIcon", icon(one(".ap-tools > .review")))

    const record = one(".record")
    if (record) {
        add("record", record)
        add("recordState", one(":scope > b", record), true)
        add("recordIcon", icon(one(":scope > b", record)))
        addText("recordTime", record)
        add("meter", one(".meter", record))
        all(".meter i", record).forEach((bar, i) => add("meterBar" + i, bar))
        const buttons = all(":scope > .action", record)
        add("recordCancel", buttons[0], true)
        add("recordDone", buttons[1], true)
    }

    add("attachments", one("div.strip"))
    all("div.strip > .file").forEach((file, i) => {
        add("attachment" + i, file)
        add("attachmentIcon" + i, one(".type svg", file))
        add("attachmentName" + i, one(".file-name", file), true)
        add("attachmentMeta" + i, one(".meta", file), true)
        add("attachmentRemove" + i, one(".remove", file))
    })

    for (const box of all(".dialog, .message, .running")) {
        const titled = one(":scope > .dialog-title", box)
        const kind = box.matches(".dialog") || titled ? "dialog" : "strip"
        add(kind, box)
        if (titled) {
            add("dialogTitle", titled, true)
            add("dialogIcon", icon(titled))
        }
        const heading = one(":scope > .heading", box)
        if (heading) {
            add("stripIcon", icon(heading))
            addText("stripText", heading)
        }
        addText(kind + "Text", box)
        all(".action", box).forEach((a, i) => add(kind + "Action" + i, a, true))
    }

    const popup = one(".popup")
    if (popup) {
        add(popup.matches(".row-menu") ? "rowMenu" : "menu", popup)
        all(".row", popup).forEach((row, i) => {
            const location = one(".location", row)
            add("menuRow" + i, row, location ? false : "own")
            add("menuIcon" + i, one(":scope > svg:not(.icon-check)", row))
            if (location)
                addText("menuRowText" + i, row)
            add("location" + i, location, true)
        })
        add("menuCheck", one(".row > svg.icon-check", popup))
        all(".section-label", popup).forEach((l, i) => add("menuLabel" + i, l, true))
        all(".efforts .action", popup).forEach((a, i) => add("effort" + i, a, true))
        add("effortReset", one(".reset", popup), true)
        add("menuRule", one(".rule", popup))
        add("menuNote", one(".menu-note", popup), true)
    }

    const search = one(".search")
    if (search) {
        add("search", search)
        add("searchIcon", icon(search))
        addText("searchText", search)
        add("searchClear", one(".tool", search))
        // The text is typed into a field: give it what is left of the box.
        if (out.searchText) {
            const clear = one(".tool", search), s = style(search)
            const end = clear ? clear.getBoundingClientRect().left - parseFloat(s.columnGap)
                              : search.getBoundingClientRect().right - parseFloat(s.paddingRight)
            out.searchText.w = round(end - origin.left - out.searchText.x)
            delete out.searchText.byLabel
        }
    }

    all(".group").forEach((g, i) => add("group" + i, g, true))
    all(".history-row").forEach((row, i) => {
        add("row" + i, row)
        const r = row.getBoundingClientRect(), v = row.closest(".ap-body").getBoundingClientRect()
        if (r.bottom <= v.top || r.top >= v.bottom)
            return
        const summary = one(":scope > div:not(.actions):not(.rename-field)", row)
        if (summary) {
            add("rowTitle" + i, one(":scope > b", summary), true)
            const meta = one(":scope > .meta", summary), live = one(".live", summary)
            add("rowMeta" + i, meta, !live)
            if (live)
                addText("rowMetaText" + i, meta)
            add("rowLive" + i, live, true)
        }
        add("rowPin" + i, one(":scope > .pin", row))
        add("rowMark" + i, one(":scope > .mark", row))
        add("rowOpen" + i, one(":scope > span.meta", row), true)
        add("rowBox" + i, one(":scope > .box", row))
        const field = one(":scope > .rename-field", row)
        if (field) {
            add("renameField", field)
            add("renameText", one(".selected-name", field), true)
            add("renameHint", one(".hint", field), true)
            const buttons = all(":scope > .row-button", row)
            add("renameSave", buttons[0])
            add("renameCancel", buttons[1])
        } else {
            add("rowMore" + i, one(":scope > .row-button", row))
        }
        if (row.matches(".confirm")) {
            addText("confirmText", row)
            all(".action", row).forEach((a, j) => add("confirmAction" + j, a, true))
        }
    })

    const shelf = one(".shelf")
    if (shelf) {
        add("shelf", shelf)
        add("shelfIcon", icon(shelf))
        addText("shelfText", shelf)
        addText("shelfText", one(":scope > div:not(.actions)", shelf))
        add("shelfMeta", one(".meta", shelf), true)
        all(".action", shelf).forEach((a, i) => add("shelfAction" + i, a, true))
    }
    return out
}

// Every colour pair the drawing puts next to each other, for the contrast check.
function pairs(panel, into) {
    const note = (kind, a, b) => { if (a && a !== b) into[kind].add(a + " " + b) }
    for (const el of [panel, ...panel.querySelectorAll("*")]) {
        if (el.getClientRects().length === 0 || el.closest("symbol"))
            continue
        if (el.tagName === "svg") {
            note("icon", hex(style(el).color), backdrop(el))
            continue
        }
        if (el.ownerSVGElement)
            continue
        if (directText(el).length)
            note("text", hex(style(el).color), backdrop(el))
        const ring = insetShadow(el)
        if (ring) {
            note("outline", ring.line, backdrop(el))
            note("outline", ring.line, backdrop(el.parentElement))
        }
        if (el.matches(".thumb"))
            note("outline", hex(style(el).backgroundColor), backdrop(el.parentElement))
        if (el.matches(".meter i"))
            note("icon", hex(style(el).backgroundColor), backdrop(el.parentElement))
        const after = getComputedStyle(el, "::after")
        if (el.matches(".answer-action") && after.display !== "none")
            note("text", hex(after.color), hex(after.backgroundColor))
    }
}

function tokens(samples) {
    const tables = document.querySelectorAll("#spec table")
    if (tables.length !== 2)
        throw new Error("expected the colour and the size table")
    const vars = table => [...new Set(Array.from(table.querySelectorAll("tbody td:nth-child(2)"),
                                                 td => td.textContent.trim()))]
    const rename = { model: "modelWidth", review: "reviewWidth" }
    const read = (panel, v) => style(panel).getPropertyValue(v).trim()
    function colours(panel) {
        const out = {}
        for (const v of vars(tables[0])) {
            const value = read(panel, v).toLowerCase()
            if (!/^#[0-9a-f]{6}$/.test(value))
                throw new Error(v + " is not a plain colour: " + value)
            out[camel(v.slice(2))] = value
        }
        const probe = panel.appendChild(document.createElement("i"))
        probe.style.color = "var(--shadow)"
        out.shadow = hex(style(probe).color)
        probe.remove()
        return out
    }
    function sizes(panel) {
        const out = {}
        for (const v of vars(tables[1])) {
            const key = camel(v.slice(2)), name = rename[key] || key, value = read(panel, v)
            let m
            if ((m = /^([\d.]+)px$/.exec(value)))
                out[name] = Number(m[1])
            else if ((m = /^([\d.]+)px\/([\d.]+)px$/.exec(value)))
                [out[name + "Size"], out[name + "Line"]] = [Number(m[1]), Number(m[2])]
            else if ((m = /^([\d.]+)%$/.exec(value)))
                out[name] = Number(m[1]) / 100
            else
                throw new Error(v + " has an unknown value: " + value)
        }
        for (const [name, v] of [["sansFamily", "--sans"], ["fixedFamily", "--fixed"]])
            out[name] = read(panel, v).split(",")[0].replace(/["']/g, "").trim()
        return out
    }
    const out = {}
    for (const sample of samples) {
        const [, theme, size] = /-(light|dark)-(366|600)$/.exec(sample.id)
        const panel = sample.querySelector(".ap-panel")
        for (const [key, value] of [[theme, colours(panel)], [size, sizes(panel)]]) {
            if (out[key] && JSON.stringify(out[key]) !== JSON.stringify(value))
                throw new Error(sample.id + " disagrees about " + key)
            out[key] = value
        }
    }
    return out
}

function icons() {
    const out = {}
    for (const symbol of document.querySelectorAll("symbol")) {
        const paths = symbol.querySelectorAll("path")
        if (symbol.children.length !== 1 || paths.length !== 1 || symbol.getAttribute("viewBox") !== "0 0 24 24")
            throw new Error(symbol.id + " is not one path in a 24 box")
        const turn = paths[0].getAttribute("transform")
        if (turn && turn !== "rotate(180 12 12)")
            throw new Error(symbol.id + " has an unknown transform " + turn)
        out[camel(symbol.id.slice(2))] = { d: paths[0].getAttribute("d"),
                                           filled: paths[0].hasAttribute("fill"), turned: !!turn }
    }
    return out
}

// A family is there when text in it does not take the fallback's width.
function installed(family) {
    const context = document.createElement("canvas").getContext("2d")
    const width = font => { context.font = "32px " + font; return context.measureText("Lịch sử mW0il").width }
    return width(`"${family}", serif`) === width(`"${family}", monospace`)
}

try {
    await document.fonts.ready
    await new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))
    if (innerWidth < 1320)
        throw new Error("window too narrow: " + innerWidth)
    const samples = Array.from(document.querySelectorAll(".sample[id]"))
        .filter(s => !s.id.startsWith("overview-"))
    if (samples.length !== 184)
        throw new Error("expected 184 samples, found " + samples.length)
    const states = {}
    const seen = { light: { text: new Set(), icon: new Set(), outline: new Set() },
                   dark: { text: new Set(), icon: new Set(), outline: new Set() } }
    for (const sample of samples) {
        const panel = sample.querySelector(".ap-panel")
        states[sample.id] = measure(panel)
        pairs(panel, seen[sample.id.split("-").at(-2)])
    }
    for (const theme of Object.values(seen))
        for (const kind in theme)
            theme[kind] = [...theme[kind]].sort()
    const sizes = tokens(samples)
    const fonts = {}
    for (const key of ["sansFamily", "fixedFamily"])
        fonts[key] = installed(sizes["366"][key]) ? sizes["366"][key] : "fallback"
    const stroke = selector => parseFloat(style(document.querySelector(selector)).strokeWidth)
    await fetch("/result", { method: "POST", body: JSON.stringify({
        fonts: fonts,
        stroke: { width: stroke(".ap-head svg"), chipWidth: stroke(".ap-tools .model > svg") },
        tokens: sizes, icons: icons(), pairs: seen, states: states }) })
} catch (error) {
    await fetch("/error", { method: "POST", body: String(error) + "\n" + (error.stack || "") })
}
})()
JS

python3 -I - "$source_html" "$tmp" <<'PY' &
import http.server, json, os, re, sys, time

source, tmp = sys.argv[1:3]
html = open(source, encoding="utf-8").read()
# The policy of the drawing forbids scripts.
html, removed = re.subn(r'<meta http-equiv="Content-Security-Policy"[^>]*>', "", html)
if removed != 1 or "</body>" not in html:
    sys.exit("drawing.sh: the drawing has no policy line or no </body>")
script = open(os.path.join(tmp, "measure.js"), encoding="utf-8").read()
page = html.replace("</body>", "<script>" + script + "</script></body>").encode()
reply = {}


class Handler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = page if self.path == "/" else b""
        self.send_response(200 if body else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        reply[self.path] = self.rfile.read(int(self.headers["Content-Length"])).decode()
        self.send_response(204)
        self.end_headers()

    def log_message(self, *args):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
server.daemon_threads = True
server.timeout = 1
with open(os.path.join(tmp, "port.new"), "w") as f:
    f.write(str(server.server_address[1]))
os.rename(os.path.join(tmp, "port.new"), os.path.join(tmp, "port"))
deadline = time.monotonic() + 45
while not reply:
    if time.monotonic() > deadline:
        sys.exit("drawing.sh: Firefox sent no measurement within 45 s")
    server.handle_request()
if "/result" not in reply:
    sys.exit("drawing.sh: measuring failed: " + reply.get("/error", "unknown request"))
data = json.loads(reply["/result"])


def plain(value):
    if isinstance(value, dict):
        return {k: plain(v) for k, v in value.items()}
    if isinstance(value, list):
        return [plain(v) for v in value]
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return value


def natural(name):
    return [int(part) if part.isdigit() else part for part in re.split(r"(\d+)", name)]


def line(value):
    return json.dumps(plain(value), ensure_ascii=False, separators=(",", ":"))


FIELDS = ["x", "y", "w", "h", "fg", "bg", "under", "text", "size", "weight",
          "radius", "line", "lineWidth", "clipped", "lines", "byLabel", "elided"]


def block(entries, render):
    return "{\n" + ",\n".join(json.dumps(k) + ":" + render(k) for k in sorted(entries, key=natural)) + "\n}"


tokens = data["tokens"]
states = data["states"]
out = [
    "// Measured from docs/specs/assets/2026-12-23-island-ai-v2.html by drawing.sh. Do not edit.",
    ".pragma library",
    "",
    "// The families Firefox measured the text with.",
    "var fonts = " + line(data["fonts"]),
    "",
    "var stroke = " + line(data["stroke"]),
    "",
    "var tokens = " + block(tokens, lambda group: block(tokens[group], lambda k: line(tokens[group][k]))),
    "",
    "var icons = " + block(data["icons"], lambda k: line(data["icons"][k])),
    "",
    "// \"first second\" colours that the drawing places on each other.",
    "var pairs = " + block(data["pairs"], lambda t: block(data["pairs"][t], lambda k: line(data["pairs"][t][k]))),
    "",
    "var states = " + block(states, lambda s: block(
        states[s], lambda n: line({f: states[s][n][f] for f in FIELDS if f in states[s][n]}))),
]
with open(os.path.join(tmp, "drawing.js"), "w", encoding="utf-8") as f:
    f.write("\n".join(out) + "\n")
for key, family in data["fonts"].items():
    if family == "fallback":
        print("drawing.sh: warning: the " + key + " of the drawing is not installed", file=sys.stderr)
PY
server=$!

for ((i = 0; i < 100; i++)); do
    [[ -e $tmp/port ]] && break
    kill -0 "$server" 2>/dev/null || { echo "drawing.sh: the local server did not start" >&2; exit 1; }
    sleep 0.1
done
[[ -e $tmp/port ]] || { echo "drawing.sh: the local server did not start" >&2; exit 1; }

env HOME="$tmp/home" XDG_CONFIG_HOME="$tmp/home/.config" XDG_CACHE_HOME="$tmp/home/.cache" \
    MOZ_CRASHREPORTER_DISABLE=1 \
    firefox --headless --no-remote --profile "$tmp/profile" --window-size=1600,1000 \
    "http://127.0.0.1:$(<"$tmp/port")/" >"$tmp/firefox.log" 2>&1 </dev/null &

if ! wait "$server"; then
    tail -n 20 "$tmp/firefox.log" >&2
    exit 1
fi
ui=$(cd "$here/../../../../ui" && pwd)
cp "$tmp/drawing.js" "$ui/drawing.js"
echo "drawing.sh: wrote $ui/drawing.js"
