import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T
import QtQuick.Window
import QtTest

Item {
    id: scene
    width: 440
    height: 600

    property int chatCreated: 0
    property int chatDestroyed: 0
    property int panelCreated: 0
    property int panelDestroyed: 0
    property int innerPanelDestroyed: 0
    property var chatDestroyedFlags: ({})
    property var panelDestroyedFlags: ({})
    property int currentCycle: -1
    property var postDestroyEvents: []

    QtObject {
        id: stubTheme
        readonly property bool dark: false
        readonly property color bg: "#ffffff"
        readonly property color fg: "#111418"
        readonly property color sub: "#4b5563"
        readonly property color card: "#f4f6f9"
        readonly property color line: "#68707a"
        readonly property color surface: "#f2f4f7"
        readonly property color field: "#ffffff"
        readonly property color button: "#e6e9ef"
        readonly property color border: "#68707a"
        readonly property color text: "#111418"
        readonly property color muted: "#4b5563"
        readonly property color accent: "#0b57d0"
        readonly property color accentText: "#ffffff"
        readonly property color sparkle: "#0f766e"
        readonly property color chipBg: "#e8ecf2"
        readonly property color chipBorder: "#b8c0cc"
        readonly property color userBubble: "#e8f0fe"
        readonly property color userBorder: "#b8d0fa"
        readonly property color codeSurface: "#f4f6f9"
        readonly property color codeHeader: "#e8ecf2"
        readonly property color codeBorder: "#b8c0cc"
        readonly property color diffSurface: "#f3f7f5"
        readonly property color noticeSurface: "#eef1f5"
        readonly property color errorSurface: "#fef2f2"
        readonly property color errorBorder: "#b91c1c"
        readonly property color errorText: "#991b1b"
    }

    // Main host matching tst_TrialGeometry.qml for create/destroy and replay tests.
    T.Control {
        id: host
        width: 368
        height: popupLayout.implicitHeight
        padding: 0
        background: Rectangle { color: "#ffffff" }
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader {
                id: loader
                Layout.fillWidth: true
                active: true
            }
        }
    }

    // Hidden-container host (ancestor Item hidden while Loader remains active).
    Item {
        id: collapsedHost
        width: 368
        height: 350
        visible: true
        Loader {
            id: hostLoader
            width: parent.width
            active: true
        }
    }

    // Separate Window host matching IslandMorphWindow / Plasma Dialog collapse
    // where Loader.active remains true while Window.window.visible becomes false.
    Window {
        id: subWin
        width: 368
        height: 360
        visible: false
        color: "#ffffff"
        ColumnLayout {
            id: subLayout
            width: parent.width
            Loader {
                id: subLoader
                Layout.fillWidth: true
                active: true
            }
        }
    }

    Component {
        id: trialChatWrapper
        TrialChat {
            readonly property int cycleId: scene.currentCycle
            transportEnabled: false
            availableHeight: 350
            Component.onCompleted: {
                scene.chatCreated += 1
                scene.chatDestroyedFlags[cycleId] = false
            }
            Component.onDestruction: {
                scene.chatDestroyed += 1
                scene.chatDestroyedFlags[cycleId] = true
            }
        }
    }

    Component {
        id: agentPanelWrapper
        AgentPanel {
            readonly property int cycleId: scene.currentCycle
            width: 368
            height: 260
            colors: stubTheme
            placeholderText: "test"
            Component.onCompleted: {
                scene.panelCreated += 1
                scene.panelDestroyedFlags[cycleId] = false
            }
            Component.onDestruction: {
                scene.panelDestroyed += 1
                scene.panelDestroyedFlags[cycleId] = true
            }
        }
    }

    // Child sentinel parented to an inner QObject (e.g. TrialChat's AgentPanel)
    // so C++ ~QObject() destruction is observed reliably without QObject::destroyed.
    Component {
        id: innerPanelSentinel
        QtObject {
            Component.onDestruction: scene.innerPanelDestroyed += 1
        }
    }

    TestCase {
        name: "AgentLifecycle"
        when: windowShown

        function isTextNode(n) { return n instanceof Text || n instanceof TextEdit }

        function isFrameAnimation(n) {
            return typeof FrameAnimation !== "undefined" && n instanceof FrameAnimation
        }

        function timerDesc(n) {
            if (isFrameAnimation(n))
                return "FrameAnimation(objectName=" + n.objectName + ")"
            return "Timer(objectName=" + n.objectName + ", interval=" + n.interval + ", repeat=" + n.repeat + ")"
        }

        function findAll(node, pred, out, seen) {
            if (!node || !node.visible || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                findAll(node.contentItem, pred, out, seen)
            if (node.footerItem)
                findAll(node.footerItem, pred, out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen)
            return out
        }

        function findSchedulers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            // Styled scroll bars own their fade timers (org.kde.desktop).
            if (node instanceof T.ScrollBar) return out
            if (node instanceof Timer || isFrameAnimation(node))
                out.push(node)
            if (node.contentItem)
                findSchedulers(node.contentItem, out, seen)
            if (node.footerItem)
                findSchedulers(node.footerItem, out, seen)
            for (let i = 0; node.resources && i < node.resources.length; ++i)
                findSchedulers(node.resources[i], out, seen)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findSchedulers(node.data[i], out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findSchedulers(node.children[i], out, seen)
            return out
        }

        function findPollTimer(chat) {
            for (let i = 0; chat && chat.data && i < chat.data.length; ++i) {
                if (chat.data[i] instanceof Timer)
                    return chat.data[i]
            }
            return null
        }

        function findAgentPanel(node, seen) {
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (typeof node.acceptPage === "function" && typeof node.clearAll === "function"
                    && node.committedCount !== undefined && node.previewOffset !== undefined)
                return node
            if (node.contentItem) {
                let hit = findAgentPanel(node.contentItem, seen)
                if (hit) return hit
            }
            for (let i = 0; node.data && i < node.data.length; ++i) {
                let hit = findAgentPanel(node.data[i], seen)
                if (hit) return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                let hit = findAgentPanel(node.children[i], seen)
                if (hit) return hit
            }
            return null
        }

        function make32KiBPages() {
            const blocks = []
            let id = 1
            blocks.push({
                ID: id, Conversation: 1, Role: "user", Kind: "text",
                Text: "Hãy tạo báo cáo Markdown dài hơn 32 KiB gồm tiêu đề, danh sách và mã Go.", Language: ""
            })
            id += 1
            const sections = [
                { Kind: "heading", Text: "Phần phân tích <b>chi tiết</b> bộ nhớ Plasma", Language: "" },
                { Kind: "text", Text: "Đoạn mô tả gồm <b>đậm</b>, <i>nghiêng</i> và <font face=\"monospace\">smaps_rollup</font>. ".repeat(14), Language: "" },
                { Kind: "list", Text: "Mục kiểm tra: giữ PSS rảnh trong ngưỡng 5 MiB và hủy Loader khi đóng tab AI. ".repeat(10), Language: "" },
                { Kind: "code", Language: "go", Text:
                    "package sample\n\nimport \"fmt\"\n\nfunc report(cycle int, pss int) {\n"
                    + "    // Dòng mẫu kiểm tra cuộn ngang và cấp phát QML delegate.\n"
                    + "    fmt.Printf(\"cycle=%d pss=%d\\n\", cycle, pss)\n}\n".repeat(4) }
            ]
            let totalBytes = 0
            let idx = 0
            while (totalBytes < 33000) {
                const tpl = sections[idx % sections.length]
                const text = "[" + (idx + 1) + "] " + tpl.Text
                blocks.push({
                    ID: id, Conversation: 1, Role: "assistant",
                    Kind: tpl.Kind, Text: text, Language: tpl.Language
                })
                // UTF-8 byte length approximation via encodeURIComponent.
                totalBytes += decodeURIComponent(encodeURIComponent(text)).length > 0
                    ? unescape(encodeURIComponent(text)).length
                    : text.length
                idx += 1
            }
            const pages = []
            let offset = 0
            while (offset < blocks.length) {
                let pageBytes = 0
                const slice = []
                while (offset < blocks.length && slice.length < 20) {
                    const b = blocks[offset]
                    const blen = unescape(encodeURIComponent(b.Text)).length
                    if (slice.length > 0 && pageBytes + blen > 20480)
                        break
                    slice.push(b)
                    pageBytes += blen
                    offset += 1
                }
                pages.push({
                    State: "ready",
                    Model: "fixture",
                    Used: 1,
                    Next: offset + ":0",
                    More: offset < blocks.length,
                    Blocks: slice,
                    Delta: ""
                })
            }
            return { pages: pages, blockCount: blocks.length, byteCount: totalBytes }
        }

        function cleanup() {
            if (loader.item && "transportEnabled" in loader.item)
                loader.item.transportEnabled = false
            if (subLoader.item && "transportEnabled" in subLoader.item)
                subLoader.item.transportEnabled = false
            if (hostLoader.item && "transportEnabled" in hostLoader.item)
                hostLoader.item.transportEnabled = false
            loader.sourceComponent = undefined
            subLoader.sourceComponent = undefined
            hostLoader.sourceComponent = undefined
            subWin.visible = false
            collapsedHost.visible = true
            wait(10)
        }

        function init() {
            scene.chatCreated = 0
            scene.chatDestroyed = 0
            scene.panelCreated = 0
            scene.panelDestroyed = 0
            scene.innerPanelDestroyed = 0
            scene.chatDestroyedFlags = ({})
            scene.panelDestroyedFlags = ({})
            scene.currentCycle = -1
            scene.postDestroyEvents = []
        }

        // Pins production behavior in IslandMorphWindow / IslandPopup where
        // Loader.active stays true while the window is hidden: enables
        // transportEnabled after load so pollTimer genuinely starts and
        // onIsShownChanged/schedulePoll/pollNow exercise the !isShown guards
        // (not early !transportActive returns). Hiding synchronously before the
        // 40 ms pollTimer fires keeps the test free of D-Bus Dispatch traffic.
        function test_hidden_window_stops_timers_and_polls() {
            scene.currentCycle = 0
            subWin.visible = true
            subLoader.sourceComponent = trialChatWrapper
            tryVerify(() => subLoader.status === Loader.Ready && subLoader.item !== null, 1000)
            const chat = subLoader.item
            waitForPolish(subLayout)
            tryCompare(chat, "isShown", true, 500)

            chat.acceptPage({
                State: "streaming",
                Model: "fixture",
                Used: 1,
                Next: "1:10",
                More: true,
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Đang mở", Language: "" }],
                Delta: "Đang trả lời..."
            })
            waitForPolish(subLayout)
            wait(50)

            const pollTimer = findPollTimer(chat)
            verify(pollTimer !== null, "Expected pollTimer directly on TrialChat")
            const watched = findSchedulers(chat, [], [])
            verify(watched.length >= 2, "Expected at least pollTimer and tailLayout in panel tree")

            // Enable transport after load and arm pollTimer while shown.
            chat.transportEnabled = true
            verify(chat.transportActive, "transportActive must be true before hiding")
            chat.schedulePoll(true)
            compare(pollTimer.running, true, "pollTimer must actually start while window is shown")

            const events = []
            for (let i = 0; i < watched.length; ++i) {
                const s = watched[i]
                const desc = timerDesc(s)
                s.runningChanged.connect(function() {
                    if (s.running)
                        events.push("started:" + desc)
                })
                if (typeof s.triggered === "function") {
                    s.triggered.connect(function() {
                        events.push("triggered:" + desc)
                    })
                }
            }
            chat.pendingChanged.connect(function() {
                if (chat.pending)
                    events.push("pending:true")
            })

            // Collapse host window synchronously before 40 ms pollTimer fires.
            subWin.visible = false
            tryCompare(chat, "isShown", false, 500)
            compare(pollTimer.running, false, "onIsShownChanged must stop running pollTimer immediately on window hide")

            // Exercise TrialChat scheduling entry points while hidden with transportActive=true.
            chat.schedulePoll(true)
            chat.pollNow()
            compare(pollTimer.running, false, "schedulePoll must not arm pollTimer while hidden")
            compare(chat.pending, false, "pollNow must not dispatch while hidden")

            // Observe for > 2 s of test time without discarding early post-hide events.
            const runningFound = []
            for (let step = 0; step < 42; ++step) {
                wait(50)
                const cur = findSchedulers(chat, [], [])
                for (let j = 0; j < cur.length; ++j) {
                    if (cur[j].running)
                        runningFound.push("t=" + ((step + 1) * 50) + "ms:" + timerDesc(cur[j]))
                }
            }
            compare(chat.phase, "streaming", "Hidden panel must stay in streaming without polling/disconnecting")
            compare(events.length, 0, "Zero timer/poll starts expected while window hidden: " + events.join(", "))
            compare(runningFound.length, 0, "Zero running Timers/FrameAnimations expected while window hidden: " + runningFound.join(", "))
        }

        // Pins production behavior for a collapsed ancestor container (visible: false
        // while Window.window.visible remains true): pollTimer genuinely starts while
        // visible, stops immediately when ancestor hides, and stays stopped under
        // schedulePoll/pollNow over >= 2 s with transportActive=true.
        function test_hidden_container_stops_timers_and_polls() {
            scene.currentCycle = 0
            collapsedHost.visible = true
            hostLoader.sourceComponent = trialChatWrapper
            tryVerify(() => hostLoader.status === Loader.Ready && hostLoader.item !== null, 1000)
            const chat = hostLoader.item
            wait(50)
            tryCompare(chat, "isShown", true, 500)

            chat.acceptPage({
                State: "streaming",
                Model: "fixture",
                Used: 1,
                Next: "1:8",
                More: true,
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Container test", Language: "" }],
                Delta: "chunk..."
            })
            wait(50)

            const pollTimer = findPollTimer(chat)
            verify(pollTimer !== null, "Expected pollTimer directly on TrialChat")
            chat.transportEnabled = true
            verify(chat.transportActive, "transportActive must be true before hiding")
            chat.schedulePoll(true)
            compare(pollTimer.running, true, "pollTimer must actually start while container is visible")

            const events = []
            const watched = findSchedulers(chat, [], [])
            for (let i = 0; i < watched.length; ++i) {
                const s = watched[i]
                const desc = timerDesc(s)
                s.runningChanged.connect(function() {
                    if (s.running)
                        events.push("started:" + desc)
                })
                if (typeof s.triggered === "function") {
                    s.triggered.connect(function() {
                        events.push("triggered:" + desc)
                    })
                }
            }
            chat.pendingChanged.connect(function() {
                if (chat.pending)
                    events.push("pending:true")
            })

            collapsedHost.visible = false
            tryCompare(chat, "isShown", false, 500)
            compare(pollTimer.running, false, "onIsShownChanged must stop running pollTimer immediately on container hide")

            chat.schedulePoll(true)
            chat.pollNow()
            compare(pollTimer.running, false, "schedulePoll must not arm pollTimer while container hidden")
            compare(chat.pending, false, "pollNow must not dispatch while container hidden")

            const runningFound = []
            for (let step = 0; step < 42; ++step) {
                wait(50)
                const cur = findSchedulers(chat, [], [])
                for (let j = 0; j < cur.length; ++j) {
                    if (cur[j].running)
                        runningFound.push("t=" + ((step + 1) * 50) + "ms:" + timerDesc(cur[j]))
                }
            }
            compare(chat.phase, "streaming", "Hidden container panel must stay in streaming without polling")
            compare(events.length, 0, "Zero timer/poll starts expected while container hidden: " + events.join(", "))
            compare(runningFound.length, 0, "Zero running Timers/FrameAnimations expected while container hidden: " + runningFound.join(", "))
        }

        // Pins production behavior when a user copies a code snippet and immediately
        // hides the host window while Loader.active remains true: AgentPanel's
        // copiedReset Timer (1400 ms one-shot UI feedback) must be bounded, never
        // repeat/re-arm, and leave zero running timers and a reset "Sao chép" label.
        function test_hidden_window_stops_copy_timer() {
            scene.currentCycle = 0
            subWin.visible = true
            subLoader.sourceComponent = trialChatWrapper
            tryVerify(() => subLoader.status === Loader.Ready && subLoader.item !== null, 1000)
            const chat = subLoader.item
            chat.acceptPage({
                State: "ready",
                Model: "fixture",
                Used: 1,
                Next: "1:0",
                More: false,
                Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: "fmt.Println(42)" }]
            })
            waitForPolish(subLayout)
            wait(50)

            const btns = findAll(chat, n => n.objectName === "copyCode", [], [])
            compare(btns.length, 1, "Expected one visible copyCode button")
            mouseClick(btns[0], btns[0].width / 2, btns[0].height / 2)
            tryCompare(btns[0], "text", "Đã chép", 350)

            subWin.visible = false
            tryCompare(chat, "isShown", false, 500)

            // Immediately after hide: no FrameAnimation or repeating/unbounded timer may run.
            const initialRunning = findSchedulers(chat, [], []).filter(s => s.running)
            for (let i = 0; i < initialRunning.length; ++i) {
                verify(!isFrameAnimation(initialRunning[i]), "No FrameAnimation expected after hide")
                compare(initialRunning[i].repeat, false, "Only a single-shot feedback timer may briefly finish after copy: " + timerDesc(initialRunning[i]))
                verify(initialRunning[i].interval <= 2000, "Copy feedback timer interval must be bounded (<=2000ms): " + timerDesc(initialRunning[i]))
            }

            // Within the bounded 1400 ms feedback window, all timers stop and label resets.
            tryVerify(() => findSchedulers(chat, [], []).every(s => !s.running), 2000, "Copy feedback timer must stop within 2 s while hidden")
            compare(btns[0].text, "Sao chép", "Copy button label must reset to Sao chép rather than staying stuck on Đã chép")

            // Confirm no timer re-arms afterwards.
            for (let step = 0; step < 10; ++step) {
                wait(50)
                const stillRunning = findSchedulers(chat, [], []).filter(s => s.running)
                compare(stillRunning.length, 0, "No timer may re-arm after copy feedback completes: " + stillRunning.map(timerDesc).join(", "))
            }
        }

        // Pins Loader create/destroy hygiene across 20 cycles with a 32 KiB
        // synthetic Markdown/code/list answer: every TrialChat and AgentPanel
        // created must emit Component.onDestruction and no Timer/poll may fire
        // after destruction.
        function test_twenty_create_destroy_cycles_32k() {
            const payload = make32KiBPages()
            verify(payload.byteCount >= 32768, "Synthetic answer must be >= 32 KiB, got " + payload.byteCount)

            const cycles = 20
            let innerPanelsSeen = 0

            for (let c = 0; c < cycles; ++c) {
                scene.currentCycle = c
                loader.sourceComponent = trialChatWrapper
                tryVerify(() => loader.status === Loader.Ready && loader.item !== null, 1000)
                const chat = loader.item
                for (let p = 0; p < payload.pages.length; ++p)
                    chat.acceptPage(payload.pages[p], p === 0)
                waitForPolish(popupLayout)
                wait(10)

                const innerPanel = findAgentPanel(chat, [])
                if (innerPanel) {
                    innerPanelsSeen += 1
                    innerPanelSentinel.createObject(innerPanel)
                }

                // Track every scheduler inside TrialChat so post-destruction fires fail.
                const scheds = findSchedulers(chat, [], [])
                for (let s = 0; s < scheds.length; ++s) {
                    const obj = scheds[s]
                    const desc = timerDesc(obj)
                    const cid = c
                    obj.runningChanged.connect(function() {
                        if (scene.chatDestroyedFlags[cid] && obj.running)
                            scene.postDestroyEvents.push("chat-cycle-" + cid + "-started-" + desc)
                    })
                    if (typeof obj.triggered === "function") {
                        obj.triggered.connect(function() {
                            if (scene.chatDestroyedFlags[cid])
                                scene.postDestroyEvents.push("chat-cycle-" + cid + "-triggered-" + desc)
                        })
                    }
                }
                const cid = c
                chat.pendingChanged.connect(function() {
                    if (scene.chatDestroyedFlags[cid] && chat.pending)
                        scene.postDestroyEvents.push("chat-cycle-" + cid + "-pending-true")
                })

                loader.sourceComponent = undefined
                tryVerify(() => loader.item === null, 500)
                tryVerify(() => scene.chatDestroyedFlags[cid] === true, 500)
            }

            // Directly wrap AgentPanel too so Component.onDestruction is counted
            // without modifying TrialChat.qml or AgentPanel.qml.
            for (let c = 0; c < cycles; ++c) {
                scene.currentCycle = 100 + c
                hostLoader.sourceComponent = agentPanelWrapper
                tryVerify(() => hostLoader.status === Loader.Ready && hostLoader.item !== null, 1000)
                const panel = hostLoader.item
                for (let p = 0; p < payload.pages.length; ++p)
                    panel.acceptPage(payload.pages[p], p === 0)
                wait(10)

                const scheds = findSchedulers(panel, [], [])
                for (let s = 0; s < scheds.length; ++s) {
                    const obj = scheds[s]
                    const desc = timerDesc(obj)
                    const cid = 100 + c
                    if (typeof obj.triggered === "function") {
                        obj.triggered.connect(function() {
                            if (scene.panelDestroyedFlags[cid])
                                scene.postDestroyEvents.push("panel-cycle-" + cid + "-triggered-" + desc)
                        })
                    }
                }

                const cid = 100 + c
                hostLoader.sourceComponent = undefined
                tryVerify(() => hostLoader.item === null, 500)
                tryVerify(() => scene.panelDestroyedFlags[cid] === true, 500)
            }

            if (typeof gc === "function")
                gc()
            wait(200)

            compare(scene.chatCreated, cycles, "Expected " + cycles + " TrialChat creations")
            compare(scene.chatDestroyed, cycles, "Every created TrialChat must emit Component.onDestruction")
            compare(scene.panelCreated, cycles, "Expected " + cycles + " AgentPanel creations")
            compare(scene.panelDestroyed, cycles, "Every created AgentPanel must emit Component.onDestruction")
            compare(innerPanelsSeen, cycles, "Expected to locate inner AgentPanel in every TrialChat cycle")
            compare(scene.innerPanelDestroyed, cycles, "Every inner AgentPanel inside TrialChat must be destroyed")
            compare(scene.postDestroyEvents.length, 0, "No timer or poll may fire after destruction: " + scene.postDestroyEvents.join(", "))
        }

        // Pins production replay path (dispatch("poll:0:0", true) -> acceptPage(p, true)):
        // after destroying and re-creating TrialChat, replaying committed pages and
        // any in-flight streaming delta restores the transcript without duplicates.
        function test_reopen_replays_without_duplicates() {
            const page1 = {
                State: "ready", Model: "fixture", Used: 2, Next: "3:0", More: true, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi replay 1", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Tiêu đề replay", Language: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "fmt.Println(\"replay\")", Language: "go" }
                ]
            }
            const page2 = {
                State: "ready", Model: "fixture", Used: 2, Next: "5:0", More: false, Delta: "",
                Blocks: [
                    { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi replay 2", Language: "" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Kết quả cuối replay", Language: "" }
                ]
            }

            // First open.
            scene.currentCycle = 1
            loader.sourceComponent = trialChatWrapper
            tryVerify(() => loader.status === Loader.Ready && loader.item !== null, 1000)
            let chat = loader.item
            chat.acceptPage(page1, true)
            chat.acceptPage(page2, false)
            waitForPolish(popupLayout)
            let list = findAll(chat, n => n instanceof ListView && n.objectName === "transcript", [], [])[0]
            verify(list, "Expected transcript ListView on first open")
            compare(list.count, 5, "Initial load must have 5 committed blocks")
            compare(chat.cursor, "5:0")
            compare(chat.morePending, false)

            // Destroy (simulate switching away from AI tab).
            loader.sourceComponent = undefined
            tryVerify(() => loader.item === null, 500)
            tryVerify(() => scene.chatDestroyedFlags[1] === true, 500)

            // Re-open (simulate switching back to AI tab -> poll:0:0 replay).
            scene.currentCycle = 2
            loader.sourceComponent = trialChatWrapper
            tryVerify(() => loader.status === Loader.Ready && loader.item !== null, 1000)
            chat = loader.item
            chat.acceptPage(page1, true)
            chat.acceptPage(page2, false)
            // Duplicate delivery of page2 must be ignored.
            chat.acceptPage(page2, false)
            // Re-running full replay over populated transcript must clear and restore cleanly.
            chat.acceptPage(page1, true)
            chat.acceptPage(page2, false)
            waitForPolish(popupLayout)

            list = findAll(chat, n => n instanceof ListView && n.objectName === "transcript", [], [])[0]
            const panel = findAgentPanel(chat, [])
            verify(list && panel, "Expected transcript ListView and AgentPanel after re-open")
            compare(list.count, 5, "Replay after re-open must restore exactly 5 blocks without duplicates")
            compare(chat.cursor, "5:0")
            compare(panel.countText("Câu hỏi replay 1"), 1)
            compare(panel.countText("Tiêu đề replay"), 1)
            compare(panel.countText("fmt.Println(\"replay\")"), 1)
            compare(panel.countText("Câu hỏi replay 2"), 1)
            compare(panel.countText("Kết quả cuối replay"), 1)

            // Streaming replay after destroy must restore preview delta once.
            loader.sourceComponent = undefined
            tryVerify(() => loader.item === null, 500)
            scene.currentCycle = 3
            loader.sourceComponent = trialChatWrapper
            tryVerify(() => loader.status === Loader.Ready && loader.item !== null, 1000)
            chat = loader.item
            const streamReplay = {
                State: "streaming", Model: "fixture", Used: 3, Next: "5:13", More: false,
                Blocks: page1.Blocks.concat(page2.Blocks),
                Delta: "Đang stream"
            }
            chat.acceptPage(streamReplay, true)
            chat.acceptPage(streamReplay, true)
            waitForPolish(popupLayout)
            list = findAll(chat, n => n instanceof ListView && n.objectName === "transcript", [], [])[0]
            compare(list.count, 5, "Streaming replay must keep 5 committed blocks")
            compare(chat.cursor, "5:13")
            let deltaMatches = 0
            const texts = findAll(list, n => isTextNode(n) && n.text !== undefined, [], [])
            for (let i = 0; i < texts.length; ++i) {
                if (String(texts[i].text).indexOf("Đang stream") !== -1)
                    deltaMatches += 1
            }
            compare(deltaMatches, 1, "Streaming preview delta must appear once after repeated replay")
        }
    }
}
