.pragma library

// Drafts contain only composer text. A turn owns its backup until it gives it back.
var drafts = Object.create(null)
var aside = Object.create(null)
// Bounded in-memory undo/redo snapshots keyed separately from draft text so
// undone-to-empty drafts stay empty and edits stay isolated from originals.
var histories = Object.create(null)
var asideHistories = Object.create(null)
var editHistories = Object.create(null)
var historySerial = 0
var maxHistoryUndo = 32
var maxHistoryRedo = 32
var maxHistoryChars = 65536
var maxHistoryDrafts = 20
var maxTotalHistoryChars = 262144
var sent = null
// Waiting messages queued behind a running answer. Never enter sent.
var queued = []
// Per-chat quick-action selection/pin state in RAM; survives popup reloads.
var quickActions = Object.create(null)
var quickActionSerial = 0
var pendingQueueQA = Object.create(null)
// Per-chat reply style selection in RAM (absent means default); survives popup reloads.
var replyStyles = Object.create(null)
var replyStyleGens = Object.create(null)
var replyStyleGenSerial = 0
// Queued texts recovered while an input method is composing, applied on commit.
var queueReturns = Object.create(null)
// Lost turns waiting for their own page while another chat sends.
var waiting = Object.create(null)
// The draft of the conversation on screen, and the one the composer writes.
// They differ only while an input method is composing.
var shownKey = "new"
var composerKey = "new"
var viewedChat = ""
var viewNo = 0
// The conversation whose draft goes to the new one once the composer lets go of it.
var carryFrom = ""
// An edit that ended while the composer was composing: restore once it finishes.
var endAside = null
var tokenSerial = 0
// The last voice notice shown. The broker repeats it until the next verb.
var voiceNotice = ""
// The View of a sign-out that did not finish, while nobody has heard its notice.
var unsaidView = 0
// The drafts with files attached, as the last reply that showed each said, and
// those whose files a disconnect removed, which have not been told yet.
var attached = Object.create(null)
var removed = Object.create(null)
// The copies of the tab that are on screen, and the broker run that was told so.
var onScreen = []
var seenRun = ""

// The word that a broker has not heard yet, "" if it has: the first copy to come
// into view says "seen:1", the last to leave it "seen:0". A broker that was
// started anew has heard nothing.
function seenWord(copy, shown, run) {
    const at = onScreen.indexOf(copy)
    if (shown && at === -1)
        onScreen.push(copy)
    else if (!shown && at !== -1)
        onScreen.splice(at, 1)
    if (onScreen.length > 0) {
        if (run === null || seenRun === run)
            return ""
        seenRun = run
        return "seen:1"
    }
    if (seenRun === "")
        return ""
    seenRun = ""
    return "seen:0"
}

function draftKey(chat) {
    return (chat === undefined || chat === null || String(chat) === "") ? "new" : String(chat)
}

function cloneQuickActions(src) {
    const out = Object.create(null)
    if (!src)
        return out
    for (const k of Object.keys(src)) {
        if (src[k])
            out[k] = Object.assign({}, src[k])
    }
    return out
}

function clonePendingQueueQA(src) {
    const out = Object.create(null)
    if (!src)
        return out
    for (const k of Object.keys(src)) {
        if (src[k])
            out[k] = Object.assign({}, src[k])
    }
    return out
}

function settleQuickActionAckOn(st, qaKey, qaGen, promoteToChat) {
    if (!st.quickActions)
        return
    if (promoteToChat) {
        const curNew = st.quickActions["new"]
        if (curNew) {
            if (qaKey === "new" && qaGen > 0 && curNew.gen === qaGen) {
                if (curNew.pinned && !st.quickActions[promoteToChat])
                    st.quickActions[promoteToChat] = curNew
            } else if (!st.quickActions[promoteToChat]) {
                st.quickActions[promoteToChat] = curNew
            }
            delete st.quickActions["new"]
        }
        return
    }
    if (!qaKey || !(qaGen > 0))
        return
    const cur = st.quickActions[qaKey]
    if (cur && cur.gen === qaGen && !cur.pinned)
        delete st.quickActions[qaKey]
}

function cloneReplyStyleObj(style) {
    if (!style || typeof style !== "object" || style.Kind === "default")
        return null
    if (style.Kind === "custom")
        return { Kind: "custom", Prompt: String(style.Prompt || "") }
    return { Kind: String(style.Kind) }
}

function sameReplyStyleObj(a, b) {
    const ca = cloneReplyStyleObj(a)
    const cb = cloneReplyStyleObj(b)
    if (!ca && !cb)
        return true
    if (!ca || !cb || ca.Kind !== cb.Kind)
        return false
    return ca.Kind !== "custom" || ca.Prompt === cb.Prompt
}

function cloneReplyStyles(src) {
    const out = Object.create(null)
    if (!src)
        return out
    for (const k of Object.keys(src)) {
        const c = cloneReplyStyleObj(src[k])
        if (c)
            out[k] = c
    }
    return out
}

function setReplyStyleOn(st, key, style) {
    if (!st.replyStyles)
        st.replyStyles = Object.create(null)
    if (!st.replyStyleGens)
        st.replyStyleGens = Object.create(null)
    const c = cloneReplyStyleObj(style)
    if (c)
        st.replyStyles[key] = c
    else
        delete st.replyStyles[key]
    st.replyStyleGens[key] = ++replyStyleGenSerial
}

function clearReplyStyleOn(st, key) {
    setReplyStyleOn(st, key, null)
}

function emptyState() {
    return {
        drafts: Object.create(null),
        aside: Object.create(null),
        histories: Object.create(null),
        asideHistories: Object.create(null),
        editHistories: Object.create(null),
        sent: null,
        queued: [],
        quickActions: Object.create(null),
        pendingQueueQA: Object.create(null),
        replyStyles: Object.create(null),
        replyStyleGens: Object.create(null),
        queueReturns: Object.create(null),
        waiting: Object.create(null),
        shownKey: "new",
        composerKey: "new",
        viewedChat: "",
        viewNo: 0,
        carryFrom: "",
        endAside: null
    }
}

function cloneState(st) {
    return {
        drafts: Object.assign(Object.create(null), st.drafts),
        aside: Object.assign(Object.create(null), st.aside),
        histories: Object.assign(Object.create(null), st.histories),
        asideHistories: Object.assign(Object.create(null), st.asideHistories),
        editHistories: Object.assign(Object.create(null), st.editHistories),
        waiting: Object.assign(Object.create(null), st.waiting),
        sent: st.sent ? Object.assign({}, st.sent) : null,
        queued: (st.queued || []).map(q => Object.assign({}, q, {
            names: Array.isArray(q.names) ? q.names.slice() : []
        })),
        quickActions: cloneQuickActions(st.quickActions),
        pendingQueueQA: clonePendingQueueQA(st.pendingQueueQA),
        replyStyles: cloneReplyStyles(st.replyStyles),
        replyStyleGens: Object.assign(Object.create(null), st.replyStyleGens),
        queueReturns: Object.assign(Object.create(null), st.queueReturns),
        shownKey: st.shownKey,
        composerKey: st.composerKey,
        viewedChat: st.viewedChat,
        viewNo: st.viewNo,
        carryFrom: st.carryFrom || "",
        endAside: st.endAside ? Object.assign({}, st.endAside) : null
    }
}

