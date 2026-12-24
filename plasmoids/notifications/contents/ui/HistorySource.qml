import QtQuick
import org.kde.plasma.workspace.dbus as DBus

// The notification history of macosglass-agent on D-Bus. The controller and the settings page load
// this file through a Loader, because it is the only one that needs Plasma's D-Bus module.
//
// Every call carries its signature: without one the module first asks the object for it, and a call
// without arguments would then pass those that were made before it.
QtObject {
    id: source

    // What the agent says. While it is not ready, its days and its count keep what was said before.
    property bool ready: false
    property string lastError: ""
    property int retentionDays: 0
    property int messages: 0
    // The agent has been asked for these once, and an answer, good or bad, has come.
    property bool answered: false
    // How long an answer is waited for: the agent itself gives up after 4 s.
    property int readLimit: 2500
    property int writeLimit: 5000

    signal changed()
    // Plasma closed a notification for the user or its sender: the agent deletes it.
    signal closed(var number)

    readonly property string busName: "org.macosglass.Agent"
    readonly property string objectPath: "/org/macosglass/Agent/History"
    readonly property string historyInterface: "org.macosglass.Agent.History1"

    property var values: ({})          // the properties, as they arrived
    property int registration: 0       // answers about an earlier owner of the name count no more
    property var waiting: new Set()    // calls without a reply

    // ---- the calls; each callback is called exactly once, unless this object is gone ----

    function listGroups(limit, cb) {
        read("ListGroups", "(u)", [new DBus.uint32(limit)], function(reply) {
            cb(parse(reply, "groups"));
        });
    }

    function listMessages(app, timeMs, id, newer, inclusive, limit, cb) {
        read("ListMessages", "(sttbbu)", [new DBus.string(app), new DBus.uint64(timeMs), new DBus.uint64(id),
            new DBus.bool(newer), new DBus.bool(inclusive), new DBus.uint32(limit)], function(reply) {
            cb(parse(reply, "messages"));
        });
    }

    function countNewer(timeMs, id, cb) {
        read("CountNewer", "(tt)", [new DBus.uint64(timeMs), new DBus.uint64(id)], function(reply) {
            cb(reply ? Number(reply.value) : null);
        });
    }

    // cb(true) when it is done.
    function deleteMessage(id, cb) {
        write("Delete", "(t)", [new DBus.uint64(id)], function(reply) {
            cb(reply !== null);
        });
    }

    // One group, or with `app` null everything. cb(token), 0 when there was nothing, null on failure.
    function hide(app, cb) {
        const all = app === null;
        write(all ? "DeleteAll" : "DeleteGroup", all ? "()" : "(s)", all ? [] : [new DBus.string(app)],
            function(reply) {
                cb(reply ? Number(reply.value) : null);
            }, function(reply) {
                // Nobody can offer to undo it any more.
                if (reply && Number(reply.value) > 0) {
                    source.undo(Number(reply.value), function() {});
                }
            });
    }

    // cb(true) when the rows are back, false when it was too late, null on failure.
    function undo(token, cb) {
        write("Undo", "(t)", [new DBus.uint64(token)], function(reply) {
            cb(reply ? reply.value === true : null);
        });
    }

    function setRetentionDays(days, cb) {
        write("SetRetentionDays", "(u)", [new DBus.uint32(days)], function(reply) {
            cb(reply !== null);
        });
    }

    // Which of [[number, time], …] the history lacks: cb(numbers), null on failure, false when the
    // agent does not know the method.
    function missing(held, cb) {
        read("Missing", "(s)", [new DBus.string(JSON.stringify(held))], function(reply, unknown) {
            let numbers = null;
            try {
                numbers = reply ? JSON.parse(String(reply.value)) : null;
            } catch (e) {
                // As a failure.
            }
            cb(unknown ? false : Array.isArray(numbers) ? numbers : null);
        });
    }

    // Messages the history lacks: cb(how many were stored), null or false as above.
    function add(messages, cb) {
        write("Add", "(s)", [new DBus.string(JSON.stringify(messages))], function(reply, unknown) {
            cb(unknown ? false : reply ? Number(reply.value) : null);
        });
    }

    function parse(reply, list) {
        if (!reply) {
            return null;
        }
        try {
            const found = JSON.parse(String(reply.value));
            return found && Array.isArray(found[list]) ? found : null;
        } catch (e) {
            return null;
        }
    }

    function read(member, signature, args, done) {
        call(historyInterface, member, signature, args, readLimit, done);
    }

    function write(member, signature, args, done, late) {
        call(historyInterface, member, signature, args, writeLimit, done, late);
    }

    // done(reply), or done(null) after an error or `limit` ms, with a second `true` when the error says
    // that there is no such method; late(reply) for a reply after that.
    // Each at most once: destroy() takes the timer away only later, so it can still fire after the
    // reply, and the reply can come in the turn in which it fired.
    function call(iface, member, signature, args, limit, done, late) {
        // Without an owner of the name nothing is sent, and the answer is null at the next turn.
        const owned = watcher.registered;
        const record = { gone: false, done: false, expired: false, late: false,
            timer: deadline.createObject(source) };
        waiting.add(record);
        const settle = function(reply, unknown) {
            if (record.gone) {
                return;
            }
            waiting.delete(record);
            if (record.expired) {
                if (late && !record.late) {
                    record.late = true;
                    late(reply);
                }
                return;
            }
            if (record.done) {
                return;
            }
            record.done = true;
            record.timer.stop();
            record.timer.destroy();
            done(reply, unknown);
        };
        record.timer.triggered.connect(function() {
            if (record.gone || record.done) {
                return;
            }
            record.done = true;
            record.expired = true;
            record.timer.stop();
            record.timer.destroy();
            if (!owned) {
                waiting.delete(record);
            }
            done(null);
        });
        record.timer.interval = owned ? limit : 0;
        record.timer.start();
        if (owned) {
            DBus.SessionBus.asyncCall({ service: busName, path: objectPath, iface: iface, member: member,
                arguments: args, signature: signature }, function(reply) {
                    settle(reply);
                }, function(reply) {
                    settle(null, reply.error.name === "org.freedesktop.DBus.Error.UnknownMethod");
                });
        }
    }

    // ---- the properties and signals ----

    // When the agent has just become ready, the lists are to be read: the real agent takes its name
    // before its store is open, says Ready later and says nothing else. That is told before `ready`
    // says so, so that a list which is there reads again, and one which only begins with `ready`
    // reads once, by beginning.
    function take(changedValues) {
        for (const name in changedValues) {
            values[name] = changedValues[name];
        }
        const nowReady = String(values.Ready) === "true";
        lastError = String(values.LastError || "");
        if (nowReady) {
            retentionDays = Number(values.RetentionDays || 0);
            messages = Number(values.Messages || 0);
        }
        if (nowReady && !ready) {
            changed();
        }
        // Last: the days and the count belong to it.
        ready = nowReady;
    }

    function follow() {
        registration += 1;
        values = ({});
        ready = false;
        if (!watcher.registered) {
            return;
        }
        const mine = registration;
        call("org.freedesktop.DBus.Properties", "GetAll", "(s)", [new DBus.string(historyInterface)], readLimit,
            function(reply) {
                if (mine !== registration) {
                    return;
                }
                if (reply) {
                    take(reply.value);
                }
                answered = true;
            });
    }

    property Component deadline: Component {
        Timer {}
    }

    property var watcher: DBus.DBusServiceWatcher {
        busType: DBus.BusType.Session
        watchedService: source.busName
        onRegisteredChanged: source.follow()
    }

    property var historySignals: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: source.busName
        path: source.objectPath
        iface: source.historyInterface

        function dbusChanged(count) {
            source.take({ Messages: count });
            source.changed();
        }
    }

    property var closeSignals: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: "org.freedesktop.Notifications"
        path: "/org/freedesktop/Notifications"
        iface: "org.freedesktop.Notifications"

        // Reason 1 is that its time ran out.
        function dbusNotificationClosed(number, reason) {
            if (Number(reason) !== 1) {
                source.closed(Number(number));
            }
        }

        // The interface has these signals too, and the module warns about each one without a
        // handler: nothing here is to be done with them.
        function dbusActionInvoked(number, action) {}
        function dbusActivationToken(number, token) {}
    }

    property var propertySignals: DBus.SignalWatcher {
        busType: DBus.BusType.Session
        service: source.busName
        path: source.objectPath
        iface: "org.freedesktop.DBus.Properties"

        function dbusPropertiesChanged(name, changedValues, invalidated) {
            if (String(name) === source.historyInterface) {
                source.take(changedValues);
            }
        }
    }

    Component.onCompleted: {
        if (watcher.registered && registration === 0) {
            follow();
        }
    }

    Component.onDestruction: {
        for (const record of waiting) {
            record.gone = true;
        }
    }
}
