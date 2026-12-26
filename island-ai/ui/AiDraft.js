.pragma library

// Drafts contain only composer text. A turn owns its backup until it gives it back.
var drafts = Object.create(null)
var aside = Object.create(null)
var sent = null
// Waiting messages queued behind a running answer. Never enter sent.
var queued = []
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

function emptyState() {
    return {
        drafts: Object.create(null),
        aside: Object.create(null),
        sent: null,
        queued: [],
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
        waiting: Object.assign(Object.create(null), st.waiting),
        sent: st.sent ? Object.assign({}, st.sent) : null,
        queued: (st.queued || []).map(q => Object.assign({}, q, {
            names: Array.isArray(q.names) ? q.names.slice() : []
        })),
        queueReturns: Object.assign(Object.create(null), st.queueReturns),
        shownKey: st.shownKey,
        composerKey: st.composerKey,
        viewedChat: st.viewedChat,
        viewNo: st.viewNo,
        carryFrom: st.carryFrom || "",
        endAside: st.endAside ? Object.assign({}, st.endAside) : null
    }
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
        mergeKeyInto(st.queueReturns, from, "new")
        mergeKeyInto(st.drafts, from, "new")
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
    if (composing && st.composerKey === key)
        st.queueReturns[key] = mergeDrafts(st.queueReturns[key], piece)
    else
        st.drafts[key] = mergeDrafts(piece, st.drafts[key])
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
    if (!options.keepDraft && draftEntry && draftEntry.text === text)
        delete next.drafts[slot]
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
    return result(prev, next, composing)
}

function clearQueued(prev, composing = false) {
    const next = cloneState(prev)
    next.queued = []
    return result(prev, next, composing)
}

function beginEdit(prev, chat, message, text) {
    const next = cloneState(prev)
    if (next.endAside && next.endAside.chat === chat)
        next.endAside = null
    const saved = next.aside[chat] || next.drafts[chat] || { text: "", cursor: 0 }
    next.aside[chat] = { message: message, text: saved.text, cursor: saved.cursor }
    next.drafts[chat] = { text: text, cursor: text.length }
    return result(prev, next, false)
}

function restoreAside(st, chat, keepText, sent) {
    const saved = st.aside[chat]
    if (!saved)
        return
    const draft = { text: saved.text, cursor: saved.cursor }
    // After sending, typing belongs after the saved draft. On loss keep the correction first.
    const restored = sent ? mergeDrafts(draft, st.drafts[chat])
        : mergeDrafts(keepText ? st.drafts[chat] : null, draft)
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
    if (turn.state === "refused" && !turn.synthetic && !turn.given && turn.text) {
        if (turn.fromAside && turn.chat && st.aside[turn.chat]) {
            const saved = st.aside[turn.chat]
            const merged = mergeDrafts({ text: turn.text, cursor: turn.cursor },
                saved.text ? { text: saved.text, cursor: saved.cursor } : null)
            st.aside[turn.chat] = { message: saved.message, text: merged.text, cursor: merged.cursor }
        } else {
            st.drafts[turn.key] = mergeDrafts({ text: turn.text, cursor: turn.cursor }, draft)
        }
    }
    if (draft && draft.returned === turn.token) {
        if (turn.state === "sent")
            delete st.drafts[turn.key]
        else
            st.drafts[turn.key] = { text: draft.text, cursor: draft.cursor }
    }
    if (turn.edits && turn.state === "sent")
        restoreAside(st, turn.chat, false, true)
    else if (turn.edits && turn.state === "refused" && turn.chat && targetChat !== turn.chat)
        restoreAside(st, turn.chat, true, false)
    mergeKeyInto(st.queueReturns, turn.key, to)
    mergeKeyInto(st.drafts, turn.key, to)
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
        t.given = true
    }
}