// Computes the minimal single-span replacement from before to after without splitting UTF-16 surrogates.
function diffText(before, after) {
    const a = typeof before === "string" ? before : ""
    const b = typeof after === "string" ? after : ""
    const minLen = Math.min(a.length, b.length)
    let prefix = 0
    while (prefix < minLen && a.charCodeAt(prefix) === b.charCodeAt(prefix))
        ++prefix
    if (prefix > 0) {
        const hi = a.charCodeAt(prefix - 1)
        if (hi >= 0xD800 && hi <= 0xDBFF)
            --prefix
    }
    let suffix = 0
    const maxSuffix = minLen - prefix
    while (suffix < maxSuffix && a.charCodeAt(a.length - 1 - suffix) === b.charCodeAt(b.length - 1 - suffix))
        ++suffix
    if (suffix > 0) {
        const lo = a.charCodeAt(a.length - suffix)
        if (lo >= 0xDC00 && lo <= 0xDFFF)
            --suffix
    }
    return {
        pos: prefix,
        del: a.slice(prefix, a.length - suffix),
        ins: b.slice(prefix, b.length - suffix)
    }
}

function historyEntryChars(h) {
    if (!h)
        return 0
    if (typeof h.chars === "number")
        return h.chars
    let n = typeof h.text === "string" ? h.text.length : 0
    if (Array.isArray(h.ops)) {
        for (let i = 0; i < h.ops.length; ++i)
            n += h.ops[i].del.length + h.ops[i].ins.length
    }
    return n
}

function pruneHistories(keepKind, keepKey) {
    const entries = []
    let totalChars = 0
    const pushMap = (map, kind) => {
        for (const k of Object.keys(map)) {
            const raw = map[k]
            const hist = kind === "draft" ? raw : (raw ? raw.history : null)
            if (!hist)
                continue
            const chars = historyEntryChars(hist)
            totalChars += chars
            entries.push({ kind: kind, key: k, seq: hist.seq || 0, chars: chars })
        }
    }
    pushMap(histories, "draft")
    pushMap(editHistories, "edit")
    pushMap(asideHistories, "aside")
    if (entries.length <= maxHistoryDrafts && totalChars <= maxTotalHistoryChars)
        return
    entries.sort((a, b) => {
        const aAside = a.kind === "aside" ? 1 : 0
        const bAside = b.kind === "aside" ? 1 : 0
        if (aAside !== bAside)
            return aAside - bAside
        return a.seq - b.seq
    })
    let remaining = entries.length
    for (let i = 0; i < entries.length && (remaining > maxHistoryDrafts || totalChars > maxTotalHistoryChars); ++i) {
        const e = entries[i]
        if (e.kind === keepKind && e.key === keepKey)
            continue
        if (e.kind === "draft")
            delete histories[e.key]
        else if (e.kind === "edit")
            delete editHistories[e.key]
        else
            delete asideHistories[e.key]
        totalChars -= e.chars
        --remaining
    }
}

function moveHistory(st, from, to, hadSrc, hadDest, hadQr) {
    if (from === to) {
        if (hadQr)
            delete st.histories[to]
        return
    }
    const srcHist = st.histories[from]
    const destText = textAt(st, to)
    if (!hadDest && !hadQr && srcHist && srcHist.text === destText
            && (hadSrc || !st.histories[to])) {
        st.histories[to] = srcHist
    } else if (hadSrc || hadQr) {
        delete st.histories[to]
    }
    delete st.histories[from]
}

function textAt(st, key) {
    const d = st.drafts[key]
    return d ? d.text : ""
}

function mergeDrafts(older, newer) {
    if (!older || !older.text)
        return newer && newer.text ? { text: newer.text, cursor: newer.cursor } : null
    if (!newer || !newer.text)
        return older
    const sep = "\n\n"
    const text = older.text + sep + newer.text
    const raw = Number(newer.cursor)
    const c = isFinite(raw) && raw >= 0 ? Math.min(Math.floor(raw), newer.text.length) : newer.text.length
    return { text: text, cursor: older.text.length + sep.length + c }
}

// Preserves both texts (older first, blank line, newer second) when destination is non-empty.
function mergeKeyInto(map, from, to) {
    if (from === to)
        return
    const src = map[from]
    if (!src || !src.text)
        return
    map[to] = mergeDrafts(src, map[to])
    delete map[from]
}

// "Bắt đầu cuộc mới" takes the draft along. A text on its way only moves into
// an empty draft, and nothing is merged into it.
function carry(st, from) {
    const pending = st.sent
    const onItsWay = pending && pending.key === from
    if (!(pending && pending.key === "new") && !(onItsWay && st.drafts["new"])) {
        const hadDest = Boolean(st.drafts["new"] && st.drafts["new"].text)
        const hadSrc = Boolean(st.drafts[from] && st.drafts[from].text)
        const hadQr = Boolean(st.queueReturns[from] && st.queueReturns[from].text)
        mergeKeyInto(st.queueReturns, from, "new")
        mergeKeyInto(st.drafts, from, "new")
        moveHistory(st, from, "new", hadSrc, hadDest, hadQr)
        if (onItsWay)
            pending.key = "new"
    }
}

function queueDraftSlot(st, chat, view) {
    if (chat)
        return chat
    const turn = st.sent
    if (turn && turn.chat === "" && turn.state !== "sent" && turn.state !== "refused"
            && (turn.view === view || !view || turn.state === "lost"))
        return turn.key
    return "new"
}

function sameQueueTarget(q, chat, view) {
    return chat ? q.chat === chat : (q.chat === "" && (!q.view || !view || q.view === view))
}

function isPollZero(req) {
    if (typeof req !== "string" || req.indexOf("poll:") !== 0)
        return false
    const raw = req.indexOf("poll:edit:") === 0 ? req.slice(10) : req.slice(5)
    const parts = raw.split(":")
    return parts.length >= 2 && parts[parts.length - 2] === "0" && parts[parts.length - 1] === "0"
}

function returnQueuedText(st, key, text, composing) {
    if (!text)
        return
    const piece = { text: text, cursor: text.length }
    if (composing && st.composerKey === key) {
        st.queueReturns[key] = mergeDrafts(st.queueReturns[key], piece)
    } else {
        st.drafts[key] = mergeDrafts(piece, st.drafts[key])
        delete st.histories[key]
        delete st.editHistories[key]
    }
}

function recoverQueuedInto(st, predicate, composing) {
    const kept = []
    const groups = Object.create(null)
    const order = []
    for (let i = 0; i < st.queued.length; ++i) {
        const q = st.queued[i]
        if (!predicate(q)) {
            kept.push(q)
            continue
        }
        if (st.pendingQueueQA)
            delete st.pendingQueueQA[q.token]
        if (!q.text)
            continue
        const slot = queueDraftSlot(st, q.chat, q.view)
        if (!groups[slot]) {
            groups[slot] = { text: q.text, cursor: q.text.length }
            order.push(slot)
        } else {
            groups[slot] = mergeDrafts(groups[slot], { text: q.text, cursor: q.text.length })
        }
    }
    st.queued = kept
    for (let i = 0; i < order.length; ++i)
        returnQueuedText(st, order[i], groups[order[i]].text, composing)
}

function beginQueue(prev, token, text, chatId, run, names = [], options = {}) {
    const next = cloneState(prev)
    const chat = chatId || ""
    const view = options.view !== undefined ? Number(options.view) : next.viewNo
    const slot = queueDraftSlot(next, chat, view)
    const draftEntry = next.drafts[slot]
    if (!options.keepDraft && draftEntry && draftEntry.text === text) {
        delete next.drafts[slot]
        delete next.histories[slot]
        if (chat)
            delete next.editHistories[chat]
    }
    const list = Array.isArray(names) ? names.slice() : []
    next.queued.push({
        token: String(token),
        chat: chat,
        view: view,
        text: String(text || ""),
        run: String(run || ""),
        names: list,
        files: options.files !== undefined ? Number(options.files) : list.length,
        after: String(options.after || ""),
        afterMsg: Number(options.afterMsg) || 0,
        confirmed: Boolean(options.confirmed),
        orphaned: false
    })
    return result(prev, next, Boolean(options.composing))
}

