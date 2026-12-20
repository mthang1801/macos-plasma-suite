import QtQuick
import org.kde.plasma.workspace.dbus as DBus

// Guest only. Keep the P0.5G scroll and input workload. During stationary
// intervals deliver the preview without needing a running FrameAnimation.
Item {
    id: test
    required property var view
    required property var probe
    required property var chat
    required property var preview
    required property var typing
    required property var editor
    readonly property int duration: view.mode === "soak" ? 3600000 : 12000
    property int minute: 0
    property int scrollStart: 0
    property int batches: 0
    property int count: 0
    property int stops: 0
    property int last: 0
    property int maxGap: 0
    property int maxSwap: 0
    property var staged: null
    // Release a completed reply before the next pull. No per-call JS
    // closure retaining both its sender and the entire reply.
    property var pending: null
    Connections {
        target: test.pending
        function onFinished() { test.received() }
    }

    Component.onCompleted: {
        if (view.mode === "cycle") {
            closeCycle.start()
            return
        }
        startScroll()
        tick.start()
    }
    Timer {
        id: closeCycle
        interval: 150
        onTriggered: {
            if (!test.view.Window.window.visible) return test.view.fail("cycle-hidden")
            console.warn("CHAT_OPEN", test.view.width, test.view.height, test.probe.pssKiB())
            test.view.Window.window.close()
        }
    }

    function startScroll() {
        minute++
        view.keys = 0
        view.composing = 0
        editor.clear()
        typing.start()
        scrollStart = probe.elapsedMs()
        probe.startScroll()
        scroll.start()
    }
    function flush() {
        const item = staged
        if (!item) return
        staged = null
        preview.text = item.text
        if (!probe.publish(item.us, preview, item.text)) view.fail("swap")
    }
    FrameAnimation {
        id: scroll
        onTriggered: {
            test.flush()
            const elapsed = test.probe.elapsedMs() - test.scrollStart
            test.chat.contentY = Math.min(8000, elapsed) * 5120 / 8000
            if (elapsed < 8000) return
            stop()
            test.probe.endScroll(test.minute)
            if (test.view.keys !== 60 || test.view.composing !== 52 ||
                test.editor.text !== "tiếng Việt ".repeat(4) || test.editor.inputMethodComposing)
                test.view.fail("input")
        }
    }
    function pull() {
        const cancel = batches % 250 === 125
        const call = DBus.SessionBus.asyncCall({
            service: "org.example.IslandChat", path: "/Burst", iface: "org.example.IslandChat",
            member: cancel ? "StopBurst" : "Burst", signature: "", arguments: []
        })
        pending = call
        if (call.isFinished) received()
    }
    function received() {
        const call = pending
        pending = null
        const cancel = batches % 250 === 125
        if (call.isError) return view.fail("burst")
        const us = probe.elapsedUs()
        const ids = JSON.parse(String(call.value))
        if (ids.length !== (cancel ? 13 : 64)) return view.fail("size")
        for (let i = 0; i < ids.length; i++)
            if (ids[i] !== batches * 64 + i) return view.fail("sequence")
        count += ids.length
        if (cancel) stops++
        batches++
        const now = probe.elapsedMs()
        maxGap = Math.max(maxGap, now - last)
        last = now
        staged = {us, text: (cancel ? "Stop · " : "Chunk · ") + ids[ids.length - 1]}
        if (!scroll.running) flush()
    }
    Timer {
        id: tick
        interval: 40
        repeat: true
        onTriggered: {
            const now = test.probe.elapsedMs()
            if (test.view.width !== 640 || test.view.height !== 720)
                return test.view.fail("resize")
            if (test.pending || test.staged !== null) return
            const swap = test.probe.consume()
            if (swap < 0) return
            test.maxSwap = Math.max(test.maxSwap, swap)
            if (now >= Math.min(test.duration, test.minute * 60000)) {
                console.warn("CHAT_BLOCK", test.minute, now, test.batches, test.count,
                             test.stops, test.maxGap, test.maxSwap, test.probe.pssKiB())
                test.maxGap = test.maxSwap = 0
                if (now >= test.duration) {
                    stop()
                    test.view.Window.window.close()
                    return
                }
                test.startScroll()
            }
            if (test.view.mode !== "control") test.pull()
        }
    }
}
