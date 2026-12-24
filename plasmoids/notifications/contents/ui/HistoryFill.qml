import QtQuick
import org.kde.notificationmanager as NotificationManager

// Hands the agent what Plasma holds and the history missed: in steps of at most 50, newest first,
// each in its own turn of the event loop, and the next one only when the agent has answered. A step
// that fails is tried again, later each time, until stop(). No text is held longer than its step.
QtObject {
    id: fill

    property var controller
    property var model           // every message of Plasma, ungrouped
    property var backend         // HistorySource

    // { numbers: null until noted, at: the first not yet asked about, wanted: asked about and missing,
    //   delay: what the last failure waited, 0 after an answer }
    property var work: null
    readonly property bool running: work !== null

    readonly property int stepSize: 50
    readonly property int stepPause: 16
    readonly property int firstRetry: 1000
    readonly property int longestRetry: 60000
    // Characters of text above which the rest of a step waits for the next "Add".
    readonly property int callLimit: 262144
    // A little more than the agent reads of a body, so that it sees that one was cut.
    readonly property int bodyLimit: 65540
    readonly property int nameLimit: 2048
    // The agent refuses a time further ahead of the clock, and with it the whole call.
    readonly property int aheadLimit: 60000

    function start() {
        work = { numbers: null, at: 0, wanted: [], delay: 0 };
        proceed(work);
    }

    function stop() {
        pause.stop();
        work = null;
    }

    function proceed(run) {
        run.delay = 0;
        pause.interval = stepPause;
        pause.restart();
    }

    function again(run) {
        run.delay = run.delay > 0 ? Math.min(longestRetry, run.delay * 2) : firstRetry;
        pause.interval = run.delay;
        pause.restart();
    }

    function step() {
        const run = work;
        if (run === null) {
            return;
        }
        if (run.numbers === null) {
            note(run);
        } else if (run.wanted.length > 0) {
            hand(run);
        } else if (run.at < run.numbers.length) {
            ask(run);
        } else {
            work = null;
        }
    }

    // Rows come and go while this runs, so it goes by Plasma's numbers, not by rows.
    function note(run) {
        const numbers = [];
        for (let row = 0; row < model.count; ++row) {
            numbers.push(model.data(model.index(row, 0), NotificationManager.Notifications.IdRole));
        }
        run.numbers = numbers.sort(function(a, b) { return b - a; });
        proceed(run);
    }

    // [number, index] of those still there and to be handed over, in the order given.
    function lookUp(numbers) {
        const copies = controller.plasmaCopies(new Set(numbers));
        const latest = controller.wallClock() + aheadLimit;
        const found = [];
        for (const number of numbers) {
            const idx = copies.get(number);
            if (idx && model.data(idx, NotificationManager.Notifications.TransientRole) !== true
                    && controller.plasmaTime(idx) <= latest
                    && controller.timeOf(model.data(idx, NotificationManager.Notifications.CreatedRole)) <= latest
                    && !controller.isHeldBack(number, controller.plasmaTime(idx))) {
                found.push([number, idx]);
            }
        }
        return found;
    }

    function ask(run) {
        const numbers = run.numbers.slice(run.at, run.at + stepSize);
        run.at += numbers.length;
        const held = lookUp(numbers).map(function(each) { return [each[0], controller.plasmaTime(each[1])]; });
        if (held.length === 0) {
            proceed(run);
            return;
        }
        backend.missing(held, function(missing) {
            if (run !== fill.work) {
                return;
            }
            if (missing === false) {
                fill.stop();                      // an agent without the method
            } else if (missing === null) {
                run.at -= numbers.length;
                fill.again(run);
            } else {
                const wanted = new Set(missing);
                run.wanted = numbers.filter(function(number) { return wanted.has(number); });
                fill.proceed(run);
            }
        });
    }

    function hand(run) {
        const messages = [];
        let size = 0;
        for (const [number, idx] of lookUp(run.wanted)) {
            const message = read(number, idx);
            size += message.body.length + message.summary.length;
            if (messages.length > 0 && size > callLimit) {
                break;
            }
            messages.push(message);
        }
        if (messages.length === 0) {
            run.wanted = [];
            proceed(run);
            return;
        }
        const wanted = run.wanted;
        run.wanted = run.wanted.slice(run.wanted.indexOf(messages[messages.length - 1].plasmaId) + 1);
        backend.add(messages, function(count) {
            if (run !== fill.work) {
                return;
            }
            // Fewer than given is no failure: excluded, too old, or there by now.
            if (count === false) {
                fill.stop();
            } else if (count === null) {
                run.wanted = wanted;
                fill.again(run);
            } else {
                fill.proceed(run);
            }
        });
    }

    function cut(value, limit) {
        const text = String(value || "");
        if (text.length <= limit) {
            return text;
        }
        const last = text.charCodeAt(limit - 1);
        return text.slice(0, last >= 0xd800 && last <= 0xdbff ? limit - 1 : limit);
    }

    // One message of "Add": as the sender gave it, as far as Plasma keeps that.
    function read(number, idx) {
        const roles = NotificationManager.Notifications;
        const get = function(role) { return model.data(idx, role); };
        const time = controller.plasmaTime(idx);
        // Without Plasma's wrapper, which is "<html/>" when nothing is left of a body.
        const body = String(get(roles.BodyRole) || "")
            .replace(/^\s*<\?xml[^>]*\?>\s*(?:<html\s*\/>\s*|<html>)/, "").replace(/<\/html>\s*$/, "");
        return {
            plasmaId: number,
            appName: cut(get(roles.ApplicationNameRole), nameLimit),
            desktopEntry: cut(controller.hintOf(idx), nameLimit),
            notifyRc: cut(get(roles.NotifyRcNameRole), nameLimit),
            origin: cut(get(roles.OriginNameRole), nameLimit),
            icon: cut(get(roles.IconNameRole), nameLimit),
            summary: cut(get(roles.SummaryRole), nameLimit),
            body: cut(body, bodyLimit),
            critical: get(roles.UrgencyRole) === roles.CriticalUrgency,
            timeMs: time,
            createdMs: controller.timeOf(get(roles.CreatedRole)) || time
        };
    }

    property Timer pause: Timer {
        onTriggered: fill.step()
    }
}