function abortQueue(prev, token, composing = false, restore = true) {
    const next = cloneState(prev)
    const tok = String(token || "")
    if (restore)
        recoverQueuedInto(next, q => q.token === tok, composing)
    else
        next.queued = next.queued.filter(q => q.token !== tok)
    return result(prev, next, composing)
}

// Marks unconfirmed queue: calls whose tab closed so the next hydrated page can
// settle them without duplicating a message the broker already sent.
function orphanQueued(prev, token = "") {
    const next = cloneState(prev)
    const tok = String(token || "")
    for (let i = 0; i < next.queued.length; ++i) {
        const q = next.queued[i]
        if (!q.confirmed && (!tok || q.token === tok))
            q.orphaned = true
    }
    return result(prev, next, false)
}

function recoverQueued(prev, composing = false, keepRun = "") {
    const next = cloneState(prev)
    recoverQueuedInto(next, q => !keepRun || (q.run && q.run !== keepRun), composing)
    if (!keepRun)
        next.pendingQueueQA = Object.create(null)
    return result(prev, next, composing)
}

function clearQueued(prev, composing = false) {
    const next = cloneState(prev)
    next.queued = []
    next.pendingQueueQA = Object.create(null)
    return result(prev, next, composing)
}

function beginEdit(prev, chat, message, text) {
    const next = cloneState(prev)
    if (next.endAside && next.endAside.chat === chat)
        next.endAside = null
    const hadAside = Boolean(next.aside[chat])
    const saved = next.aside[chat] || next.drafts[chat] || { text: "", cursor: 0 }
    if (!hadAside) {
        const origHist = next.histories[chat]
        if (origHist && origHist.text === saved.text)
            next.asideHistories[chat] = { message: message, history: origHist }
        else
            delete next.asideHistories[chat]
    } else if (next.asideHistories[chat]) {
        next.asideHistories[chat] = { message: message, history: next.asideHistories[chat].history }
    }
    delete next.histories[chat]
    delete next.editHistories[chat]
    next.aside[chat] = { message: message, text: saved.text, cursor: saved.cursor }
    next.drafts[chat] = { text: text, cursor: text.length }
    return result(prev, next, false)
}

function restoreAside(st, chat, keepText, sent) {
    const saved = st.aside[chat]
    if (!saved)
        return
    const hadDraft = Boolean(st.drafts[chat] && st.drafts[chat].text)
    const draft = { text: saved.text, cursor: saved.cursor }
    // After sending, typing belongs after the saved draft. On loss keep the correction first.
    const restored = sent ? mergeDrafts(draft, st.drafts[chat])
        : mergeDrafts(keepText ? st.drafts[chat] : null, draft)
    const restoredText = restored ? restored.text : ""
    const savedHist = st.asideHistories[chat]
    const unmodified = !hadDraft || (!sent && !keepText)
    if (savedHist && savedHist.message === saved.message && unmodified
            && savedHist.history && savedHist.history.text === restoredText) {
        st.histories[chat] = savedHist.history
    } else {
        delete st.histories[chat]
    }
    delete st.asideHistories[chat]
    delete st.editHistories[chat]
    if (restored)
        st.drafts[chat] = restored
    else
        delete st.drafts[chat]
    delete st.aside[chat]
}

function endEdit(prev, chat, keepText, composing = false) {
    const next = cloneState(prev)
    if (next.aside[chat]) {
        if (composing && next.composerKey === chat) {
            next.endAside = { chat: chat, keepText: Boolean(keepText) }
        } else {
            restoreAside(next, chat, keepText, false)
            if (next.endAside && next.endAside.chat === chat)
                next.endAside = null
        }
    }
    return result(prev, next, composing)
}

// Restores aside drafts for edits with no unsettled turn (e.g. when the helper ends).
function endOrphanEdits(prev, keepText, composing = false) {
    const next = cloneState(prev)
    for (const chat of Object.keys(next.aside)) {
        if (next.waiting[chat] || (next.sent && next.sent.chat === chat))
            continue
        if (composing && next.composerKey === chat)
            next.endAside = { chat: chat, keepText: Boolean(keepText) }
        else
            restoreAside(next, chat, keepText, false)
    }
    return result(prev, next, composing)
}

// Applies the outcome of the turn to the drafts. Not while the composer holds
// one of them: it would write its old text back over the result.
function settle(st, composing, targetChat = st.viewedChat) {
    const turn = st.sent
    if (!turn || (turn.state !== "sent" && turn.state !== "refused"))
        return
    const to = turn.chat === "" ? (turn.to || "new") : turn.key
    if (composing && (st.composerKey === turn.key || st.composerKey === to))
        return
    const draft = st.drafts[turn.key]
    const hadDraft = Boolean(draft && draft.text)
    if (turn.state === "refused" && !turn.synthetic && !turn.given && turn.text) {
        if (turn.fromAside && turn.chat && st.aside[turn.chat]) {
            const saved = st.aside[turn.chat]
            const merged = mergeDrafts({ text: turn.text, cursor: turn.cursor },
                saved.text ? { text: saved.text, cursor: saved.cursor } : null)
            st.aside[turn.chat] = { message: saved.message, text: merged.text, cursor: merged.cursor }
            if (saved.text)
                delete st.asideHistories[turn.chat]
            else if (turn.history && turn.history.text === merged.text)
                st.asideHistories[turn.chat] = { message: saved.message, history: turn.history }
        } else {
            st.drafts[turn.key] = mergeDrafts({ text: turn.text, cursor: turn.cursor }, draft)
            if (!hadDraft && turn.history && turn.history.text === turn.text) {
                if (turn.edits > 0 && turn.chat && st.aside[turn.chat] && st.aside[turn.chat].message === turn.edits)
                    st.editHistories[turn.chat] = { message: turn.edits, history: turn.history }
                else
                    st.histories[turn.key] = turn.history
            } else if (hadDraft) {
                delete st.histories[turn.key]
                if (turn.edits > 0 && turn.chat)
                    delete st.editHistories[turn.chat]
            }
        }
    }
    if (draft && draft.returned === turn.token) {
        if (turn.state === "sent") {
            delete st.drafts[turn.key]
            delete st.histories[turn.key]
            if (turn.edits > 0 && turn.chat)
                delete st.editHistories[turn.chat]
        } else {
            st.drafts[turn.key] = { text: draft.text, cursor: draft.cursor }
        }
    }
    if (turn.edits && turn.state === "sent")
        restoreAside(st, turn.chat, false, true)
    else if (turn.edits && turn.state === "refused" && turn.chat && targetChat !== turn.chat)
        restoreAside(st, turn.chat, true, false)
    const hadDest = Boolean(st.drafts[to] && st.drafts[to].text)
    const hadSrc = Boolean(st.drafts[turn.key] && st.drafts[turn.key].text)
    const hadQr = Boolean(st.queueReturns[turn.key] && st.queueReturns[turn.key].text)
    mergeKeyInto(st.queueReturns, turn.key, to)
    mergeKeyInto(st.drafts, turn.key, to)
    moveHistory(st, turn.key, to, hadSrc, hadDest, hadQr)
    st.sent = null
}

