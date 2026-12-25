import QtQuick
import QtTest
import org.kde.plasma.workspace.dbus as DBus

Item {
    id: scene
    width: 400
    height: 400

    property int destroyedChats: 0
    property int postDestroySignals: 0
    property bool unloaded: false

    property int finishedOk: 0
    property int finishedErr: 0
    property int okValidCount: 0
    property int errMatchCount: 0
    property int destroyedOk: 0
    property int destroyedErr: 0
    property string lastOkVal: ""
    property string lastErrName: ""

    Loader {
        id: loader
        width: 368
        height: 350
    }

    Component {
        id: chatSentinel
        QtObject {
            Component.onDestruction: scene.destroyedChats += 1
        }
    }

    Component {
        id: okReplySentinel
        QtObject {
            Component.onDestruction: scene.destroyedOk += 1
        }
    }

    Component {
        id: errReplySentinel
        QtObject {
            Component.onDestruction: scene.destroyedErr += 1
        }
    }

    TestCase {
        name: "DbusReplyLifecycle"
        when: windowShown

        function cleanup() {
            scene.unloaded = true
            loader.setSource("")
            scene.unloaded = false
        }

        function loadTrialChatDisabled() {
            scene.unloaded = false
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error, 2000)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load")
            return loader.item
        }

        // Drives the real TrialChat.qml dispatch() path over the private session bus
        // (ServiceUnknown error path; no com.macosglass.IslandAI1 service runs in $D/test)
        // and verifies pending semantics when inactive as well as Loader destruction.
        // Note: TrialChat.qml's local DBusPendingReply cannot be observed from outside
        // without adding a bus seam, because QV4 dispatches QObject methods directly
        // and ignores Object.defineProperty(DBus.SessionBus, "asyncCall", ...).
        function test_real_trialchat_dispatch_20_and_unload() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|org\.kde\.plasma\.workspace\.dbus/)
            scene.destroyedChats = 0
            const chat = loadTrialChatDisabled()
            chatSentinel.createObject(chat)
            chat.transportEnabled = true

            const N = 20
            for (let i = 0; i < N; ++i) {
                chat.phase = "ready"
                chat.hasHydrated = true
                const req = (i % 2 === 0) ? "poll:0:0" : "send:probe"
                chat.dispatch(req, i % 4 === 0)
                compare(chat.pending, true, "dispatch must mark pending=true immediately")
                tryCompare(chat, "pending", false, 2000)
                compare(chat.phase, "offline", "ServiceUnknown must transition phase from ready to offline")
                compare(chat.hasHydrated, false, "ServiceUnknown must reset hasHydrated via disconnected()")
            }

            // Inactive-while-alive guard: toggling transportEnabled=false mid-flight must
            // still clear pending without running disconnected().
            chat.phase = "ready"
            chat.hasHydrated = true
            chat.dispatch("poll:0:0")
            compare(chat.pending, true)
            chat.transportEnabled = false
            tryCompare(chat, "pending", false, 2000)
            compare(chat.phase, "ready", "inactive chat must skip disconnected() on late reply")
            compare(chat.hasHydrated, true, "inactive chat must preserve hasHydrated on late reply")

            loader.setSource("")
            tryCompare(scene, "destroyedChats", 1, 2000)
            for (let k = 0; k < 5; ++k) {
                if (typeof gc === "function")
                    gc()
                wait(50)
            }
        }

        // Dispatches through the real TrialChat.qml and unloads via Loader before the
        // async D-Bus reply arrives. Fails on unguarded callbacks or post-destroy
        // TypeError/QQmlVMEMetaObject warnings.
        function test_real_trialchat_unload_before_reply() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|TRIAL_ERROR|org\.kde\.plasma\.workspace\.dbus/)
            scene.destroyedChats = 0
            scene.postDestroySignals = 0

            const runs = 5
            for (let i = 0; i < runs; ++i) {
                const chat = loadTrialChatDisabled()
                chatSentinel.createObject(chat)
                chat.pendingChanged.connect(function() {
                    if (scene.unloaded) scene.postDestroySignals += 1
                })
                chat.phaseChanged.connect(function() {
                    if (scene.unloaded) scene.postDestroySignals += 1
                })
                chat.noteChanged.connect(function() {
                    if (scene.unloaded) scene.postDestroySignals += 1
                })
                chat.transportEnabled = true
                chat.dispatch("poll:0:0")
                compare(chat.pending, true, "dispatch must be in flight before unload")

                scene.unloaded = true
                loader.setSource("")
                tryCompare(scene, "destroyedChats", i + 1, 2000)
                wait(100)
                if (typeof gc === "function")
                    gc()
                wait(20)
                scene.unloaded = false
            }
            compare(scene.postDestroySignals, 0, "received callback must not mutate destroyed TrialChat")
        }

        // Contract test on org.kde.plasma.workspace.dbus (same seam as n3/dbus-probe):
        // verifies 3-arg asyncCall + call.destroy() releases 20/20 reply objects on both
        // success (GetId) and error (ServiceUnknown) paths without waiting for gc().
        function test_dbus_3arg_reply_collection_contract() {
            failOnWarning(/TypeError|ReferenceError|QQmlVMEMetaObject|org\.kde\.plasma\.workspace\.dbus/)
            const N = 20
            scene.finishedOk = 0
            scene.finishedErr = 0
            scene.okValidCount = 0
            scene.errMatchCount = 0
            scene.destroyedOk = 0
            scene.destroyedErr = 0
            scene.lastOkVal = ""
            scene.lastErrName = ""

            for (let i = 0; i < N; ++i) {
                const onOkDone = function(call) {
                    try {
                        okReplySentinel.createObject(call)
                        if (!call.isError && String(call.value).length > 0) {
                            scene.okValidCount += 1
                            scene.lastOkVal = String(call.value)
                        }
                        scene.finishedOk += 1
                    } finally {
                        if (call)
                            call.destroy()
                    }
                }
                DBus.SessionBus.asyncCall({
                    service: "org.freedesktop.DBus",
                    path: "/org/freedesktop/DBus",
                    iface: "org.freedesktop.DBus",
                    member: "GetId"
                }, onOkDone, onOkDone)

                const onErrDone = function(call) {
                    try {
                        errReplySentinel.createObject(call)
                        if (call.isError && String(call.error.name) === "org.freedesktop.DBus.Error.ServiceUnknown") {
                            scene.errMatchCount += 1
                            scene.lastErrName = String(call.error.name)
                        }
                        scene.finishedErr += 1
                    } finally {
                        if (call)
                            call.destroy()
                    }
                }
                DBus.SessionBus.asyncCall({
                    service: "com.macosglass.IslandAI1",
                    path: "/Chat",
                    iface: "com.macosglass.IslandAI1",
                    member: "Dispatch",
                    signature: "(s)",
                    arguments: ["poll:0:0"]
                }, onErrDone, onErrDone)
            }

            tryCompare(scene, "finishedOk", N, 2000)
            tryCompare(scene, "finishedErr", N, 2000)
            wait(50)
            compare(scene.destroyedOk, N, "3-arg ok + call.destroy() must free every reply before gc()")
            compare(scene.destroyedErr, N, "3-arg error + call.destroy() must free every reply before gc()")
            compare(scene.okValidCount, N, "every 3-arg GetId reply must succeed with non-empty call.value")
            compare(scene.errMatchCount, N, "every 3-arg ServiceUnknown reply must report ServiceUnknown")
            verify(scene.lastOkVal.length > 0, "3-arg success must expose call.value")
            compare(scene.lastErrName, "org.freedesktop.DBus.Error.ServiceUnknown", "3-arg error must expose call.error.name")

            for (let k = 0; k < 5; ++k) {
                if (typeof gc === "function")
                    gc()
                wait(50)
            }
            compare(scene.destroyedOk, N)
            compare(scene.destroyedErr, N)
        }
    }
}
