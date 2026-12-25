.pragma library

// Typed text that no reply has proven sent, by conversation: a stored chat ID,
// "new", or "turn:<token>" while a turn from a new conversation is unsettled.
var drafts = Object.create(null)
// The unsettled turn, at most one: { token, chat, key, view, text, to,
// deferredClear, deferredRelease }. chat is "" for a new conversation, key is
// where its draft is and view the View it was sent from. The deferred flags say
// that a reply has reported it sent, or not sent.
// lost: the helper that had it is gone, and the page of the conversation lostChat,
// the turn's own, will tell; after is the number of the last message there when it
// was sent.
var sent = null
// The draft of the conversation on screen, and the one the composer writes.
// They differ only while an input method is composing.
var shownKey = "new"
var composerKey = "new"
var viewedChat = ""
var viewNo = 0
// The conversation whose draft goes to the new one once the composer lets go of it.
var carryFrom = ""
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
        sent: null,
        shownKey: "new",
        composerKey: "new",
        viewedChat: "",
        viewNo: 0,
        carryFrom: ""
    }
}

function cloneState(st) {
    const map = Object.create(null)
    for (const k in st.drafts)
        map[k] = { text: st.drafts[k].text, cursor: st.drafts[k].cursor }
    return {
        drafts: map,
        sent: st.sent ? Object.assign({}, st.sent) : null,
        shownKey: st.shownKey,
        composerKey: st.composerKey,
        viewedChat: st.viewedChat,
        viewNo: st.viewNo,
        carryFrom: st.carryFrom || ""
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
        return { text: older.text, cursor: older.cursor }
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
        mergeKeyInto(st.drafts, from, "new")
        if (onItsWay)
            pending.key = "new"
    }
}

// Applies the outcome of the turn to the drafts. Not while the composer holds
// one of them: it would write its old text back over the result.
function settle(st, composing) {
    const turn = st.sent
    if (!turn || !(turn.deferredClear || turn.deferredRelease))
        return
    const to = turn.chat === "" ? (turn.to || "new") : turn.key
    if (composing && (st.composerKey === turn.key || st.composerKey === to))
        return
    // An edited draft is a new text and stays.
    if (turn.deferredClear && textAt(st, turn.key) === turn.text)
        delete st.drafts[turn.key]
    mergeKeyInto(st.drafts, turn.key, to)
    st.sent = null
}

function screenKey(st) {
    if (st.viewedChat)
        return st.viewedChat
    const turn = st.sent
    // A lost turn of a new conversation waits on the new page, whatever its View.
    const waitingHere = turn && turn.chat === "" && !turn.deferredClear && !turn.deferredRelease
        && (turn.view === st.viewNo || turn.lost && turn.lostChat === "")
    return waitingHere ? turn.key : "new"
}

// Every transition ends here: the composer follows the screen unless an input method holds it.
function result(prev, next, composing) {
    next.shownKey = screenKey(next)
    if (!composing)
        next.composerKey = next.shownKey
    return {
        state: next,
        shownKey: next.shownKey,
        composerKey: next.composerKey,
        loadComposer: !composing && (next.composerKey !== prev.composerKey
            || textAt(next, next.composerKey) !== textAt(prev, prev.composerKey))
    }
}

// Whether this turn may go again: it was not taken, and that is not applied yet.
function canResend(st, token) {
    return Boolean(st.sent) && st.sent.deferredRelease && st.sent.token === String(token)
}

// Records the turn before any reply. Does nothing while another one is unsettled.
function beginTurn(prev, token, text, chatId, after) {
    const next = cloneState(prev)
    // Another message goes while a lost one still waits for its page: that one
    // stays a draft.
    if (next.sent && next.sent.lost && !canResend(next, token)) {
        mergeKeyInto(next.drafts, next.sent.key, next.sent.chat === "" ? "new" : next.sent.key)
        next.sent = null
    }
    if (canResend(next, token)) {
        next.sent.deferredRelease = false
    } else if (!next.sent) {
        const chat = chatId ? String(chatId) : ""
        const key = chat || "turn:" + token
        // A new conversation has no ID yet, so its text goes by the token.
        if (chat === "") {
            mergeKeyInto(next.drafts, "new", key)
            if (next.composerKey === "new")
                next.composerKey = key
        }
        next.sent = {
            token: String(token),
            chat: chat,
            key: key,
            view: next.viewNo,
            text: String(text),
            to: "",
            after: Number(after) || 0,
            lost: false,
            lostChat: "",
            deferredClear: false,
            deferredRelease: false
        }
    }
    // The text only changes its key, so the composer is left as it is.
    return result(prev, next, true)
}

