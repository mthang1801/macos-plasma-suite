import QtQuick
import QtTest
import org.kde.plasma.plasma5support as Plasma5Support
// Each widget package ships its own copy of the library, hence one state per widget.
import "plasmoids/island/contents/ui/shared/CommandSlots.js" as IslandSlots
import "plasmoids/controlcenter/contents/ui/shared/CommandSlots.js" as ControlCenterSlots
import "plasmoids/topbar/contents/ui/shared/CommandSlots.js" as TopbarSlots

Item {
    id: root
    width: 200
    height: 200

    function i18n(text) {
        let out = String(text);
        for (let i = 1; i < arguments.length; ++i) {
            out = out.replace("%" + i, String(arguments[i]));
        }
        return out;
    }

    function i18np(singular, plural, count) {
        let out = (count === 1 ? String(singular) : String(plural));
        for (let i = 2; i < arguments.length; ++i) {
            out = out.replace("%" + (i - 1), String(arguments[i]));
        }
        return out;
    }

    function busyBlock(ms) {
        const end = Date.now() + ms;
        while (Date.now() < end) {
        }
    }

    // Minimal stub for AppMenuController's required tracker property.
    QtObject {
        id: appMenuTracker
        property bool hasActiveWindow: false
        property string appId: ""
        property string appName: ""
        property string menuServiceName: ""
        property string menuObjectPath: ""
        property string launcherUrl: ""
        property bool hasNativeAppMenu: false
        property bool isMaximized: false
        property bool isFullScreen: false
        property bool isKeepAbove: false
        property bool isOnAllVirtualDesktops: false
        property bool hasMinimizedWindows: false
        property bool isClosable: false
        property bool isMaximizable: false
        property bool isMinimizable: false
        property bool isFullScreenable: false
        property bool isVirtualDesktopsChangeable: false
        property bool canLaunchNewInstance: false
        property var sameAppWindows: []
    }

    // Idle observer receives permanent keys for every command run on the executable engine.
    Plasma5Support.DataSource {
        id: observer
        engine: "executable"
        connectedSources: []

        // DataSource.sources is not updated on removal, so follow the signals.
        property var live: new Set()
        onSourceAdded: function(sourceName) {
            live.add(sourceName);
        }
        onSourceRemoved: function(sourceName) {
            live.delete(sourceName);
        }
    }

    // Real executable DataSource for back-to-back and stalled CommandSlots verification.
    Plasma5Support.DataSource {
        id: btbEngine
        engine: "executable"
        connectedSources: []

        property var pending: new Map()
        property string lastOutput: ""
        property int completedCount: 0
        property bool releasing: false
        property var afterComplete: null

        onNewData: function(sourceName, data) {
            const active = pending.has(sourceName);
            if (active) {
                pending.delete(sourceName);
            }
            disconnectSource(sourceName);
            if (!active) {
                return;
            }
            lastOutput = String(data.stdout || "").trim();
            completedCount += 1;
            const cb = afterComplete;
            afterComplete = null;
            if (cb) {
                Qt.callLater(cb);
            }
        }

        onSourceRemoved: function(sourceName) {
            if (btbEngine.releasing) {
                IslandSlots.release(sourceName);
            }
        }
    }

    // Asks the staged audio bridge stub how often a command really ran.
    Plasma5Support.DataSource {
        id: runCounter
        engine: "executable"
        connectedSources: []

        property int queries: 0
        property var results: new Map()

        onNewData: function(sourceName, data) {
            results.set(sourceName, String(data.stdout || "").trim());
            disconnectSource(sourceName);
        }
    }

    TestCase {
        name: "CommandNames"

        function bridgeCommand(ctrl) {
            return "python3 -B " + ctrl.shQuote(ctrl.bridgePath);
        }

        // Sends a control request to the stub without waiting for the answer.
        function sendStub(bridge, request) {
            const cmd = bridge + " " + request + " #count=" + (++runCounter.queries);
            runCounter.connectSource(cmd);
            return cmd;
        }

        function askStub(bridge, request) {
            const cmd = sendStub(bridge, request);
            tryVerify(function() {
                return runCounter.results.has(cmd);
            }, 5000, "audio bridge stub did not answer " + request);
            return runCounter.results.get(cmd);
        }

        function toggleRunCount(ctrl) {
            const out = askStub(bridgeCommand(ctrl), "runs toggle-mute");
            verify(/^\d+$/.test(out), "audio bridge stub is not staged, got: " + out);
            return Number(out);
        }

        function createAudio() {
            return createController("plasmoids/controlcenter/contents/ui/AudioController.qml", {});
        }

        function settleAudio(ctrls) {
            settle(ctrls, "pendingCommands", "audio");
        }

        function lastPending(ctrl) {
            const keys = Array.from(ctrl.pendingCommands.keys());
            return keys.length > 0 ? keys[keys.length - 1] : "";
        }

        // Records every toggle-mute reply delivered to ctrl.
        function recordToggles(ctrl) {
            const replies = [];
            findExecEngine(ctrl).newData.connect(function(sourceName, data) {
                if (sourceName.indexOf("'toggle-mute'") !== -1) {
                    replies.push({ name: sourceName, run: JSON.parse(String(data.stdout)).run });
                }
            });
            return replies;
        }

        function test_two_instances_toggling_in_one_tick_both_run() {
            const a = createAudio();
            const b = createAudio();
            try {
                settleAudio([a, b]);
                const before = toggleRunCount(a);

                a.toggleMute();
                b.toggleMute();
                const nameA = lastPending(a);
                const nameB = lastPending(b);
                settleAudio([a, b]);

                compare(toggleRunCount(a) - before, 2, "two toggles must run twice; A=" + nameA + " B=" + nameB);
                verify(nameA !== nameB, "both instances used " + nameA);
            } finally {
                a.destroy();
                b.destroy();
            }
        }

        function test_second_instance_toggle_after_ui_stall_runs() {
            const a = createAudio();
            const b = createAudio();
            try {
                settleAudio([a, b]);
                const before = toggleRunCount(a);
                const repliesA = recordToggles(a);
                const repliesB = recordToggles(b);

                let toggledB = false;
                findExecEngine(a).newData.connect(function(sourceName, _data) {
                    if (toggledB || sourceName.indexOf("'toggle-mute'") === -1) {
                        return;
                    }
                    Qt.callLater(function() {
                        root.busyBlock(300);
                        b.toggleMute();
                        toggledB = true;
                    });
                });

                a.toggleMute();
                tryVerify(function() {
                    return toggledB && repliesB.length > 0;
                }, 5000, "second instance got no toggle reply");
                settleAudio([a, b]);

                verify(repliesB[0].run !== repliesA[0].run,
                    "B got a replay of A's run " + repliesA[0].run + " from " + repliesB[0].name);
                compare(toggleRunCount(a) - before, 2, "both toggles must run");
            } finally {
                a.destroy();
                b.destroy();
            }
        }

        function test_command_runs_after_owner_destroyed_in_flight() {
            const a = createAudio();
            const bridge = bridgeCommand(a);
            let b = null;
            try {
                settleAudio([a]);
                const before = toggleRunCount(a);

                // The stub now keeps every toggle running until released.
                compare(askStub(bridge, "hold toggle-mute"), "ok");
                a.toggleMute();
                const nameA = lastPending(a);
                tryVerify(function() {
                    return toggleRunCount(a) === before + 1;
                }, 5000, "first toggle never started");

                ignoreWarning(/QProcess: Destroyed while process .* is still running/);
                let destroyed = false;
                a.Component.destruction.connect(function() { destroyed = true; });
                verify(a.pendingCommands.has(nameA), "first toggle finished before destroy");
                a.destroy();
                tryVerify(function() { return destroyed; }, 1000, "first controller not destroyed");

                b = createAudio();
                const replies = recordToggles(b);
                b.toggleMute();
                const nameB = lastPending(b);
                compare(askStub(bridge, "release toggle-mute"), "ok");
                settleAudio([b]);

                compare(replies.length, 1, "new controller got no toggle reply");
                compare(replies[0].run, before + 2,
                    "new controller got the old run; A=" + nameA + " B=" + nameB);
            } finally {
                sendStub(bridge, "release toggle-mute");
                if (b) {
                    b.destroy();
                }
            }
        }

        function countLabelSources(label) {
            const re = new RegExp("#" + label + "=\\d+$");
            const keys = Object.keys(observer.data || {});
            let count = 0;
            for (let i = 0; i < keys.length; ++i) {
                if (re.test(keys[i])) {
                    count += 1;
                }
            }
            return count;
        }

        function findExecEngines(ctrl) {
            return Array.from(ctrl.data).filter(function(obj) {
                return obj && obj.engine === "executable" && typeof obj.connectSource === "function";
            });
        }

        function findExecEngine(ctrl) {
            const engines = findExecEngines(ctrl);
            return engines.length > 0 ? engines[0] : null;
        }

        // Waits until every command is answered and the engine has dropped its source.
        function settle(ctrls, pendingProp, label) {
            const re = new RegExp("#" + label + "=\\d+$");
            tryVerify(function() {
                return ctrls.every(function(c) { return c[pendingProp].size === 0; })
                    && Array.from(observer.live).every(function(s) { return !re.test(s); });
            }, 5000, "#" + label + " commands did not settle");
        }

        function createController(relPath, props) {
            const comp = Qt.createComponent(Qt.resolvedUrl(relPath));
            verify(comp.status === Component.Ready, relPath + " failed to load: " + comp.errorString());
            const obj = comp.createObject(root, props || {});
            verify(obj !== null, relPath + " failed to instantiate");
            // Without an agent on the bus this takes a few milliseconds.
            tryVerify(function() { return obj.waitingForAgent !== true; }, 1000);
            return obj;
        }

        function runSequentialPolls(relPath, props, pendingProp, triggerFn, label) {
            const ctrl = createController(relPath, props);
            const re = new RegExp("#" + label + "=\\d+$");
            const names = new Set();
            let completed = 0;
            findExecEngines(ctrl).forEach(function(engine) {
                engine.newData.connect(function(sourceName, _data) {
                    if (re.test(sourceName)) {
                        names.add(sourceName);
                        completed += 1;
                    }
                });
            });
            try {
                settle([ctrl], pendingProp, label);
                wait(260);

                const before = completed;
                for (let i = 0; i < 20; ++i) {
                    triggerFn(ctrl);
                    tryVerify(function() {
                        return ctrl[pendingProp].size === 0;
                    }, 5000, label + " poll " + i + " did not finish");
                    wait(100);
                }
                settle([ctrl], pendingProp, label);

                verify(completed - before >= 20, label + " completed only " + (completed - before) + " of 20 polls");
                verify(names.size >= 1, "no #" + label + " name was seen");
                const distinct = countLabelSources(label);
                verify(distinct >= 1 && distinct <= 5, "#" + label + " created " + distinct + " distinct names (expected 1..5)");
            } finally {
                ctrl.destroy();
            }
        }

        function test_privacy_refresh_now_reuses_names() {
            runSequentialPolls(
                "plasmoids/island/contents/ui/PrivacyController.qml",
                { pollEnabled: true, pollSeconds: 30 },
                "pendingCommands",
                function(ctrl) { ctrl.refreshNow(); },
                "priv"
            );
        }

        function test_system_services_refresh_now_reuses_names() {
            runSequentialPolls(
                "plasmoids/controlcenter/contents/ui/SystemServicesController.qml",
                { pollEnabled: false, pollSeconds: 30 },
                "pendingCommands",
                function(ctrl) { ctrl.refreshNow(); },
                "probe"
            );
        }

        function test_audio_refresh_reuses_names() {
            runSequentialPolls(
                "plasmoids/controlcenter/contents/ui/AudioController.qml",
                {},
                "pendingCommands",
                function(ctrl) { ctrl.refresh(); },
                "audio"
            );
        }

        function test_media_refresh_volume_reuses_names() {
            runSequentialPolls(
                "plasmoids/island/contents/ui/MediaController.qml",
                {},
                "pendingVolCmds",
                function(ctrl) { ctrl.refreshVolume(); },
                "islandVol"
            );
        }

        function test_two_quick_mute_toggles_both_run() {
            const ctrl = createController("plasmoids/controlcenter/contents/ui/AudioController.qml", {});
            try {
                settleAudio([ctrl]);
                const before = toggleRunCount(ctrl);

                ctrl.toggleMute();
                ctrl.toggleMute();
                const keys = Array.from(ctrl.pendingCommands.keys());
                settleAudio([ctrl]);

                compare(toggleRunCount(ctrl) - before, 2, "both toggles must run, pending were: " + JSON.stringify(keys));
                compare(keys.length, 2, "expected 2 distinct pending commands, got: " + JSON.stringify(keys));
                verify(keys[0] !== keys[1], "pending commands must have distinct names");
            } finally {
                ctrl.destroy();
            }
        }

        function test_mute_toggle_after_ui_stall_runs() {
            const ctrl = createController("plasmoids/controlcenter/contents/ui/AudioController.qml", {});
            try {
                const engine = findExecEngine(ctrl);
                verify(engine !== null, "AudioController executable DataSource not found");
                const registered = new Set();
                if (engine.sources) {
                    for (let i = 0; i < engine.sources.length; ++i) {
                        registered.add(engine.sources[i]);
                    }
                }
                engine.sourceAdded.connect(function(s) { registered.add(s); });
                engine.sourceRemoved.connect(function(s) { registered.delete(s); });

                settleAudio([ctrl]);
                const baseline = ControlCenterSlots.trackedCount();
                const before = toggleRunCount(ctrl);

                let firstCmd = "";
                let secondCmd = "";
                let secondWasRegistered = false;
                let secondDone = false;

                engine.newData.connect(function(sourceName, _data) {
                    if (sourceName !== firstCmd || secondDone) {
                        return;
                    }
                    Qt.callLater(function() {
                        root.busyBlock(300);
                        const before = new Set(registered);
                        ctrl.toggleMute();
                        const keys = Array.from(ctrl.pendingCommands.keys());
                        secondCmd = keys.length > 0 ? keys[keys.length - 1] : "";
                        secondWasRegistered = before.has(secondCmd);
                        secondDone = true;
                    });
                });

                ctrl.toggleMute();
                const firstKeys = Array.from(ctrl.pendingCommands.keys());
                compare(firstKeys.length, 1, "expected first toggle command");
                firstCmd = firstKeys[0];

                tryVerify(function() {
                    return secondDone;
                }, 5000, "second mute toggle did not run after stall");
                settleAudio([ctrl]);
                compare(toggleRunCount(ctrl) - before, 2, "both toggles must run, second was: " + secondCmd);
                verify(secondCmd.length > 0, "second toggle command name was empty");
                verify(!secondWasRegistered, "second mute command reused still-registered source: " + secondCmd);
                compare(ControlCenterSlots.trackedCount(), baseline, "mute toggle commands did not release slots");
            } finally {
                ctrl.destroy();
            }
        }

        function test_command_runs_after_ui_stall() {
            const baseline = IslandSlots.trackedCount();
            btbEngine.releasing = true;
            btbEngine.completedCount = 0;
            btbEngine.pending.clear();
            btbEngine.afterComplete = null;

            const outputs = new Set();
            const rounds = 10;
            let doneCount = 0;
            let badOutput = "";

            function launchNext() {
                const cmd = IslandSlots.acquire("date +%N", "stall");
                btbEngine.pending.set(cmd, true);
                btbEngine.afterComplete = function() {
                    const out = btbEngine.lastOutput;
                    if (!/^\d+$/.test(out)) {
                        badOutput = out;
                        doneCount = rounds;
                        return;
                    }
                    outputs.add(out);
                    doneCount += 1;
                    if (doneCount < rounds) {
                        root.busyBlock(300);
                        launchNext();
                    }
                };
                btbEngine.connectSource(cmd);
            }

            try {
                launchNext();
                tryVerify(function() {
                    return doneCount === rounds;
                }, 15000, "stalled date +%N rounds did not finish (" + doneCount + "/" + rounds + ")");
                compare(badOutput, "", "unexpected date output: " + badOutput);
                compare(outputs.size, rounds, "expected " + rounds + " distinct outputs from stalled date +%N");
                tryVerify(function() {
                    return IslandSlots.trackedCount() === baseline;
                }, 5000, "slots did not return to 0 after stalled rounds");
            } finally {
                btbEngine.afterComplete = null;
                btbEngine.releasing = false;
            }
        }

        function test_back_to_back_commands_really_run() {
            const baseline = IslandSlots.trackedCount();
            btbEngine.releasing = true;
            btbEngine.completedCount = 0;
            btbEngine.pending.clear();
            btbEngine.afterComplete = null;

            const outputs = new Set();
            try {
                for (let i = 0; i < 30; ++i) {
                    const prev = btbEngine.completedCount;
                    const cmd = IslandSlots.acquire("date +%N", "btb");
                    btbEngine.pending.set(cmd, true);
                    btbEngine.connectSource(cmd);
                    tryVerify(function() {
                        return btbEngine.completedCount === prev + 1;
                    }, 5000, "date command " + i + " did not finish");
                    verify(/^\d+$/.test(btbEngine.lastOutput), "unexpected date output: " + btbEngine.lastOutput);
                    outputs.add(btbEngine.lastOutput);
                }
                compare(outputs.size, 30, "expected 30 distinct outputs from date +%N");
                tryVerify(function() {
                    return IslandSlots.trackedCount() === baseline;
                }, 5000, "slots did not return to 0 after back-to-back commands");
            } finally {
                btbEngine.releasing = false;
            }
        }

        function verifyControllerWiring(relPath, props, pendingProp, triggerFn, label, slots) {
            const ctrl = createController(relPath, props);
            const name = relPath.split("/").pop();
            try {
                settle([ctrl], pendingProp, label);
                const baseline = slots.trackedCount();

                triggerFn(ctrl);
                verify(slots.trackedCount() > baseline, name + " did not acquire a slot");

                settle([ctrl], pendingProp, label);
                compare(slots.trackedCount(), baseline, name + " did not release its slot");
            } finally {
                ctrl.destroy();
            }
        }

        function test_all_controllers_release_slots_on_source_removed() {
            verifyControllerWiring(
                "plasmoids/island/contents/ui/PrivacyController.qml",
                { pollEnabled: true, pollSeconds: 30 },
                "pendingCommands",
                function(ctrl) { ctrl.refreshNow(); },
                "priv", IslandSlots
            );
            verifyControllerWiring(
                "plasmoids/controlcenter/contents/ui/SystemServicesController.qml",
                { pollEnabled: false, pollSeconds: 30 },
                "pendingCommands",
                function(ctrl) { ctrl.refreshNow(); },
                "probe", ControlCenterSlots
            );
            verifyControllerWiring(
                "plasmoids/controlcenter/contents/ui/AudioController.qml",
                {},
                "pendingCommands",
                function(ctrl) { ctrl.refresh(); },
                "audio", ControlCenterSlots
            );
            verifyControllerWiring(
                "plasmoids/island/contents/ui/MediaController.qml",
                {},
                "pendingVolCmds",
                function(ctrl) { ctrl.refreshVolume(); },
                "islandVol", IslandSlots
            );
            verifyControllerWiring(
                "plasmoids/island/contents/ui/ShelfController.qml",
                { persistEnabled: false },
                "pendingCommands",
                function(ctrl) { ctrl.statUris(["file:///dev/null"]); },
                "stat", IslandSlots
            );
            verifyControllerWiring(
                "plasmoids/topbar/contents/ui/AppMenuController.qml",
                { tracker: appMenuTracker, registerAppMenuView: false },
                "pendingCommands",
                function(ctrl) { ctrl.runBridgeWithSeq(["noop"], { kind: "noop" }, 1); },
                "req", TopbarSlots
            );
        }
    }
}
