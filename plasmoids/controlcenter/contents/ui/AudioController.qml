import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: audioCtrl

    visible: false

    property bool available: false
    property int volume: 0
    property bool muted: false
    property bool micAvailable: false
    property bool micMuted: false
    property string defaultSink: ""
    property string defaultSinkLabel: "Audio Output"
    property var sinks: []

    property int pendingVolume: -1
    property int reqSeq: 0
    property int latestStatusSeq: 0
    property var pendingCommands: new Map()

    signal nightLightToggled(bool enabled)

    readonly property string bridgePath: decodeURIComponent(
        Qt.resolvedUrl("../code/audio_bridge.py").toString().replace(/^file:\/\//, "")
    )

    Plasma5Support.DataSource {
        id: audioEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const meta = audioCtrl.pendingCommands.get(sourceName);
            if (meta) {
                audioCtrl.pendingCommands.delete(sourceName);
            }
            disconnectSource(sourceName);
            if (!meta) {
                return;
            }
            const rawOut = String(data.stdout || "").trim();
            if (rawOut.length === 0) {
                return;
            }
            let parsed = null;
            try {
                parsed = JSON.parse(rawOut);
            } catch (e) {
                return;
            }
            if (!parsed || !parsed.ok) {
                return;
            }
            if (meta.kind === "nightlight") {
                audioCtrl.nightLightToggled(parsed.enabled === true);
                return;
            }
            if (meta.seq >= audioCtrl.latestStatusSeq) {
                audioCtrl.applyStatus(parsed);
            }
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    function runBridge(args, kind) {
        const seq = ++reqSeq;
        if (kind !== "nightlight") {
            latestStatusSeq = seq;
        }
        let base = "python3 -B " + shQuote(bridgePath);
        for (let i = 0; i < args.length; ++i) {
            base += " " + shQuote(args[i]);
        }
        const cmd = CommandSlots.acquire(base, "audio");
        pendingCommands.set(cmd, { seq: seq, kind: kind });
        audioEngine.connectSource(cmd);
    }

    function applyStatus(parsed) {
        available = true;
        volume = Math.max(0, Math.min(100, Number(parsed.volume || 0)));
        muted = parsed.muted === true;
        micAvailable = parsed.micAvailable === true;
        micMuted = parsed.micMuted === true;
        defaultSink = String(parsed.defaultSink || "");
        defaultSinkLabel = String(parsed.defaultSinkLabel || "Audio Output");
        sinks = Array.isArray(parsed.sinks) ? parsed.sinks : [];
    }

    function refresh() {
        runBridge(["status"], "status");
    }

    Timer {
        id: volumeThrottleTimer
        interval: 60
        repeat: false
        onTriggered: {
            if (audioCtrl.pendingVolume >= 0) {
                const target = audioCtrl.pendingVolume;
                audioCtrl.pendingVolume = -1;
                audioCtrl.runBridge(["set-volume", String(target)], "volume");
            }
        }
    }

    function setVolume(pct) {
        const clamped = Math.max(0, Math.min(100, Math.round(pct)));
        volume = clamped;
        pendingVolume = clamped;
        if (!volumeThrottleTimer.running) {
            volumeThrottleTimer.restart();
        }
    }

    function toggleMute() {
        muted = !muted;
        runBridge(["toggle-mute"], "mute");
    }

    function toggleMicMute() {
        micMuted = !micMuted;
        runBridge(["toggle-mic"], "mic");
    }

    function setSink(name) {
        if (name && name.length > 0) {
            runBridge(["set-sink", name], "sink");
        }
    }

    function toggleNightLight() {
        runBridge(["toggle-nightlight"], "nightlight");
    }

    Component.onCompleted: refresh()
}

