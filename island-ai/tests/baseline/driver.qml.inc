    // Inserted only in the archive staged in a disposable test guest.
    Connections {
        id: swapProbe
        target: morphOverlay
        property string tab: ""
        property double start: 0
        property double previous: 0
        property var delays: []
        property int shown: -1
        property int returned: -1
        property int expanded: -1
        property int content: -1
        property int settled: -1
        property int changes: 0
        function open(name) {
            delays = []
            shown = returned = expanded = content = settled = -1
            changes = 0
            tab = name
            start = previous = Date.now()
            console.warn("ISLAND_STATE", start, name)
            root.openTab(name)
            returned = Date.now() - start
        }
        function onVisibleChanged() {
            if (start && morphOverlay.visible) shown = Date.now() - start
        }
        function onIsExpandedChanged() {
            if (start && morphOverlay.isExpanded) expanded = Date.now() - start
        }
        function onPopupSettledChanged() {
            if (start && morphOverlay.popupSettled) settled = Date.now() - start
        }
        function onTargetExpandedHeightChanged() {
            if (start && shown >= 0 && settled < 0) changes++
        }
        function onFrameSwapped() {
            if (!start || (settled >= 0 && content >= 0) || delays.length >= 128) return
            const now = Date.now()
            delays.push(now - previous)
            previous = now
            if (content < 0 && morphOverlay.probeContent(tab)) content = now - start
        }
        function finish() {
            start = 0
            console.warn("ISLAND_FRAMES", tab, delays.join(" "))
            console.warn("ISLAND_TIMING", tab, shown, returned, expanded, @CONTENT@, settled, changes)
        }
    }

    Timer {
        property int tick: -@WARM@
        readonly property var tabs: ["media", "privacy", "timer", "shelf", "live"]
        interval: 1000
        running: true
        repeat: true
        onTriggered: {
            if (tick === 0) {
                if (!root.sandboxMode || !root.useMonolithicMorph || !root.compactInstance) {
                    console.warn("ISLAND_FAIL panel-or-sandbox")
                    stop()
                    return
                }
                console.warn("ISLAND_STATE", Date.now(), "idle")
            }
            const step = tick++ - @IDLE@
            if (step < 0) return
            if (step % 6 === 0 && morphOverlay.visible) {
                console.warn("ISLAND_FAIL still-visible")
                stop()
                return
            }
            if (step === @DURATION@) {
                console.warn("ISLAND_END", Date.now())
                stop()
                return
            }
            const tab = tabs[(tabs.indexOf("@FIRST@") + Math.floor(step / 6)) % tabs.length]
            if (step % 6 === 0) {
                swapProbe.open(tab)
            } else if (step % 6 === 5) {
                if (!morphOverlay.popupSettled || !morphOverlay.probeContent(tab)) {
                    console.warn("ISLAND_FAIL tab", tab)
                    stop()
                    return
                }
                swapProbe.finish()
                console.warn("ISLAND_SEEN", Date.now(), tab)
                morphOverlay.collapse()
            }
        }
    }
