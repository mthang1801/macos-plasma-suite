import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus

Item {
    id: scene
    width: 400
    height: 400

    property var sentRequests: []
    property var queuedReplies: []
    property int destroyedReplies: 0

    Loader {
        id: loader
        width: 368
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

    property var fakeBus: ({
        asyncCall: function(msg, resolve, reject) {
            const req = String(msg.arguments[0])
            scene.sentRequests.push(req)
            const queued = scene.queuedReplies.shift()
            const next = queued && typeof queued.fn === "function" ? queued.fn(req) : queued
            const reply = replyObj.createObject(scene, {
                isError: Boolean(next && next.isError),
                value: next ? next.value : "",
                error: next && next.error !== undefined ? next.error : ({ name: "" })
            })
            Qt.callLater(function() {
                if (reply.isError)
                    reject(reply)
                else
                    resolve(reply)
            })
        }
    })

    TestCase {
        name: "TrialReplyShape"
        when: windowShown

        function cleanup() {
            loader.setSource("")
            scene.sentRequests = []
            scene.queuedReplies = []
        }

        function findPollTimer(chat) {
            for (let i = 0; chat && chat.data && i < chat.data.length; ++i) {
                if (chat.data[i].objectName === "aiPollTimer")
                    return chat.data[i]
            }
            return null
        }

        function findAgentPanel(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (typeof node.acceptPage === "function" && typeof node.countText === "function")
                return node
            if (node.contentItem) {
                const hit = findAgentPanel(node.contentItem, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                const hit = findAgentPanel(node.data[i], seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findAgentPanel(node.children[i], seen)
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

        function loadChat() {
            scene.sentRequests = []
            scene.queuedReplies = []
            scene.destroyedReplies = 0
            loader.setSource("")
            loader.setSource("TrialChat.qml", {
                transportEnabled: false,
                sessionBus: scene.fakeBus
            })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            verify("sessionBus" in loader.item, "TrialChat must expose sessionBus seam")
            return loader.item
        }

        function seedStreaming(chat, panel) {
            chat.acceptPage({
                State: "streaming",
                Model: "fixture",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Giữ lại câu hỏi", Language: "" }
                ]
            }, true)
            chat.hasHydrated = true
            chat.morePending = true
            chat.note = ""
            compare(chat.phase, "streaming")
            compare(chat.used, 1)
            compare(chat.cursor, "1:0")
            compare(panel.blockCount, 1)
        }

        function test_malformed_poll_replies_data() {
            return [
                { tag: "non_json", raw: "RAW_SECRET_NOT_JSON{" },
                { tag: "empty_string", raw: "" },
                { tag: "json_array", raw: '["RAW_SECRET_ARR"]' },
                { tag: "json_null", raw: "null" },
                { tag: "json_string", raw: '"RAW_SECRET_STR"' },
                { tag: "json_number", raw: "42" },
                { tag: "missing_all", raw: "{}" },
                { tag: "missing_used_next", raw: '{"State":"ready","Model":"RAW_SECRET_MDL"}' },
                { tag: "missing_next_on_poll", raw: '{"State":"ready","Model":"fixture","Used":1,"More":false}' },
                { tag: "missing_more_on_poll", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"1:0"}' },
                { tag: "bad_state", raw: '{"State":"RAW_SECRET_STATE","Model":"fixture","Used":1,"Next":"1:0","More":false,"Blocks":[],"Delta":""}' },
                { tag: "proto_state", raw: '{"State":"__proto__","Model":"fixture","Used":1,"Next":"1:0","More":false,"Blocks":[],"Delta":""}' },
                { tag: "bad_used_type", raw: '{"State":"ready","Model":"fixture","Used":"1","Next":"1:0","More":false,"Blocks":[],"Delta":""}' },
                { tag: "negative_used", raw: '{"State":"ready","Model":"fixture","Used":-1,"Next":"1:0","More":false,"Blocks":[],"Delta":""}' },
                { tag: "bad_model_type", raw: '{"State":"ready","Model":123,"Used":1,"Next":"1:0","More":false,"Blocks":[],"Delta":""}' },
                { tag: "bad_next_cursor", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"RAW_SECRET_CUR","More":false,"Blocks":[],"Delta":""}' },
                { tag: "bad_blocks_type", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"1:0","More":false,"Blocks":"RAW_SECRET_BLK","Delta":""}' },
                { tag: "null_block_element", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"2:0","More":false,"Blocks":[null],"Delta":""}' },
                { tag: "primitive_block_element", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"2:0","More":false,"Blocks":["RAW_SECRET_ELEM"],"Delta":""}' },
                { tag: "bad_delta_type", raw: '{"State":"ready","Model":"fixture","Used":1,"Next":"1:0","More":false,"Blocks":[],"Delta":123}' },
                { tag: "bad_tail_type", raw: '{"State":"streaming","Model":"fixture","Used":1,"Next":"1:1","More":false,"Tail":"RAW_SECRET_TAIL"}' },
                { tag: "bad_tail_keep", raw: '{"State":"streaming","Model":"fixture","Used":1,"Next":"1:1","More":false,"Tail":{"Keep":-1}}' },
                { tag: "bad_tail_append", raw: '{"State":"streaming","Model":"fixture","Used":1,"Next":"1:1","More":false,"Tail":{"Keep":0,"Append":123}}' },
                { tag: "bad_tail_blocks_type", raw: '{"State":"streaming","Model":"fixture","Used":1,"Next":"1:1","More":false,"Tail":{"Keep":0,"Blocks":"RAW_SECRET_TB"}}' },
                { tag: "bad_tail_block_elem", raw: '{"State":"streaming","Model":"fixture","Used":1,"Next":"1:1","More":false,"Tail":{"Keep":0,"Blocks":[null]}}' }
            ]
        }

        function test_malformed_poll_replies(data) {
            failOnWarning(/Cannot assign to non-existent property|SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|RAW_SECRET|org\.kde\.plasma\.workspace\.dbus/)
            const chat = loadChat()
            const panel = findAgentPanel(chat, [])
            const pollTimer = findPollTimer(chat)
            verify(panel !== null && pollTimer !== null, "AgentPanel and pollTimer must exist")

            seedStreaming(chat, panel)
            chat.transportEnabled = true
            chat.stopQueued = true

            scene.queuedReplies = [{ isError: false, value: data.raw }]
            chat.pollNow()
            compare(chat.pending, true)
            tryCompare(chat, "pending", false, 2000)
            tryVerify(() => scene.destroyedReplies >= 1, 2000)
            compare(scene.destroyedReplies, 1)

            verify(chat.phase !== "streaming", "malformed reply must leave streaming phase")
            compare(chat.phase, "failed", "malformed reply must move to failed phase")
            compare(chat.stopQueued, false, "malformed reply must clear stopQueued")
            compare(chat.morePending, false, "malformed reply must clear morePending")
            compare(pollTimer.running, false, "malformed reply must stop polling")
            compare(chat.note, "Phản hồi từ dịch vụ không hợp lệ.", "must show fixed Vietnamese error notice")
            verify(chat.note.indexOf("RAW_SECRET") === -1, "error notice must not echo raw payload")
            compare(panel.blockCount, 1, "transcript must be kept on protocol error")
            compare(panel.countText("Giữ lại câu hỏi"), 1)
            compare(scene.sentRequests.length, 1, "must not auto-resend or dispatch queued stop")
            compare(scene.sentRequests[0], "poll:edit:1:0")

            wait(100)
            compare(scene.sentRequests.length, 1, "polling must stay stopped after protocol error")

            // Next valid page must clear the fixed protocol error and recover cleanly.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    Next: "2:0",
                    More: false,
                    Delta: "",
                    Blocks: [
                        { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Giữ lại câu hỏi", Language: "" },
                        { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phục hồi tốt", Language: "" }
                    ]
                })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            tryCompare(scene, "destroyedReplies", 2, 2000)

            compare(chat.phase, "ready", "valid page after error must restore ready phase")
            compare(chat.note, "", "valid page after error must clear protocol error notice")
            compare(chat.cursor, "2:0")
            compare(panel.blockCount, 2)
            compare(panel.countText("Giữ lại câu hỏi"), 1)
            compare(panel.countText("Phục hồi tốt"), 1)
            compare(pollTimer.running, false)
            compare(scene.sentRequests.length, 2)
            compare(scene.sentRequests[1], "poll:edit:1:0")
        }

        function test_malformed_send_reply_keeps_composer_and_no_resend() {
            failOnWarning(/SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|RAW_SECRET|org\.kde\.plasma\.workspace\.dbus/)
            const chat = loadChat()
            const panel = findAgentPanel(chat, [])
            const composer = findComposer(chat, [])
            const pollTimer = findPollTimer(chat)
            verify(panel !== null && composer !== null && pollTimer !== null)

            chat.acceptPage({
                State: "ready",
                Model: "fixture",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Tin cũ", Language: "" }
                ]
            }, true)
            chat.hasHydrated = true
            chat.transportEnabled = true
            composer.text = "Câu hỏi chưa gửi được"

            scene.queuedReplies = [{ isError: false, value: "RAW_SECRET_BROKEN" }]
            chat.submit()
            compare(chat.pending, true)
            tryCompare(chat, "pending", false, 2000)
            tryCompare(scene, "destroyedReplies", 1, 2000)

            compare(chat.phase, "failed")
            compare(chat.stopQueued, false)
            compare(pollTimer.running, false)
            compare(chat.note, "Phản hồi từ dịch vụ không hợp lệ.")
            compare(composer.text, "Câu hỏi chưa gửi được", "malformed send reply must keep composer text")
            compare(panel.blockCount, 1, "transcript must be kept")
            compare(panel.countText("Tin cũ"), 1)
            compare(scene.sentRequests.length, 1, "must not auto-resend prompt")
            verify(scene.sentRequests[0].indexOf("turn:") === 0)
            const sentTurn = JSON.parse(scene.sentRequests[0].slice(5))
            compare(sentTurn.Text, "Câu hỏi chưa gửi được")
            compare(sentTurn.Items, [])
            compare(sentTurn.Confirm, false)
            compare(sentTurn.Chat, "")
            verify(typeof sentTurn.Token === "string" && sentTurn.Token.length > 0)

            wait(100)
            compare(scene.sentRequests.length, 1)

            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    Next: "1:0",
                    More: false,
                    Delta: "",
                    Blocks: null
                })
            }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            tryCompare(scene, "destroyedReplies", 2, 2000)
            compare(chat.phase, "ready")
            compare(chat.note, "")
            compare(panel.blockCount, 1)
        }

        function test_valid_status_ack_clears_composer_and_schedules_poll() {
            failOnWarning(/SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|org\.kde\.plasma\.workspace\.dbus/)
            const chat = loadChat()
            const composer = findComposer(chat, [])
            const pollTimer = findPollTimer(chat)
            verify(composer !== null && pollTimer !== null)

            chat.acceptPage({
                State: "ready",
                Model: "fixture",
                Used: 1,
                Next: "0:0",
                More: false,
                Delta: "",
                Blocks: null
            }, true)
            chat.hasHydrated = true
            chat.transportEnabled = true
            composer.text = "Hỏi thử"

            scene.queuedReplies = [{
                fn: function(req) {
                    const tok = JSON.parse(req.slice(5)).Token
                    return { isError: false, value: JSON.stringify({ State: "streaming", Model: "fixture", Used: 2, Turn: { Token: tok, State: "sent" } }) }
                }
            }]
            chat.submit()
            tryCompare(chat, "pending", false, 2000)
            tryVerify(() => scene.destroyedReplies >= 1, 2000)
            compare(scene.destroyedReplies, 1)
            compare(chat.phase, "streaming")
            compare(chat.used, 2)
            compare(composer.text, "")
            compare(pollTimer.running, true)
            pollTimer.stop()
        }

        function test_session_bus_defaults_to_dbus_session_bus() {
            failOnWarning(/Cannot assign to non-existent property|SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject/)
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null)
            verify("sessionBus" in loader.item, "TrialChat must expose sessionBus")
            compare(loader.item.sessionBus, DBus.SessionBus, "sessionBus must default to DBus.SessionBus")
        }

        function test_stop_close_and_disconnect_during_protocol_error() {
            failOnWarning(/Cannot assign to non-existent property|SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|RAW_SECRET|org\.kde\.plasma\.workspace\.dbus/)
            const chat = loadChat()
            const panel = findAgentPanel(chat, [])
            const composer = findComposer(chat, [])
            const pollTimer = findPollTimer(chat)
            verify(panel !== null && composer !== null && pollTimer !== null)

            seedStreaming(chat, panel)
            composer.text = "Chưa gửi"
            chat.transportEnabled = true

            // Trigger protocol error first.
            scene.queuedReplies = [{ isError: false, value: "RAW_SECRET_BAD_POLL" }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "failed")
            compare(chat.note, "Phản hồi từ dịch vụ không hợp lệ.")

            // Malformed reply to logout must keep failed state without wedging pending or leaking payload.
            scene.queuedReplies = [{ isError: false, value: "RAW_SECRET_BAD_LOGOUT" }]
            chat.dispatch("logout")
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "failed")
            compare(chat.note, "Phản hồi từ dịch vụ không hợp lệ.")
            verify(chat.note.indexOf("RAW_SECRET") === -1)
            compare(panel.blockCount, 1)
            compare(pollTimer.running, false)

            // Valid Go broker close reply on logout clears transcript, composer, and protocolErrorNote.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "closed", Model: "", Used: 1 })
            }]
            chat.dispatch("logout")
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "closed")
            compare(chat.note, "")
            compare(chat.modelName, "Gemini")
            compare(panel.blockCount, 0)
            compare(composer.text, "")
            compare(pollTimer.running, false)

            // Reconnect from closed moves through offline -> valid broker state.
            scene.queuedReplies = [{
                isError: false,
                value: JSON.stringify({ State: "login", Model: "", Used: 0, Next: "0:0", More: false, Blocks: null, Delta: "" })
            }]
            chat.reconnect()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "login")
            compare(pollTimer.running, true)
            pollTimer.stop()

            // Protocol error followed by D-Bus disconnect (e.g. ServiceUnknown on stop) clears stale protocolErrorNote.
            scene.queuedReplies = [{ isError: false, value: "RAW_SECRET_AGAIN" }]
            chat.pollNow()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "failed")
            compare(chat.note, "Phản hồi từ dịch vụ không hợp lệ.")

            scene.queuedReplies = [{
                isError: true,
                value: "",
                error: { name: "org.freedesktop.DBus.Error.ServiceUnknown" }
            }]
            chat.requestStop()
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "offline")
            compare(chat.note, "", "disconnect after protocol error must clear stale protocolErrorNote")
            compare(pollTimer.running, false)
        }

        function test_all_go_broker_states_accepted() {
            failOnWarning(/Cannot assign to non-existent property|SyntaxError|TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|org\.kde\.plasma\.workspace\.dbus/)
            const chat = loadChat()
            const pollTimer = findPollTimer(chat)
            verify(pollTimer !== null)
            chat.transportEnabled = true

            const states = [
                { state: "login", model: "", used: 0, expectPoll: true },
                { state: "connecting", model: "", used: 1, expectPoll: true },
                { state: "ready", model: "gemini-4-hydrogen-medium", used: 1, expectPoll: false },
                { state: "streaming", model: "fixture", used: 2, expectPoll: true },
                { state: "interrupted", model: "fixture", used: 2, expectPoll: false },
                { state: "limit", model: "fixture", used: 5, expectPoll: false },
                { state: "failed", model: "fixture", used: 5, expectPoll: false },
                { state: "closed", model: "", used: 5, expectPoll: false }
            ]
            for (let i = 0; i < states.length; ++i) {
                const st = states[i]
                scene.queuedReplies = [{
                    isError: false,
                    value: JSON.stringify({
                        State: st.state,
                        Model: st.model,
                        Used: st.used,
                        Next: "0:0",
                        More: false,
                        Blocks: null,
                        Delta: ""
                    })
                }]
                chat.pollNow()
                tryCompare(chat, "pending", false, 2000)
                compare(chat.phase, st.state, "broker state " + st.state + " must be accepted")
                compare(chat.used, st.used)
                compare(pollTimer.running, st.expectPoll, "pollTimer state for " + st.state)
                pollTimer.stop()
            }
        }
    }
}