function takeBack(st) {
    const t = st.sent
    const draft = t && st.drafts[t.key]
    if (draft && draft.returned === t.token) {
        delete st.drafts[t.key]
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
        next.sent = { token: token, chat: chat, key: key, view: next.viewNo, text: text,
                      cursor: Math.min(rawCursor, text.length), after: after || 0,
                      edits: edits, fromAside: fromAside, given: false, synthetic: !!options.synthetic,
                      itemIds: Array.isArray(options.itemIds) ? options.itemIds.slice() : [] }
        // The turn owns this text until settlement. The earlier draft stays aside.
        if (!options.synthetic) {
            if (fromAside) {
                if (asideEntry.text === text)
                    next.aside[chat] = { message: asideEntry.message, text: "", cursor: 0 }
            } else if (draftEntry && draftEntry.text === text) {
                delete next.drafts[chat || "new"]
            }
        }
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
    const extra = { shouldScroll: false, refusal: null, viewChanged: false, ignored: false, startedQueued: null }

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
    settle(next, composing, hasView ? chat : next.viewedChat)

    if (req === "logout" || s.State === "disconnected") {
        next.queued = []
    } else {
        if (typeof s.Run === "string" && s.Run.length > 0)
            recoverQueuedInto(next, q => q.run && q.run !== s.Run, composing)
        if (hasView && prev.viewedChat === "" && chat !== "") {
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && (!next.queued[i].view || next.queued[i].view === view))
                    next.queued[i].chat = chat
            }
        } else if (assignedChat) {
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && (!next.queued[i].view || !assignedView || next.queued[i].view === assignedView))
                    next.queued[i].chat = assignedChat
            }
        } else if (s.Turn && s.Turn.State === "sent" && s.Live) {
            const turnTok = String(s.Turn.Token || "")
            for (let i = 0; i < next.queued.length; ++i) {
                if (next.queued[i].chat === "" && turnTok && next.queued[i].after === turnTok)
                    next.queued[i].chat = String(s.Live)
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
        if (ret && ret.text)
            next.drafts[key] = mergeDrafts(ret, next.drafts[key])
    }
    next.queueReturns = Object.create(null)
    return result(prev, next, false)
}

function exportState() {
    return { drafts: drafts, aside: aside, sent: sent, queued: queued, queueReturns: queueReturns, waiting: waiting,
             shownKey: shownKey, composerKey: composerKey, viewedChat: viewedChat, viewNo: viewNo,
             carryFrom: carryFrom, endAside: endAside }
}

// Every transition works on a copy, so its result can be kept as it is.
function apply(res) {
    const st = res.state
    drafts = st.drafts
    aside = st.aside
    sent = st.sent
    queued = st.queued || []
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
    if (s.length === 0) {
        drop(key)
        return
    }
    const raw = Number(cursor)
    const c = isFinite(raw) && raw >= 0 ? Math.min(Math.floor(raw), s.length) : s.length
    const prior = cursorOnly && drafts[key]
    drafts[key] = prior ? Object.assign({}, prior, { cursor: c }) : { text: s, cursor: c }
}

function drop(chat) {
    delete drafts[draftKey(chat)]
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
    sent = null
    queued = []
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
        endAside = null
        for (const key of Object.keys(waiting)) {
            if (key)
                delete waiting[key]
        }
        for (const key of Object.keys(queueReturns)) {
            if (/^[0-9a-f]{32}$/.test(key))
                delete queueReturns[key]
        }
        for (const key of Object.keys(drafts)) {
            if (/^[0-9a-f]{32}$/.test(key))
                drop(key)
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
            delete waiting[id]
            delete queueReturns[id]
            drop(String(id))
        }
    } catch (e) {
    }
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
            if (idx >= 0) {
                if (call && call.isError) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    // Defer to an already-mounted tab's hydrated settlement so its composer reloads cleanly.
                    if (errorPrefix && errName.indexOf(errorPrefix) === 0 && onScreen.length === 0)
                        applyAbortQueue(tok, false, true)
                } else if (call) {
                    try {
                        const s = JSON.parse(String(call.value))
                        if (s && s.Turn && String(s.Turn.Token) === tok && s.Turn.State === "sent") {
                            applyAbortQueue(tok, false, false)
                        } else if (s && ((Array.isArray(s.Queue) && s.Queue.some(r => r && String(r.Token) === tok))
                                || (s.Turn && String(s.Turn.Token) === tok && s.Turn.State === "opening"))) {
                            const q = queued[idx]
                            queued[idx] = Object.assign({}, q, {
                                confirmed: true,
                                orphaned: false,
                                run: s.Run ? String(s.Run) : q.run,
                                chat: (s.Chat && !q.chat) ? String(s.Chat) : q.chat
                            })
                        }
                    } catch (e) {
                    }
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
