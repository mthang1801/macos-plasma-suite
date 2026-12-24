import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support
import "shared"
import "shared/CommandSlots.js" as CommandSlots

// The volume, the microphone and the outputs. macosglass-agent serves them while it is there and says
// something that can be read: its State is shown when it changes, and its methods act. Otherwise the
// Python helper does both, one process for each.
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

    property bool usingAgent: false
    property alias agentObjectUrl: link.objectUrl
    readonly property alias agentObject: link.object
    // At the start, until it is known whether the agent serves.
    readonly property alias waitingForAgent: link.waiting

    signal nightLightToggled(bool enabled)

    readonly property string bridgePath: decodeURIComponent(
        Qt.resolvedUrl("../code/audio_bridge.py").toString().replace(/^file:\/\//, "")
    )

    // What each action is for the agent and for the helper.
    readonly property var members: ({
        status: ["Status", "status"],
        volume: ["SetVolume", "set-volume"],
        mute: ["ToggleMute", "toggle-mute"],
        mic: ["ToggleMicMute", "toggle-mic"],
        sink: ["SetSink", "set-sink"],
        nightlight: ["ToggleNightLight", "toggle-nightlight"]
    })

    QtObject {
        id: internal

        // Four tools of 2 s each and an action, the worst the agent does.
        readonly property int answerLimit: 9000

        property var agentState: null   // the agent's newest document, null when it cannot be read
        property bool doubted: false    // it did not answer; until it says something again
        property var held: null         // the newest document not shown yet
        property var good: null         // the last one that knew a sink

        // The calls go to the agent one at a time, in order. When it goes, those that wait go to the
        // helper in the same way.
        property var queue: []          // { kind, value }
        property var current: null
    }

    AgentLink {
        id: link

        objectPath: "/org/macosglass/Agent/Audio"
        interfaceName: "org.macosglass.Agent.Audio1"

        onUpdated: function(changedValues) {
            if ("State" in changedValues) {
                audioCtrl.hear(audioCtrl.parse(changedValues.State));
            } else if (internal.doubted && link.ready && String(changedValues.LastError) === "") {
                // It is well again, and says no State when that is the same as before.
                internal.doubted = false;
                audioCtrl.decide();
                audioCtrl.refresh();
            } else {
                audioCtrl.decide();
            }
        }
        onWaitingChanged: {
            if (!waiting && !audioCtrl.usingAgent) {
                audioCtrl.refresh();
            }
        }
    }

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
            if (meta) {
                audioCtrl.helperAnswered(meta, audioCtrl.parse(String(data.stdout || "").trim()));
            }
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    // A document that says whether it is ok, or null.
    function parse(text) {
        try {
            const parsed = JSON.parse(String(text));
            return parsed && typeof parsed.ok === "boolean" ? parsed : null;
        } catch (e) {
            return null;
        }
    }

    // ---- who serves ----

    // The agent said `document`, in its State or in an answer.
    function hear(document) {
        internal.agentState = document;
        internal.held = document;
        internal.doubted = false;
        decide();
    }

    function decide() {
        const now = link.ready && internal.agentState !== null && !internal.doubted;
        if (now === usingAgent) {
            settle();
            return;
        }
        usingAgent = now;
        if (now) {
            // The helper's answers count no more; what it still does shows in the agent's next State.
            internal.held = internal.agentState;
            settle();
            return;
        }
        internal.held = null;
        const last = internal.queue.length > 0 ? internal.queue[internal.queue.length - 1].kind : "";
        if (internal.current && internal.current.byAgent) {
            // It may have run, so it is not repeated: only asked how things are.
            internal.current = null;
        }
        if (last !== "status") {
            internal.queue.push({ kind: "status", value: null });
        }
        step();
    }

    // ---- the calls ----

    function act(kind, value) {
        flushVolume(kind);
        const call = { kind: kind, value: value === undefined ? null : value };
        if (!usingAgent && !internal.current && internal.queue.length === 0) {
            // What was held back is older than this call's answer.
            internal.held = null;
            runHelper(call);
            return;
        }
        const last = internal.queue.length > 0 ? internal.queue[internal.queue.length - 1] : null;
        if (last && last.kind === kind && (kind === "volume" || kind === "status")) {
            // Nobody has seen the one before, and the answer to the new one says the same or more.
            last.value = call.value;
        } else {
            internal.queue.push(call);
        }
        step();
    }

    // A volume that still waits for its timer goes before what the user did after it.
    function flushVolume(kind) {
        if (kind !== "volume" && kind !== "status" && pendingVolume >= 0) {
            volumeThrottleTimer.stop();
            sendVolume();
        }
    }

    function sendVolume() {
        const target = pendingVolume;
        pendingVolume = -1;
        if (target >= 0) {
            act("volume", target);
        }
    }

    function step() {
        settle();
        if (internal.current || internal.queue.length === 0) {
            return;
        }
        const call = internal.queue.shift();
        internal.current = call;
        call.byAgent = usingAgent;
        if (!usingAgent) {
            runHelper(call);
            return;
        }
        link.call(members[call.kind][0], call.value === null ? [] : [call.value], internal.answerLimit,
            function(text, error) {
                if (internal.current === call) {
                    audioCtrl.agentAnswered(call, text, error);
                }
            }, function(text) {
                audioCtrl.agentAnsweredLate(call, text);
            });
    }

    function agentAnswered(call, text, error) {
        if (error === "org.freedesktop.DBus.Error.LimitsExceeded"
                || error === "org.freedesktop.DBus.Error.ServiceUnknown") {
            // It has certainly not run: too many calls wait there, or nobody has the name any more.
            call.byAgent = false;
            call.refused = true;
            runHelper(call);
            return;
        }
        const document = text === null ? null : parse(text);
        if (!document) {
            internal.doubted = true;
            decide();
            return;
        }
        take(call, document);
        internal.current = null;
        step();
    }

    function agentAnsweredLate(call, text) {
        const document = parse(text);
        if (!document || !internal.doubted) {
            return;
        }
        if (call.kind !== "nightlight") {
            hear(document);
            return;
        }
        take(call, document);
        internal.doubted = false;
        decide();
    }

    function take(call, document) {
        if (call.kind === "nightlight") {
            if (document.ok) {
                nightLightToggled(document.enabled === true);
            }
            return;
        }
        internal.held = document;
        if (call.byAgent) {
            internal.agentState = document;
        }
    }

    function runHelper(call) {
        const args = [members[call.kind][1]];
        if (call.value !== null) {
            args.push(String(call.value));
        }
        const seq = ++reqSeq;
        if (call.kind !== "nightlight") {
            latestStatusSeq = seq;
        }
        let base = "python3 -B " + shQuote(bridgePath);
        for (let i = 0; i < args.length; ++i) {
            base += " " + shQuote(args[i]);
        }
        const cmd = CommandSlots.acquire(base, "audio");
        pendingCommands.set(cmd, { seq: seq, call: call });
        audioEngine.connectSource(cmd);
    }

    function helperAnswered(meta, document) {
        const call = meta.call;
        const queued = internal.current === call;
        if (document && document.ok) {
            if (call.kind === "nightlight") {
                nightLightToggled(document.enabled === true);
            } else if (queued && (call.refused || !usingAgent)) {
                internal.held = document;
            } else if (!usingAgent && meta.seq >= latestStatusSeq) {
                show(document);
            }
        }
        if (queued) {
            internal.current = null;
            step();
        }
    }

    // ---- what is shown ----

    // Whether the user did something that the newest document may not know of yet.
    function acting() {
        const acts = function(call) { return call.kind !== "status"; };
        return pendingVolume >= 0 || (internal.current !== null && acts(internal.current)) || internal.queue.some(acts);
    }

    function settle() {
        if (internal.held && !acting()) {
            const document = internal.held;
            internal.held = null;
            show(document);
        }
    }

    function show(document) {
        if (document.ok) {
            internal.good = document;
            available = true;
        }
        // Without a sink the last one stays, which also takes back a toggle that did nothing.
        const sink = internal.good || {};
        volume = Math.max(0, Math.min(100, Number(sink.volume || 0)));
        muted = sink.muted === true;
        defaultSink = String(sink.defaultSink || "");
        defaultSinkLabel = String(sink.defaultSinkLabel || "Audio Output");
        sinks = Array.isArray(sink.sinks) ? sink.sinks : [];
        micAvailable = document.micAvailable === true;
        micMuted = document.micMuted === true;
    }

    // ---- for the widget ----

    function refresh() {
        // At the start it is asked once it is known who serves.
        if (!link.waiting) {
            act("status");
        }
    }

    Timer {
        id: volumeThrottleTimer
        interval: 60
        repeat: false
        onTriggered: audioCtrl.sendVolume()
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
        act("mute");
    }

    function toggleMicMute() {
        micMuted = !micMuted;
        act("mic");
    }

    function setSink(name) {
        if (name && name.length > 0) {
            act("sink", name);
        }
    }

    function toggleNightLight() {
        act("nightlight");
    }
}