function screenKey(st) {
    if (st.viewedChat)
        return st.viewedChat
    const turn = st.sent
    // A lost turn of a new conversation waits on the new page, whatever its View.
    const waitingHere = turn && turn.chat === "" && turn.state !== "sent" && turn.state !== "refused"
        && (turn.view === st.viewNo || turn.state === "lost")
    return waitingHere ? turn.key : "new"
}

// Every transition ends here: the composer follows the screen unless an input method holds it.
function result(prev, next, composing) {
    const here = next.waiting[next.viewedChat]
    if (here && (!next.sent || next.sent.state === "lost")) {
        if (next.sent)
            next.waiting[next.sent.chat] = next.sent
        next.sent = Object.assign({}, here)
        delete next.waiting[next.viewedChat]
    }
    next.shownKey = screenKey(next)
    if (!composing)
        next.composerKey = next.shownKey
    return {
        state: next,
        shownKey: next.shownKey,
        composerKey: next.composerKey,
        loadComposer: !composing && (next.composerKey !== prev.composerKey
            || next.drafts[next.composerKey] !== prev.drafts[prev.composerKey])
    }
}

// An edit replaces the record, so only an untouched return can be withdrawn.
function giveBack(st) {
    const t = st.sent
    if (t && !t.synthetic && !t.given && t.text && t.key === st.composerKey && !st.drafts[t.key]
            && !(t.fromAside && t.chat && st.aside[t.chat])) {
        st.drafts[t.key] = { text: t.text, cursor: t.cursor, returned: t.token }
        if (t.history && t.history.text === t.text) {
            if (t.edits > 0 && t.chat && st.aside[t.chat] && st.aside[t.chat].message === t.edits)
                st.editHistories[t.chat] = { message: t.edits, history: t.history }
            else
                st.histories[t.key] = t.history
        }
        t.given = true
    }
}

function takeBack(st) {
    const t = st.sent
    const draft = t && st.drafts[t.key]
    if (draft && draft.returned === t.token) {
        delete st.drafts[t.key]
        if (t.edits > 0 && t.chat)
            delete st.editHistories[t.chat]
        else
            delete st.histories[t.key]
        t.given = false
    }
}

function beginTurn(prev, token, text, chatId, after, options = {}) {
    const next = cloneState(prev)
    const chat = chatId || ""
    if (next.sent && next.sent.state === "lost" && next.sent.chat !== chat) {
        next.waiting[next.sent.chat] = next.sent
        next.sent = null
    }
    if (!next.sent) {
        const key = chat || "turn:" + token
        const edits = options.synthetic ? 0
            : (options.edits !== undefined ? (Number(options.edits) || 0)
                : (next.aside[chat] ? next.aside[chat].message : 0))
        const asideEntry = chat ? next.aside[chat] : null
        const draftEntry = next.drafts[chat || "new"]
        const fromAside = !options.synthetic && !edits && Boolean(asideEntry)
            && (asideEntry.text === text || !draftEntry || draftEntry.text !== text)
        const draft = fromAside ? asideEntry : draftEntry
        const rawCursor = draft ? draft.cursor : text.length
        let savedHist = null
        // The turn owns this text until settlement. The earlier draft stays aside.
        if (!options.synthetic) {
            if (fromAside) {
                if (asideEntry.text === text) {
                    const ah = next.asideHistories[chat]
                    if (ah && ah.message === asideEntry.message && ah.history && ah.history.text === text)
                        savedHist = ah.history
                    next.aside[chat] = { message: asideEntry.message, text: "", cursor: 0 }
                    delete next.asideHistories[chat]
                }
            } else if (draftEntry && draftEntry.text === text) {
                const slot = chat || "new"
                if (edits > 0 && chat) {
                    const eh = next.editHistories[chat]
                    if (eh && eh.message === edits && eh.history && eh.history.text === text)
                        savedHist = eh.history
                    delete next.editHistories[chat]
                } else {
                    const h = next.histories[slot]
                    if (h && h.text === text)
                        savedHist = h
                    delete next.histories[slot]
                }
                delete next.drafts[slot]
            }
        }
        next.sent = { token: token, chat: chat, key: key, view: next.viewNo, text: text,
                      cursor: Math.min(rawCursor, text.length), after: after || 0,
                      edits: edits, fromAside: fromAside, given: false, synthetic: !!options.synthetic,
                      history: savedHist,
                      qaKey: (!options.synthetic && options.qaKey) ? String(options.qaKey) : "",
                      qaGen: (!options.synthetic && options.qaGen) ? Number(options.qaGen) : 0,
                      replyStyle: (!options.synthetic && options.replyStyle) ? cloneReplyStyleObj(options.replyStyle) : null,
                      replyStyleGen: (!options.synthetic && !chat) ? ((prev.replyStyleGens && prev.replyStyleGens["new"]) || 0) : 0,
                      itemIds: Array.isArray(options.itemIds) ? options.itemIds.slice() : [] }
        if (!chat && next.composerKey === "new")
            next.composerKey = key
    } else if (next.sent.state !== "question" || next.sent.token !== token) {
        return result(prev, next, true)
    }
    const t = next.sent
    t.state = options.queued ? "queued" : "opening"
    t.withdraw = false
    if (options.show) {
        if (!options.composing)
            giveBack(next)
    } else if (options.composing && t.key === next.composerKey) {
        const draft = next.drafts[t.key]
        // Wait for the input method before withdrawing a confirmed return.
        if (draft && draft.returned === token)
            t.withdraw = true
    } else {
        takeBack(next)
    }
    return result(prev, next, options.composing)
}

// A question pauses the turn. Cancelling it releases the backup.
function abortTurn(prev, composing, question = false) {
    const next = cloneState(prev)
    if (next.sent) {
        next.sent.state = question ? "question" : "refused"
        next.sent.withdraw = false
    }
    settle(next, composing)
    return result(prev, next, composing)
}

function loseTurn(prev, composing, waitForPage = true) {
    const next = cloneState(prev)
    const t = next.sent
    if (t && (t.state === "opening" || t.state === "lost")) {
        if (waitForPage)
            t.state = "lost"
        t.withdraw = false
        if (!composing)
            giveBack(next)
    }
    return result(prev, next, composing)
}

function settleLost(prev, stored, composing) {
    const next = cloneState(prev)
    if (next.sent && next.sent.state === "lost")
        next.sent.state = stored ? "sent" : "refused"
    settle(next, composing)
    return result(prev, next, composing)
}

function lostTurn() {
    return sent && sent.state === "lost" ? sent : null
}