// An error of the helper's own on D-Bus: the broker did not take the turn.
function abortTurn(prev, composing) {
    const next = cloneState(prev)
    if (next.sent)
        next.sent.deferredRelease = true
    settle(next, composing)
    return result(prev, next, composing)
}

// The helper is gone and no reply will say what became of the turn.
function loseTurn(prev, composing) {
    const next = cloneState(prev)
    const turn = next.sent
    if (turn && !turn.lost && !turn.deferredClear && !turn.deferredRelease) {
        turn.lost = true
        // Not the page on screen: another may have been opened while it waited. A
        // first message gets its ID in the reply that says it was sent.
        turn.lostChat = turn.chat
    }
    return result(prev, next, composing)
}

// The page has been read: the lost message stands in it, or it does not.
function settleLost(prev, stored, composing) {
    const next = cloneState(prev)
    const turn = next.sent
    if (turn && turn.lost) {
        turn.lost = false
        if (stored) {
            turn.deferredClear = true
            turn.to = turn.chat === "" ? turn.lostChat : turn.key
        } else {
            turn.deferredRelease = true
        }
    }
    settle(next, composing)
    return result(prev, next, composing)
}

function lostTurn() {
    return sent && sent.lost && !sent.deferredClear && !sent.deferredRelease ? sent : null
}

// Pure transition deciding every draft movement from one broker reply.
function resolveDraftReply(prev, reply, req, firstReply, composing) {
    const next = cloneState(prev)
    const s = reply || {}
    const hasView = s.View !== undefined && s.View !== null
    const view = hasView ? Number(s.View) : prev.viewNo
    const chat = s.Chat ? String(s.Chat) : (hasView ? "" : prev.viewedChat)
    const extra = { shouldScroll: false, refusal: null, viewChanged: false, ignored: false }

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

    const turn = next.sent
    if (turn && !turn.deferredClear && !turn.deferredRelease) {
        const mine = Boolean(s.Turn) && String(s.Turn.Token) === turn.token
        if (mine) // a helper that has it is there after all
            turn.lost = false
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
                turn.deferredClear = true
                extra.shouldScroll = onView
                if (onView)
                    extra.refusal = ""
            } else {
                turn.deferredRelease = true
                if (onView)
                    extra.refusal = s.Turn.Reason && s.Turn.Reason !== "cancelled" ? String(s.Turn.Reason) : ""
            }
        } else if (!mine && !turn.lost) {
            // Calls are answered in order: a reply that does not name the turn proves it was not taken.
            turn.deferredRelease = true
        }
    }
    settle(next, composing)

    const from = prev.viewedChat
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
    settle(next, false)
    if (next.carryFrom && next.viewedChat === "")
        carry(next, next.carryFrom)
    next.carryFrom = ""
    return result(prev, next, false)
}

function exportState() {
    return { drafts: drafts, sent: sent, shownKey: shownKey, composerKey: composerKey,
             viewedChat: viewedChat, viewNo: viewNo, carryFrom: carryFrom }
}

// Every transition works on a copy, so its result can be kept as it is.
function apply(res) {
    const st = res.state
    drafts = st.drafts
    sent = st.sent
    shownKey = st.shownKey
    composerKey = st.composerKey
    viewedChat = st.viewedChat
    viewNo = st.viewNo
    carryFrom = st.carryFrom
    return res
}

function mayResend(token) {
    return canResend(exportState(), token)
}

function applyBeginTurn(token, text, chatId, after) {
    return apply(beginTurn(exportState(), token, text, chatId, after))
}

function applyLoseTurn(composing) {
    return apply(loseTurn(exportState(), composing))
}

function applySettleLost(stored, composing) {
    return apply(settleLost(exportState(), stored, composing))
}

function applyAbortTurn(composing) {
    return apply(abortTurn(exportState(), composing))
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

function set(chat, text, cursor) {
    const key = draftKey(chat)
    const s = typeof text === "string" ? text : ""
    if (s.length === 0) {
        drop(key)
        return
    }
    const raw = Number(cursor)
    const c = isFinite(raw) && raw >= 0 ? Math.min(Math.floor(raw), s.length) : s.length
    drafts[key] = { text: s, cursor: c }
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
        } else {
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
    sent = null
    shownKey = "new"
    composerKey = "new"
    viewedChat = ""
    viewNo = 0
    carryFrom = ""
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
        for (const key of Object.keys(drafts)) {
            if (/^[0-9a-f]{32}$/.test(key))
                drop(key)
        }
        return
    }
    try {
        for (const id of JSON.parse(req.slice("chat-delete:".length)).IDs)
            drop(String(id))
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

// For a call whose panel is gone. It must not live in the destroyed component.
function release(call) {
    if (call)
        call.destroy()
}
