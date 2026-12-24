import QtQuick
import org.kde.plasma.workspace.dbus as DBus

// One object of macosglass-agent on D-Bus: its properties, and calls that answer with a text. Loaded by
// AgentLink.qml, because this file is the one that needs Plasma's D-Bus module.
//
// Every call carries its signature: without one the module first asks the object for it, and a call
// without arguments would then pass those that were made before it.
QtObject {
    id: object

    required property string objectPath
    required property string interfaceName

    // The property Ready of the object; false while nobody has the name.
    property bool ready: false
    // The agent is not there, or is one without this object.
    property bool absent: false
    // The properties, as they arrived; none while nobody has the name.
    property var values: ({})

    // `values` and `ready` are up to date; `changedValues` holds what has come, nothing when the agent went.
    signal updated(var changedValues)

    readonly property string busName: "org.macosglass.Agent"
    readonly property int readLimit: 2500
    property int registration: 0       // answers about an earlier owner of the name count no more
    property var waiting: new Set()    // calls without a reply

    // Calls `member` with numbers (u) and texts (s). done(text, ""), or done(null, error) with the name of
    // the D-Bus error or "timeout" after `limit` ms; late(text) for an answer after that.
    function call(member, args, limit, done, late) {
        let signature = "";
        const wrapped = args.map(function(arg) {
            signature += typeof arg === "number" ? "u" : "s";
            return typeof arg === "number" ? new DBus.uint32(arg) : new DBus.string(arg);
        });
        send(busName, objectPath, interfaceName, member, "(" + signature + ")", wrapped, limit,
            function(reply, error) {
                done(reply ? String(reply.value) : null, error);
            }, function(reply) {
                if (late) {
                    late(String(reply.value));
                }
            });
    }

    // Each of done and late at most once: destroy() takes the timer away only later, so it can still fire
    // after the reply, and the reply can come in the turn in which it fired.
    function send(service, path, iface, member, signature, args, limit, done, late) {
        // Without an owner of the name nothing is sent, and the answer comes at the next turn.
        const owned = service !== busName || watcher.registered;
        const record = { gone: false, done: false, late: false, timer: deadline.createObject(object) };
        waiting.add(record);
        const finish = function(reply, error) {
            record.done = true;
            record.timer.stop();
            record.timer.destroy();
            done(reply, error);
        };
        const settle = function(reply, error) {
            if (record.gone || !waiting.delete(record)) {
                return;
            }
            if (!record.done) {
                finish(reply, error);
            } else if (reply && late) {
                late(reply);
            }
        };
        record.timer.triggered.connect(function() {
            if (record.gone || record.done) {
                return;
            }
            if (!owned) {
                waiting.delete(record);
            }
            finish(null, "timeout");
        });
        record.timer.interval = owned ? limit : 0;
        record.timer.start();
        if (owned) {
            DBus.SessionBus.asyncCall({ service: service, path: path, iface: iface, member: member,
                arguments: args, signature: signature }, function(reply) {
                    settle(reply, "");
                }, function(reply) {
                    settle(null, String(reply.error.name || "error"));
                });
        }
    }

    function take(changedValues) {
        for (const name in changedValues) {
            values[name] = changedValues[name];
        }
        ready = String(values.Ready) === "true";
        updated(changedValues);
    }

    function follow() {
        registration += 1;
        const had = Object.keys(values).length > 0;
        values = ({});
        ready = false;
        absent = false;
        if (had) {
            updated({});
        }
        const mine = registration;
        if (!watcher.registered) {
            // The watcher says the same before it has asked the bus.
            send("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "NameHasOwner",
                "(s)", [new DBus.string(busName)], readLimit, function(reply) {
                    if (mine === registration && !(reply && reply.value === true)) {
                        absent = true;
                    }
                });
            return;
        }
        const read = function(reply) {
            if (mine !== registration) {
                return;
            }
            absent = !(reply && Object.keys(reply.value).length > 0);
            if (!absent) {
                take(reply.value);
            }
        };
        // A late answer counts as well: properties that do not change are not told again.
        send(busName, objectPath, "org.freedesktop.DBus.Properties", "GetAll", "(s)",
            [new DBus.string(interfaceName)], readLimit, read, read);
    }

    property Component deadline: Component {
        Timer {}
    }

    property var watcher: DBus.DBusServiceWatcher {
        busType: DBus.BusType.Session
        watchedService: object.busName
        onRegisteredChanged: object.follow()
    }

    property var propertySignals: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: object.busName
        path: object.objectPath
        iface: "org.freedesktop.DBus.Properties"

        function dbusPropertiesChanged(name, changedValues, invalidated) {
            if (String(name) === object.interfaceName) {
                object.take(changedValues);
            }
        }
    }

    Component.onCompleted: {
        if (registration === 0) {
            follow();
        }
    }

    Component.onDestruction: {
        for (const record of waiting) {
            record.gone = true;
        }
    }
}