// Pure transition deciding every draft movement from one broker reply.
function resolveDraftReply(prev, reply, req, firstReply, composing) {
    const next = cloneState(prev)
    const s = reply || {}
    const hasView = s.View !== undefined && s.View !== null
    const view = hasView ? Number(s.View) : prev.viewNo
    const chat = s.Chat ? String(s.Chat) : (hasView ? "" : prev.viewedChat)
    const extra = { shouldScroll: false, refusal: null, viewChanged: false, ignored: false, startedQueued: null, promotedStyleChat: "", promotedStylePending: null }

    if (!firstReply && hasView && prev.viewNo > 0 && view < prev.viewNo) {
        extra.ignored = true
        return Object.assign({ state: next, shownKey: next.shownKey, composerKey: next.composerKey,
                               loadComposer: false }, extra)
    }

    // A sign-out forgets the drafts: the next account may be another's. The
    // desktop's disconnect is not one.
    if (req === "logout" && s.State !== "disconnected" || s.State === "closed") {
        const cleared = emptyState()
        // A failed lock leaves the broker signed in, at the new View.
        if (req === "logout" && s.State !== "closed" && hasView)
            cleared.viewNo = view
        extra.refusal = ""
        extra.viewChanged = true
        return Object.assign(result(prev, cleared, false), extra)
    }

    const turnBefore = next.sent
    const turn = next.sent
    if (turn && (turn.state === "opening" || turn.state === "lost")) {
        const mine = Boolean(s.Turn) && String(s.Turn.Token) === turn.token
        if (mine) // a helper that has it is there after all
            turn.state = "opening"
        // A broker without a history names no turn: streaming is its yes to the turn call.
        const taken = !hasView && String(req).indexOf("turn:") === 0 && s.State === "streaming"
        const state = mine ? String(s.Turn.State) : (taken ? "sent" : "")
        // Sent before any View was known: the first reply that names it tells.
        if (mine && hasView && !turn.view)
            turn.view = view
        if (state === "sent" || state === "refused") {
            // A new conversation gets its ID on the View it was sent from, or as the live one.
            const sameNew = turn.chat === "" && hasView && view === turn.view
            turn.to = turn.chat || (sameNew ? chat : "")
                || (state === "sent" && s.Live ? String(s.Live) : "")
            const onView = !hasView ? prev.shownKey === turn.key
                : (turn.to ? chat === turn.to : sameNew)
            if (state === "sent") {
                turn.state = "sent"
                extra.shouldScroll = onView
                if (onView)
                    extra.refusal = ""
            } else {
                turn.state = "refused"
                if (onView)
                    extra.refusal = s.Turn.Reason && s.Turn.Reason !== "cancelled" ? String(s.Turn.Reason) : ""
            }
        } else if (!mine && turn.state !== "lost") {
            // Calls are answered in order: a reply that does not name the turn proves it was not taken.
            turn.state = "refused"
        }
    }
    const assignedChat = turnBefore && turnBefore.chat === "" && turnBefore.to ? turnBefore.to : ""
    const assignedView = turnBefore ? turnBefore.view : 0
    const ackedTurn = (turnBefore && !turnBefore.synthetic && turnBefore.state === "sent") ? turnBefore : null
    settle(next, composing, hasView ? chat : next.viewedChat)
    if (ackedTurn) {
        const promoteTo = (ackedTurn.chat === "" && assignedChat) ? assignedChat : ""
        settleQuickActionAckOn(next, ackedTurn.qaKey || (promoteTo ? "new" : ""), ackedTurn.qaGen || 0, promoteTo)
        if (promoteTo) {
            const curNewGen = (next.replyStyleGens && next.replyStyleGens["new"]) || 0
            const curNewStyle = cloneReplyStyleObj(next.replyStyles && next.replyStyles["new"])
            const changedWhilePending = curNewGen !== (ackedTurn.replyStyleGen || 0)
            const stillHere = hasView ? (chat === promoteTo) : (prev.viewedChat === "")
            // Mirror what the broker persisted at promotion first; sync any newer selection via style-set:.
            setReplyStyleOn(next, promoteTo, ackedTurn.replyStyle)
            if (stillHere || !changedWhilePending)
                clearReplyStyleOn(next, "new")
            if (stillHere) {
                extra.promotedStyleChat = promoteTo
                if (changedWhilePending && !sameReplyStyleObj(ackedTurn.replyStyle, curNewStyle))
                    extra.promotedStylePending = { chat: promoteTo, style: curNewStyle || { Kind: "default" } }
            }
        }
    }

    if (req === "logout" || s.State === "disconnected") {
        next.queued = []
        next.quickActions = Object.create(null)
        next.pendingQueueQA = Object.create(null)
        next.replyStyles = Object.create(null)
        next.replyStyleGens = Object.create(null)
    } else {
        if (typeof s.Run === "string" && s.Run.length > 0)
            recoverQueuedInto(next, q => q.run && q.run !== s.Run, composing)
        if (hasView && prev.viewedChat === "" && chat !== "") {
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && (!next.queued[i].view || next.queued[i].view === view)) {
                    next.queued[i].chat = chat
                    if (next.pendingQueueQA && next.pendingQueueQA[next.queued[i].token]
                            && next.pendingQueueQA[next.queued[i].token].key === "new")
                        next.pendingQueueQA[next.queued[i].token].key = chat
                }
            }
        } else if (assignedChat) {
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && (!next.queued[i].view || !assignedView || next.queued[i].view === assignedView)) {
                    next.queued[i].chat = assignedChat
                    if (next.pendingQueueQA && next.pendingQueueQA[next.queued[i].token]
                            && next.pendingQueueQA[next.queued[i].token].key === "new")
                        next.pendingQueueQA[next.queued[i].token].key = assignedChat
                }
            }
        } else if (s.Turn && s.Turn.State === "sent" && s.Live) {
            const turnTok = String(s.Turn.Token || "")
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && turnTok && next.queued[i].after === turnTok) {
                    next.queued[i].chat = String(s.Live)
                    if (next.pendingQueueQA && next.pendingQueueQA[next.queued[i].token]
                            && next.pendingQueueQA[next.queued[i].token].key === "new")
                        next.pendingQueueQA[next.queued[i].token].key = String(s.Live)
                }
            }
        }
        if (hasView && chat !== "" && Array.isArray(s.Queue)) {
            const inQueue = Object.create(null)
            for (let i = 0; i < s.Queue.length; ++i)
                inQueue[String(s.Queue[i].Token)] = true
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && inQueue[next.queued[i].token])
                    next.queued[i].chat = chat
            }
        }
        if (s.Turn && s.Turn.Token) {
            const tok = String(s.Turn.Token)
            const tState = String(s.Turn.State || "")
            if ((tState === "sent" || tState === "opening") && next.pendingQueueQA && next.pendingQueueQA[tok]) {
                const meta = next.pendingQueueQA[tok]
                delete next.pendingQueueQA[tok]
                settleQuickActionAckOn(next, meta.key, meta.gen, "")
            }
            const idx = next.queued.findIndex(q => q.token === tok)
            if (idx >= 0) {
                const q = next.queued[idx]
                if (tState === "sent") {
                    extra.startedQueued = q
                    next.queued = next.queued.filter((entry, i) =>
                        i !== idx && !(i < idx && sameQueueTarget(entry, q.chat, q.view)))
                } else if (tState === "opening") {
                    q.confirmed = true
                    q.orphaned = false
                    if (s.Run && !q.run)
                        q.run = String(s.Run)
                    next.queued = next.queued.filter((entry, i) =>
                        !(i < idx && entry.confirmed && sameQueueTarget(entry, q.chat, q.view)))
                } else if (tState === "refused" && s.QueueHeld === true) {
                    q.confirmed = true
                    q.orphaned = false
                }
            }
        }
        if (s.Dropped && typeof s.Dropped.Token === "string" && s.Dropped.Token.length > 0) {
            const dTok = String(s.Dropped.Token)
            if (next.pendingQueueQA)
                delete next.pendingQueueQA[dTok]
            const idx = next.queued.findIndex(q => q.token === dTok)
            const entry = idx >= 0 ? next.queued[idx] : null
            if (idx >= 0)
                next.queued.splice(idx, 1)
            const dropChat = entry ? entry.chat : (hasView ? chat : next.viewedChat)
            const dropView = entry ? entry.view : (hasView ? view : next.viewNo)
            const dropText = s.Dropped.Text !== undefined ? String(s.Dropped.Text) : (entry ? entry.text : "")
            returnQueuedText(next, queueDraftSlot(next, dropChat, dropView), dropText, composing)
        }
        const targetChat = hasView ? chat : next.viewedChat
        const targetView = hasView ? view : next.viewNo
        let reqQueueToken = ""
        if (String(req).indexOf("queue:") === 0) {
            const raw = String(req).slice(6)
            try {
                const parsed = JSON.parse(raw)
                reqQueueToken = parsed && parsed.Token ? String(parsed.Token) : ""
            } catch (e) {
                reqQueueToken = raw
            }
        }
        const isPollReq = String(req).indexOf("poll:") === 0
        const hasPage = typeof s.Next === "string" && /^\d+:\d+$/.test(s.Next)
        if (Array.isArray(s.Queue)) {
            const byToken = Object.create(null)
            const others = []
            for (let i = 0; i < next.queued.length; ++i) {
                const q = next.queued[i]
                byToken[q.token] = q
                if (!sameQueueTarget(q, targetChat, targetView))
                    others.push(q)
            }
            const seen = Object.create(null)
            const synced = []
            for (let i = 0; i < s.Queue.length; ++i) {
                const row = s.Queue[i]
                const tok = String(row.Token)
                seen[tok] = true
                if (next.pendingQueueQA && next.pendingQueueQA[tok]) {
                    const meta = next.pendingQueueQA[tok]
                    delete next.pendingQueueQA[tok]
                    settleQuickActionAckOn(next, meta.key, meta.gen, "")
                }
                const prevEntry = byToken[tok]
                const text = (row.Text !== undefined && row.Text !== "") ? String(row.Text)
                    : (prevEntry ? prevEntry.text : (row.Text !== undefined ? String(row.Text) : ""))
                const files = row.Files !== undefined ? Number(row.Files)
                    : (Array.isArray(row.Names) ? row.Names.length : (prevEntry ? prevEntry.files : 0))
                const names = Array.isArray(row.Names) && row.Names.length > 0 ? row.Names.slice()
                    : (files === 0 ? [] : (prevEntry ? prevEntry.names.slice() : []))
                synced.push({
                    token: tok,
                    chat: targetChat,
                    view: targetView,
                    text: text,
                    run: s.Run ? String(s.Run) : (prevEntry ? prevEntry.run : ""),
                    names: names,
                    files: files,
                    after: prevEntry ? prevEntry.after : "",
                    afterMsg: prevEntry ? (prevEntry.afterMsg || 0) : 0,
                    confirmed: true,
                    orphaned: false
                })
            }
            // Keep optimistic entries awaiting their queue: reply and orphaned entries
            // awaiting hydrated-page settlement.
            if (reqQueueToken && !seen[reqQueueToken] && next.pendingQueueQA)
                delete next.pendingQueueQA[reqQueueToken]
            for (let i = 0; i < next.queued.length; ++i) {
                const q = next.queued[i]
                if (sameQueueTarget(q, targetChat, targetView) && !q.confirmed && !seen[q.token]
                        && (q.orphaned || q.token !== reqQueueToken))
                    synced.push(q)
            }
            next.queued = others.concat(synced)
        } else if (hasView && isPollReq && hasPage && s.CanQueue === true
                && s.QueueHeld !== true && s.Dropped === undefined) {
            // Broker panel.go always sends Queue on a non-empty 0:0/Reset poll when
            // messages remain here, and never leaves unheld queued items with a finished
            // non-live page containing new blocks. Never clear on unrelated status replies.
            const fullPage = (isPollZero(req) && s.Next !== "0:0") || s.Reset === true
            const quietProgress = s.State !== undefined && s.State !== "streaming" && s.State !== "connecting"
                && Array.isArray(s.Blocks) && s.Blocks.length > 0
            if (fullPage || quietProgress)
                next.queued = next.queued.filter(q => !(q.confirmed && sameQueueTarget(q, targetChat, targetView)))
        }
    }

    const from = prev.viewedChat
    if (hasView && from && from !== chat && next.aside[from] && !next.waiting[from] && !(next.sent && next.sent.chat === from)) {
        if (composing && next.composerKey === from)
            next.endAside = { chat: from, keepText: Boolean(firstReply) }
        else
            restoreAside(next, from, firstReply, false)
    }
    if ((req === "chat-new" || req === "chat-carry") && hasView && chat === "")
        clearReplyStyleOn(next, "new")
    if (req === "chat-carry" && s.Carried === true && from && chat === "") {
        if (composing)
            next.carryFrom = from
        else
            carry(next, from)
    }

    // Left for another conversation: nothing is carried there any more.
    if (hasView && chat !== "")
        next.carryFrom = ""

    if (hasView) {
        const chatChanged = chat !== from && !(from === "" && chat !== "")
        extra.viewChanged = Boolean(firstReply) || view !== prev.viewNo || chatChanged
        next.viewNo = view
        next.viewedChat = chat
    }
    return Object.assign(result(prev, next, composing), extra)
}

