import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtTest
import "AiDraft.js" as AiDraft

Item {
    id: scene
    width: 560
    height: 420

    property var sentRequests: []
    property var queuedReplies: []
    property bool holdReplies: false
    property var heldCallbacks: []
    property int destroyedReplies: 0
    property int destroyedChats: 0
    property int postDestroySignals: 0
    property bool unloaded: false

    Loader {
        id: loader
        width: 520
        height: 350
    }

    Component {
        id: replyObj
        QtObject {
            property bool isError: false
            property var value: ""
            property var error: ({ name: "" })
            Component.onDestruction: scene.destroyedReplies += 1
        }
    }

    Component {
        id: chatSentinel
        QtObject {
            Component.onDestruction: scene.destroyedChats += 1
        }
    }

    function flushHeldReplies() {
        const list = scene.heldCallbacks.slice()
        scene.heldCallbacks = []
        for (let i = 0; i < list.length; ++i)
            list[i]()
    }

    // What the broker last said, for a poll that no test scripted: a live answer is
    // polled on its own, whenever the machine gets to it, and an empty reply is invalid.
    property var lastState: null
    // Only a page is remembered: a row of the history has a State of its own, inside.
    function remember(value) {
        try {
            const s = JSON.parse(String(value))
            if (s && typeof s.State === "string" && typeof s.Used === "number")
                lastState = s
        } catch (e) {
        }
    }
    function unchanged(req) {
        const at = /(\d+:\d+)$/.exec(req)
        if (!lastState || !at || req.indexOf("poll:") !== 0)
            return undefined
        return { value: JSON.stringify(Object.assign({}, lastState,
            { Next: at[1], More: false, Blocks: null, Delta: "", Rejected: null, Items: undefined })) }
    }

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sentRequests.push(req)
            let queued = scene.queuedReplies.shift()
            if (queued === undefined)
                queued = scene.unchanged(req)
            const next = queued && typeof queued.fn === "function" ? queued.fn(req) : queued
            const reply = replyObj.createObject(scene, {
                isError: Boolean(next && next.isError),
                value: next ? next.value : "",
                error: next && next.error !== undefined ? next.error : ({ name: "" })
            })
            const deliver = function() {
                if (!reply.isError)
                    scene.remember(reply.value)
                if (reply.isError)
                    reject(reply)
                else
                    resolve(reply)
            }
            if (scene.holdReplies)
                scene.heldCallbacks.push(deliver)
            else
                Qt.callLater(deliver)
        }
    })

    TestCase {
        name: "ComposerDraft"
        when: windowShown

        function init() {
            AiDraft.clear()
            scene.unloaded = false
            scene.holdReplies = false
            scene.heldCallbacks = []
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.lastState = null
            scene.destroyedReplies = 0
            scene.destroyedChats = 0
            scene.postDestroySignals = 0
        }

        function cleanup() {
            scene.unloaded = true
            scene.holdReplies = false
            scene.heldCallbacks = []
            loader.setSource("")
            AiDraft.clear()
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.unloaded = false
        }

        function loadChat(transportOn) {
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: Boolean(transportOn),
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            wait(20)
            return loader.item
        }

        function findByName(node, target, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node.objectName === target)
                return node
            if (node.contentItem) {
                const hit = findByName(node.contentItem, target, seen)
                if (hit)
                    return hit
            }
            if (node.footerItem) {
                const hit = findByName(node.footerItem, target, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findByName(node.data[i], target, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findByName(node.children[i], target, seen)
                if (hit)
                    return hit
            }
            return null
        }

        function findComposer(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node instanceof TextEdit && !node.readOnly)
                return node
            if (node.contentItem) {
                const hit = findComposer(node.contentItem, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findComposer(node.data[i], seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findComposer(node.children[i], seen)
                if (hit)
                    return hit
            }
            return null
        }

        function findTimers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (node instanceof T.ScrollBar)
                return out
            if (node instanceof Timer)
                out.push(node)
            if (node.contentItem)
                findTimers(node.contentItem, out, seen)
            if (node.footerItem)
                findTimers(node.footerItem, out, seen)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findTimers(node.data[i], out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findTimers(node.children[i], out, seen)
            return out
        }

        function pollPage(state, used) {
            return JSON.stringify({
                State: state,
                Model: "fixture",
                Used: used,
                Next: "0:0",
                More: false,
                Blocks: null,
                Delta: ""
            })
        }

        function editingState() {
            const st = AiDraft.resolveDraftReply(AiDraft.emptyState(), { View: 1, Chat: "a" }, "poll", true, false).state
            st.drafts.a = { text: "draft", cursor: 2 }
            return AiDraft.beginEdit(st, "a", 2, "old").state
        }

        function test_edit_switch_and_cancel() {
            const first = editingState()
            first.drafts.a.text = "half"
            const st = AiDraft.beginEdit(first, "a", 7, "next").state
            compare(first.aside.a.message, 2)
            compare(st.aside.a, { message: 7, text: "draft", cursor: 2 })
            compare(st.drafts.a, { text: "next", cursor: 4 })
            compare(AiDraft.endEdit(st, "a", false).state.drafts.a, { text: "draft", cursor: 2 })
            compare(AiDraft.endEdit(st, "a", true).state.drafts.a.text, "next\n\ndraft")
        }

        function test_edit_turn_data() {
            return ["question", "refused", "lost", "waiting", "sent"].map(tag => ({tag: tag}))
        }

        function test_edit_turn(d) {
            let st = AiDraft.beginTurn(editingState(), "t", "old", "a").state
            verify(!st.drafts.a)
            compare(st.aside.a.text, "draft")
            compare(st.sent.edits, 2)
            if (d.tag === "question") {
                st = AiDraft.abortTurn(st, false, true).state
                compare(st.sent.edits, 2)
                st = AiDraft.abortTurn(st, false).state
            } else if (d.tag === "lost" || d.tag === "waiting") {
                st = AiDraft.loseTurn(st, false).state
                if (d.tag === "waiting") {
                    st = AiDraft.resolveDraftReply(st, { View: 2, Chat: "b" }, "poll", false, false).state
                    st = AiDraft.beginTurn(st, "b", "other", "b").state
                    compare(st.waiting.a.edits, 2)
                    st = AiDraft.abortTurn(st, false).state
                    st = AiDraft.resolveDraftReply(st, { View: 3, Chat: "a" }, "poll", false, false).state
                }
                st = AiDraft.settleLost(st, false, false).state
            } else {
                st = AiDraft.resolveDraftReply(st, { View: 1, Chat: "a", Turn: { Token: "t", State: d.tag } }, "turn:", false, false).state
            }
            compare(st.sent, null)
            if (d.tag === "sent") {
                verify(!st.aside.a)
                compare(st.drafts.a, { text: "draft", cursor: 2 })
            } else {
                compare(st.aside.a.message, 2)
                compare(st.drafts.a.text, "old")
            }
        }

        function test_delete_open_turn_data() {
            return ["chat-delete:", "chat-delete-all"].map(tag => ({tag: tag}))
        }

        function test_delete_open_turn(d) {
            const id = "a".repeat(32)
            AiDraft.applyBeginTurn("t", "gone", id)
            AiDraft.dropDeleted(d.tag + JSON.stringify({IDs: [id]}))
            compare(AiDraft.sent, null)
            AiDraft.apply(AiDraft.beginEdit(AiDraft.exportState(), id, 2, "gone"))
            AiDraft.dropDeleted(d.tag + JSON.stringify({IDs: [id]}))
            verify(!AiDraft.aside[id])
            verify(!AiDraft.get(id).text)
        }

        function test_edit_leaving() {
            const st = editingState()
            for (const verb of ["chat-open:b", "chat-new", "chat-carry"]) {
                const left = AiDraft.resolveDraftReply(st, {View: 2, Chat: verb === "chat-open:b" ? "b" : ""}, verb, false, false).state
                compare(Object.keys(left.aside), [])
                compare(left.drafts.a.text, "draft")
                compare(AiDraft.textAt(left, left.composerKey), "")
            }
            const closed = AiDraft.resolveDraftReply(st, {State: "closed"}, "logout", false, false).state
            compare(Object.keys(closed.aside), [])
            compare(Object.keys(closed.drafts), [])
        }

        function test_edit_composing_preserves_aside() {
            // Leaving a conversation while an IME composes must not clobber the aside draft.
            let res = AiDraft.resolveDraftReply(editingState(), { View: 2, Chat: "b" }, "chat-open:b", false, true)
            compare(res.composerKey, "a")
            compare(res.loadComposer, false)
            // IME finishes typing in the old composer before switching.
            res.state.drafts.a = { text: "old ime", cursor: 7 }
            const done = AiDraft.finishComposing(res.state)
            compare(done.composerKey, "b")
            compare(done.state.drafts.a, { text: "draft", cursor: 2 })
            compare(Object.keys(done.state.aside), [])

            // Ending an edit on helper loss while composing keeps the committed word above the aside draft.
            let lost = AiDraft.endEdit(editingState(), "a", true, true)
            compare(lost.loadComposer, false)
            lost.state.drafts.a = { text: "old ime", cursor: 7 }
            const merged = AiDraft.finishComposing(lost.state)
            compare(merged.loadComposer, true)
            compare(merged.state.drafts.a.text, "old ime\n\ndraft")
            compare(Object.keys(merged.state.aside), [])
        }

        function test_edit_refused_after_leaving_restores_aside() {
            let st = AiDraft.beginTurn(editingState(), "t", "old", "a").state
            st = AiDraft.resolveDraftReply(st, { View: 2, Chat: "b", Turn: { Token: "t", State: "opening" } }, "chat-open:b", false, false).state
            compare(st.aside.a.text, "draft")
            st = AiDraft.resolveDraftReply(st, { View: 2, Chat: "b", Turn: { Token: "t", State: "refused", Reason: "start" } }, "poll", false, false).state
            compare(st.sent, null)
            compare(Object.keys(st.aside), [])
            compare(st.drafts.a.text, "old\n\ndraft")
        }

        function test_edit_sent_lost_reply_returns_draft_once() {
            for (const typed of [false, true]) {
                let st = AiDraft.beginTurn(editingState(), "t", "old", "a").state
                if (typed)
                    st.drafts.a = { text: "after", cursor: 5 }
                st = AiDraft.loseTurn(st, false).state
                compare(st.sent.state, "lost")
                compare(st.aside.a.text, "draft")
                // Settling while composing waits; finishing restores aside exactly once.
                st = AiDraft.settleLost(st, true, true).state
                compare(st.aside.a.text, "draft")
                const done = AiDraft.finishComposing(st)
                compare(done.state.sent, null)
                compare(Object.keys(done.state.aside), [])
                compare(done.state.drafts.a.text, typed ? "draft\n\nafter" : "draft")
            }
        }

        function test_edit_synthetic_and_note_files() {
            const st = AiDraft.beginTurn(editingState(), "t", "Tiếp tục", "a", 0, { synthetic: true }).state
            compare(st.sent.edits, 0)
            AiDraft.clear()
            AiDraft.noteFiles({ View: 1, Chat: "a", Items: [{ ID: "1" }] })
            verify(AiDraft.hasFilesElsewhere("b"))
            // Files put aside by the broker during editing still belong to chat "a".
            AiDraft.noteFiles({ View: 1, Chat: "a", Items: [], Editing: { Message: 2, Files: false } })
            verify(AiDraft.hasFilesElsewhere("b"))
            AiDraft.noteFiles({ View: 1, Chat: "a", Items: [] })
            verify(!AiDraft.hasFilesElsewhere("b"))
        }

        function test_refused_non_edit_turn_returns_to_aside() {
            // A second copy that does not know of the edit yet sends its draft without Edits:
            // the correction stays in drafts, and refusal puts the non-edit text back in aside.
            let st = editingState()
            st.drafts.a = { text: "câu sửa", cursor: 7 }
            let res = AiDraft.beginTurn(st, "t-b", "draft", "a", 0, { edits: 0 })
            st = res.state
            compare(st.sent.edits, 0)
            compare(st.sent.text, "draft")
            compare(st.drafts.a, { text: "câu sửa", cursor: 7 })
            compare(st.aside.a, { message: 2, text: "", cursor: 0 })
            compare(res.loadComposer, false)

            res = AiDraft.abortTurn(st, false)
            st = res.state
            compare(st.sent, null)
            compare(st.drafts.a, { text: "câu sửa", cursor: 7 })
            compare(st.aside.a, { message: 2, text: "draft", cursor: 2 })

            // If aside already held different text, refusal merges instead of dropping either.
            let st2 = editingState()
            st2.drafts.a = { text: "câu sửa", cursor: 7 }
            st2 = AiDraft.beginTurn(st2, "t-b2", "khác", "a", 0, { edits: 0 }).state
            compare(st2.aside.a.text, "draft")
            st2 = AiDraft.abortTurn(st2, false).state
            compare(st2.drafts.a, { text: "câu sửa", cursor: 7 })
            compare(st2.aside.a.text, "khác\n\ndraft")

            // Even with an empty correction and a lost turn, giveBack must not write non-edit text into drafts.
            let st3 = editingState()
            delete st3.drafts.a
            st3 = AiDraft.beginTurn(st3, "t-b3", "draft", "a", 0, { edits: 0 }).state
            st3 = AiDraft.loseTurn(st3, false).state
            verify(!st3.drafts.a)
            st3 = AiDraft.settleLost(st3, false, false).state
            verify(!st3.drafts.a)
            compare(st3.aside.a, { message: 2, text: "draft", cursor: 2 })
        }

        function test_begin_turn_from_aside_flag() {
            // C-1a: edits === 0 with aside present, but sent text came from drafts[chat] (not aside):
            // fromAside must be false so drafts[chat] clears and typing during the turn stays in drafts[chat].
            let st = editingState()
            st.drafts.a = { text: "sửa", cursor: 3 }
            let res = AiDraft.beginTurn(st, "t-draft", "sửa", "a", 0, { edits: 0 })
            st = res.state
            compare(st.sent.fromAside, false, "text matching drafts[chat] (not aside) must not set fromAside")
            compare(res.loadComposer, true)
            verify(!st.drafts.a, "drafts[chat] must clear when sent text came from drafts[chat]")
            compare(st.aside.a, { message: 2, text: "draft", cursor: 2 })

            // Typing while open goes to drafts[chat]; after sent + endEdit -> typed text then aside draft.
            st.drafts.a = { text: " VIET THEM", cursor: 10 }
            st = AiDraft.resolveDraftReply(st, { View: 1, Chat: "a", Turn: { Token: "t-draft", State: "sent" } }, "turn:", false, false).state
            compare(st.sent, null)
            compare(st.drafts.a.text, " VIET THEM")
            st = AiDraft.endEdit(st, "a", true, false).state
            compare(st.drafts.a.text, " VIET THEM\n\ndraft")

            // On lost turn with empty drafts[chat], giveBack returns "sửa" because fromAside is false.
            let lostSt = editingState()
            lostSt.drafts.a = { text: "sửa", cursor: 3 }
            lostSt = AiDraft.beginTurn(lostSt, "t-lost", "sửa", "a", 0, { edits: 0 }).state
            compare(lostSt.sent.fromAside, false)
            lostSt = AiDraft.loseTurn(lostSt, false).state
            compare(lostSt.drafts.a.text, "sửa")
            compare(lostSt.sent.given, true)

            // On refusal with typed text, settle merges into drafts[chat] (not aside).
            let refSt = editingState()
            refSt.drafts.a = { text: "sửa", cursor: 3 }
            refSt = AiDraft.beginTurn(refSt, "t-ref", "sửa", "a", 0, { edits: 0 }).state
            refSt.drafts.a = { text: " thêm", cursor: 5 }
            refSt = AiDraft.abortTurn(refSt, false).state
            compare(refSt.drafts.a.text, "sửa\n\n thêm")
            compare(refSt.aside.a.text, "draft")

            // When text really came from aside (aside.text === text OR drafts[chat].text !== text):
            // fromAside is true across refused, question, sent, lost0, lost1 (tst_ZSix test_e_pure).
            const checkAsideCase = (own, sentText, end) => {
                let s = AiDraft.resolveDraftReply(AiDraft.emptyState(), { View: 1, Chat: "x" }, "poll", true, false).state
                if (own)
                    s.drafts.x = { text: own, cursor: 1 }
                s = AiDraft.beginEdit(s, "x", 2, "sửa").state
                s = AiDraft.beginTurn(s, "t1", sentText, "x", 0, { edits: 0 }).state
                compare(s.sent.fromAside, true, JSON.stringify([own, sentText, end]))
                compare(s.drafts.x.text, "sửa")
                if (end === "refused") {
                    s = AiDraft.abortTurn(s, false, false).state
                } else if (end === "question") {
                    s = AiDraft.abortTurn(s, false, true).state
                    s = AiDraft.abortTurn(s, false, false).state
                } else if (end === "sent" || end === "rrefused") {
                    s = AiDraft.resolveDraftReply(s, { View: 1, Chat: "x", Turn: { Token: "t1", State: end === "sent" ? "sent" : "refused" } }, "poll:", false, false).state
                } else {
                    s = AiDraft.loseTurn(s, false, true).state
                    s = AiDraft.settleLost(s, end === "lost1", false).state
                }
                compare(s.sent, null)
                compare(s.drafts.x.text, "sửa")
                const restored = AiDraft.endEdit(s, "x", true, false).state
                verify(restored.drafts.x.text.indexOf("sửa") !== -1)
                if (end !== "sent" && end !== "lost1")
                    verify(restored.drafts.x.text.indexOf(sentText) !== -1, JSON.stringify([own, sentText, end, restored.drafts.x]))
                if (own && own !== sentText)
                    verify(restored.drafts.x.text.indexOf(own) !== -1, JSON.stringify([own, sentText, end, restored.drafts.x]))
            }
            for (const e of ["refused", "question", "sent", "rrefused", "lost0", "lost1"]) {
                checkAsideCase("own", "own", e)
                checkAsideCase("own two", "own", e)
                checkAsideCase("", "own", e)
                checkAsideCase("sửa", "sửa", e)
            }

            // Stale send whose text does not match drafts[chat] must not wipe drafts[chat].
            let stale = AiDraft.resolveDraftReply(AiDraft.emptyState(), { View: 1, Chat: "a" }, "poll", true, false).state
            stale.drafts.a = { text: "nháp", cursor: 4 }
            stale = AiDraft.beginTurn(stale, "t-stale", "câu sửa", "a", 0, { edits: 2 }).state
            compare(stale.drafts.a.text, "nháp")
            stale = AiDraft.abortTurn(stale, false).state
            compare(stale.drafts.a.text, "câu sửa\n\nnháp")
        }

        function test_draft_survives_reload() {
            let chat = loadChat(false)
            let composer = findComposer(chat, [])
            verify(composer !== null)

            // AiDraft stores drafts per conversation ("new" before an ID exists).
            compare(AiDraft.get("new").text, "")
            compare(AiDraft.get("new").cursor, 0)
            compare(typeof AiDraft.clearAll, "function")

            composer.text = "Xin chào"
            composer.cursorPosition = 3
            compare(AiDraft.get("new").text, "Xin chào")
            compare(AiDraft.get("new").cursor, 3)

            // Destroy and recreate: draft text and cursor return without stealing focus or opening popups.
            scene.forceActiveFocus()
            loader.setSource("")
            wait(20)
            chat = loadChat(false)
            composer = findComposer(chat, [])
            verify(composer !== null)
            compare(composer.text, "Xin chào", "draft text must survive TrialChat reload")
            compare(composer.cursorPosition, 3, "draft cursor must survive TrialChat reload")
            compare(composer.activeFocus, false, "restoring draft must not move focus")
            const overlay = T.Overlay.overlay
            verify(overlay === null || overlay.children.filter(c => c.visible).length === 0,
                "restoring draft must not open a popup")

            // Refused send keeps the draft.
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Xin chào", "refused send must keep composer text")
            compare(AiDraft.get("new").text, "Xin chào", "refused send must keep AiDraft text")
            compare(AiDraft.get("new").cursor, 3, "refused send must keep AiDraft cursor")

            // Malformed send reply keeps the draft.
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: "not-json" }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Xin chào", "malformed send must keep composer text")
            compare(AiDraft.get(chat.currentDraftKey()).text, "Xin chào", "malformed send must keep AiDraft text")
            compare(AiDraft.get(chat.currentDraftKey()).cursor, 3, "malformed send must keep AiDraft cursor")
            compare(AiDraft.get("new").text, "", "unconfirmed turn stays under its token key")

            // Nothing more is sent until a good reply has settled that turn.
            chat.phase = "ready"
            scene.sentRequests = []
            chat.submit()
            compare(scene.sentRequests.length, 0, "Send must wait for the unsettled turn")
            const settling = JSON.stringify({ State: "ready", Model: "fixture", Used: 0, View: 1, Access: "open", Next: "0:0", More: false })
            scene.queuedReplies = [{ isError: false, value: settling }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(AiDraft.get("new").text, "Xin chào", "a turn the broker does not name was not sent")

            // Failed send (ServiceUnknown) keeps the draft.
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "Xin chào", "failed send must keep composer text")
            compare(AiDraft.get(chat.currentDraftKey()).text, "Xin chào", "failed send must keep AiDraft text")
            compare(AiDraft.get(chat.currentDraftKey()).cursor, 3, "failed send must keep AiDraft cursor")
            compare(AiDraft.get("new").text, "", "unconfirmed turn stays under its token key")
            scene.queuedReplies = [{ isError: false, value: settling }]
            chat.reconnect()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            compare(composer.text, "Xin chào")

            // Accepted send (Turn.State "sent" for its own Token) clears draft and reload stays empty.
            chat.phase = "ready"
            chat.used = 0
            scene.queuedReplies = [{ fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1, Turn: { Token: tok, State: "sent" } }) }
            } }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "", "accepted send must clear composer")
            compare(AiDraft.get("new").text, "", "accepted send must clear AiDraft text")
            compare(AiDraft.get("new").cursor, 0, "accepted send must clear AiDraft cursor")
            loader.setSource("")
            chat = loadChat(false)
            composer = findComposer(chat, [])
            compare(composer.text, "")
            compare(composer.cursorPosition, 0)

            // Logout clears draft and reload stays empty.
            composer.text = "Bản nháp trước đăng xuất"
            composer.cursorPosition = 5
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 1 }) }]
            chat.dispatch("logout")
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "", "logout must clear composer")
            compare(AiDraft.get("new").text, "", "logout must clear AiDraft text")
            compare(AiDraft.get("new").cursor, 0, "logout must clear AiDraft cursor")
            loader.setSource("")
            chat = loadChat(false)
            composer = findComposer(chat, [])
            compare(composer.text, "")

            // Poll reporting closed session clears draft and reload stays empty.
            composer.text = "Bản nháp khi đóng phiên"
            composer.cursorPosition = 4
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.queuedReplies = [{ isError: false, value: pollPage("closed", 1) }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(composer.text, "", "closed poll must clear composer")
            compare(AiDraft.get("new").text, "", "closed poll must clear AiDraft text")
            compare(AiDraft.get("new").cursor, 0, "closed poll must clear AiDraft cursor")
            loader.setSource("")
            chat = loadChat(false)
            composer = findComposer(chat, [])
            compare(composer.text, "")
        }

        // The tab can go away between sending and the answer. What was sent must not come back as a draft.
        function test_sent_text_does_not_return_as_draft_data() {
            return [
                { tag: "accepted", turnState: "sent", edit: "", left: "" },
                { tag: "not accepted", turnState: "refused", edit: "", left: "Đã gửi" },
                { tag: "changed since", turnState: "sent", edit: "Câu mới", left: "Câu mới" }
            ]
        }

        function test_sent_text_does_not_return_as_draft(data) {
            for (const how of ["destroyed", "hidden"]) {
                let chat = loadChat(false)
                chat.transportEnabled = true
                chat.phase = "ready"
                chat.used = 1
                findComposer(chat, []).text = "Đã gửi"
                let sentTok = ""
                const makeTurnReply = function() {
                    return data.turnState === "refused"
                        ? { Token: sentTok, State: "refused", Reason: "history" }
                        : { Token: sentTok, State: "sent" }
                }
                scene.holdReplies = true
                scene.queuedReplies = [
                    { fn: function(req) {
                        sentTok = JSON.parse(req.slice(5)).Token
                        return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 2, Turn: makeTurnReply() }) }
                    } },
                    { fn: function() {
                        return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 2, Next: "0:0", More: false, Blocks: null, Delta: "", Turn: makeTurnReply() }) }
                    } }
                ]
                chat.submit()
                compare(scene.heldCallbacks.length, 1)
                if (how === "destroyed") {
                    loader.setSource("")
                    scene.flushHeldReplies()
                    chat = loadChat(false)
                } else {
                    chat.transportEnabled = false
                    scene.flushHeldReplies()
                }
                const composer = findComposer(chat, [])
                compare(composer.text, "Đã gửi")
                if (data.edit)
                    composer.text = data.edit
                chat.transportEnabled = true
                if (!chat.pending)
                    chat.pollNow()
                scene.flushHeldReplies()
                compare(composer.text, data.left, how)
                compare(AiDraft.get("new").text, data.left, how)
                chat.transportEnabled = false
                scene.heldCallbacks = []
            }
        }

        // Leaving the tab must not undo a sign-out, nor keep what was typed before it.
        function test_logout_survives_leaving_the_tab_data() {
            return [{ tag: "destroyed" }, { tag: "hidden" }]
        }

        function test_logout_survives_leaving_the_tab(data) {
            for (const first of ["poll", "none"]) {
                scene.sentRequests = []
                scene.heldCallbacks = []
                const chat = loadChat(false)
                chat.transportEnabled = true
                chat.phase = "ready"
                findComposer(chat, []).text = "Riêng tư"
                scene.holdReplies = true
                if (first === "poll")
                    chat.pollNow()
                chat.enqueue("logout")
                compare(AiDraft.get("new").text, "", first)
                if (data.tag === "destroyed")
                    loader.setSource("")
                else
                    chat.transportEnabled = false
                compare(scene.sentRequests.filter(r => r === "logout").length, 1, first)
            }
        }

        // A refused message was not sent, whatever the count of a later session says.
        function test_refused_text_stays_a_draft() {
            const chat = loadChat(false)
            chat.transportEnabled = true
            chat.phase = "ready"
            const composer = findComposer(chat, [])
            composer.text = "Chưa gửi"
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } },
                { isError: false, value: pollPage("ready", 1) }
            ]
            chat.submit()
            scene.flushHeldReplies()
            if (!chat.pending)
                chat.pollNow()
            scene.flushHeldReplies()
            compare(chat.used, 1)
            compare(composer.text, "Chưa gửi")
        }

        function test_keypad_enter_sends_data() {
            return [
                { tag: "return", key: Qt.Key_Return },
                { tag: "enter", key: Qt.Key_Enter }
            ]
        }

        function test_keypad_enter_sends(data) {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            chat.phase = "ready"
            chat.transportEnabled = true
            composer.text = "Gửi " + data.tag
            composer.cursorPosition = composer.text.length
            composer.forceActiveFocus()
            scene.queuedReplies = [{ fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1, Turn: { Token: tok, State: "sent" } }) }
            } }]
            keyClick(data.key)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1, data.tag + " must send exactly once")
            verify(scene.sentRequests[0].indexOf("turn:") === 0, "submit must send turn:")
            const sentPayload = JSON.parse(scene.sentRequests[0].slice(5))
            compare(sentPayload.Text, "Gửi " + data.tag)
            compare(sentPayload.Items, [])
            compare(sentPayload.Confirm, false)
            compare(sentPayload.Chat, "")
            verify(typeof sentPayload.Token === "string" && sentPayload.Token.length > 0)
            compare(chat.phase, "streaming")
            compare(composer.text, "")
            compare(AiDraft.get("new").text, "")
        }

        function test_enter_while_answering_adds_nothing() {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            chat.phase = "streaming"
            chat.transportEnabled = true
            composer.forceActiveFocus()
            for (const key of [Qt.Key_Return, Qt.Key_Enter])
                keyClick(key)
            compare(composer.text, "")
            compare(scene.sentRequests.filter(r => r.indexOf("poll:") !== 0).length, 0)
        }

        function test_shift_enter_adds_line_data() {
            return [
                { tag: "return", key: Qt.Key_Return },
                { tag: "enter", key: Qt.Key_Enter }
            ]
        }

        function test_shift_enter_adds_line(data) {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            chat.phase = "ready"
            chat.transportEnabled = true
            composer.text = "AB"
            composer.cursorPosition = 1
            composer.forceActiveFocus()
            keyClick(data.key, Qt.ShiftModifier)
            wait(20)
            compare(scene.sentRequests.length, 0, "Shift+" + data.tag + " must not send")
            compare(composer.text, "A\nB", "Shift+" + data.tag + " must insert a newline at the cursor")
            compare(composer.cursorPosition, 2)
        }

        Component {
            id: synchronousInput
            QtObject {
                property bool inputMethodComposing: true
                property string preeditText: "đâu"
            }
        }

        function test_enter_during_ime_commits_and_sends_once_data() {
            return [
                { tag: "return-preedit-first", key: Qt.Key_Return, order: "preedit-first" },
                { tag: "enter-preedit-first", key: Qt.Key_Enter, order: "preedit-first" },
                { tag: "return-composing-first", key: Qt.Key_Return, order: "composing-first" },
                { tag: "return-already-emptied", key: Qt.Key_Return, order: "already-emptied" }
            ]
        }

        function test_enter_during_ime_commits_and_sends_once(data) {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            chat.phase = "ready"
            chat.transportEnabled = true
            composer.forceActiveFocus()
            verify(typeof composer.handleEnter === "function", "composer must expose shared handleEnter(event)")

            const want = "Bây giờ là mấy giờ, ở đâu"
            composer.text = "Bây giờ là mấy giờ, ở "
            composer.cursorPosition = composer.text.length
            const ime = synchronousInput.createObject(chat)
            chat.composerInput = ime
            chat.commitInput = () => {
                if (data.order === "already-emptied")
                    ime.preeditText = ""
                verify(chat.sendWanted.length > 0, "Enter during IME must arm sendWanted like pressSend")
                compare(scene.sentRequests.length, 0, "must wait until composition ends before sending")
                composer.text = want
                composer.cursorPosition = want.length
                if (data.order === "preedit-first") {
                    ime.preeditText = ""
                    compare(scene.sentRequests.length, 0, "must still wait while composing is true")
                }
                ime.inputMethodComposing = false
                ime.preeditText = ""
            }
            scene.queuedReplies = [{ fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1, Turn: { Token: tok, State: "sent" } }) }
            } }]

            const ev = { key: data.key, modifiers: 0, accepted: false, isAutoRepeat: false }
            composer.handleEnter(ev)
            compare(ev.accepted, true, "Enter during IME must accept " + data.tag + " so no newline is inserted")
            compare(ime.inputMethodComposing, false)
            compare(chat.sendWanted, "")

            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1, "one Enter during IME must send exactly once")
            const sentPayload = JSON.parse(scene.sentRequests[0].slice(5))
            compare(sentPayload.Text, want)
            compare(composer.text, "", "composer must be empty after the send")
            compare(AiDraft.get("new").text, "", "draft must be empty after the send")
        }

        function test_enter_during_ime_guards() {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            chat.phase = "ready"
            chat.transportEnabled = true
            composer.text = "Đang "
            composer.cursorPosition = composer.text.length
            chat.preedit = "gõ"
            compare(chat.composing, true)

            // A synchronous commit leaves the newline to TextEdit.
            chat.commitInput = () => {
                composer.insert(composer.cursorPosition, chat.preedit)
                chat.preedit = ""
            }
            let ev = { key: Qt.Key_Return, modifiers: Qt.ShiftModifier, accepted: true, isAutoRepeat: false }
            composer.handleEnter(ev)
            compare(ev.accepted, false, "Shift+Enter while composing must stay unaccepted")
            compare(chat.sendWanted, "")

            compare(composer.text, "Đang gõ")
            composer.text = "Đang "
            chat.preedit = "gõ"
            // Auto-repeat is swallowed and does not send.
            ev = { key: Qt.Key_Return, modifiers: 0, accepted: false, isAutoRepeat: true }
            composer.handleEnter(ev)
            compare(ev.accepted, true, "auto-repeat Enter while composing must be accepted")
            compare(chat.sendWanted, "")

            // Open @ mention popup leaves Enter unaccepted and does not send.
            chat.mentionOpen = true
            ev = { key: Qt.Key_Return, modifiers: 0, accepted: true, isAutoRepeat: false }
            composer.handleEnter(ev)
            compare(ev.accepted, false, "Enter while composing with open @ list must stay unaccepted")
            compare(chat.sendWanted, "")
            chat.mentionOpen = false

            // Inactive tab swallows Enter and does not send.
            chat.visible = false
            ev = { key: Qt.Key_Return, modifiers: 0, accepted: false, isAutoRepeat: false }
            composer.handleEnter(ev)
            compare(ev.accepted, true, "Enter on inactive tab must be accepted")
            compare(chat.sendWanted, "")
            chat.visible = true

            composer.text = "Đang gõ"
            chat.preedit = ""
            compare(chat.composing, false)
            wait(20)
            compare(scene.sentRequests.filter(r => r.indexOf("turn:") === 0).length, 0)
        }

        function test_long_blank_margins() {
            const chat = loadChat(false)
            compare(chat.trimBlankLines("\u00a0\n chữ \n\u00a0"), " chữ ")
            const margin = "\n\r".repeat(32000)
            compare(chat.trimBlankLines(margin + "\n a\r\nb" + margin), " a\r\nb")
        }

        function test_blank_lines_trimmed_on_send_data() {
            return [
                { tag: "trailing-blank-line", input: "Bây giờ là mấy giờ, ở đâu\n", want: "Bây giờ là mấy giờ, ở đâu" },
                { tag: "leading-and-trailing-blank-lines", input: "\n  \n\t\nXin chào\n  \n\n", want: "Xin chào" },
                { tag: "inner-breaks-kept", input: "\nDòng 1\n\nDòng 2\r\n  \r\n", want: "Dòng 1\n\nDòng 2" },
                { tag: "indentation-kept", input: "\n  a\n  b\n", want: "  a\n  b" }
            ]
        }

        function test_blank_lines_trimmed_on_send(data) {
            const chat = loadChat(false)
            const composer = findComposer(chat, [])
            verify(composer !== null)
            chat.phase = "ready"
            chat.transportEnabled = true
            composer.text = data.input
            composer.cursorPosition = data.input.length
            composer.forceActiveFocus()
            scene.queuedReplies = [{ fn: function(req) {
                const tok = JSON.parse(req.slice(5)).Token
                return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1, Turn: { Token: tok, State: "sent" } }) }
            } }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            compare(scene.sentRequests.length, 1)
            const sentPayload = JSON.parse(scene.sentRequests[0].slice(5))
            compare(sentPayload.Text, data.want)
            compare(composer.text, "", "composer must be empty after trimmed send")
            compare(AiDraft.get("new").text, "", "draft must be cleared after trimmed send")
        }

        function test_stop_cancels_answer() {
            const chat = loadChat(false)
            const send = findByName(chat, "aiSend", [], false)
            verify(send !== null)
            chat.phase = "streaming"
            chat.used = 1
            chat.transportEnabled = true
            wait(20)

            // Footer must no longer warn that Stop ends the session (Ask Review and Auto).
            let noticeText = findByName(chat, "aiTopNoticeText", [], [])
            verify(noticeText !== null)
            verify(noticeText.text.indexOf("Dừng sẽ kết thúc phiên thử.") === -1,
                "streaming notice must not say Stop ends the session, got: " + noticeText.text)
            chat.autoDemo = true
            wait(20)
            verify(noticeText.text.indexOf("Dừng sẽ kết thúc phiên thử.") === -1,
                "streaming Auto notice must not say Stop ends the session, got: " + noticeText.text)

            // Clicking ■ dispatches cancel once per answer, also after a double click while still streaming.
            // The heartbeat of the streaming answer goes out when the machine gets to it.
            const verbs = () => scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 1 }) }]
            mouseClick(send)
            tryCompare(chat, "pending", false, 2000)
            compare(verbs(), ["cancel"], "■ must dispatch cancel")
            compare(send.enabled, false, "■ must stay disabled after cancel until answer leaves streaming")
            mouseClick(send)
            chat.requestStop()
            compare(chat.enqueue("cancel"), false, "duplicate cancel for the same answer must be refused")
            compare(verbs(), ["cancel"], "double click on ■ must send cancel only once")

            // Next answer allows cancel again.
            chat.phase = "ready"
            chat.used = 1
            chat.phase = "streaming"
            chat.used = 2
            wait(20)
            compare(send.enabled, true, "■ must re-enable for the next streaming answer")
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "ready", Model: "fixture", Used: 2 }) }]
            mouseClick(send)
            tryCompare(chat, "pending", false, 2000)
            compare(verbs(), ["cancel", "cancel"])

            // Double-click while a poll is pending queues cancel once and sends it immediately after the poll.
            chat.phase = "streaming"
            chat.used = 3
            // Nothing out and no heartbeat owed: the poll below is the one waited behind.
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            scene.sentRequests = []
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: pollPage("streaming", 3) },
                { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 3 }) }
            ]
            chat.pollNow()
            mouseClick(send)
            mouseClick(send)
            chat.requestStop()
            compare(scene.sentRequests.length, 1, "only the poll should be sent so far")
            scene.flushHeldReplies()
            compare(scene.sentRequests.length, 2, "cancel must be sent immediately after the pending poll")
            compare(scene.sentRequests[0], "poll:edit:0:0")
            compare(scene.sentRequests[1], "cancel")
            scene.flushHeldReplies()
            compare(chat.pending, false)
            compare(send.enabled, false)
            compare(scene.sentRequests.length, 2, "cancel must not be sent twice")
        }

        function test_queue_keeps_user_action_while_polling() {
            const chat = loadChat(false)
            verify(typeof chat.enqueue === "function", "TrialChat must expose enqueue(request)")
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: false, value: pollPage("ready", 1) },
                { isError: false, value: JSON.stringify({ State: "ready", Model: "fixture", Used: 1 }) }
            ]
            chat.pollNow()
            compare(chat.pending, true)
            compare(chat.enqueue("poll:0:0"), false, "polls must never enter the queue")
            compare(chat.enqueue("detach:a"), true, "user action during pending poll must be queued")
            compare(scene.sentRequests.length, 1)
            compare(scene.sentRequests[0], "poll:edit:0:0")

            scene.flushHeldReplies()
            compare(scene.sentRequests.length, 2, "queued action must be sent right after the poll reply")
            compare(scene.sentRequests[1], "detach:a")
            scene.flushHeldReplies()
            compare(chat.pending, false)
            compare(scene.sentRequests.length, 2, "queued action must be sent exactly once")
        }

        function test_queue_fifo_cap_and_find_replace() {
            const chat = loadChat(false)
            verify(typeof chat.enqueue === "function")
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.holdReplies = true
            scene.queuedReplies = [{ isError: false, value: pollPage("ready", 1) }]
            for (let k = 0; k < 8; ++k)
                scene.queuedReplies.push({ isError: false, value: JSON.stringify({ State: "ready", Model: "fixture", Used: 1 }) })

            chat.pollNow()
            compare(chat.enqueue("detach:1"), true)
            compare(chat.enqueue("find:a"), true)
            compare(chat.enqueue("detach:2"), true)
            compare(chat.enqueue("detach:3"), true)
            compare(chat.enqueue("detach:4"), true)
            compare(chat.enqueue("detach:5"), true)
            compare(chat.enqueue("detach:6"), true)
            compare(chat.enqueue("detach:7"), true)
            compare(chat.enqueue("detach:8"), false, "9th queued request must be refused")
            compare(chat.enqueue("find:ab"), true, "newer find: must replace queued find: even at cap 8")
            compare(chat.enqueue("find:abc"), true, "newer find: must replace again")

            for (let step = 0; step < 9; ++step)
                scene.flushHeldReplies()

            compare(chat.pending, false)
            compare(scene.sentRequests, [
                "poll:edit:0:0",
                "detach:1",
                "find:abc",
                "detach:2",
                "detach:3",
                "detach:4",
                "detach:5",
                "detach:6",
                "detach:7"
            ])
        }

        function test_queue_drains_on_error_and_clears_on_lifecycle() {
            // (a) Recoverable error (InvalidTurn) still drains queued action once.
            let chat = loadChat(false)
            verify(typeof chat.enqueue === "function")
            chat.phase = "ready"
            chat.transportEnabled = true
            scene.holdReplies = true
            scene.queuedReplies = [
                { isError: true, value: "", error: { name: "com.macosglass.IslandAI1.Error.InvalidTurn" } },
                { isError: false, value: JSON.stringify({ State: "ready", Model: "fixture", Used: 1 }) }
            ]
            chat.dispatch("send:bad")
            compare(chat.enqueue("detach:after-err"), true)
            scene.flushHeldReplies()
            compare(scene.sentRequests, ["send:bad", "detach:after-err"])
            scene.flushHeldReplies()
            compare(chat.pending, false)
            compare(scene.sentRequests.length, 2)

            // (b) Logout clears queued actions after it.
            scene.sentRequests = []
            scene.queuedReplies = [
                { isError: false, value: pollPage("ready", 1) },
                { isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 1 }) }
            ]
            chat.pollNow()
            compare(chat.enqueue("logout"), true)
            compare(chat.enqueue("detach:after-logout"), true)
            scene.flushHeldReplies()
            compare(scene.sentRequests, ["poll:edit:0:0", "logout"])
            scene.flushHeldReplies()
            compare(chat.phase, "closed")
            compare(chat.pending, false)
            compare(scene.sentRequests.length, 2, "queue must be emptied on logout")

            // (c) Closed poll clears queued actions.
            scene.sentRequests = []
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: pollPage("closed", 1) }]
            chat.pollNow()
            compare(chat.enqueue("detach:after-closed"), true)
            scene.flushHeldReplies()
            compare(chat.phase, "closed")
            compare(chat.pending, false)
            compare(scene.sentRequests, ["poll:edit:0:0"], "queue must be emptied on closed")

            // (d) Malformed reply (failure) clears queued actions.
            scene.sentRequests = []
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: "broken" }]
            chat.pollNow()
            compare(chat.enqueue("detach:after-malformed"), true)
            scene.flushHeldReplies()
            compare(chat.phase, "failed")
            compare(chat.pending, false)
            compare(scene.sentRequests, ["poll:edit:0:0"], "queue must be emptied on failure")

            // (e) Transport error (ServiceUnknown) clears queued actions.
            scene.sentRequests = []
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: true, value: "", error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" } }]
            chat.pollNow()
            compare(chat.enqueue("detach:after-disconnect"), true)
            scene.flushHeldReplies()
            compare(chat.phase, "offline")
            compare(chat.pending, false)
            compare(scene.sentRequests, ["poll:edit:0:0"], "queue must be emptied on disconnect")

            // (f) Transport becoming inactive clears queued actions.
            scene.sentRequests = []
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: pollPage("ready", 1) }]
            chat.pollNow()
            compare(chat.enqueue("detach:while-inactive"), true)
            chat.transportEnabled = false
            scene.flushHeldReplies()
            chat.transportEnabled = true
            compare(chat.pending, false)
            compare(scene.sentRequests, ["poll:edit:0:0"], "queue must be emptied when transport becomes inactive")

            // (g) Destruction while reply and queued action are pending: callback touches nothing.
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject/)
            scene.sentRequests = []
            scene.destroyedChats = 0
            scene.postDestroySignals = 0
            chat = loadChat(false)
            chatSentinel.createObject(chat)
            chat.pendingChanged.connect(function() { if (scene.unloaded) scene.postDestroySignals += 1 })
            chat.phaseChanged.connect(function() { if (scene.unloaded) scene.postDestroySignals += 1 })
            chat.transportEnabled = true
            chat.phase = "ready"
            scene.queuedReplies = [{ isError: false, value: pollPage("ready", 1) }]
            chat.pollNow()
            compare(chat.enqueue("detach:after-destroy"), true)
            scene.unloaded = true
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            scene.flushHeldReplies()
            wait(20)
            scene.unloaded = false
            compare(scene.postDestroySignals, 0, "no callback may touch destroyed TrialChat")
            compare(scene.sentRequests, ["poll:edit:0:0"])
        }

        // Qt TestCase cannot hold an input method mid-word, so the transitions are driven here.
        function test_a_draft_carried_while_a_word_is_composed_goes_along_after_it() {
            const before = { drafts: { a: { text: "xin ch", cursor: 6 } }, sent: null, shownKey: "a", composerKey: "a",
                             viewedChat: "a", viewNo: 1 }
            const carried = AiDraft.resolveDraftReply(before, { View: 2, Chat: "", Carried: true }, "chat-carry", false, true)
            compare(carried.composerKey, "a", "the field is left to the input method")
            compare(carried.loadComposer, false)
            // The word is committed into the field it was typed in.
            carried.state.drafts.a = { text: "xin chào", cursor: 8 }
            const done = AiDraft.finishComposing(carried.state)
            compare(done.state.drafts["new"], { text: "xin chào", cursor: 8 })
            compare(done.state.drafts.a, undefined)
            compare(done.composerKey, "new")
            compare(done.loadComposer, true)
            const again = AiDraft.finishComposing(done.state)
            compare(again.state.drafts["new"], { text: "xin chào", cursor: 8 }, "carried once")
        }

        function test_no_idle_timers() {
            const chat = loadChat(false)
            chat.phase = "ready"
            wait(50)
            const timers = findTimers(chat, [], [])
            for (let i = 0; i < timers.length; ++i)
                verify(!timers[i].running, "no timer may run while idle: " + timers[i].objectName)
        }

        function focusComposerForKeys(chat) {
            const composer = findComposer(chat, [])
            verify(composer !== null, "composer must exist")
            if (Window.window)
                Window.window.requestActivate()
            composer.forceActiveFocus()
            tryCompare(composer, "activeFocus", true, 500)
            return composer
        }

        function nonPollRequests() {
            return scene.sentRequests.filter(r => r.indexOf("poll:") !== 0)
        }

        function visualLineY(composer, pos) {
            return composer.positionToRectangle(pos).y
        }

        function sameVisualLine(composer, a, b) {
            return Math.abs(visualLineY(composer, a) - visualLineY(composer, b)) < 1
        }

        function visualLines(composer) {
            const lines = []
            for (let p = 0; p <= composer.length; ++p) {
                const y = visualLineY(composer, p)
                if (lines.length === 0 || Math.abs(y - lines[lines.length - 1].y) >= 1)
                    lines.push({ y: y, start: p, end: p })
                else
                    lines[lines.length - 1].end = p
            }
            for (let i = 0; i < lines.length; ++i)
                lines[i].mid = Math.floor((lines[i].start + lines[i].end) / 2)
            return lines
        }

        function typeKeys(text) {
            for (let i = 0; i < text.length; ++i)
                keyClick(text.charAt(i))
        }

        function test_arrow_undo_redo_single_line() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            chat.phase = "ready"
            chat.transportEnabled = true
            const composer = focusComposerForKeys(chat)

            // Build two distinct native Qt undo units via non-contiguous real typing.
            typeKeys("beta")
            compare(composer.text, "beta")
            verify(composer.canUndo, "typing must create a native Qt undo unit")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            compare(composer.text, "alpha beta")
            verify(composer.canUndo)
            compare(composer.canRedo, false)
            waitForPolish(chat)
            compare(visualLines(composer).length, 1, "expected a single visual line")

            // Plain Up from middle of the single line undoes the latest unit.
            composer.cursorPosition = 5
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "Up on single line must undo latest typing unit")
            compare(AiDraft.get("new").text, "beta", "draft store must reflect undo")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)
            compare(composer.activeFocus, true)

            // Plain Up from end of the single line undoes the first unit.
            composer.cursorPosition = composer.length
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "second Up must undo earlier typing unit")
            compare(AiDraft.get("new").text, "")
            compare(composer.canUndo, false)
            compare(composer.canRedo, true)

            // Extra Up when nothing left to undo is a safe no-op.
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            compare(composer.canRedo, true)

            // Plain Down redoes step by step back to the latest draft.
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", "Down on single line must redo first unit")
            compare(AiDraft.get("new").text, "beta", "draft store must reflect redo")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            composer.cursorPosition = 2
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "second Down must redo latest unit")
            compare(AiDraft.get("new").text, "alpha beta")
            compare(composer.canRedo, false)

            // Extra Down when nothing left to redo is a safe no-op.
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta")
            compare(composer.canUndo, true)
            compare(nonPollRequests(), [], "arrow undo/redo must not dispatch requests")
        }

        function test_arrow_undo_redo_multiline_boundaries_and_interior_data() {
            return [{ tag: "up-undo" }, { tag: "down-redo" }]
        }

        function test_arrow_undo_redo_multiline_boundaries_and_interior(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            chat.phase = "ready"
            chat.transportEnabled = true
            const composer = focusComposerForKeys(chat)

            composer.text = "line1\nline2\nline3"
            composer.cursorPosition = 0
            typeKeys("A")
            composer.cursorPosition = composer.length
            typeKeys("Z")
            compare(composer.text, "Aline1\nline2\nline3Z")
            verify(composer.canUndo)
            waitForPolish(chat)

            let lines = visualLines(composer)
            compare(lines.length, 3, "expected 3 visual lines")

            if (data.tag === "up-undo") {
                // Up on last line navigates to middle line without undoing.
                composer.cursorPosition = lines[2].mid
                keyClick(Qt.Key_Up)
                compare(composer.text, "Aline1\nline2\nline3Z", "Up on last line must navigate, not undo")
                verify(sameVisualLine(composer, composer.cursorPosition, lines[1].mid), "Up from line 3 must move to line 2")

                // Up on interior line navigates to first line without undoing.
                keyClick(Qt.Key_Up)
                compare(composer.text, "Aline1\nline2\nline3Z", "Up on middle line must navigate, not undo")
                verify(sameVisualLine(composer, composer.cursorPosition, lines[0].mid), "Up from line 2 must move to line 1")

                // Up on first visual line triggers undo.
                keyClick(Qt.Key_Up)
                compare(composer.text, "Aline1\nline2\nline3", "Up on first visual line must undo")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
            } else {
                composer.undo()
                compare(composer.text, "Aline1\nline2\nline3")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
                waitForPolish(chat)
                lines = visualLines(composer)
                compare(lines.length, 3)

                // Down on first line navigates to middle line without redoing.
                composer.cursorPosition = lines[0].mid
                keyClick(Qt.Key_Down)
                compare(composer.text, "Aline1\nline2\nline3", "Down on first line must navigate, not redo")
                verify(sameVisualLine(composer, composer.cursorPosition, lines[1].mid), "Down from line 1 must move to line 2")

                // Down on interior line navigates to last line without redoing.
                keyClick(Qt.Key_Down)
                compare(composer.text, "Aline1\nline2\nline3", "Down on middle line must navigate, not redo")
                verify(sameVisualLine(composer, composer.cursorPosition, lines[2].mid), "Down from line 2 must move to line 3")

                // Down on last visual line triggers redo.
                keyClick(Qt.Key_Down)
                compare(composer.text, "Aline1\nline2\nline3Z", "Down on last visual line must redo")
                compare(composer.canRedo, false)
            }
            compare(nonPollRequests(), [])
        }

        function test_arrow_undo_redo_soft_wrap_data() {
            return [{ tag: "up-undo" }, { tag: "down-redo" }]
        }

        function test_arrow_undo_redo_soft_wrap(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            chat.phase = "ready"
            chat.transportEnabled = true
            const composer = focusComposerForKeys(chat)

            const words = []
            for (let i = 1; i <= 40; ++i)
                words.push("word" + i)
            composer.text = words.join(" ")
            composer.cursorPosition = 0
            typeKeys("lead ")
            const midText = composer.text
            composer.cursorPosition = composer.length
            typeKeys(" tail")
            const fullText = composer.text
            compare(fullText.indexOf("\n"), -1, "soft-wrap fixture must contain no hard newlines")
            verify(composer.canUndo)
            waitForPolish(chat)

            let lines = visualLines(composer)
            verify(lines.length >= 3, "fixture must soft-wrap to at least 3 visual lines, got " + lines.length)

            if (data.tag === "up-undo") {
                // Interior soft-wrapped visual line keeps Up cursor navigation.
                composer.cursorPosition = lines[1].mid
                let yBefore = visualLineY(composer, composer.cursorPosition)
                keyClick(Qt.Key_Up)
                compare(composer.text, fullText, "Up on interior soft-wrapped line must not undo")
                verify(visualLineY(composer, composer.cursorPosition) < yBefore - 1, "Up on interior soft-wrapped line must move up")

                // Last soft-wrapped visual line keeps Up cursor navigation.
                composer.cursorPosition = lines[lines.length - 1].mid
                yBefore = visualLineY(composer, composer.cursorPosition)
                keyClick(Qt.Key_Up)
                compare(composer.text, fullText, "Up on last soft-wrapped line must navigate, not undo")
                verify(visualLineY(composer, composer.cursorPosition) < yBefore - 1, "Up on last soft-wrapped line must move up")

                // First soft-wrapped visual line triggers undo.
                composer.cursorPosition = lines[0].mid
                keyClick(Qt.Key_Up)
                compare(composer.text, midText, "Up on first soft-wrapped visual line must undo")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
            } else {
                composer.undo()
                compare(composer.text, midText)
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
                waitForPolish(chat)
                lines = visualLines(composer)
                verify(lines.length >= 3)

                // First soft-wrapped visual line keeps Down cursor navigation.
                composer.cursorPosition = lines[0].mid
                let yBefore = visualLineY(composer, composer.cursorPosition)
                keyClick(Qt.Key_Down)
                compare(composer.text, midText, "Down on first soft-wrapped line must navigate, not redo")
                verify(visualLineY(composer, composer.cursorPosition) > yBefore + 1, "Down on first soft-wrapped line must move down")

                // Interior soft-wrapped visual line keeps Down cursor navigation.
                composer.cursorPosition = lines[1].mid
                yBefore = visualLineY(composer, composer.cursorPosition)
                keyClick(Qt.Key_Down)
                compare(composer.text, midText, "Down on interior soft-wrapped line must navigate, not redo")
                verify(visualLineY(composer, composer.cursorPosition) > yBefore + 1, "Down on interior soft-wrapped line must move down")

                // Last soft-wrapped visual line triggers redo.
                composer.cursorPosition = lines[lines.length - 1].mid
                keyClick(Qt.Key_Down)
                compare(composer.text, fullText, "Down on last soft-wrapped visual line must redo")
                compare(composer.canRedo, false)
            }
            compare(nonPollRequests(), [])
        }

        function test_modified_arrows_do_not_undo_or_redo() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            chat.phase = "ready"
            chat.transportEnabled = true
            const composer = focusComposerForKeys(chat)

            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            composer.undo()
            compare(composer.text, "beta")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            const mods = [Qt.ShiftModifier, Qt.ControlModifier, Qt.AltModifier, Qt.MetaModifier]
            for (let i = 0; i < mods.length; ++i) {
                const mod = mods[i]
                composer.deselect()
                composer.cursorPosition = composer.length
                keyClick(Qt.Key_Up, mod)
                compare(composer.text, "beta", "Up with modifier " + mod + " must not undo")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)

                composer.deselect()
                composer.cursorPosition = 0
                keyClick(Qt.Key_Down, mod)
                compare(composer.text, "beta", "Down with modifier " + mod + " must not redo")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
            }

            // Shift+Up / Shift+Down still select across lines without undoing/redoing.
            composer.text = "row1\nrow2"
            composer.cursorPosition = 0
            typeKeys("x")
            composer.cursorPosition = composer.length
            typeKeys("y")
            composer.undo()
            compare(composer.text, "xrow1\nrow2")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)
            waitForPolish(chat)

            composer.deselect()
            composer.cursorPosition = composer.length
            keyClick(Qt.Key_Up, Qt.ShiftModifier)
            compare(composer.text, "xrow1\nrow2")
            verify(composer.selectedText.length > 0, "Shift+Up must retain text selection")

            composer.deselect()
            composer.cursorPosition = 0
            keyClick(Qt.Key_Down, Qt.ShiftModifier)
            compare(composer.text, "xrow1\nrow2")
            verify(composer.selectedText.length > 0, "Shift+Down must retain text selection")
            compare(nonPollRequests(), [])
        }

        function test_arrow_undo_redo_noop_and_no_side_effects() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    CanEdit: true,
                    Next: "1:0",
                    More: false,
                    Blocks: [{ ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Sent earlier", Message: 2, Editable: true }],
                    Delta: ""
                })
            }]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.serverCanEdit, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            scene.sentRequests = []

            // Empty composer with an editable sent message: Up/Down are no-ops, never open edit mode.
            const composer = focusComposerForKeys(chat)
            compare(composer.text, "")
            compare(composer.canUndo, false)
            compare(composer.canRedo, false)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            wait(20)
            compare(composer.text, "")
            compare(chat.editingActive, false, "Up on empty composer must not edit a sent message")
            compare(nonPollRequests(), [], "Up/Down no-op must not send requests")

            // Programmatically loaded text (.text =) has no undo unit: Up/Down are no-ops.
            composer.text = "loaded"
            composer.cursorPosition = 3
            compare(composer.canUndo, false)
            compare(composer.canRedo, false)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Down)
            compare(composer.text, "loaded")
            compare(composer.activeFocus, true)
            compare(nonPollRequests(), [])

            // While streaming with queue mode active, Up/Down undo/redo draft only without queueing or cancelling.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "streaming",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Live: chatId,
                    Access: "open",
                    CanQueue: true,
                    Turn: { Token: "live-tok", State: "sent" },
                    Next: "1:0",
                    More: false,
                    Blocks: null,
                    Delta: ""
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming" && chat.canQueueMode, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            scene.sentRequests = []

            composer.text = ""
            typeKeys("queued draft")
            verify(composer.canUndo)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up while streaming must undo draft text")
            keyClick(Qt.Key_Down)
            compare(composer.text, "queued draft", "Down while streaming must redo draft text")
            wait(20)
            compare(nonPollRequests(), [], "Up/Down while streaming must not queue, send, cancel, or edit")

            // Read-only composer must not undo even if text was typed before locking.
            chat.phase = "ready"
            chat.setChatAccess("ended")
            compare(composer.readOnly, true)
            keyClick(Qt.Key_Up)
            compare(composer.text, "queued draft", "Up on read-only composer must not alter text")
            compare(nonPollRequests(), [])
        }

        function test_arrow_undo_redo_draft_isolation() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idA = "a".repeat(32)
            const idB = "b".repeat(32)
            const viewPage = (view, cid) => ({
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            })

            // Start in chat A and type a draft with real undo history.
            scene.queuedReplies = [viewPage(1, idA)]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === idA && chat.hasHydrated, 2000)

            const composer = focusComposerForKeys(chat)
            typeKeys("draft A")
            compare(composer.text, "draft A")
            verify(composer.canUndo)

            // Switch to empty chat B: Up must not undo into chat A's draft.
            scene.queuedReplies = [viewPage(2, idB), viewPage(2, idB)]
            chat.openChat(idB)
            tryVerify(() => !chat.pending && chat.viewedChat === idB && chat.hasHydrated, 2000)
            compare(composer.text, "")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in chat B must not pull chat A's draft")
            compare(AiDraft.get(idA).text, "draft A", "chat A draft must remain untouched")

            // Switch back to chat A, type and undo to empty (canRedo === true), then switch to empty chat B.
            scene.queuedReplies = [viewPage(3, idA), viewPage(3, idA)]
            chat.openChat(idA)
            tryVerify(() => !chat.pending && chat.viewedChat === idA && chat.hasHydrated, 2000)
            compare(composer.text, "draft A")
            composer.text = ""
            focusComposerForKeys(chat)
            typeKeys("secret A")
            composer.undo()
            compare(composer.text, "")
            compare(composer.canRedo, true)

            scene.queuedReplies = [viewPage(4, idB), viewPage(4, idB)]
            chat.openChat(idB)
            tryVerify(() => !chat.pending && chat.viewedChat === idB && chat.hasHydrated, 2000)
            compare(composer.text, "")
            compare(composer.canRedo, false, "switching to empty chat B must clear chat A's redo stack")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down in empty chat B must not redo chat A's undone text")

            // Undo/redo in chat B stays local, and accepted send clears undo history.
            typeKeys("draft B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in chat B must undo chat B's draft")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "Down in chat B must redo chat B's draft")

            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 1,
                            View: 4,
                            Chat: idB,
                            Access: "open",
                            Turn: { Token: tok, State: "sent" }
                        })
                    }
                }
            }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after accepted send must not restore sent text")
        }

        function test_arrow_undo_redo_delayed_ack_same_chat_data() {
            return [
                { tag: "existing-chat", initialChat: "a".repeat(32), assignedChat: "a".repeat(32) },
                { tag: "new-chat-promoted", initialChat: "", assignedChat: "c".repeat(32) }
            ]
        }

        function test_arrow_undo_redo_delayed_ack_same_chat(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idOther = "d".repeat(32)
            const viewPage = (view, cid) => ({
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            })

            scene.queuedReplies = [viewPage(1, data.initialChat)]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === data.initialChat && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            const composer = focusComposerForKeys(chat)
            typeKeys("sent A")
            compare(composer.text, "sent A")
            verify(composer.canUndo)

            let sentTok = ""
            scene.holdReplies = true
            scene.queuedReplies = [{
                fn: function(req) {
                    sentTok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 1,
                            View: 1,
                            Chat: data.assignedChat,
                            Live: data.assignedChat,
                            Access: "open",
                            Turn: { Token: sentTok, State: "sent" }
                        })
                    }
                }
            }]

            // Send A via Enter while holding the broker acknowledgement.
            keyClick(Qt.Key_Return)
            compare(scene.heldCallbacks.length, 1, data.tag + ": turn ack must be held")
            verify(sentTok.length > 0)
            if (data.initialChat === "")
                compare(chat.currentDraftKey(), "turn:" + sentTok, "new chat must use temporary turn key before ack")
            compare(composer.text, "")
            compare(composer.canUndo, false)
            compare(composer.canRedo, false)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", data.tag + ": Up before ack must not recall sent A")

            // Type completely new B, undo to empty, then release A's acknowledgement.
            typeKeys("draft B")
            compare(composer.text, "draft B")
            verify(composer.canUndo)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", data.tag + ": Up must undo B to empty")
            compare(composer.canRedo, true)

            scene.flushHeldReplies()
            findByName(chat, "aiPollTimer", []).stop()
            compare(chat.pending, false)
            compare(chat.phase, "streaming")
            compare(chat.viewedChat, data.assignedChat)
            compare(chat.currentDraftKey(), data.assignedChat)
            compare(composer.text, "")

            // Down must redo B in the same chat; Up must never recall sent A.
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", data.tag + ": Down after delayed ack must redo B")
            compare(AiDraft.get(data.assignedChat).text, "draft B")
            compare(composer.activeFocus, true)

            keyClick(Qt.Key_Up)
            compare(composer.text, "", data.tag + ": Up must undo redone B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", data.tag + ": extra Up must never recall sent A")
            compare(composer.canRedo, true)

            // Switching from empty-with-redo to an unrelated empty chat must still isolate redo.
            scene.holdReplies = false
            scene.queuedReplies = [viewPage(2, idOther), viewPage(2, idOther)]
            chat.openChat(idOther)
            tryVerify(() => !chat.pending && chat.viewedChat === idOther && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            compare(composer.canRedo, false, data.tag + ": switching to unrelated empty chat must clear redo")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "", data.tag + ": Down in unrelated empty chat must not redo B")
        }

        function test_arrow_undo_redo_new_chat_promotion_nonempty_and_switch_isolation() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idNew = "c".repeat(32)
            const idOther = "e".repeat(32)
            const idOtherNew = "f".repeat(32)
            const viewPage = (view, cid, state) => ({
                isError: false,
                value: JSON.stringify({
                    State: state || "ready",
                    Model: "fixture",
                    Used: 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            })

            scene.queuedReplies = [viewPage(1, "")]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === "" && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            const composer = focusComposerForKeys(chat)
            typeKeys("sent A")
            compare(composer.text, "sent A")

            let sentTok = ""
            scene.holdReplies = true
            scene.queuedReplies = [{
                fn: function(req) {
                    sentTok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 1,
                            View: 1,
                            Chat: idNew,
                            Live: idNew,
                            Access: "open",
                            Turn: { Token: sentTok, State: "sent" }
                        })
                    }
                }
            }]

            keyClick(Qt.Key_Return)
            compare(scene.heldCallbacks.length, 1)
            compare(chat.currentDraftKey(), "turn:" + sentTok)
            compare(composer.text, "")

            // Type nonempty B and select part of it before identity promotion arrives.
            typeKeys("draft B")
            compare(composer.text, "draft B")
            verify(composer.canUndo)
            composer.select(0, 5)
            compare(composer.selectedText, "draft")

            scene.flushHeldReplies()
            findByName(chat, "aiPollTimer", []).stop()
            compare(chat.viewedChat, idNew)
            compare(chat.currentDraftKey(), idNew)
            compare(composer.text, "draft B")
            compare(composer.selectedText, "draft", "identity promotion must preserve active selection")
            compare(composer.canUndo, true, "identity promotion must preserve native undo stack")

            // Up after promotion undoes nonempty B and never recalls sent A; Down redoes B.
            composer.deselect()
            composer.cursorPosition = composer.length
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after promotion must undo nonempty B")
            compare(AiDraft.get(idNew).text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after promotion must never recall sent A")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "Down after promotion must redo B")

            // Native Qt undo shortcut stays functional after promotion.
            keyClick(Qt.Key_Z, Qt.ControlModifier)
            compare(composer.text, "", "Ctrl+Z after promotion must undo B")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B")

            // Leaving a temporary turn key for an unrelated empty chat (even when the turn settles
            // simultaneously to a different id) must still clear redo history.
            scene.holdReplies = false
            scene.queuedReplies = [viewPage(2, ""), viewPage(2, "")]
            chat.newChat(false)
            tryVerify(() => !chat.pending && chat.viewedChat === "" && chat.viewNo === 2 && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            focusComposerForKeys(chat)
            typeKeys("other A")
            let tok2 = ""
            scene.queuedReplies = [{
                fn: function(req) {
                    tok2 = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "connecting",
                            Model: "fixture",
                            Used: 1,
                            View: 2,
                            Chat: "",
                            Access: "open",
                            Turn: { Token: tok2, State: "opening" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(chat.currentDraftKey(), "turn:" + tok2)
            compare(composer.text, "")

            typeKeys("secret B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            compare(composer.canRedo, true)

            scene.queuedReplies = [
                {
                    isError: false,
                    value: JSON.stringify({
                        State: "streaming",
                        Model: "fixture",
                        Used: 2,
                        View: 3,
                        Chat: idOther,
                        Live: idOtherNew,
                        Access: "open",
                        Turn: { Token: tok2, State: "sent" }
                    })
                },
                viewPage(3, idOther, "streaming")
            ]
            chat.openChat(idOther)
            tryVerify(() => !chat.pending && chat.viewedChat === idOther && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            compare(composer.canRedo, false, "switching from temporary turn key to unrelated empty chat must clear redo")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down in unrelated empty chat must not redo secret B")
        }

        function test_arrow_undo_redo_persists_across_chat_switch() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idA = "a".repeat(32)
            const idB = "b".repeat(32)
            const viewPage = (view, cid) => ({
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            })

            // Start in chat A and build two distinct native undo units, then undo the latest.
            scene.queuedReplies = [viewPage(1, idA)]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === idA && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            const composer = focusComposerForKeys(chat)
            typeKeys("beta")
            compare(composer.text, "beta")
            verify(composer.canUndo, "first typing unit must be undoable")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            compare(composer.text, "alpha beta")
            waitForPolish(chat)
            compare(visualLines(composer).length, 1, "expected a single visual line")

            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "Up in chat A must undo latest unit")
            compare(AiDraft.get(idA).text, "beta")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            // Switch to chat B: no leakage from A, and B keeps its own independent draft.
            scene.queuedReplies = [viewPage(2, idB), viewPage(2, idB)]
            chat.openChat(idB)
            tryVerify(() => !chat.pending && chat.viewedChat === idB && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")

            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down in empty chat B must not leak chat A's redo")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in empty chat B must not leak chat A's undo")

            typeKeys("draft B")
            compare(composer.text, "draft B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in chat B must undo only chat B's draft")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "extra Up in chat B must not leak chat A's draft")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "Down in chat B must redo only chat B's draft")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "extra Down in chat B must not leak chat A's redo")
            compare(AiDraft.get(idA).text, "beta", "chat A draft must remain untouched while editing B")

            // Return to chat A: Down must redo latest unit and Up must undo through both units.
            scene.queuedReplies = [viewPage(3, idA), viewPage(3, idA)]
            chat.openChat(idA)
            tryVerify(() => !chat.pending && chat.viewedChat === idA && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "beta", "returning to chat A must restore its draft text")

            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "Down after returning to chat A must redo latest unit")
            compare(AiDraft.get(idA).text, "alpha beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "Up after returning to chat A must undo latest unit again")
            compare(AiDraft.get(idA).text, "beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "second Up after returning to chat A must undo earlier unit")
            compare(AiDraft.get(idA).text, "")
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", "Down in chat A must redo first unit from empty")
            compare(AiDraft.get(idB).text, "draft B", "undo/redo in chat A must not alter chat B's draft")

            // Return to chat B: B's draft and undo history remain independent.
            scene.queuedReplies = [viewPage(4, idB), viewPage(4, idB)]
            chat.openChat(idB)
            tryVerify(() => !chat.pending && chat.viewedChat === idB && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "draft B")
            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in chat B after round-trip must undo B's draft")
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "Down in chat B after round-trip must redo B's draft")
            compare(AiDraft.get(idA).text, "beta")
        }

        function test_arrow_undo_redo_survives_composer_reload_data() {
            return [
                { tag: "nonempty-undo-and-redo", undoToEmpty: false },
                { tag: "undone-to-empty", undoToEmpty: true }
            ]
        }

        function test_arrow_undo_redo_survives_composer_reload(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chat.phase = "ready"
            chatSentinel.createObject(chat)
            let composer = focusComposerForKeys(chat)

            // Build two distinct native Qt undo units before popup destruction.
            typeKeys("beta")
            compare(composer.text, "beta")
            verify(composer.canUndo, "typing must create a native undo unit")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            compare(composer.text, "alpha beta")
            waitForPolish(chat)

            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "Up before reload must undo latest unit")
            if (data.undoToEmpty) {
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up before reload must undo draft to empty")
                compare(composer.canUndo, false)
                compare(composer.canRedo, true)
                compare(AiDraft.get("new").text, "")
            } else {
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
                compare(AiDraft.get("new").text, "beta")
            }

            // Destroy and recreate TrialChat in the same QML engine (no AiDraft.clear in between).
            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            chat = loadChat(false)
            chat.phase = "ready"
            composer = findComposer(chat, [])
            verify(composer !== null)
            compare(composer.text, data.undoToEmpty ? "" : "beta",
                data.tag + ": reloaded composer must restore draft text")
            compare(composer.activeFocus, false,
                data.tag + ": restoring draft after reload must not steal focus")

            composer = focusComposerForKeys(chat)
            waitForPolish(chat)
            if (data.undoToEmpty) {
                keyClick(Qt.Key_Down)
                compare(composer.text, "beta", "Down after reload of undone-to-empty draft must redo first unit")
                compare(AiDraft.get("new").text, "beta")
                keyClick(Qt.Key_Down)
                compare(composer.text, "alpha beta", "second Down after reload must redo latest unit")
                compare(AiDraft.get("new").text, "alpha beta")
                keyClick(Qt.Key_Up)
                compare(composer.text, "beta", "Up after redo must undo back to first unit")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up after redo must undo back to empty")
            } else {
                keyClick(Qt.Key_Down)
                compare(composer.text, "alpha beta", "Down after reload must redo latest unit")
                compare(AiDraft.get("new").text, "alpha beta")
                keyClick(Qt.Key_Up)
                compare(composer.text, "beta", "Up after reload must undo back to earlier unit")
                compare(AiDraft.get("new").text, "beta")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up after reload must undo to empty")
                compare(AiDraft.get("new").text, "")
                keyClick(Qt.Key_Down)
                compare(composer.text, "beta", "Down after reload must redo first unit from empty")
                keyClick(Qt.Key_Z, Qt.ControlModifier)
                compare(composer.text, "", "Ctrl+Z after reload must undo restored unit")
                keyClick(Qt.Key_Down)
                compare(composer.text, "beta", "Down after Ctrl+Z must redo restored unit")
            }
        }

        function test_arrow_undo_redo_restores_original_draft_after_edit_data() {
            return [
                { tag: "cancel-edit" },
                { tag: "finish-edit" }
            ]
        }

        function test_arrow_undo_redo_restores_original_draft_after_edit(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    CanEdit: true,
                    Next: "2:0",
                    More: false,
                    Blocks: [
                        { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Old sent", Message: 2, Editable: true },
                        { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply", Message: 3, Status: "done" }
                    ],
                    Delta: ""
                })
            }]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.serverCanEdit, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            scene.sentRequests = []

            // Compose original draft with two distinct native undo units and undo the latest.
            const composer = focusComposerForKeys(chat)
            typeKeys("beta")
            compare(composer.text, "beta")
            verify(composer.canUndo)
            composer.cursorPosition = 0
            typeKeys("alpha ")
            compare(composer.text, "alpha beta")
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "Up before edit must undo latest unit of original draft")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)
            compare(AiDraft.get(chatId).text, "beta")

            // Enter edit mode for the earlier sent message: original draft history must stay isolated.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    Editing: { Message: 2, Text: "Old sent", Files: false }
                })
            }]
            chat.requestEdit(2)
            tryVerify(() => !chat.pending && chat.editSynced && chat.editingMessage === 2, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "Old sent")

            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Old sent", "Up at start of edit must not leak original draft undo")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Old sent", "Down at start of edit must not leak original draft redo")

            composer.cursorPosition = composer.length
            typeKeys(" fixed")
            compare(composer.text, "Old sent fixed")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Old sent", "Up during edit must undo only edit text")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Old sent fixed", "Down during edit must redo only edit text")

            // Either cancel the edit or finish sending it; both restore the original draft.
            if (data.tag === "cancel-edit") {
                scene.queuedReplies = [{
                    isError: false,
                    value: JSON.stringify({
                        State: "ready",
                        Model: "fixture",
                        Used: 1,
                        View: 1,
                        Chat: chatId,
                        Access: "open"
                    })
                }]
                chat.cancelEdit(true)
                tryVerify(() => !chat.pending && !chat.editingActive, 2000)
                findByName(chat, "aiPollTimer", []).stop()
            } else {
                let sentPayload = null
                scene.queuedReplies = [{
                    fn: function(req) {
                        sentPayload = JSON.parse(req.slice(5))
                        return {
                            isError: false,
                            value: JSON.stringify({
                                State: "streaming",
                                Model: "fixture",
                                Used: 2,
                                View: 1,
                                Chat: chatId,
                                Live: chatId,
                                Access: "open",
                                Turn: { Token: sentPayload.Token, State: "sent" }
                            })
                        }
                    }
                }]
                keyClick(Qt.Key_Return)
                tryVerify(() => !chat.pending && !chat.editingActive && chat.phase === "streaming", 2000)
                findByName(chat, "aiPollTimer", []).stop()
                verify(sentPayload !== null)
                compare(sentPayload.Edits, 2)
                compare(sentPayload.Text, "Old sent fixed")
            }

            const reqCount = nonPollRequests().length
            compare(composer.text, "beta", data.tag + ": original draft text must be restored")
            compare(AiDraft.get(chatId).text, "beta")

            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", data.tag + ": Down must redo original draft's latest unit")
            compare(AiDraft.get(chatId).text, "alpha beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", data.tag + ": Up must undo original draft back to earlier unit")
            compare(AiDraft.get(chatId).text, "beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", data.tag + ": second Up must undo original draft to empty")
            compare(AiDraft.get(chatId).text, "")
            if (data.tag === "finish-edit") {
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "finish-edit: Up before poll delivers confirmed edit must not recall stale original")
                scene.queuedReplies = [{
                    isError: false,
                    value: JSON.stringify({
                        State: "streaming",
                        Model: "fixture",
                        Used: 2,
                        View: 1,
                        Chat: chatId,
                        Live: chatId,
                        Access: "open",
                        CanEdit: true,
                        Next: "3:0",
                        More: false,
                        Blocks: [
                            { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Old sent fixed", Message: 4, Editable: true, Edits: 2 }
                        ],
                        Delta: ""
                    })
                }]
                chat.pollNow()
                tryVerify(() => !chat.pending && chat.sendingTurn === null, 2000)
                findByName(chat, "aiPollTimer", []).stop()
            }
            const expectedRecalled = data.tag === "finish-edit" ? "Old sent fixed" : "Old sent"
            keyClick(Qt.Key_Up)
            compare(composer.text, expectedRecalled, data.tag + ": extra Up on empty composer must recall latest eligible user message")
            compare(chat.editingActive, false, data.tag + ": recall must not enter edit mode")
            compare(nonPollRequests().length, reqCount, data.tag + ": recalling sent message must not auto-send")
            if (data.tag === "finish-edit") {
                keyClick(Qt.Key_Up)
                compare(composer.text, "Old sent fixed", "finish-edit: recall must skip edited-away original")
            }
            keyClick(Qt.Key_Down)
            compare(composer.text, "", data.tag + ": Down after recalling latest message must return to empty")
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", data.tag + ": further Down must still redo undone original draft")
            compare(AiDraft.get(chatId).text, "beta")
            compare(nonPollRequests().length, reqCount, data.tag + ": arrow recall/redo must not dispatch requests")
        }

        function test_arrow_undo_redo_selected_replacement_survives_reload_data() {
            return [
                { tag: "reload-before-undo", undoBeforeReload: false },
                { tag: "reload-after-undo", undoBeforeReload: true }
            ]
        }

        function test_arrow_undo_redo_selected_replacement_survives_reload(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chat.phase = "ready"
            chatSentinel.createObject(chat)
            let composer = focusComposerForKeys(chat)

            // Build native selected replacement: selectAll then type one key is one Qt undo step.
            typeKeys("hello")
            compare(composer.text, "hello")
            keyClick(Qt.Key_A, Qt.ControlModifier)
            compare(composer.selectedText, "hello")
            typeKeys("x")
            compare(composer.text, "x")
            waitForPolish(chat)

            // Verify uninterrupted native Qt behavior first: single Up restores "hello", single Down redoes "x".
            keyClick(Qt.Key_Up)
            compare(composer.text, "hello", "uninterrupted Up must undo selected replacement in one step")
            keyClick(Qt.Key_Down)
            compare(composer.text, "x", "uninterrupted Down must redo selected replacement in one step")

            if (data.undoBeforeReload) {
                keyClick(Qt.Key_Up)
                compare(composer.text, "hello")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
            }

            // Destroy and recreate TrialChat in the same QML engine.
            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            chat = loadChat(false)
            chat.phase = "ready"
            composer = focusComposerForKeys(chat)
            waitForPolish(chat)

            if (data.undoBeforeReload) {
                compare(composer.text, "hello")
                keyClick(Qt.Key_Down)
                compare(composer.text, "x", "Down after reload must redo selected replacement in one step, not empty")
                keyClick(Qt.Key_Up)
                compare(composer.text, "hello", "Up after redo must restore replaced text in one step")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up must undo initial typing to empty")
            } else {
                compare(composer.text, "x")
                keyClick(Qt.Key_Up)
                compare(composer.text, "hello", "Up after reload must undo selected replacement in one step, not empty")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up after reload must undo initial typing to empty")
                keyClick(Qt.Key_Down)
                compare(composer.text, "hello", "first Down after reload must redo initial typing")
                keyClick(Qt.Key_Down)
                compare(composer.text, "x", "second Down after reload must redo selected replacement in one step")
            }
        }

        function test_arrow_undo_redo_adjacent_units_survive_reload_data() {
            return [
                { tag: "reload-before-undo", undoBeforeReload: false },
                { tag: "reload-after-undo", undoBeforeReload: true }
            ]
        }

        function test_arrow_undo_redo_adjacent_units_survive_reload(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chat.phase = "ready"
            chatSentinel.createObject(chat)
            let composer = focusComposerForKeys(chat)

            // Create two separate adjacent native undo units: type "alpha", undo a typo at start,
            // then continue typing " beta" at the end.
            typeKeys("alpha")
            keyClick(Qt.Key_Home)
            typeKeys("x")
            compare(composer.text, "xalpha")
            keyClick(Qt.Key_Up)
            compare(composer.text, "alpha")
            keyClick(Qt.Key_End)
            typeKeys(" beta")
            compare(composer.text, "alpha beta")
            waitForPolish(chat)

            // Confirm uninterrupted Qt composer treats them as two distinct undo steps.
            keyClick(Qt.Key_Up)
            compare(composer.text, "alpha", "uninterrupted Up must undo only second adjacent unit")
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "uninterrupted Down must redo second adjacent unit")

            if (data.undoBeforeReload) {
                keyClick(Qt.Key_Up)
                compare(composer.text, "alpha")
                compare(composer.canUndo, true)
                compare(composer.canRedo, true)
            }

            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            chat = loadChat(false)
            chat.phase = "ready"
            composer = focusComposerForKeys(chat)
            waitForPolish(chat)

            if (data.undoBeforeReload) {
                compare(composer.text, "alpha")
                keyClick(Qt.Key_Down)
                compare(composer.text, "alpha beta", "Down after reload must redo second adjacent unit")
                keyClick(Qt.Key_Up)
                compare(composer.text, "alpha", "Up after redo must undo only second adjacent unit")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up must undo first unit to empty")
            } else {
                compare(composer.text, "alpha beta")
                keyClick(Qt.Key_Up)
                compare(composer.text, "alpha", "Up after reload must undo only second adjacent unit")
                keyClick(Qt.Key_Up)
                compare(composer.text, "", "second Up after reload must undo first unit to empty")
            }
        }

        function test_arrow_undo_redo_empty_original_draft_restored_after_finish_edit() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    CanEdit: true,
                    Next: "2:0",
                    More: false,
                    Blocks: [
                        { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Old sent", Message: 2, Editable: true },
                        { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply", Message: 3, Status: "done" }
                    ],
                    Delta: ""
                })
            }]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.serverCanEdit, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            // Original draft undone all the way to empty with redo history intact.
            const composer = focusComposerForKeys(chat)
            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            compare(composer.canUndo, false)
            compare(composer.canRedo, true)

            // Edit an earlier sent message and finish sending the edit.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    Editing: { Message: 2, Text: "Old sent", Files: false }
                })
            }]
            chat.requestEdit(2)
            tryVerify(() => !chat.pending && chat.editSynced && chat.editingMessage === 2, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "Old sent")

            focusComposerForKeys(chat)
            composer.cursorPosition = composer.length
            typeKeys(" fixed")
            compare(composer.text, "Old sent fixed")

            let sentPayload = null
            scene.queuedReplies = [{
                fn: function(req) {
                    sentPayload = JSON.parse(req.slice(5))
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 2,
                            View: 1,
                            Chat: chatId,
                            Live: chatId,
                            Access: "open",
                            Turn: { Token: sentPayload.Token, State: "sent" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.editingActive && chat.phase === "streaming", 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")

            // Finishing the edit must restore the undone-to-empty original draft's redo stack.
            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", "Down after finishing edit must redo undone-to-empty original draft")
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "second Down after finishing edit must redo latest unit")
        }

        function test_arrow_undo_redo_preserved_on_refused_send_in_existing_chat() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            }]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === chatId && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            const composer = focusComposerForKeys(chat)
            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "ready",
                            Model: "fixture",
                            Used: 1,
                            View: 1,
                            Chat: chatId,
                            Access: "open",
                            Turn: { Token: tok, State: "refused", Reason: "history" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "beta", "refused send must restore draft text")

            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "Down after refused send in existing chat must redo latest unit")
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after refused send in existing chat must undo to empty")
        }

        function test_arrow_undo_redo_empty_pending_new_chat_promoted_while_away() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idNew = "c".repeat(32)
            const idOther = "e".repeat(32)
            const viewPage = (view, cid, state) => ({
                isError: false,
                value: JSON.stringify({
                    State: state || "ready",
                    Model: "fixture",
                    Used: 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            })

            scene.queuedReplies = [viewPage(1, "")]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.viewedChat === "" && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            const composer = focusComposerForKeys(chat)
            typeKeys("sent A")
            let tok = ""
            scene.queuedReplies = [{
                fn: function(req) {
                    tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "connecting",
                            Model: "fixture",
                            Used: 1,
                            View: 1,
                            Chat: "",
                            Access: "open",
                            Turn: { Token: tok, State: "opening" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(chat.currentDraftKey(), "turn:" + tok)

            // Type subsequent draft B and undo it to empty before switching away.
            typeKeys("draft B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            compare(composer.canRedo, true)

            // Switch to idOther while the new chat settles to permanent idNew.
            scene.queuedReplies = [
                {
                    isError: false,
                    value: JSON.stringify({
                        State: "streaming",
                        Model: "fixture",
                        Used: 1,
                        View: 2,
                        Chat: idOther,
                        Live: idNew,
                        Access: "open",
                        Turn: { Token: tok, State: "sent" }
                    })
                },
                viewPage(2, idOther, "streaming")
            ]
            chat.openChat(idOther)
            tryVerify(() => !chat.pending && chat.viewedChat === idOther && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "idOther must stay isolated from idNew's redo stack")

            // Return to promoted idNew: undone-to-empty draft B's redo stack must survive promotion.
            scene.queuedReplies = [viewPage(3, idNew, "ready"), viewPage(3, idNew, "ready")]
            chat.openChat(idNew)
            tryVerify(() => !chat.pending && chat.viewedChat === idNew && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            focusComposerForKeys(chat)
            waitForPolish(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "draft B", "Down in promoted idNew must redo undone-to-empty draft B")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "extra Up must never recall sent A")
        }

        function test_arrow_undo_redo_survives_reload_after_logout_relogin() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chat.phase = "ready"
            chat.transportEnabled = true
            chatSentinel.createObject(chat)
            let composer = focusComposerForKeys(chat)

            // Sign out from the new chat and re-enter ready state on the same TrialChat instance.
            typeKeys("private")
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 1 }) }]
            verify(chat.enqueue("logout"))
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")

            chat.phase = "ready"
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 0,
                    View: 1,
                    Chat: "",
                    Access: "open",
                    Next: "0:0",
                    More: false,
                    Blocks: [],
                    Delta: ""
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated && chat.phase === "ready", 2000)
            findByName(chat, "aiPollTimer", []).stop()

            // Compose a fresh draft with undo + redo, then reload the popup.
            composer = focusComposerForKeys(chat)
            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta")
            compare(composer.canUndo, true)
            compare(composer.canRedo, true)

            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            chat = loadChat(false)
            chat.phase = "ready"
            composer = focusComposerForKeys(chat)
            waitForPolish(chat)
            compare(composer.text, "beta")
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "Down after logout+relogin reload must redo latest unit")
            keyClick(Qt.Key_Up)
            compare(composer.text, "beta")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after logout+relogin reload must undo earlier unit")
        }

        function hydrateChat(chat, opts) {
            const o = opts || {}
            const blocks = o.Blocks || []
            const payload = Object.assign({
                State: "ready",
                Model: "fixture",
                Used: 1,
                View: 1,
                Chat: "a".repeat(32),
                Access: "open",
                Run: "1".repeat(32),
                CanEdit: true,
                Next: blocks.length + ":0",
                More: false,
                Blocks: blocks,
                Delta: ""
            }, o)
            scene.queuedReplies = [{ isError: false, value: JSON.stringify(payload) }]
            chat.transportEnabled = true
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            scene.sentRequests = []
        }

        function findAllByName(node, target, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (node.objectName === target)
                out.push(node)
            if (node.contentItem)
                findAllByName(node.contentItem, target, out, seen)
            if (node.footerItem)
                findAllByName(node.footerItem, target, out, seen)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findAllByName(node.data[i], target, out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAllByName(node.children[i], target, out, seen)
            return out
        }

        function test_arrow_recall_undo_first_browse_order_and_redo_return() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chatSentinel.createObject(chat)
            const chatId = "a".repeat(32)
            const blocks = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "First sent", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Second sent", Message: 4, Editable: true },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" },
                { ID: 6, Conversation: 1, Role: "user", Kind: "text", Text: "Third sent", Message: 6, Editable: true },
                { ID: 7, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 3", Message: 7, Status: "done" }
            ]
            hydrateChat(chat, { Chat: chatId, Blocks: blocks })

            // Plain Up undoes unsent draft units first before recalling sent messages.
            let composer = focusComposerForKeys(chat)
            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            compare(composer.text, "alpha beta")
            waitForPolish(chat)

            keyClick(Qt.Key_Up)
            compare(composer.text, "beta", "first Up must undo latest draft unit before recall")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "second Up must undo earlier draft unit to empty")

            // Empty with nothing left to undo: Up recalls most recent confirmed own text.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Third sent", "Up on empty composer must recall most recent sent message")
            compare(chat.editingActive, false, "recall must not open edit mode")
            compare(nonPollRequests(), [], "recall must not send requests")

            // Further Up/Down browse older/newer in stable order without reordering.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second sent")
            keyClick(Qt.Key_Up)
            compare(composer.text, "First sent")
            keyClick(Qt.Key_Up)
            compare(composer.text, "First sent", "Up at oldest message must stay clamped without wrapping")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Second sent")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Third sent")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second sent", "browsing must not reorder sent messages")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Third sent")

            // Down past most recent returns to empty, and a further Down redoes previously undone draft.
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down after most recent recalled message must return to empty")
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", "further Down after returning to empty must redo first undone draft unit")
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta", "next Down must redo latest undone draft unit")
            compare(AiDraft.get(chatId).text, "alpha beta")
            compare(nonPollRequests(), [])

            // Non-empty text with no undo stack must not trigger recall.
            composer.text = "preset draft"
            composer.cursorPosition = 0
            compare(composer.canUndo, false)
            keyClick(Qt.Key_Up)
            compare(composer.text, "preset draft", "Up on non-empty text with no undo must not recall")

            // Restored undone-to-empty draft history also survives a recall round-trip across reload.
            composer.text = ""
            typeKeys("beta")
            composer.cursorPosition = 0
            typeKeys("alpha ")
            waitForPolish(chat)
            keyClick(Qt.Key_Up)
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            chat = loadChat(false)
            hydrateChat(chat, { Chat: chatId, Blocks: blocks })
            composer = focusComposerForKeys(chat)
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Third sent", "Up after reload on undone-to-empty draft must recall")
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down after reload recall must return to empty")
            keyClick(Qt.Key_Down)
            compare(composer.text, "beta", "further Down must redo restored draft history")
            keyClick(Qt.Key_Down)
            compare(composer.text, "alpha beta")
            compare(nonPollRequests(), [])
        }

        function test_arrow_recall_typing_exits_browse_and_preserves_original() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            const suffix = "\n📎 secret.txt"
            hydrateChat(chat, {
                Chat: chatId,
                Blocks: [
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Older prompt", Message: 2, Editable: true },
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                    { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Latest prompt" + suffix, Message: 4, Editable: true, AttachmentChars: suffix.length },
                    { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
                ]
            })

            const composer = focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Latest prompt", "recalled message must strip display-only file suffix")
            compare(chat.stagedCount, 0, "recalling a file-bearing message must not reattach files")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Older prompt")

            // Typing into recalled text exits browse, never auto-submits, and never mutates the transcript.
            composer.cursorPosition = composer.length
            typeKeys(" extra")
            compare(composer.text, "Older prompt extra")
            compare(chat.editingActive, false)
            compare(nonPollRequests(), [], "typing into recalled text must not auto-submit")

            const visibleBodies = findAllByName(chat, "blockText", [], []).map(t => String(t.text))
            verify(visibleBodies.indexOf("Older prompt") !== -1, "original sent message must remain intact in transcript")
            compare(visibleBodies.indexOf("Older prompt extra"), -1, "typing into recalled text must not mutate transcript")

            // Browse is exited: Down does not jump to Latest prompt; Up undoes only the typed edit.
            keyClick(Qt.Key_Down)
            compare(composer.text, "Older prompt extra", "Down after typing must not resume sent-message browse")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Older prompt", "Up after typing into recalled text must undo the typed edit")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Older prompt", "extra Up on non-empty unedited text must not re-enter browse")
            keyClick(Qt.Key_Down)
            compare(composer.text, "Older prompt extra", "Down must redo the typed edit")
            compare(nonPollRequests(), [])

            // Manually sending a recalled file-bearing message submits a fresh turn without Edits or files.
            composer.text = ""
            keyClick(Qt.Key_Up)
            compare(composer.text, "Latest prompt")
            compare(chat.stagedCount, 0)
            let sentPayload = null
            scene.queuedReplies = [{
                fn: function(req) {
                    sentPayload = JSON.parse(req.slice(5))
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 2,
                            View: 1,
                            Chat: chatId,
                            Live: chatId,
                            Access: "open",
                            Turn: { Token: sentPayload.Token, State: "sent" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            verify(sentPayload !== null)
            compare(sentPayload.Text, "Latest prompt")
            compare(sentPayload.Items, [], "sending recalled text must not reattach old files")
            verify(!sentPayload.Edits, "sending recalled text must not mutate the earlier message")
        }

        function test_arrow_recall_filters_ineligible_keeps_clip_and_joins_split() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            const clipOnlyText = "Giữ 📎 nguyên\n📎 không phải tệp.txt"
            const clipWithFilesOwn = "Kiểm tra 📎 này\n📎 giả.md"
            const clipWithFilesSuffix = "\n📎 báo cáo 🚀.pdf\n📎 ảnh.png"
            const splitOwn = "Đoạn 1 📎 dài"
            const splitSuffix = "\n📎 tệp 🚀.txt"
            const soloFile = "📎 solo.png"
            const splitFiles1 = "📎 a.txt\n"
            const splitFiles2 = "📎 b 🚀.txt"
            const blankWithFileSuffix = "\n📎 clip.wav"

            const initialBlocks = [
                // Split edited-away original: Edited is only on the final block (broker contract).
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Split edited part 1 ", Message: 2 },
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "part 2", Message: 2, Editable: true, Edited: true },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Old folded reply", Message: 3, Status: "done" },
                // Incremental edit target (will be marked edited-away by Edits: 4 below).
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Will be edited away", Message: 4, Editable: true },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Assistant heading", Message: 5, Status: "done" },
                // Notices (text + error) must be skipped.
                { ID: 5, Conversation: 1, Role: "notice", Kind: "text", Text: "— Phiên mới · chưa gửi lại nội dung cũ —" },
                { ID: 6, Conversation: 1, Role: "notice", Kind: "error", Text: "[Không gửi được yêu cầu.]" },
                // Legitimate literal 📎 with no attached files.
                { ID: 7, Conversation: 1, Role: "user", Kind: "text", Text: clipOnlyText, Message: 6, Editable: true },
                { ID: 8, Conversation: 1, Role: "assistant", Kind: "code", Text: "const x = 1", Language: "js", Message: 7, Status: "done" },
                // Files-only messages: single, split multi-file, and whitespace-only + file.
                { ID: 9, Conversation: 1, Role: "user", Kind: "text", Text: soloFile, Message: 8, Editable: false, AttachmentChars: soloFile.length },
                { ID: 10, Conversation: 1, Role: "user", Kind: "text", Text: splitFiles1, Message: 9 },
                { ID: 10, Conversation: 1, Role: "user", Kind: "text", Text: splitFiles2, Message: 9, Editable: false, AttachmentChars: (splitFiles1 + splitFiles2).length },
                { ID: 11, Conversation: 1, Role: "user", Kind: "text", Text: "   " + blankWithFileSuffix, Message: 10, Editable: false, AttachmentChars: blankWithFileSuffix.length },
                // Legitimate 📎 combined with real Unicode/emoji files.
                { ID: 12, Conversation: 1, Role: "user", Kind: "text", Text: clipWithFilesOwn + clipWithFilesSuffix, Message: 11, Editable: true, AttachmentChars: clipWithFilesSuffix.length },
                // Split multi-block user message whose file suffix crosses the block boundary.
                { ID: 13, Conversation: 1, Role: "user", Kind: "text", Text: splitOwn + "\n", Message: 12 },
                { ID: 13, Conversation: 1, Role: "user", Kind: "text", Text: "📎 tệp 🚀.txt", Message: 12, Editable: true, AttachmentChars: splitSuffix.length },
                { ID: 14, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply split", Message: 13, Status: "done" }
            ]
            hydrateChat(chat, { Chat: chatId, Desktop: true, Blocks: initialBlocks })

            // Incremental poll delivers the revised message marking Message 4 as edited-away.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 2,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    Desktop: true,
                    CanEdit: true,
                    Next: (initialBlocks.length + 2) + ":0",
                    More: false,
                    Blocks: [
                        { ID: 15, Conversation: 1, Role: "user", Kind: "text", Text: "Revised latest", Message: 14, Editable: true, Edits: 4 },
                        { ID: 16, Conversation: 1, Role: "assistant", Kind: "text", Text: "Revised reply", Message: 15, Status: "done" }
                    ],
                    Delta: ""
                })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            // Expand both folded edited-away originals in desktop mode; they must still be skipped.
            const list = findByName(chat, "transcript", [])
            verify(list !== null)
            for (const rowIdx of [1, 3]) {
                list.positionViewAtIndex(rowIdx, ListView.Beginning)
                list.forceLayout()
                waitForPolish(chat)
                const rowItem = list.itemAtIndex(rowIdx)
                verify(rowItem !== null)
                const toggle = findByName(rowItem, "editFoldToggle", [])
                verify(toggle !== null && toggle.text === "Xem bản cũ", "row " + rowIdx + " must be folded before expanding")
                mouseClick(toggle)
                waitForPolish(chat)
                compare(toggle.text, "Thu gọn", "row " + rowIdx + " must be visibly expanded")
            }

            const composer = focusComposerForKeys(chat)

            // Refused/cancelled turn must never appear in sent-message recall.
            typeKeys("Cancelled prompt")
            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "ready",
                            Model: "fixture",
                            Used: 2,
                            View: 1,
                            Chat: chatId,
                            Access: "open",
                            Desktop: true,
                            Turn: { Token: tok, State: "refused", Reason: "cancelled" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            composer.text = ""

            // Streaming with broker-queued and newly user-queued messages: both must be skipped.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "streaming",
                    Model: "fixture",
                    Used: 2,
                    View: 1,
                    Chat: chatId,
                    Live: chatId,
                    Access: "open",
                    Desktop: true,
                    CanQueue: true,
                    Turn: { Token: "live-tok", State: "sent" },
                    Queue: [{ Token: "q-existing", Text: "Queued waiting", Files: 0 }],
                    Next: (initialBlocks.length + 2) + ":0",
                    More: false,
                    Blocks: null,
                    Delta: ""
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "streaming" && chat.canQueueMode, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            typeKeys("Queued by user")
            scene.queuedReplies = [{
                fn: function(req) {
                    verify(req.indexOf("queue:") === 0, "expected queue: request, got " + req)
                    const q = JSON.parse(req.slice(6))
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming",
                            Model: "fixture",
                            Used: 2,
                            View: 1,
                            Chat: chatId,
                            Live: chatId,
                            Access: "open",
                            Desktop: true,
                            CanQueue: true,
                            Turn: { Token: "live-tok", State: "sent" },
                            Queue: [
                                { Token: "q-existing", Text: "Queued waiting", Files: 0 },
                                { Token: q.Token, Text: q.Text, Files: 0 }
                            ]
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(chat.queuedView.length, 2, "both queued messages must be present in queuedView")
            compare(composer.text, "")
            scene.sentRequests = []

            // Walk the entire eligible recall chain newest -> oldest -> empty.
            const expected = [
                "Revised latest",
                splitOwn,
                clipWithFilesOwn,
                clipOnlyText
            ]
            for (let i = 0; i < expected.length; ++i) {
                keyClick(Qt.Key_Up)
                compare(composer.text, expected[i], "Up step " + i + " recalled unexpected message")
                compare(chat.stagedCount, 0)
            }
            keyClick(Qt.Key_Up)
            compare(composer.text, expected[expected.length - 1], "Up past oldest eligible message must skip expanded edited-away originals")

            // Return newer -> empty.
            for (let i = expected.length - 2; i >= 0; --i) {
                // Multi-line recalled message: place cursor on last visual line before stepping Down.
                composer.cursorPosition = composer.length
                keyClick(Qt.Key_Down)
                compare(composer.text, expected[i], "Down step to " + i)
            }
            composer.cursorPosition = composer.length
            keyClick(Qt.Key_Down)
            compare(composer.text, "", "Down past newest eligible message must return to empty")
            compare(nonPollRequests(), [], "recall browsing while streaming must not send or queue")

            // Unconfirmed optimistic sendingTurn must also be skipped by recall.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 2,
                    View: 1,
                    Chat: chatId,
                    Access: "open",
                    Desktop: true,
                    Next: (initialBlocks.length + 2) + ":0",
                    More: false,
                    Blocks: null,
                    Delta: ""
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.phase === "ready", 2000)
            findByName(chat, "aiPollTimer", []).stop()

            scene.holdReplies = true
            typeKeys("Optimistic unsent")
            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "ready",
                            Model: "fixture",
                            Used: 2,
                            View: 1,
                            Chat: chatId,
                            Access: "open",
                            Desktop: true,
                            Turn: { Token: tok, State: "refused", Reason: "cancelled" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            compare(chat.showingSendingTurn, true)
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Revised latest", "Up must skip unconfirmed sendingTurn and recall latest confirmed message")
            keyClick(Qt.Key_Down)
            compare(composer.text, "")
            scene.holdReplies = false
            scene.flushHeldReplies()
            findByName(chat, "aiPollTimer", []).stop()
        }

        function test_arrow_recall_soft_wrap_and_multiline_navigation_data() {
            const words = []
            for (let i = 1; i <= 40; ++i)
                words.push("word" + i)
            return [
                { tag: "soft-wrap", text: words.join(" ") },
                { tag: "hard-multiline", text: "first line\nsecond line\nthird line" }
            ]
        }

        function test_arrow_recall_soft_wrap_and_multiline_navigation(data) {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            hydrateChat(chat, {
                Blocks: [
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Older short", Message: 2, Editable: true },
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                    { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: data.text, Message: 4, Editable: true },
                    { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
                ]
            })

            const composer = focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, data.text, data.tag + ": Up on empty composer must recall multiline message")
            waitForPolish(chat)

            let lines = visualLines(composer)
            verify(lines.length >= 3, data.tag + ": recalled text must span at least 3 visual lines, got " + lines.length)

            // Interior visual line: Up and Down move cursor vertically without stepping recall.
            composer.cursorPosition = lines[1].mid
            let yBefore = visualLineY(composer, composer.cursorPosition)
            keyClick(Qt.Key_Up)
            compare(composer.text, data.text, data.tag + ": Up on interior line must move cursor, not recall older")
            verify(visualLineY(composer, composer.cursorPosition) < yBefore - 1)

            composer.cursorPosition = lines[1].mid
            yBefore = visualLineY(composer, composer.cursorPosition)
            keyClick(Qt.Key_Down)
            compare(composer.text, data.text, data.tag + ": Down on interior line must move cursor, not exit recall")
            verify(visualLineY(composer, composer.cursorPosition) > yBefore + 1)

            // Last visual line: Up navigates within text; Down exits recall back to empty.
            composer.cursorPosition = lines[lines.length - 1].mid
            yBefore = visualLineY(composer, composer.cursorPosition)
            keyClick(Qt.Key_Up)
            compare(composer.text, data.text, data.tag + ": Up on last line must move up, not recall older")
            verify(visualLineY(composer, composer.cursorPosition) < yBefore - 1)

            composer.cursorPosition = lines[lines.length - 1].mid
            keyClick(Qt.Key_Down)
            compare(composer.text, "", data.tag + ": Down on last visual line must return to empty")

            // First visual line: Down navigates within text; Up steps to older message.
            keyClick(Qt.Key_Up)
            compare(composer.text, data.text)
            waitForPolish(chat)
            lines = visualLines(composer)

            composer.cursorPosition = lines[0].mid
            yBefore = visualLineY(composer, composer.cursorPosition)
            keyClick(Qt.Key_Down)
            compare(composer.text, data.text, data.tag + ": Down on first line must move down, not exit recall")
            verify(visualLineY(composer, composer.cursorPosition) > yBefore + 1)

            composer.cursorPosition = lines[0].mid
            keyClick(Qt.Key_Up)
            compare(composer.text, "Older short", data.tag + ": Up on first visual line must step to older message")

            keyClick(Qt.Key_Down)
            compare(composer.text, data.text, data.tag + ": Down from older must return to newer multiline message")
            waitForPolish(chat)
            lines = visualLines(composer)
            composer.cursorPosition = lines[lines.length - 1].mid
            keyClick(Qt.Key_Down)
            compare(composer.text, "")
            compare(nonPollRequests(), [])
        }

        function test_arrow_recall_guards_mention_ime_modifiers_readonly_edit_history() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            const otherId = "b".repeat(32)
            const runId = "1".repeat(32)
            hydrateChat(chat, {
                Chat: chatId,
                Run: runId,
                Blocks: [
                    { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "First prompt", Message: 2, Editable: true },
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                    { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Second prompt", Message: 4, Editable: true },
                    { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
                ]
            })
            const composer = focusComposerForKeys(chat)

            // 1. Modifiers on empty composer must never trigger recall.
            const mods = [Qt.ShiftModifier, Qt.ControlModifier, Qt.AltModifier, Qt.MetaModifier]
            for (let i = 0; i < mods.length; ++i) {
                keyClick(Qt.Key_Up, mods[i])
                compare(composer.text, "", "modified Up (" + mods[i] + ") must not recall")
                keyClick(Qt.Key_Down, mods[i])
                compare(composer.text, "", "modified Down (" + mods[i] + ") must not recall")
            }

            // 2. Open @ mention popup owns Up/Down without undoing or recalling.
            // (Active IME preedit recall guards use real QInputMethodEvent in tests/ime/tst_RealIme.qml.)
            const pollTimer = findByName(chat, "aiPollTimer", [])
            verify(pollTimer !== null)
            let postMentionPolled = false
            scene.queuedReplies = [
                {
                    fn: function(req) {
                        compare(req, "find:a")
                        return {
                            isError: false,
                            value: JSON.stringify({
                                State: "ready",
                                Model: "fixture",
                                Used: 1,
                                View: 1,
                                Chat: chatId,
                                Access: "open",
                                Run: runId,
                                Folders: [{ ID: "f1", Name: "Docs", Parent: "" }],
                                Matches: [
                                    { Folder: "f1", Rel: "a.txt", Name: "a.txt" },
                                    { Folder: "f1", Rel: "b.txt", Name: "b.txt" }
                                ],
                                Partial: false
                            })
                        }
                    }
                },
                {
                    // Model the real broker's poll:edit: page after non-poll find: so CanEdit stays true.
                    fn: function(req) {
                        verify(req.indexOf("poll:edit:") === 0, "expected post-mention poll:edit:, got " + req)
                        const at = /(\d+:\d+)$/.exec(req)
                        verify(at !== null, "expected cursor on poll:edit:, got " + req)
                        postMentionPolled = true
                        return {
                            isError: false,
                            value: JSON.stringify({
                                State: "ready",
                                Model: "fixture",
                                Used: 1,
                                View: 1,
                                Chat: chatId,
                                Access: "open",
                                Run: runId,
                                CanEdit: true,
                                Next: at[1],
                                More: false,
                                Blocks: null,
                                Delta: ""
                            })
                        }
                    }
                }
            ]
            composer.insert(0, "@a")
            tryVerify(() => chat.mentionOpen && chat.mentionHasReply && chat.mentionMatches.length === 2, 1000)
            // Drain the automatic 40ms post-action poll while @ is open before continuing to edit mode.
            tryVerify(() => postMentionPolled && !chat.pending && !pollTimer.running, 1000)
            compare(scene.queuedReplies.length, 0)
            compare(chat.serverCanEdit, true, "post-mention poll:edit: must keep serverCanEdit true")
            const mentionPopup = findByName(chat, "aiMention", [])
            verify(mentionPopup !== null)
            compare(mentionPopup.currentIndex, 0)
            keyClick(Qt.Key_Down)
            compare(mentionPopup.currentIndex, 1, "Down with @ popup open must move mention selection")
            compare(composer.text, "@a")
            keyClick(Qt.Key_Up)
            compare(mentionPopup.currentIndex, 0, "Up with @ popup open must move mention selection, not undo/recall")
            compare(composer.text, "@a")
            keyClick(Qt.Key_Escape)
            compare(chat.mentionOpen, false)
            composer.text = ""

            // 4. Edit mode blocks sent-message recall even when the edit field is cleared to empty.
            scene.queuedReplies = [{
                fn: function(req) {
                    verify(req.indexOf("edit:") === 0, "expected edit: request, got " + req)
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "ready",
                            Model: "fixture",
                            Used: 1,
                            View: 1,
                            Chat: chatId,
                            Access: "open",
                            Run: runId,
                            Editing: { Message: 2, Text: "First prompt", Files: false }
                        })
                    }
                }
            }]
            chat.requestEdit(2)
            tryVerify(() => !chat.pending && chat.editSynced && chat.editingActive, 2000)
            pollTimer.stop()
            focusComposerForKeys(chat)
            composer.text = ""
            compare(composer.canUndo, false)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up during edit mode must never recall other sent messages")

            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "ready", Model: "fixture", Used: 1, View: 1, Chat: chatId, Access: "open" })
            }]
            chat.cancelEdit(true)
            tryVerify(() => !chat.pending && !chat.editingActive, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")

            // 5. Read-only states (ended access / trial limit) block recall.
            focusComposerForKeys(chat)
            chat.setChatAccess("ended")
            compare(composer.readOnly, true)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up on read-only ended chat must not recall")
            chat.setChatAccess("open")
            chat.phase = "limit"
            compare(composer.readOnly, true)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up at trial limit must not recall")
            chat.phase = "ready"
            compare(composer.readOnly, false)

            // 6. History panel navigation owns arrows and must not recall into the hidden composer.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    Run: runId,
                    Rev: 1,
                    Archived: 0,
                    Total: 2,
                    Next: "",
                    Rows: [
                        { ID: chatId, Title: "Current chat", Model: "Hydrogen", Time: "10:00", Group: "today", Pinned: false, State: "current" },
                        { ID: otherId, Title: "Other chat", Model: "Hydrogen", Time: "09:50", Group: "today", Pinned: false, State: "" }
                    ]
                })
            }]
            chat.openHistory()
            tryVerify(() => chat.historyOpen && chat.historyPage !== null && chat.historyPage.rowCount === 2, 2000)
            verify(chat.historyPage.focusRow(0, Qt.TabFocusReason))
            keyClick(Qt.Key_Down)
            compare(chat.historyPage.lastRowFocusId, otherId, "Down in history must navigate history rows")
            keyClick(Qt.Key_Up)
            compare(chat.historyPage.lastRowFocusId, chatId, "Up in history must navigate history rows")
            compare(composer.text, "", "arrows in history must not recall into hidden composer")
            chat.closeHistory(false)
            tryCompare(chat, "historyOpen", false, 1000)
            compare(composer.text, "")

            // 6. Once active again, plain Up recalls, while modifiers still guard browsing.
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second prompt", "plain Up in active composer must recall latest sent message")
            for (let i = 0; i < mods.length; ++i) {
                composer.deselect()
                keyClick(Qt.Key_Up, mods[i])
                compare(composer.text, "Second prompt", "modified Up while browsing must not step older")
                composer.deselect()
                keyClick(Qt.Key_Down, mods[i])
                compare(composer.text, "Second prompt", "modified Down while browsing must not exit recall")
            }
            composer.deselect()
            keyClick(Qt.Key_Down)
            compare(composer.text, "")
        }

        function test_arrow_recall_chat_isolation_and_no_leakage() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const idA = "a".repeat(32)
            const idB = "b".repeat(32)
            const idC = "c".repeat(32)
            const blocksA = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Msg A1", Message: 2, Editable: true },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply A1", Message: 3, Status: "done" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Msg A2", Message: 4, Editable: true }
            ]
            const blocksB = [
                { ID: 2, Conversation: 1, Role: "user", Kind: "text", Text: "Msg B1", Message: 2, Editable: true }
            ]
            const openReply = (view, cid, blocks) => ({
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: blocks.length > 0 ? 1 : 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    CanEdit: cid.length > 0,
                    Next: blocks.length + ":0",
                    More: false,
                    Blocks: blocks,
                    Delta: ""
                })
            })

            hydrateChat(chat, { View: 1, Chat: idA, Blocks: blocksA })
            const composer = focusComposerForKeys(chat)

            // Browse in chat A before switching away.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Msg A2")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Msg A1")

            // Switch to chat B: composer starts empty and only recalls chat B's messages.
            scene.queuedReplies = [openReply(2, idB, blocksB), openReply(2, idB, blocksB)]
            chat.openChat(idB)
            tryVerify(() => !chat.pending && chat.viewedChat === idB && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "", "switching from browsing chat A to chat B must not leak A's recalled text")
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Msg B1", "Up in chat B must recall only chat B's message")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Msg B1", "extra Up in chat B must not leak chat A's messages")
            keyClick(Qt.Key_Down)
            compare(composer.text, "")

            // Switch to empty chat C: no leakage from A or B.
            scene.queuedReplies = [openReply(3, idC, []), openReply(3, idC, [])]
            chat.openChat(idC)
            tryVerify(() => !chat.pending && chat.viewedChat === idC && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in empty chat C must not leak earlier chats")

            // New chat: empty, no leakage.
            scene.queuedReplies = [openReply(4, "", []), openReply(4, "", [])]
            chat.newChat(false)
            tryVerify(() => !chat.pending && chat.viewedChat === "" && chat.viewNo === 4 && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up in new chat must not leak earlier chats")

            // Logout clears recalled state cleanly.
            scene.queuedReplies = [openReply(5, idA, blocksA), openReply(5, idA, blocksA)]
            chat.openChat(idA)
            tryVerify(() => !chat.pending && chat.viewedChat === idA && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Msg A2")
            scene.queuedReplies = [{ isError: false, value: JSON.stringify({ State: "closed", Model: "", Used: 1 }) }]
            verify(chat.enqueue("logout"))
            tryCompare(chat, "pending", false, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            hydrateChat(chat, { View: 6, Chat: "", Blocks: [] })
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up after logout must not leak pre-logout messages")
        }

        function recallOpenReply(view, cid, blocks, extra) {
            return {
                isError: false,
                value: JSON.stringify(Object.assign({
                    State: "ready",
                    Model: "fixture",
                    Used: blocks.length > 0 ? 1 : 0,
                    View: view,
                    Chat: cid,
                    Access: "open",
                    Run: "1".repeat(32),
                    Lazy: true,
                    CanEdit: cid.length > 0,
                    Next: blocks.length + ":0",
                    More: false,
                    Blocks: blocks,
                    Delta: ""
                }, extra || {}))
            }
        }

        function test_arrow_recall_skips_unsent_user_blocks() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            hydrateChat(chat, {
                View: 1,
                Chat: chatId,
                Lazy: true,
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Confirmed prompt", Message: 2, Editable: true },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                    { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Cancelled abandoned", Message: 4, Editable: true, Unsent: true },
                    { ID: 4, Conversation: 1, Role: "notice", Kind: "text", Text: "Lượt bị ngắt.", Message: 5, Status: "interrupted" },
                    { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Split unsent part 1 ", Message: 6 },
                    { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "part 2", Message: 6, Editable: true, Unsent: true },
                    { ID: 6, Conversation: 1, Role: "notice", Kind: "text", Text: "Lượt bị ngắt.", Message: 7, Status: "interrupted" }
                ]
            })
            const composer = focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Confirmed prompt", "Up must skip Unsent user blocks and recall confirmed prompt")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Confirmed prompt", "no older confirmed message exists")
            keyClick(Qt.Key_Down)
            compare(composer.text, "")
        }

        function test_arrow_recall_blocks_partial_and_unpolled_confirmed_edit() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            const twoMsgs = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Original first", Message: 2, Editable: true },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Second confirmed", Message: 4, Editable: true },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
            ]
            hydrateChat(chat, { View: 1, Chat: chatId, Lazy: true, Blocks: twoMsgs })
            const composer = focusComposerForKeys(chat)

            // 1. Partial transcript after helperLost mid-pagination (More: true) must block recall.
            scene.queuedReplies = [recallOpenReply(2, chatId, twoMsgs.slice(0, 2), { More: true, Next: "2:0" })]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.morePending, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            chat.serviceOwned = false
            chat.serviceChanged(false)
            compare(chat.helperGone, true)
            compare(chat.morePending, false)
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up on partial transcript after helperLost must not recall page-1 message")

            // Revive back to complete chat.
            scene.queuedReplies = [recallOpenReply(3, chatId, []), recallOpenReply(3, chatId, twoMsgs)]
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => !chat.pending && chat.hasHydrated && !chat.morePending && !chat.helperGone, 2000)
            findByName(chat, "aiPollTimer", []).stop()

            // 2. After an edited turn acks (Turn: sent, no Blocks yet -> sendingTurn.taken), Up must wait for poll
            // instead of recalling the stale un-marked original.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready", Model: "fixture", Used: 1, View: 3, Chat: chatId, Access: "open", Lazy: true,
                    Editing: { Message: 4, Text: "Second confirmed", Files: false }
                })
            }]
            chat.requestEdit(4)
            tryVerify(() => !chat.pending && chat.editSynced, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            typeKeys(" v2")
            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return {
                        isError: false,
                        value: JSON.stringify({
                            State: "streaming", Model: "fixture", Used: 2, View: 3, Chat: chatId, Live: chatId,
                            Access: "open", Lazy: true, Turn: { Token: tok, State: "sent" }
                        })
                    }
                }
            }]
            keyClick(Qt.Key_Return)
            tryVerify(() => !chat.pending && !chat.editingActive && chat.sendingTurn !== null && chat.sendingTurn.taken, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "Up before follow-up poll delivers confirmed edit must not recall stale original")

            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready", Model: "fixture", Used: 2, View: 3, Chat: chatId, Access: "open", Lazy: true,
                    CanEdit: true, Next: "6:0", More: false, Delta: "",
                    Blocks: [
                        { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "Second confirmed v2", Message: 6, Editable: true, Edits: 4 },
                        { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 3", Message: 7, Status: "done" }
                    ]
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.sendingTurn === null, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed v2", "Up after poll must recall confirmed edited text")
        }

        function test_arrow_recall_unwinds_on_edits_poll_and_remote_editing() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            const chat = loadChat(false)
            const chatId = "a".repeat(32)
            hydrateChat(chat, {
                View: 1,
                Chat: chatId,
                Lazy: true,
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Original first", Message: 2, Editable: true },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                    { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Second confirmed", Message: 4, Editable: true },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
                ]
            })
            const composer = focusComposerForKeys(chat)

            // 1. Incremental poll delivering Edits: 2 while browsing must unwind recall so Up cannot show stale original.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready", Model: "fixture", Used: 2, View: 1, Chat: chatId, Access: "open", Lazy: true,
                    CanEdit: true, Next: "6:0", More: false, Delta: "",
                    Blocks: [
                        { ID: 5, Conversation: 1, Role: "user", Kind: "text", Text: "First edited remotely", Message: 6, Editable: true, Edits: 2 },
                        { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 3", Message: 7, Status: "done" }
                    ]
                })
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "", "incremental poll marking an edited-away original must unwind recall")
            keyClick(Qt.Key_Up)
            compare(composer.text, "First edited remotely")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed", "edited-away Original first must stay skipped")
            keyClick(Qt.Key_Down)
            keyClick(Qt.Key_Down)
            compare(composer.text, "")

            // 2. Remote s.Editing arriving while browsing must unwind recall instead of keeping recall active in edit mode.
            keyClick(Qt.Key_Up)
            compare(composer.text, "First edited remotely")
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready", Model: "fixture", Used: 2, View: 1, Chat: chatId, Access: "open", Lazy: true,
                    CanEdit: true, Editing: { Message: 6, Files: false }, Next: "6:0", More: false, Blocks: null, Delta: ""
                })
            }, {
                isError: true,
                error: { name: "com.macosglass.IslandAI1.Error.InvalidEdit" }
            }]
            chat.pollNow()
            tryVerify(() => !chat.pending && chat.editingActive && chat.editUnsynced, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "", "remote Editing while browsing must unwind transient recall text")
            compare(chat.recallBrowsing, false, "remote Editing must clear recallBrowsing")
        }

        function test_arrow_recall_lifetime_across_revive_hide_disconnect_and_same_new() {
            failOnWarning(/TypeError|ReferenceError|Binding loop|Cannot read|Cannot assign/)
            let chat = loadChat(false)
            chatSentinel.createObject(chat)
            const chatId = "a".repeat(32)
            const twoMsgs = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Original first", Message: 2, Editable: true },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 1", Message: 3, Status: "done" },
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Second confirmed", Message: 4, Editable: true },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Reply 2", Message: 5, Status: "done" }
            ]
            hydrateChat(chat, { View: 1, Chat: chatId, Lazy: true, Blocks: twoMsgs })
            let composer = focusComposerForKeys(chat)

            // 1. helperLost + revive on same chat while browsing must unwind recalled text and preserve undone draft redo.
            typeKeys("keep redo")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            chat.serviceOwned = false
            chat.serviceChanged(false)
            scene.queuedReplies = [recallOpenReply(2, chatId, []), recallOpenReply(2, chatId, twoMsgs)]
            chat.serviceOwned = true
            chat.serviceChanged(true)
            tryVerify(() => !chat.pending && chat.hasHydrated && !chat.helperGone, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "", "revive on same chat must not leave recalled text stuck in composer")
            compare(chat.recallBrowsing, false)
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Down)
            compare(composer.text, "keep redo", "undone draft redo stack must survive revive during recall")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")

            // 2. Popup hide (isShown false -> true) and popup destroy/reload while actively browsing recall.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            chat.visible = false
            compare(composer.text, "", "hiding popup while browsing recall must unwind transient recalled text")
            compare(chat.recallBrowsing, false)
            compare(AiDraft.get(chatId).text, "", "hiding popup must not persist recalled text to AiDraft")
            scene.queuedReplies = [recallOpenReply(2, chatId, twoMsgs)]
            chat.visible = true
            tryVerify(() => !chat.pending && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            focusComposerForKeys(chat)
            compare(composer.text, "")
            keyClick(Qt.Key_Down)
            compare(composer.text, "keep redo", "redo must survive popup hide/show during recall")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            scene.forceActiveFocus()
            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            compare(AiDraft.get(chatId).text, "", "destroying popup during recall must not persist recalled text")
            chat = loadChat(false)
            hydrateChat(chat, { View: 2, Chat: chatId, Lazy: true, Blocks: twoMsgs })
            composer = focusComposerForKeys(chat)
            compare(composer.text, "")
            keyClick(Qt.Key_Down)
            compare(composer.text, "keep redo", "redo must survive popup reload during recall")
            keyClick(Qt.Key_Up)
            compare(composer.text, "")

            // 3. disconnected() while browsing recall must unwind recalled text back to empty.
            keyClick(Qt.Key_Up)
            compare(composer.text, "Second confirmed")
            chat.lazy = false
            chat.serviceOwned = false
            chat.serviceChanged(false)
            compare(chat.phase, "offline")
            compare(composer.text, "", "disconnected() must unwind transient recall back to empty")
            compare(chat.recallBrowsing, false)

            // 4. chat-new on same empty "new" key (view 1 -> view 2) while browsing must not leak recalled text.
            hydrateChat(chat, {
                View: 1,
                Chat: "",
                Lazy: false,
                CanEdit: false,
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Old ephemeral prompt" }
                ]
            })
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "Old ephemeral prompt")
            scene.queuedReplies = [recallOpenReply(2, "", [], { Lazy: false, CanEdit: false }),
                                   recallOpenReply(2, "", [], { Lazy: false, CanEdit: false })]
            chat.newChat(false)
            tryVerify(() => !chat.pending && chat.viewNo === 2 && chat.hasHydrated, 2000)
            findByName(chat, "aiPollTimer", []).stop()
            compare(composer.text, "", "chat-new on same new key must not leak old recalled text into new view")
            compare(chat.recallBrowsing, false)
            focusComposerForKeys(chat)
            keyClick(Qt.Key_Up)
            compare(composer.text, "", "new empty view must not recall old view message")
        }
    }
}
