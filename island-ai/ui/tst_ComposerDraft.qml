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
    }
}
