import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager
import org.kde.plasma.plasma5support as Plasma5Support

// NotificationRows.qml with a JS array as its source, and NotificationsController.qml with Plasma's
// real model, fed by real notifications on the session bus of the test runner.
TestCase {
    id: testCase
    name: "NotificationRows"

    readonly property string uiDir: "plasmoids/notifications/contents/ui/"
    readonly property var roles: ["key", "notificationId", "isGroup", "isInGroup", "groupExpanded",
        "groupCount", "appName", "summary", "body", "iconName", "timeMs", "createdMs", "critical",
        "closable", "hasDefaultAction", "actionsJson", "desktopEntry"]

    property var source: []
    property int reads: 0
    property var ctrl: null
    // Output files of the senders that wait for an action, by notification id.
    property var answers: new Map()
    property bool desktopFileWritten: false
    readonly property string chatKey: 'g:["","Chat",""]'

    function i18n(text, a) { return String(text).replace("%1", a); }
    function i18np(singular, plural, count) { return String(count === 1 ? singular : plural).replace("%1", count); }

    Plasma5Support.DataSource {
        id: shell
        engine: "executable"
        connectedSources: []
        property var results: new Map()
        property int count: 0
        onNewData: function(sourceName, data) {
            results.set(sourceName, { code: data["exit code"], out: String(data.stdout), err: String(data.stderr) });
            disconnectSource(sourceName);
        }
    }

    // ---- shell and notifications ----

    function quoted(text) {
        return "'" + String(text).replace(/'/g, "'\\''") + "'";
    }

    function sh(command, timeout) {
        const name = command + " #sh=" + (++shell.count);
        shell.connectSource(name);
        tryVerify(function() { return shell.results.has(name); }, timeout || 10000, "shell command did not finish: " + command);
        const result = shell.results.get(name);
        shell.results.delete(name);
        compare(result.code, 0, command + "\n" + result.out + result.err);
        return result.out;
    }

    function busCall(method, arg) {
        return sh("gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus"
            + " --method org.freedesktop.DBus." + method + " " + arg);
    }

    // Outside the runner's private bus the name belongs to the desktop: nothing may be sent there.
    function requireOwnBus() {
        if (busCall("NameHasOwner", "org.freedesktop.Notifications").indexOf("true") === -1) {
            return;
        }
        const out = busCall("GetConnectionUnixProcessID", "org.freedesktop.Notifications; echo $PPID");
        const owner = out.match(/uint32 (\d+)/)[1];
        const self = out.trim().split("\n").pop();
        compare(owner, self, "another process serves notifications on this bus: run these tests on a private bus");
    }

    // Returns the id of the notification. Plasma drops a message's actions when its sender leaves the
    // bus, so with actions notify-send stays connected and writes the chosen one to a file.
    function send(app, summary, options) {
        const o = options || {};
        let command = "notify-send -p -t 0 -a " + quoted(app);
        if (o.replaces) command += " -r " + o.replaces;
        if (o.icon) command += " -n " + quoted(o.icon);
        if (o.urgency) command += " -u " + o.urgency;
        for (const hint in o.hints || {}) {
            command += " -h " + quoted("string:" + hint + ":" + o.hints[hint]);
        }
        for (const action of o.actions || []) {
            command += " -A " + quoted(action[0] + "=" + action[1]);
        }
        command += " " + quoted(summary) + " " + quoted(o.body || "body");
        if (!o.actions) {
            return Number(sh(command));
        }
        const log = sh("mktemp").trim();
        const id = Number(sh(command + " > " + quoted(log) + " 2>&1 < /dev/null & i=0; while [ ! -s " + quoted(log)
            + " ]; do i=$((i+1)); [ $i -gt 100 ] && exit 1; sleep 0.05; done; head -n 1 " + quoted(log)));
        answers.set(id, log);
        return id;
    }

    // What the sender of notification `id` heard: the invoked action, or "".
    function answer(id) {
        return sh("sed -n 2p " + quoted(answers.get(id))).trim();
    }

    function tryAnswer(id, expected) {
        for (let i = 0; i < 40 && answer(id) !== expected; ++i) {
            wait(50);
        }
        compare(answer(id), expected, "action heard by the sender of " + id);
    }

    // Plasma removes closed rows a little later, so one pass and then wait.
    function closeAll(model) {
        for (let row = model.count - 1; row >= 0; --row) {
            model.close(model.index(row, 0));
        }
        tryVerify(function() { return model.count === 0; }, 5000, "notifications left over from a test");
    }

    function createController() {
        requireOwnBus();
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationsController.qml"));
        verify(comp.status === Component.Ready, "controller does not load: " + comp.errorString());
        ctrl = createTemporaryObject(comp, testCase,
            { showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false });
        verify(ctrl !== null, "controller was not created");
        closeAll(ctrl.notificationsModel);
        return ctrl;
    }

    function requireFunction(name) {
        verify(typeof ctrl[name] === "function", "NotificationsController has no " + name + "()");
    }

    function tryCount(count) {
        tryVerify(function() { return ctrl.notificationsModel.count === count; }, 10000,
            "the model has " + ctrl.notificationsModel.count + " rows, expected " + count);
    }

    // ---- NotificationRows with a JS source ----

    function entry(id, extra) {
        return Object.assign({
            key: "n:" + id, notificationId: id, isGroup: false, isInGroup: false, groupExpanded: false,
            groupCount: 0, appName: "App", summary: "Summary " + id, body: "Body " + id, iconName: "bell",
            timeMs: 1000 + id, createdMs: 1000 + id, critical: false, closable: true,
            hasDefaultAction: false, actionsJson: "[]", desktopEntry: ""
        }, extra || {});
    }

    function entries(count) {
        const list = [];
        for (let i = 1; i <= count; ++i) {
            list.push(entry(i));
        }
        return list;
    }

    function readSource() {
        testCase.reads += 1;
        return testCase.source.map(function(e) { return Object.assign({}, e); });
    }

    function createRows(properties) {
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationRows.qml"));
        verify(comp.status === Component.Ready, "NotificationRows.qml does not load: " + comp.errorString());
        const rows = createTemporaryObject(comp, testCase, Object.assign({ read: readSource }, properties || {}));
        verify(rows !== null, "NotificationRows was not created");
        return rows;
    }

    // Rows that are open and show `list`.
    function openRows(list) {
        source = list;
        const view = createRows();
        view.active = true;
        compare(difference(view.rows, source), "");
        return view;
    }

    // "" when the model shows exactly the entries.
    function difference(model, list) {
        if (model.count !== list.length) {
            return model.count + " rows, expected " + list.length;
        }
        for (let i = 0; i < list.length; ++i) {
            const row = model.get(i);
            for (const role of roles) {
                if (row[role] !== list[i][role]) {
                    return "row " + i + " " + role + ": " + row[role] + " != " + list[i][role];
                }
            }
        }
        return "";
    }

    // What the model announces from here on.
    function watch(model) {
        const log = { inserted: [], removed: [], moved: 0, changed: [], reset: 0, insertedKeys: [], removedKeys: [] };
        model.rowsInserted.connect(function(parent, first, last) {
            log.inserted.push(first + "-" + last);
            for (let i = first; i <= last; ++i) {
                log.insertedKeys.push(model.get(i).key);
            }
        });
        model.rowsAboutToBeRemoved.connect(function(parent, first, last) {
            log.removed.push(first + "-" + last);
            for (let i = first; i <= last; ++i) {
                log.removedKeys.push(model.get(i).key);
            }
        });
        model.rowsMoved.connect(function() { log.moved += 1; });
        model.dataChanged.connect(function(topLeft) { log.changed.push(topLeft.row); });
        model.modelReset.connect(function() { log.reset += 1; });
        return log;
    }

    function rowOf(model, key) {
        for (let i = 0; i < model.count; ++i) {
            if (model.get(i).key === key) {
                return i;
            }
        }
        return -1;
    }

    function initTestCase() {
        // A desktop file, so that Plasma fills desktopEntry. Only in the throwaway home of a sandbox.
        desktopFileWritten = sh("case \"$HOME\" in /tmp/*) mkdir -p \"$HOME/.local/share/applications\" &&"
            + " printf '[Desktop Entry]\\nType=Application\\nName=Rows Test\\nExec=true\\n'"
            + " > \"$HOME/.local/share/applications/rows.test.desktop\" && echo yes;; esac").trim() === "yes";
    }

    function init() {
        source = [];
        reads = 0;
        ctrl = null;
    }

    function cleanup() {
        // Closing a notification also ends its waiting sender.
        if (ctrl) {
            closeAll(ctrl.notificationsModel);
        }
        for (const log of answers.values()) {
            sh("rm -f " + quoted(log));
        }
        answers.clear();
    }

    // ---- NotificationRows ----

    function test_closed_does_nothing() {
        source = entries(5);
        const view = createRows();
        for (let i = 0; i < 200; ++i) {
            view.schedule();
        }
        wait(300);
        compare(reads, 0, "read() while closed");
        compare(view.rows.count, 0);
    }

    function test_open_shows_at_once() {
        source = [entry(1), entry(2, { isGroup: true, critical: true, groupCount: 3 }), entry(3, { isInGroup: true })];
        const view = createRows();
        view.active = true;
        compare(difference(view.rows, source), "");
        for (let i = 0; i < view.rows.count; ++i) {
            compare(view.rows.get(i).detailsExpanded, false);
        }
    }

    function test_active_from_the_start() {
        source = entries(3);
        const view = createRows({ active: true });
        compare(difference(view.rows, source), "");
    }

    // A sync reads the newest state: a wait that runs has nothing left to bring.
    function test_a_sync_takes_the_waiting_one_with_it() {
        const view = openRows([entry(1)]);
        reads = 0;
        view.schedule();
        view.sync();
        wait(3 * view.interval);
        compare(reads, 1, "read again for nothing");
        source = [entry(2)];
        view.schedule();
        tryVerify(function() { return view.rows.get(0).key === String(entry(2).key); }, 1000, "the later change is missing");
        compare(reads, 2);
    }

    function test_burst_is_throttled() {
        const view = openRows([entry(1)]);
        compare(view.interval, 100);
        reads = 0;
        const start = Date.now();
        for (let i = 0; i < 200; ++i) {
            source = [entry(1, { summary: "message " + i })];
            view.schedule();
            wait(5);
        }
        const readsInBurst = reads;
        tryVerify(function() { return view.rows.get(0).summary === "message 199"; }, 1000, "the last message is missing");
        const elapsed = Date.now() - start;
        verify(readsInBurst >= 2, "only " + readsInBurst + " reads while messages kept coming");
        verify(reads <= Math.ceil(elapsed / view.interval) + 1, reads + " reads in " + elapsed + " ms");
    }

    function test_last_change_is_applied() {
        const view = openRows([entry(1)]);
        view.interval = 400;
        source = [entry(1, { summary: "first" })];
        view.schedule();
        wait(30);
        source = [entry(1, { summary: "last" })];
        tryVerify(function() { return view.rows.get(0).summary === "last"; }, 1000, "the change made during the wait is not shown");
        const count = reads;
        wait(900);
        compare(reads, count, "it keeps reading without a change");
    }

    function test_insert_is_one_insert() {
        const view = openRows(entries(40));
        const log = watch(view.rows);
        source = [entry(41)].concat(source);
        view.sync();
        compare(difference(view.rows, source), "");
        compare(log.inserted.join(), "0-0", "inserts");
        compare(log.removed.join(), "", "removals");
        compare(log.changed.join(), "", "rows written without a change");
        compare(log.moved, 0);
        compare(log.reset, 0);
    }

    function test_reorder() {
        const view = openRows(entries(10));
        const log = watch(view.rows);
        source = [source[9], source[0], source[1], source[5], source[2], source[3], source[4], source[6], source[8], source[7]];
        view.sync();
        compare(difference(view.rows, source), "");
        compare(log.inserted.join(), "", "inserts");
        compare(log.removed.join(), "", "removals");
        verify(log.moved > 0);
        compare(log.reset, 0);
    }

    function test_remove_middle() {
        const view = openRows(entries(10));
        const log = watch(view.rows);
        source = source.filter(function(e) { return e.notificationId !== 5; });
        view.sync();
        compare(difference(view.rows, source), "");
        compare(log.removed.join(), "4-4", "removals");
        compare(log.inserted.join(), "", "inserts");
        compare(log.changed.join(), "");
        compare(log.reset, 0);
    }

    function test_replace_text() {
        const view = openRows(entries(5));
        const log = watch(view.rows);
        source = source.slice();
        source[3] = entry(4, { summary: "new summary", body: "new body" });
        view.sync();
        compare(difference(view.rows, source), "");
        verify(log.changed.length > 0, "no dataChanged");
        verify(log.changed.every(function(row) { return row === 3; }), "changed rows " + log.changed);
        compare(log.inserted.join(), "");
        compare(log.removed.join(), "");
        compare(log.moved, 0);
        compare(log.reset, 0);
    }

    function test_everything_replaced() {
        const view = openRows(entries(8));
        const log = watch(view.rows);
        source = entries(20).slice(10);
        view.sync();
        compare(difference(view.rows, source), "");
        compare(log.insertedKeys.length, 10, "rows inserted");
        compare(log.removedKeys.length, 8, "rows removed");
        compare(log.reset, 0);
        source = [];
        view.sync();
        compare(view.rows.count, 0);
    }

    function test_random_steps() {
        let seed = 20261222;
        function random(n) {
            seed = (seed * 48271) % 2147483647;
            return seed % n;
        }
        let nextId = 1;
        const view = openRows([]);
        const log = watch(view.rows);
        const expanded = new Set();
        for (let step = 0; step < 300; ++step) {
            const before = source.map(function(e) { return e.key; });
            const list = source.slice();
            for (let change = random(4); change >= 0; --change) {
                const at = list.length > 0 ? random(list.length) : 0;
                const kind = list.length === 0 ? 0 : random(list.length > 30 ? 4 : 6);
                if (kind === 0 || kind === 4) {
                    list.splice(random(list.length + 1), 0, entry(nextId++));
                } else if (kind === 1) {
                    list.splice(at, 1);
                } else if (kind === 2) {
                    list.splice(random(list.length), 0, list.splice(at, 1)[0]);
                } else {
                    list[at] = Object.assign({}, list[at], {
                        summary: "text " + step, timeMs: step, critical: random(2) === 1,
                        groupCount: random(5), notificationId: random(1000)
                    });
                }
            }
            source = list;
            log.insertedKeys.length = 0;
            log.removedKeys.length = 0;
            view.sync();
            const after = list.map(function(e) { return e.key; });
            compare(difference(view.rows, list), "", "step " + step);
            compare(log.insertedKeys.slice().sort().join(),
                after.filter(function(k) { return before.indexOf(k) === -1; }).sort().join(), "inserted in step " + step);
            compare(log.removedKeys.slice().sort().join(),
                before.filter(function(k) { return after.indexOf(k) === -1; }).sort().join(), "removed in step " + step);
            for (let i = 0; i < view.rows.count; ++i) {
                const row = view.rows.get(i);
                compare(row.detailsExpanded, expanded.has(row.key), "details of " + row.key + " in step " + step);
            }
            if (list.length > 0 && step % 7 === 0) {
                const key = list[random(list.length)].key;
                expanded.add(key);
                view.setDetails(key, true);
            }
        }
        compare(log.reset, 0);
    }

    function test_incomplete_entry() {
        failOnWarning(/role|NotificationRows|TypeError|ReferenceError|Unable to assign|Cannot assign/);
        const view = openRows([]);
        source = [{ key: "n:1" }, {
            key: "n:2", notificationId: NaN, isGroup: undefined, summary: undefined, body: null,
            timeMs: NaN, createdMs: undefined, critical: undefined
        }];
        view.sync();
        compare(view.rows.count, 2);
        const texts = ["appName", "summary", "body", "iconName", "actionsJson", "desktopEntry"];
        const numbers = ["notificationId", "groupCount", "timeMs", "createdMs"];
        const flags = ["isGroup", "isInGroup", "groupExpanded", "critical", "closable", "hasDefaultAction", "detailsExpanded"];
        for (let i = 0; i < 2; ++i) {
            const row = view.rows.get(i);
            for (const role of texts) compare(row[role], "", role + " of row " + i);
            for (const role of numbers) compare(row[role], 0, role + " of row " + i);
            for (const role of flags) compare(row[role], false, role + " of row " + i);
        }
        const log = watch(view.rows);
        view.sync();
        compare(log.changed.join(), "", "a second sync of the same entries writes rows");
        compare(log.inserted.join(), "");
        compare(log.removed.join(), "");

        const full = entry(3, { critical: true, isGroup: true, groupCount: 4, timeMs: 1797940000123 });
        source = [full].concat(source);
        view.sync();
        for (const role of roles) {
            compare(view.rows.get(0)[role], full[role], role + " after the incomplete entries");
        }
    }

    function test_close_empties() {
        const view = openRows(entries(5));
        source = entries(6);
        view.schedule();
        view.active = false;
        compare(view.rows.count, 0);
        const count = reads;
        wait(250);
        compare(view.rows.count, 0, "the pending wait filled the list");
        compare(reads, count, "read() after closing");
        view.active = true;
        compare(difference(view.rows, source), "");
    }

    function test_close_forgets_details() {
        const view = openRows(entries(3));
        view.setDetails("n:2", true);
        view.active = false;
        view.active = true;
        compare(view.rows.get(1).detailsExpanded, false);
    }

    function test_details_survive() {
        const view = openRows(entries(4));
        view.setDetails("n:2", true);
        compare(view.rows.get(1).detailsExpanded, true, "setDetails() changes the row at once");
        view.sync();
        compare(view.rows.get(1).detailsExpanded, true);
        source = [source[3], source[0], source[2], entry(2, { summary: "new text" })];
        view.sync();
        compare(view.rows.get(3).summary, "new text");
        compare(view.rows.get(3).detailsExpanded, true);
        view.setDetails("n:2", false);
        compare(view.rows.get(3).detailsExpanded, false);
        view.sync();
        compare(view.rows.get(3).detailsExpanded, false);
    }

    function test_details_end_with_the_row() {
        const view = openRows(entries(3));
        view.setDetails("n:2", true);
        source = [entry(1), entry(3)];
        view.sync();
        source = entries(3);
        view.sync();
        compare(view.rows.get(1).detailsExpanded, false);
    }

    function test_sync_is_surrounded() {
        const view = openRows(entries(3));
        const order = [];
        view.beforeSync.connect(function() { order.push("before " + view.rows.count); });
        view.afterSync.connect(function() { order.push("after " + view.rows.count); });
        source = entries(5);
        view.sync();
        compare(order.join(), "before 3,after 5");
    }

    // The history's rows that did not change come as the same objects: they are not completed again.
    function test_the_same_entry_is_not_completed_again() {
        const kept = entries(5);
        const view = createRows({ read: function() { return testCase.source.slice(); } });
        source = kept;
        view.active = true;
        const first = view.shown.slice();
        const log = watch(view.rows);
        view.sync();
        compare(view.shown.filter(function(row, i) { return row === first[i]; }).length, 5);
        compare(log.changed.join(), "");

        source = [kept[0], entry(2, { summary: "new summary" }), kept[2]];
        view.sync();
        compare(difference(view.rows, source), "");
        compare(view.shown.filter(function(row) { return first.indexOf(row) >= 0; }).length, 2);
        compare(view.rowOfEntry.size, 3, "rows remembered for entries that are gone");

        // An entry that comes back is the row that is shown, with its details.
        view.setDetails("n:3", true);
        source = [kept[2]];
        view.sync();
        compare(view.rows.get(0).detailsExpanded, true);
        compare(view.rowOfEntry.size, 1);
        view.active = false;
        compare(view.rowOfEntry.size, 0, "rows remembered while closed");
    }

    // ---- NotificationsController ----

    // These tests run without an agent: the controller then shows Plasma's grouped model, as before
    // there was a history.
    function test_without_the_agent_the_grouped_model_serves() {
        createController();
        compare(ctrl.usesHistory, false);
        compare(ctrl.notificationsModel.groupMode, NotificationManager.Notifications.GroupApplicationsFlat);
        compare(ctrl.notificationsModel.groupLimit, 1);
    }

    function test_read_rows() {
        createController();
        requireFunction("readRows");
        const before = Date.now() - 1000;
        const first = send("Reader", "hello", {
            icon: "mail-unread", body: "line<br>two &amp; three",
            actions: [["default", "Open"], ["reply", "Reply"]]
        });
        // Sent raw: only the application's icon, low urgency.
        const second = Number(sh("gdbus call --session --dest org.freedesktop.Notifications"
            + " --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.Notify"
            + " Quiet 0 mail-read 'low one' body '[]' \"{'urgency': <byte 0>}\" 0").match(/uint32 (\d+)/)[1]);
        tryCount(2);
        let list = ctrl.readRows();
        compare(list.length, 2);
        const low = list[0];
        const row = list[1];
        compare(row.key, "n:" + first);
        compare(row.notificationId, first);
        compare(row.isGroup, false);
        compare(row.isInGroup, false);
        compare(row.groupExpanded, false);
        compare(row.groupCount, 0);
        compare(row.appName, "Reader");
        compare(row.summary, "hello");
        compare(row.body, "line\ntwo & three");
        compare(row.iconName, "mail-unread");
        compare(typeof row.timeMs, "number");
        verify(row.createdMs >= before && row.createdMs <= Date.now(), "createdMs " + row.createdMs);
        compare(row.timeMs, row.createdMs);
        compare(row.closable, true);
        compare(row.hasDefaultAction, true);
        compare(JSON.stringify(JSON.parse(row.actionsJson)), '[{"name":"reply","label":"Reply"}]');
        compare(row.desktopEntry, "");
        compare(low.key, "n:" + second);
        compare(low.critical, false);
        compare(low.iconName, "mail-read", "the application's icon stands in for a missing one");
        compare(low.hasDefaultAction, false);
        compare(JSON.parse(low.actionsJson || "[]").length, 0);
        for (const role of roles) {
            verify(row[role] !== undefined && row[role] !== null, role + " is missing");
        }

        wait(20);
        send("Reader", "hello again", { replaces: first });
        tryVerify(function() { return ctrl.readRows()[ctrl.readRows().length - 1].summary !== "hello"
            || ctrl.readRows()[0].summary === "hello again"; }, 5000);
        const replaced = ctrl.readRows().filter(function(e) { return e.key === "n:" + first; })[0];
        verify(replaced !== undefined, "the replaced message changed its key");
        compare(replaced.summary, "hello again");
        verify(replaced.timeMs > replaced.createdMs, "timeMs is the time of the update");
    }

    function test_only_critical_urgency_is_critical() {
        createController();
        requireFunction("readRows");
        send("Calm", "normal one");
        send("Alarm", "urgent one", { urgency: "critical" });
        tryCount(2);
        const critical = {};
        for (const row of ctrl.readRows()) {
            critical[row.summary] = row.critical;
        }
        compare(critical["normal one"], false, "a normal message is not critical");
        compare(critical["urgent one"], true, "a critical message is");
    }

    function test_rows_changed_signal() {
        createController();
        verify(typeof ctrl.rowsChanged === "function", "NotificationsController has no rowsChanged() signal");
        let count = 0;
        ctrl.rowsChanged.connect(function() { count += 1; });
        const id = send("Signals", "one");
        tryCount(1);
        verify(count > 0, "no signal for a new message");
        count = 0;
        send("Signals", "one, replaced", { replaces: id });
        tryVerify(function() { return count > 0; }, 5000, "no signal for new text");
        count = 0;
        ctrl.notificationsModel.close(ctrl.notificationsModel.index(0, 0));
        tryVerify(function() { return count > 0; }, 5000, "no signal for a closed message");
    }

    function test_group_key_is_stable() {
        createController();
        requireFunction("readRows");
        send("Chat", "c1");
        send("Chat", "c2");
        tryCount(2);
        const view = createRows({ read: function() { return testCase.ctrl.readRows(); } });
        view.active = true;
        compare(view.rows.count, 2);
        const header = view.rows.get(0);
        compare(header.isGroup, true);
        compare(header.key, chatKey);
        compare(header.summary, "");
        compare(header.body, "");
        compare(header.hasDefaultAction, false);
        compare(JSON.parse(header.actionsJson || "[]").length, 0);
        const firstId = header.notificationId;
        const log = watch(view.rows);
        const newest = send("Chat", "c3");
        tryVerify(function() { return ctrl.readRows()[1].summary === "c3"; }, 5000);
        view.sync();
        compare(view.rows.count, 2);
        compare(view.rows.get(0).key, chatKey);
        compare(view.rows.get(0).notificationId, newest, "the group takes the id of its newest message");
        verify(firstId !== newest);
        compare(view.rows.get(0).groupCount, 3);
        compare(log.removedKeys.indexOf(chatKey), -1, "the group row was removed");
        compare(log.insertedKeys.indexOf(chatKey), -1, "the group row was inserted again");
    }

    function test_group_key_uses_desktop_entry() {
        if (!desktopFileWritten) {
            skip("HOME is not a sandbox");
        }
        createController();
        requireFunction("readRows");
        const options = { hints: { "desktop-entry": "rows.test", "x-kde-origin-name": "host" } };
        send("Some Name", "d1", options);
        send("Some Name", "d2", options);
        tryCount(2);
        const list = ctrl.readRows();
        compare(list[0].desktopEntry, "rows.test");
        compare(list[0].key, 'g:["rows.test","Some Name","host"]');
    }

    // Plasma keeps two applications of one desktop entry apart. Their keys must not be told apart by
    // their places, which change with every message.
    function test_group_key_does_not_depend_on_its_place() {
        if (!desktopFileWritten) {
            skip("HOME is not a sandbox");
        }
        createController();
        requireFunction("readRows");
        const options = { hints: { "desktop-entry": "rows.test" } };
        send("One", "a", options);
        send("One", "b", options);
        send("Two", "c", options);
        send("Two", "d", options);
        tryCount(4);
        const headers = function() {
            const found = {};
            ctrl.readRows().forEach(function(row) {
                if (row.isGroup) {
                    found[row.appName] = row.key;
                }
            });
            return found;
        };
        const before = headers();
        compare(Object.keys(before).sort().join(), "One,Two", "not two groups");
        verify(before.One !== before.Two);
        send("One", "e", options);
        tryVerify(function() { return ctrl.readRows()[1].summary === "e"; }, 3000, "One did not move up");
        compare(headers().One, before.One, "One's header changed its key");
        compare(headers().Two, before.Two, "Two's header changed its key");
    }

    // Two groups whose application and origin names build the same key text.
    function test_duplicate_keys() {
        createController();
        requireFunction("readRows");
        requireFunction("rowForKey");
        for (const summary of ["a", "b"]) {
            send("a|b", summary);
        }
        for (const summary of ["c", "d"]) {
            send("a", summary, { hints: { "x-kde-origin-name": "b|" } });
        }
        // The text of this group's key is what the second one got.
        for (const summary of ["e", "f"]) {
            send("a", summary, { hints: { "x-kde-origin-name": "b|#2" } });
        }
        tryCount(6);
        const list = ctrl.readRows();
        const keys = list.map(function(e) { return e.key; });
        compare(new Set(keys).size, 6, "keys " + keys.join(" "));
        for (let i = 0; i < 6; ++i) {
            compare(ctrl.rowForKey(keys[i]), i, "rowForKey(" + keys[i] + ")");
        }
        const view = createRows({ read: function() { return testCase.ctrl.readRows(); } });
        view.active = true;
        compare(difference(view.rows, ctrl.readRows()), "");
    }

    function test_actions_use_the_key() {
        createController();
        requireFunction("rowForKey");
        requireFunction("toggleGroup");
        const a = send("A", "a", { actions: [["reply", "Reply"]] });
        const b = send("B", "b");
        const c = send("C", "c", { actions: [["default", "Open"]] });
        tryCount(3);
        compare(ctrl.rowForKey("n:" + b), 1);

        // A message arrives between looking and clicking: every row moves down.
        const d = send("D", "d");
        tryCount(4);
        compare(ctrl.rowForKey("n:" + b), 2);
        ctrl.closeRow("n:" + b);
        tryCount(3);
        compare(ctrl.rowForKey("n:" + b), -1);
        verify(ctrl.rowForKey("n:" + a) >= 0 && ctrl.rowForKey("n:" + c) >= 0 && ctrl.rowForKey("n:" + d) >= 0,
            "another message was closed");

        compare(ctrl.invokeAction("n:" + a, "reply", null), true);
        tryAnswer(a, "reply");
        tryCount(2);
        compare(ctrl.rowForKey("n:" + a), -1);
        compare(answer(c), "", "the action of another message was invoked");
        compare(ctrl.invokeAction("n:" + c, null, null), true);
        tryAnswer(c, "default");
        tryCount(1);

        const gone = "n:" + a;
        compare(ctrl.invokeAction(gone, "reply", null), false);
        ctrl.closeRow(gone);
        ctrl.toggleGroup(gone);
        wait(150);
        compare(ctrl.notificationsModel.count, 1, "an unknown key changed the list");

        const g1 = send("G", "g1", { actions: [["default", "Open"], ["reply", "Reply"]] });
        const g2 = send("G", "g2", { actions: [["default", "Open"], ["reply", "Reply"]] });
        tryCount(3);
        compare(ctrl.invokeAction('g:["","G",""]', null, null), false);
        compare(ctrl.invokeAction('g:["","G",""]', "reply", null), false);
        wait(150);
        compare(ctrl.notificationsModel.count, 3);
        compare(answer(g1) + answer(g2), "", "a group row invoked an action");

        // Closing a group row closes the group, as before.
        ctrl.closeRow('g:["","G",""]');
        tryCount(1);
        compare(ctrl.rowForKey("n:" + d), 0);
    }

    function test_toggle_group() {
        createController();
        requireFunction("readRows");
        requireFunction("toggleGroup");
        send("Chat", "c1");
        send("Chat", "c2");
        send("Chat", "c3");
        send("Other", "o1");
        tryCount(3);
        ctrl.toggleGroup(chatKey);
        tryCount(5);
        let list = ctrl.readRows();
        compare(list.map(function(e) { return e.summary; }).join(), "o1,,c3,c2,c1");
        compare(list[1].groupExpanded, true);
        compare(list[1].groupCount, 3);
        compare(list.map(function(e) { return e.isInGroup; }).join(), "false,false,true,true,true");
        ctrl.toggleGroup(chatKey);
        tryCount(3);
        compare(ctrl.readRows()[1].groupExpanded, false);
    }

    function test_clear_all() {
        createController();
        sh("i=0; while [ $i -lt 205 ]; do i=$((i+1)); notify-send -t 0 -a app$i s$i || exit 1; done", 60000);
        tryCount(205);
        ctrl.clearAll();
        tryVerify(function() { return ctrl.notificationsModel.count === 0; }, 5000,
            ctrl.notificationsModel.count + " rows left after Clear All");
    }
}