// Also for a reloaded tab: the composition of a destroyed composer is over.
function finishComposing(prev) {
    const next = cloneState(prev)
    const t = next.sent
    if (t && t.withdraw) {
        t.withdraw = false
        if (t.state === "queued" || t.state === "opening")
            takeBack(next)
    }
    settle(next, false)
    if (next.endAside) {
        restoreAside(next, next.endAside.chat, next.endAside.keepText, false)
        next.endAside = null
    }
    if (next.carryFrom && next.viewedChat === "")
        carry(next, next.carryFrom)
    next.carryFrom = ""
    for (const key of Object.keys(next.queueReturns)) {
        const ret = next.queueReturns[key]
        if (ret && ret.text) {
            next.drafts[key] = mergeDrafts(ret, next.drafts[key])
            delete next.histories[key]
            delete next.editHistories[key]
        }
    }
    next.queueReturns = Object.create(null)
    return result(prev, next, false)
}

function exportState() {
    return { drafts: drafts, aside: aside, histories: histories, asideHistories: asideHistories,
             editHistories: editHistories, sent: sent, queued: queued,
             quickActions: quickActions, pendingQueueQA: pendingQueueQA,
             replyStyles: replyStyles, replyStyleGens: replyStyleGens,
             queueReturns: queueReturns, waiting: waiting,
             shownKey: shownKey, composerKey: composerKey, viewedChat: viewedChat, viewNo: viewNo,
             carryFrom: carryFrom, endAside: endAside }
}

// Every transition works on a copy, so its result can be kept as it is.
function apply(res) {
    const st = res.state
    drafts = st.drafts
    aside = st.aside
    histories = st.histories || Object.create(null)
    asideHistories = st.asideHistories || Object.create(null)
    editHistories = st.editHistories || Object.create(null)
    sent = st.sent
    queued = st.queued || []
    quickActions = st.quickActions || Object.create(null)
    pendingQueueQA = st.pendingQueueQA || Object.create(null)
    replyStyles = st.replyStyles || Object.create(null)
    replyStyleGens = st.replyStyleGens || Object.create(null)
    queueReturns = st.queueReturns || Object.create(null)
    waiting = st.waiting
    shownKey = st.shownKey
    composerKey = st.composerKey
    viewedChat = st.viewedChat
    viewNo = st.viewNo
    carryFrom = st.carryFrom
    endAside = st.endAside || null
    return res
}

function applyBeginQueue(token, text, chatId, run, names, options) {
    return apply(beginQueue(exportState(), token, text, chatId, run, names, options))
}

function applyAbortQueue(token, composing = false, restore = true) {
    return apply(abortQueue(exportState(), token, composing, restore))
}

function applyOrphanQueued(token = "") {
    return apply(orphanQueued(exportState(), token))
}

function applyRecoverQueued(composing = false, keepRun = "") {
    return apply(recoverQueued(exportState(), composing, keepRun))
}

function applyClearQueued(composing = false) {
    return apply(clearQueued(exportState(), composing))
}

function applyBeginEdit(chat, message, text) {
    return apply(beginEdit(exportState(), chat, message, text))
}

function applyEndEdit(chat, keepText, composing = false) {
    return apply(endEdit(exportState(), chat, keepText, composing))
}

function applyEndOrphanEdits(keepText, composing = false) {
    return apply(endOrphanEdits(exportState(), keepText, composing))
}

function mayResend(token) {
    return sent && sent.state === "question" && sent.token === token
}

function applyBeginTurn(token, text, chatId, after, options) {
    return apply(beginTurn(exportState(), token, text, chatId, after, options))
}

function dispatched(after) {
    if (sent && sent.state === "queued")
        sent = Object.assign({}, sent, { state: "opening", view: viewNo, after: after })
}

function applyLoseTurn(composing, waitForPage = true) {
    return apply(loseTurn(exportState(), composing, waitForPage))
}

function applySettleLost(stored, composing) {
    return apply(settleLost(exportState(), stored, composing))
}

function applyAbortTurn(composing, question) {
    return apply(abortTurn(exportState(), composing, question))
}

function applyReply(reply, req, firstReply, composing) {
    return apply(resolveDraftReply(exportState(), reply, req, firstReply, composing))
}

function applyFinishComposing() {
    return apply(finishComposing(exportState()))
}

function get(chat) {
    const d = drafts[draftKey(chat)]
    return d ? { text: d.text, cursor: d.cursor } : { text: "", cursor: 0 }
}

function set(chat, text, cursor, cursorOnly = false) {
    const key = draftKey(chat)
    const s = typeof text === "string" ? text : ""
    if (!cursorOnly) {
        delete histories[key]
        delete editHistories[key]
    }
    if (s.length === 0) {
        delete drafts[key]
        return
    }
    const raw = Number(cursor)
    const c = isFinite(raw) && raw >= 0 ? Math.min(Math.floor(raw), s.length) : s.length
    const prior = cursorOnly && drafts[key]
    drafts[key] = prior ? Object.assign({}, prior, { cursor: c }) : { text: s, cursor: c }
}

function drop(chat) {
    const key = draftKey(chat)
    delete drafts[key]
    delete histories[key]
}

function getHistory(chat, editMsg = 0) {
    const key = draftKey(chat)
    const msg = Number(editMsg) || 0
    const expected = drafts[key] ? drafts[key].text : ""
    if (msg > 0) {
        const wrap = editHistories[key]
        if (!wrap || wrap.message !== msg || !wrap.history || wrap.history.text !== expected)
            return null
        return wrap.history
    }
    const h = histories[key]
    if (!h || h.text !== expected)
        return null
    return h
}

function setHistory(chat, editMsg, history) {
    const key = draftKey(chat)
    const msg = Number(editMsg) || 0
    if (!history || !Array.isArray(history.ops) || history.ops.length === 0
            || typeof history.text !== "string"
            || !Number.isInteger(history.index) || history.index < 0 || history.index > history.ops.length
            || historyEntryChars(history) > maxHistoryChars) {
        if (msg > 0) {
            if (editHistories[key] && editHistories[key].message === msg)
                delete editHistories[key]
        } else {
            delete histories[key]
        }
        return
    }
    const expected = drafts[key] ? drafts[key].text : ""
    if (history.text !== expected) {
        if (msg > 0) {
            if (editHistories[key] && editHistories[key].message === msg)
                delete editHistories[key]
        } else {
            delete histories[key]
        }
        return
    }
    const entry = {
        ops: history.ops,
        index: history.index,
        text: history.text,
        chars: historyEntryChars(history),
        seq: ++historySerial
    }
    if (msg > 0) {
        const a = aside[key]
        if (!a || a.message !== msg)
            return
        editHistories[key] = { message: msg, history: entry }
        pruneHistories("edit", key)
        return
    }
    histories[key] = entry
    pruneHistories("draft", key)
}

// A disconnect removes the files of every draft; the text stays.
function noteFiles(reply) {
    if (reply.State === "disconnected") {
        Object.assign(removed, attached)
        forgetFiles()
    } else if (reply.View !== undefined && Array.isArray(reply.Items)) {
        const key = draftKey(reply.Chat)
        if (reply.Items.length > 0) {
            attached[key] = true
            delete removed[key]
        } else if (!reply.Editing) {
            delete attached[key]
        }
    }
}

// The files are gone with the helper, which the tab says by itself.
function forgetFiles() {
    attached = Object.create(null)
}

function hasFilesElsewhere(chat) {
    const here = draftKey(chat)
    return Object.keys(attached).some(key => key !== here)
}

// Whether the files of this draft were removed and it has not been said: once.
function takeRemovedFiles(chat) {
    const key = draftKey(chat)
    const was = removed[key] === true
    delete removed[key]
    return was
}

function clearAll() {
    drafts = Object.create(null)
    aside = Object.create(null)
    histories = Object.create(null)
    asideHistories = Object.create(null)
    editHistories = Object.create(null)
    sent = null
    queued = []
    quickActions = Object.create(null)
    pendingQueueQA = Object.create(null)
    replyStyles = Object.create(null)
    replyStyleGens = Object.create(null)
    queueReturns = Object.create(null)
    waiting = Object.create(null)
    shownKey = "new"
    composerKey = "new"
    viewedChat = ""
    viewNo = 0
    carryFrom = ""
    endAside = null
    voiceNotice = ""
    unsaidView = 0
    forgetFiles()
    removed = Object.create(null)
}

// For the tests: a new program, which has no tab on screen either.
function clear() {
    clearAll()
    onScreen = []
    seenRun = ""
}

// Unique across Plasma restarts too, so an old broker reply cannot match a new turn.
function nextToken() {
    tokenSerial += 1
    return "t" + Date.now().toString(36) + "-" + tokenSerial + "-" + Math.floor(Math.random() * 0xffffffff).toString(36)
}

// The callback for a sign-out, which also may answer a chat that is gone.
function signOutSent(received) {
    return function(call) {
        if (!call.isError) {
            try {
                const s = JSON.parse(String(call.value))
                unsaidView = s.State !== "closed" && s.View !== undefined ? Number(s.View) : 0
            } catch (e) {
            }
        }
        received(call)
    }
}

// Recording and clip lengths as mm:ss.
function clock(seconds) {
    const s = Math.max(0, Math.floor(Number(seconds) || 0))
    const two = n => (n < 10 ? "0" : "") + n
    return two(Math.floor(s / 60)) + ":" + two(s % 60)
}

// The unsent texts of the conversations a deletion request has removed.
function dropDeleted(req) {
    if (req.indexOf("chat-delete-all") === 0) {
        if (sent && sent.chat)
            sent = null
        queued = queued.filter(q => !q.chat)
        aside = Object.create(null)
        asideHistories = Object.create(null)
        editHistories = Object.create(null)
        endAside = null
        for (const key of Object.keys(waiting)) {
            if (key)
                delete waiting[key]
        }
        for (const key of Object.keys(queueReturns)) {
            if (/^[0-9a-f]{32}$/.test(key))
                delete queueReturns[key]
        }
        for (const key of Object.keys(histories)) {
            if (/^[0-9a-f]{32}$/.test(key))
                delete histories[key]
        }
        for (const key of Object.keys(drafts)) {
            if (/^[0-9a-f]{32}$/.test(key))
                drop(key)
        }
        for (const key of Object.keys(quickActions)) {
            if (/^[0-9a-f]{32}$/.test(key))
                delete quickActions[key]
        }
        for (const tok of Object.keys(pendingQueueQA)) {
            if (/^[0-9a-f]{32}$/.test(pendingQueueQA[tok].key))
                delete pendingQueueQA[tok]
        }
        for (const key of Object.keys(replyStyles)) {
            if (/^[0-9a-f]{32}$/.test(key))
                clearReplyStyleOn({ replyStyles: replyStyles, replyStyleGens: replyStyleGens }, key)
        }
        return
    }
    try {
        for (const id of JSON.parse(req.slice("chat-delete:".length)).IDs) {
            if (sent && sent.chat === id)
                sent = null
            queued = queued.filter(q => q.chat !== id)
            if (endAside && endAside.chat === id)
                endAside = null
            delete aside[id]
            delete asideHistories[id]
            delete editHistories[id]
            delete waiting[id]
            delete queueReturns[id]
            delete quickActions[id]
            clearReplyStyleOn({ replyStyles: replyStyles, replyStyleGens: replyStyleGens }, id)
            for (const tok of Object.keys(pendingQueueQA)) {
                if (pendingQueueQA[tok].key === id)
                    delete pendingQueueQA[tok]
            }
            drop(String(id))
        }
    } catch (e) {
    }
}

function getQuickAction(chat) {
    const entry = quickActions[draftKey(chat)]
    return entry ? Object.assign({}, entry) : null
}

function selectQuickAction(chat, entry) {
    const key = draftKey(chat)
    if (!entry || !entry.label || !entry.prompt) {
        delete quickActions[key]
        return null
    }
    const next = {
        kind: entry.kind === "custom" ? "custom" : "preset",
        label: String(entry.label),
        prompt: String(entry.prompt),
        pinned: false,
        gen: ++quickActionSerial
    }
    quickActions[key] = next
    return Object.assign({}, next)
}

function toggleQuickActionPin(chat) {
    const key = draftKey(chat)
    const cur = quickActions[key]
    if (!cur)
        return null
    const next = Object.assign({}, cur, { pinned: !cur.pinned, gen: ++quickActionSerial })
    quickActions[key] = next
    return Object.assign({}, next)
}

function clearQuickAction(chat) {
    delete quickActions[draftKey(chat)]
}

function getReplyStyle(chat) {
    const entry = cloneReplyStyleObj(replyStyles[draftKey(chat)])
    return entry ? entry : { Kind: "default" }
}

function getReplyStyleGen(chat) {
    return replyStyleGens[draftKey(chat)] || 0
}

function setReplyStyle(chat, style) {
    const key = draftKey(chat)
    setReplyStyleOn({ replyStyles: replyStyles, replyStyleGens: replyStyleGens }, key, style)
    return getReplyStyle(chat)
}

function applyLoadedReplyStyle(chat, expectedGen, style) {
    const key = draftKey(chat)
    if ((replyStyleGens[key] || 0) !== expectedGen)
        return false
    setReplyStyleOn({ replyStyles: replyStyles, replyStyleGens: replyStyleGens }, key, style)
    return true
}

function clearReplyStyle(chat) {
    setReplyStyle(chat, null)
}

function reconcileQuickActions(templates) {
    if (!Array.isArray(templates))
        return
    const valid = Object.create(null)
    for (let i = 0; i < templates.length; ++i) {
        if (templates[i] && typeof templates[i].Name === "string")
            valid[templates[i].Name] = templates[i].Prompt
    }
    for (const k of Object.keys(quickActions)) {
        const entry = quickActions[k]
        if (!entry || entry.kind !== "custom")
            continue
        if (!Object.prototype.hasOwnProperty.call(valid, entry.label)) {
            delete quickActions[k]
        } else if (entry.prompt !== valid[entry.label]) {
            quickActions[k] = Object.assign({}, entry, { prompt: valid[entry.label], gen: ++quickActionSerial })
        }
    }
}

function applyQuickActionEdit(oldName, newName, newPrompt) {
    for (const k of Object.keys(quickActions)) {
        const entry = quickActions[k]
        if (entry && entry.kind === "custom" && entry.label === oldName) {
            quickActions[k] = Object.assign({}, entry, {
                label: String(newName),
                prompt: String(newPrompt),
                gen: ++quickActionSerial
            })
        }
    }
}

function applyQuickActionDelete(oldName) {
    for (const k of Object.keys(quickActions)) {
        const entry = quickActions[k]
        if (entry && entry.kind === "custom" && entry.label === oldName)
            delete quickActions[k]
    }
}

function setPendingQueueQA(token, key, gen) {
    const tok = String(token || "")
    if (!tok || !key || !(gen > 0))
        return
    pendingQueueQA[tok] = { key: String(key), gen: Number(gen) }
}

function clearPendingQueueQA(token) {
    const tok = String(token || "")
    if (tok)
        delete pendingQueueQA[tok]
}

function settlePendingQueueQA(token, stored) {
    const tok = String(token || "")
    if (!tok || !pendingQueueQA[tok])
        return
    const meta = pendingQueueQA[tok]
    delete pendingQueueQA[tok]
    if (stored)
        settleQuickActionAckOn({ quickActions: quickActions }, meta.key, meta.gen, "")
}

// For a confirmed deletion sent past the queue, which may outlive its panel.
function deletionSent(chat, req) {
    return function(call) {
        if (!call.isError)
            dropDeleted(req)
        // A destroyed panel answers to nothing, not even to "disposed".
        else if (chat && chat.disposed === false)
            chat.tellRefusedDeletion()
        call.destroy()
    }
}

// For a queue: call that may outlive its panel: reconcile acceptance, immediate start,
// or broker refusal without duplicating an already-sent message.
function queueSent(chat, req, errorPrefix, received) {
    return function(call) {
        if (chat && chat.disposed === false) {
            received(call)
            return
        }
        let tok = ""
        try {
            const parsed = JSON.parse(String(req).slice(6))
            tok = parsed && parsed.Token ? String(parsed.Token) : ""
        } catch (e) {
        }
        if (tok) {
            const idx = queued.findIndex(q => q.token === tok)
            if (call && call.isError) {
                // Panel is disposed so no share/secret notice can retry this token.
                delete pendingQueueQA[tok]
                if (idx >= 0) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    // Defer to an already-mounted tab's hydrated settlement so its composer reloads cleanly.
                    if (errorPrefix && errName.indexOf(errorPrefix) === 0 && onScreen.length === 0)
                        applyAbortQueue(tok, false, true)
                }
            } else if (call) {
                try {
                    const s = JSON.parse(String(call.value))
                    if (s && s.Turn && String(s.Turn.Token) === tok && s.Turn.State === "sent") {
                        settlePendingQueueQA(tok, true)
                        if (idx >= 0)
                            applyAbortQueue(tok, false, false)
                    } else if (s && ((Array.isArray(s.Queue) && s.Queue.some(r => r && String(r.Token) === tok))
                            || (s.Turn && String(s.Turn.Token) === tok && s.Turn.State === "opening"))) {
                        settlePendingQueueQA(tok, true)
                        if (idx >= 0) {
                            const q = queued[idx]
                            queued[idx] = Object.assign({}, q, {
                                confirmed: true,
                                orphaned: false,
                                run: s.Run ? String(s.Run) : q.run,
                                chat: (s.Chat && !q.chat) ? String(s.Chat) : q.chat
                            })
                        }
                    } else {
                        delete pendingQueueQA[tok]
                    }
                } catch (e) {
                    delete pendingQueueQA[tok]
                }
            }
        }
        if (call)
            call.destroy()
    }
}

// For a call whose panel is gone. It must not live in the destroyed component.
function release(call) {
    if (call)
        call.destroy()
}
