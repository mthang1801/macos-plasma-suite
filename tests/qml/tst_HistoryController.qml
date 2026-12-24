import QtQuick
import QtTest
import org.kde.notificationmanager as NotificationManager

// Which list the Center shows, the history's rows and their buttons, the badge, two screens and
// the settings page.
HistoryCase {
    id: testCase
    name: "HistoryController"

    // ---- which list is shown ----

    function test_same_rows_without_agent() {
        failOnWarning(ourWarnings);
        ctrl = createController();
        send("Chat", "c1", { actions: [["default", "Open"], ["reply", "Reply"]] });
        send("Chat", "c2");
        send("Other", "o1");
        tryVerify(function() { return rows().length === 3; }, 5000, keys());
        compare(ctrl.usesHistory, false);
        verify(ctrl.plasmaRows, "Plasma's grouped model is not loaded");
        compare(JSON.stringify(rows()), JSON.stringify(ctrl.plasmaRows.readRows()));
        compare(ctrl.notificationsModel.groupMode, NotificationManager.Notifications.GroupApplicationsFlat);
        compare(ctrl.notifCount, 3);
        compare(ctrl.loading, false);
        compare(ctrl.openGroup, "");
        compare(ctrl.undoText, "");
        compare(ctrl.undoDelay, 5000);
    }

    function test_uses_history_when_ready() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [
            message(1, 0, "Chat"), message(2, 0, "Chat", { summary: "<x> & y", body: "a <b>bold</b><br/>&amp; b" }),
            message(3, 0, "", { app: "\n", appName: "", icon: "" })] });
        ctrl = historyController();
        compare(ctrl.notifCount, 3, "the count is the history's also while closed");
        wait(150);
        compare(calls("ListGroups").length, 0, "asked while the panel is closed");
        compare(rows().length, 0);
        compare(ctrl.historySource.readLimit, 2500);
        compare(ctrl.historySource.writeLimit, 5000);

        const ready = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsReady" });
        const changed = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsChanged" });
        open(ctrl);
        verify(ready.count > 0, "no rowsReady()");
        verify(changed.count > 0, "no rowsChanged()");
        compare(keys(), "h:3,g:Chat\n,h:2");
        const single = rows()[0];
        compare(single.appName, "Notification");
        compare(single.iconName, "preferences-desktop-notification-bell");
        compare(single.closable, true);
        const header = rows()[1];
        compare(header.isGroup, true);
        compare(header.groupCount, 2);
        compare(header.appName, "Chat");
        compare(header.summary, "");
        compare(header.body, "");
        compare(header.closable, true);
        const card = rows()[2];
        compare(card.summary, "<x> & y", "the title is plain text");
        compare(card.body, "a bold\n& b");
        compare(card.isInGroup, true);
        compare(card.iconName, "agent-icon");
        compare(card.timeMs, base + 2000);
        compare(card.createdMs, base + 2000);
        compare(card.actionsJson, "[]");
        compare(card.hasDefaultAction, false);
        verify(ctrl.usesHistory);
        ready.destroy();
        changed.destroy();
    }

    // The list is told first that something changed, then that an answer is there: the answer is
    // shown at once, and takes the wait of the change with it.
    function test_an_answer_is_announced_after_the_change() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Chat"), message(2, 0, "Chat")] });
        ctrl = historyController();
        open(ctrl);
        wait(200);
        const seen = [];
        ctrl.rowsChanged.connect(function() { seen.push("changed"); });
        ctrl.rowsReady.connect(function() { seen.push("ready"); });
        ctrl.toggleGroup("g:Chat\n");
        tryVerify(function() { return rows().length === 3; }, 3000, keys());
        wait(200);
        compare(seen.slice(-2).join(), "changed,ready", seen.join());
    }

    function test_a_first_page_that_fails_is_announced_after_the_change() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Stored")], fail: { ListGroups: "Failed" } });
        ctrl = historyController();
        const seen = [];
        ctrl.rowsReady.connect(function() { seen.push("ready"); });
        ctrl.rowsChanged.connect(function() { seen.push("changed"); });
        ctrl.panelOpen = true;
        tryVerify(function() { return !ctrl.usesHistory; }, 5000, "no fall back");
        wait(100);
        compare(seen.slice(-2).join(), "changed,ready", seen.join());
    }

    // Plasma's list is made while the history gives way, and says that it changed before it is there.
    function test_rows_can_be_read_while_the_history_gives_way() {
        failOnWarning(/TypeError/);
        startAgent({ messages: [message(1, 0, "Stored")], fail: { ListGroups: "Failed" } });
        ctrl = historyController();
        send("Live", "there before the list is made");
        const seen = [];
        const made = ctrl;                  // still says things while it goes
        made.rowsChanged.connect(function() { seen.push(made.readRows().length); });
        ctrl.panelOpen = true;
        tryVerify(function() { return !ctrl.usesHistory; }, 5000, "no fall back");
        tryVerify(function() { return rows().length === 1; }, 3000, keys());
        verify(seen.length > 0, "nothing was said");
        compare(seen[seen.length - 1], 1);
    }

    function test_falls_back_data() {
        return [
            { tag: "not ready", agent: { ready: false }, atOnce: true },
            { tag: "older agent without the object", agent: { object: false }, atOnce: true },
            { tag: "no D-Bus module", agent: {}, broken: true, atOnce: true },
            { tag: "0 days", agent: { days: 0 }, atOnce: true },
            { tag: "an error", agent: { fail: { ListGroups: "Failed" } } },
            { tag: "an answer that cannot be read", agent: { garbage: ["ListGroups"] } },
            { tag: "no answer", agent: { hang: ["ListGroups"] }, silent: true }
        ];
    }

    function test_falls_back(data) {
        failOnWarning(ourWarnings);
        startAgent(Object.assign({ messages: [message(1, 0, "Stored")] }, data.agent));
        const props = {};
        if (data.broken) {
            props.historySourceComponent = Qt.createComponent(Qt.resolvedUrl("fixture_NoDBusModule.qml"));
            compare(props.historySourceComponent.status, Component.Error, "the fixture must not load");
        }
        ctrl = createController(props);
        // One text per case: Plasma refuses many identical notifications in a row.
        const live = "from Plasma, " + data.tag;
        send("Live", live);
        if (data.atOnce) {
            wait(250);
            compare(ctrl.usesHistory, false);
            compare(ctrl.notifCount, 1);
            ctrl.panelOpen = true;
            compare(summaries(), live);
            compare(ctrl.loading, false);
            return;
        }
        tryVerify(function() { return ctrl.usesHistory; }, 5000);
        const ready = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsReady" });
        const began = Date.now();
        ctrl.panelOpen = true;
        if (data.silent) {
            compare(ctrl.loading, true);
            wait(1500);
            compare(ctrl.usesHistory, true, "gave up too early");
        }
        tryVerify(function() { return !ctrl.usesHistory; }, 3000, "Plasma's list is not shown");
        verify(Date.now() - began < (data.silent ? 3500 : 1000));
        verify(ready.count > 0, "the view is not told to show Plasma's list now");
        compare(summaries(), live);
        compare(ctrl.loading, false);
        compare(ctrl.notifCount, 1);
        ctrl.panelOpen = false;
        compare(ctrl.usesHistory, true, "the next opening tries the history again");
        ready.destroy();
    }

    function test_switches_only_while_closed() {
        failOnWarning(ourWarnings);
        // An agent that is not handed what Plasma holds: "from Plasma" stays out of the history.
        startAgent({ old: true, messages: [message(1, 0, "Stored")] });
        ctrl = historyController();
        send("Live", "from Plasma");
        open(ctrl);
        compare(summaries(), "stored 1");
        killAgent();
        // Another application: of one application's messages the list shows the newest.
        send("Other", "second");
        wait(250);
        compare(ctrl.usesHistory, true, "the list changed under the user");
        compare(summaries(), "stored 1");
        ctrl.panelOpen = false;
        compare(ctrl.usesHistory, false);
        ctrl.panelOpen = true;
        compare(summaries(), "from Plasma,second");

        startAgent({ old: true, messages: [message(1, 0, "Stored")] });
        wait(250);
        compare(ctrl.usesHistory, false, "the list changed under the user");
        ctrl.panelOpen = false;
        tryVerify(function() { return ctrl.usesHistory; }, 3000);
    }

    // A desktop widget is never closed: it gets the history when the agent first answers.
    function test_a_panel_that_is_always_open_gets_the_history() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Stored")] });
        ctrl = createController({ panelOpen: true });
        tryVerify(function() { return summaries() === "stored 1"; }, 5000, "the history is not shown");
    }

    // Becoming active reads the list: the news that the agent is ready must not read it once more.
    function test_a_desktop_widget_asks_once_for_its_first_list_data() {
        return [{ tag: "the agent is there", late: false }, { tag: "the agent comes later", late: true }];
    }

    function test_a_desktop_widget_asks_once_for_its_first_list(data) {
        failOnWarning(ourWarnings);
        startAgent({ ready: !data.late, messages: [message(1, 0, "Stored")] });
        ctrl = createController({ panelOpen: true });
        if (data.late) {
            wait(300);
            updateAgent({ ready: true });
        }
        tryVerify(function() { return summaries() === "stored 1"; }, 5000, "the history is not shown");
        wait(300);
        compare(calls("ListGroups").length, 1);
    }

    // It would show an old list for ever. A restart of the agent takes less than the delay.
    function test_a_desktop_widget_follows_the_agent() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Stored")] });
        ctrl = createController({ panelOpen: true });
        compare(ctrl.lostDelay, 10000);
        ctrl.lostDelay = 600;
        tryVerify(function() { return ctrl.usesHistory && !ctrl.loading; }, 5000, "no history");
        const changed = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsChanged" });
        killAgent();
        wait(250);
        compare(ctrl.usesHistory, true, "the list jumped");
        compare(summaries(), "stored 1");
        tryVerify(function() { return !ctrl.usesHistory; }, 3000, "the old list stays");
        // Plasma has nothing: the view is told all the same.
        verify(changed.count > 0, "the view was not told");
        compare(rows().length, 0);
        send("Live", "from Plasma, desktop");
        tryVerify(function() { return summaries() === "from Plasma, desktop"; }, 3000, summaries());

        startAgent({ messages: [message(2, 0, "Stored")] });
        // What came while the agent was gone is filled in.
        tryVerify(function() { return ctrl.usesHistory && summaries() === "from Plasma, desktop,stored 2"; },
            5000, summaries());
        changed.destroy();
    }

    function test_a_desktop_widget_keeps_the_history_over_a_restart() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Stored")] });
        ctrl = createController({ panelOpen: true, lostDelay: 2000 });
        tryVerify(function() { return ctrl.usesHistory && !ctrl.loading; }, 5000, "no history");
        const switched = signalSpy.createObject(testCase, { target: ctrl, signalName: "usesHistoryChanged" });
        const failed = signalSpy.createObject(testCase, { target: ctrl, signalName: "failed" });
        restartAsTheAgentDoes([message(2, 0, "Stored")]);
        compare(failed.count, 0);
        failed.destroy();
        wait(2200);
        compare(switched.count, 0, "the list jumped");
        switched.destroy();
    }

    // The agent takes its name before its store is open, and says Ready later, without "Changed".
    function restartAsTheAgentDoes(messages) {
        killAgent();
        startAgent({ ready: false, messages: messages });
        wait(300);
        const asked = sh("cat " + quoted(controlDir + "/agent.log") + " 2>/dev/null; true").split("\n")
            .filter(function(line) { return line !== "" && line !== "getall"; });
        compare(asked.join(), "", "asked before Ready");
        updateAgent({ ready: true });
        tryVerify(function() { return summaries() === "stored 2"; }, 3000, summaries());
        wait(200);
        compare(calls("ListGroups").length, 1, "refreshed once");
    }

    function test_an_open_drawer_is_refreshed_when_the_agent_is_ready_again() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Stored")] });
        ctrl = historyController();
        open(ctrl);
        compare(summaries(), "stored 1");
        const failed = signalSpy.createObject(testCase, { target: ctrl, signalName: "failed" });
        restartAsTheAgentDoes([message(2, 0, "Stored")]);
        compare(ctrl.usesHistory, true);
        compare(failed.count, 0);
        failed.destroy();
    }

    // A drawer or popup changes only while closed, also at its first opening.
    function test_a_drawer_changes_only_while_closed() {
        failOnWarning(ourWarnings);
        ctrl = createController({ lostDelay: 200 });
        ctrl.panelOpen = true;
        send("Live", "from Plasma, drawer");
        startAgent({ messages: [message(1, 0, "Stored")] });
        tryVerify(function() { return ctrl.historySource.ready; }, 5000);
        wait(400);
        compare(ctrl.usesHistory, false, "the list changed under the user");
        ctrl.panelOpen = false;
        tryVerify(function() { return ctrl.usesHistory; }, 3000);
        open(ctrl);
        killAgent();
        wait(400);
        compare(ctrl.usesHistory, true, "the list changed under the user");
        // What came while there was no agent is filled in.
        compare(summaries(), "from Plasma, drawer,stored 1");
    }

    function test_grouped_model_only_without_agent() {
        failOnWarning(ourWarnings);
        ctrl = createController();
        verify(ctrl.plasmaRows);
        startAgent({ messages: [message(1, 0, "Stored")] });
        tryVerify(function() { return ctrl.usesHistory; }, 5000);
        compare(ctrl.plasmaRows, null, "the grouped model is still there");
        compare(ctrl.notificationsModel, null);
        killAgent();
        tryVerify(function() { return !ctrl.usesHistory; }, 3000);
        verify(ctrl.plasmaRows);
        verify(ctrl.notificationsModel);
    }

    // A model made after notifications have arrived does not show them by itself: a second widget,
    // or the grouped model loaded again after the history.
    function test_a_late_controller_sees_what_is_there() {
        failOnWarning(ourWarnings);
        ctrl = createController();
        send("Early", "early one");
        send("Early", "early two");
        tryCompare(ctrl, "notifCount", 2, 3000);
        const late = createController();
        tryCompare(late, "notifCount", 2, 3000);
        compare(late.readRows().length, 2);
        compare(late.plasmaModel.count, 2);
    }

    // ---- rows and buttons ----

    function test_rows_follow_the_history() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "Chat"), message(2, 0, "Chat"), message(3, 0, "Chat")] });
        ctrl = historyController();
        open(ctrl);
        compare(keys(), "g:Chat\n,h:3");
        compare(ctrl.following, true);
        const ready = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsReady" });
        ctrl.toggleGroup("g:Chat\n");
        ready.wait(3000);
        compare(ctrl.openGroup, "g:Chat\n");
        compare(keys(), "g:Chat\n,h:3,h:2,h:1");
        compare(rows()[0].groupExpanded, true);

        const changed = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsChanged" });
        store([message(1, 0, "Chat"), message(2, 0, "Chat"), message(3, 0, "Chat"), message(4, 0, "Chat")]);
        tryVerify(function() { return keys() === "g:Chat\n,h:4,h:3,h:2,h:1"; }, 3000, keys());
        verify(changed.count > 0, "no rowsChanged() for what arrived");
        compare(ctrl.notifCount, 4);

        ctrl.viewAtTop = false;
        store([message(1, 0, "Chat"), message(2, 0, "Chat"), message(3, 0, "Chat"), message(4, 0, "Chat"),
            message(5, 0, "Chat")]);
        tryCompare(ctrl, "newCount", 1, 3000);
        compare(ctrl.following, false);
        compare(keys(), "g:Chat\n,h:4,h:3,h:2,h:1", "a row moved while scrolled down");
        ctrl.viewAtTop = true;
        ctrl.toNewest();
        tryCompare(ctrl, "newCount", 0, 3000);
        compare(keys(), "g:Chat\n,h:5,h:4,h:3,h:2,h:1");

        ctrl.toggleGroup("g:Chat\n");
        compare(ctrl.openGroup, "");
        ctrl.panelOpen = false;
        compare(rows().length, 0, "rows are kept while closed");
        ready.destroy();
        changed.destroy();
    }

    function test_buttons_come_from_plasma() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const live = send("Chat", "live", { icon: "mail-unread", actions: [["default", "Open"], ["reply", "Reply"]] });
        const web = send("Chat", "web", { hints: { "x-kde-origin-name": "web.example" }, icon: "mail-read" });
        store([message(1, live, "Chat"), message(2, 0, "Gone"), message(3, 999999, "Away"),
            message(4, web, "Chat", { app: "Chat\nweb.example" })]);
        open(ctrl);
        tryVerify(function() { return rows().length === 4; }, 3000, keys());
        const found = row("h:1");
        compare(found.notificationId, live);
        compare(found.hasDefaultAction, true);
        compare(JSON.parse(found.actionsJson).map(function(a) { return a.name + "=" + a.label; }).join(), "reply=Reply");
        compare(found.iconName, "mail-unread", "a row Plasma has shows Plasma's icon");
        compare(found.summary, "stored 1", "the text is the history's");
        for (const key of ["h:2", "h:3"]) {
            compare(row(key).actionsJson, "[]", key);
            compare(row(key).hasDefaultAction, false, key);
            compare(row(key).iconName, "agent-icon", key);
            compare(row(key).closable, true, key);
        }
        compare(row("h:4").iconName, "mail-read", "the origin is part of the app");
        compare(row("h:4").notificationId, web);
    }

    // Plasma tells of invoked actions and closed messages on one interface: what the history does not
    // act on must not be complained about.
    function test_actions_and_closing_warn_of_nothing() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const live = send("Chat", "live", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, live, "Chat")]);
        open(ctrl);
        tryVerify(function() { return row("h:1") !== undefined && row("h:1").hasDefaultAction; }, 3000, keys());
        compare(ctrl.invokeAction("h:1", "reply", testCase.Window.window), true);
        tryAnswer(live, "reply");
        closeAll();
        // The signals are on the bus by now; they arrive in the turns that follow.
        wait(300);
    }

    function test_a_click_finds_the_message_again() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const first = send("A", "first", { actions: [["default", "Open"], ["reply", "Reply"]] });
        const second = send("B", "second", { actions: [["default", "Open"]] });
        const doomed = send("C", "doomed");
        store([message(1, first, "A"), message(2, second, "B"), message(3, doomed, "C")]);
        open(ctrl);
        compare(rows().length, 3);
        for (const name of ["D", "E", "F"]) {
            send(name, name, { actions: [["default", "Open"], ["reply", "Reply"]] });
        }
        plasma.close(plasma.index(plasmaRow(doomed), 0));
        tryVerify(function() { return plasmaRow(doomed) < 0; }, 3000);

        const calls = [];
        const recorder = { window: null,
            invokeAction: function(idx, action) { calls.push({ window: this.window, action: action }); },
            invokeDefaultAction: function(idx) { calls.push({ window: this.window, action: null }); } };
        verify(testCase.Window.window);
        ctrl.actionModel = recorder;
        compare(ctrl.invokeAction("h:1", "reply", testCase.Window.window), true);
        compare(ctrl.invokeAction("h:2", null, testCase.Window.window), true);
        compare(calls.length, 2);
        for (const call of calls) {
            verify(call.window === testCase.Window.window, "the window of the click was not given to Plasma");
        }
        compare(calls.map(function(call) { return call.action; }).join(), "reply,");
        compare(recorder.window, null, "the window is kept");
        ctrl.actionModel = ctrl.plasmaModel;

        compare(ctrl.invokeAction("h:1", "reply", testCase.Window.window), true);
        tryAnswer(first, "reply");
        compare(ctrl.invokeAction("h:2", null, testCase.Window.window), true);
        tryAnswer(second, "default");
        for (const id of answers.keys()) {
            if (id !== first && id !== second) {
                compare(answer(id), "", "another message was clicked");
            }
        }
        compare(ctrl.invokeAction("h:3", null, null), false, "Plasma does not have it any more");
        compare(ctrl.invokeAction("h:77", null, null), false);
        compare(ctrl.invokeAction("g:A\n", null, null), false);
    }

    function test_old_number_is_not_used() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Other", "another app", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Chat"), message(2, number, "Other", { app: "Other\nweb.example" })]);
        open(ctrl);
        for (const key of ["h:1", "h:2"]) {
            compare(row(key).actionsJson, "[]", key);
            compare(row(key).hasDefaultAction, false, key);
            compare(row(key).notificationId, 0, key);
            compare(ctrl.invokeAction(key, "reply", null), false, key);
            ctrl.closeRow(key);
        }
        tryVerify(function() { return calls("Delete").length === 2; }, 3000);
        wait(300);
        compare(plasmaSummaries(), "another app", "another message was closed");
    }

    function test_a_desktop_suffix_keeps_the_buttons() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const first = sendSuffixed("reply to me", true);
        const second = sendSuffixed("open me", true);
        const third = sendSuffixed("close me");
        store([dolphin(1, first), dolphin(2, second), dolphin(3, third)]);
        open(ctrl);
        ctrl.toggleGroup("g:org.kde.dolphin\n");
        tryVerify(function() { return rows().length === 4; }, 3000, keys());
        for (const key of ["h:1", "h:2"]) {
            compare(row(key).actionsJson, '[{"name":"reply","label":"Reply"}]', key);
            compare(row(key).hasDefaultAction, true, key);
        }
        compare(row("h:1").notificationId, first);
        compare(ctrl.invokeAction("h:1", "reply", null), true);
        tryAnswer(first, "reply");
        compare(ctrl.invokeAction("h:2", null, null), true);
        tryAnswer(second, "default");
        ctrl.closeRow("h:3");
        tryVerify(function() { return plasmaRow(third) < 0; }, 3000, "still in Plasma");
    }

    // The agent takes an entry only when such an application is installed, and else the name.
    function test_an_unknown_entry_goes_by_the_name() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Script", "from a script",
            { hints: { "desktop-entry": "com.example.nothing" }, actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Script")]);
        open(ctrl);
        compare(row("h:1").notificationId, number);
        compare(row("h:1").actionsJson, '[{"name":"reply","label":"Reply"}]');
    }

    function test_buttons_go_with_the_sender() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Chat", "live", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Chat")]);
        open(ctrl);
        tryVerify(function() { return row("h:1") && row("h:1").hasDefaultAction; }, 3000);
        const changed = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsChanged" });
        sh("kill " + answers.get(number).pid);
        tryVerify(function() { return changed.count > 0; }, 5000, "no rowsChanged() when Plasma's model changes");
        tryVerify(function() { return row("h:1").actionsJson === "[]" && !row("h:1").hasDefaultAction; }, 3000,
            row("h:1").actionsJson);
        changed.destroy();
    }

    function test_large_numbers() {
        failOnWarning(ourWarnings);
        startAgent({ generate: { app: "Many\n", count: 101, timeMs: 1797977474539 } });
        ctrl = historyController();
        open(ctrl);
        ctrl.toggleGroup("g:Many\n");
        tryCompare(ctrl, "openGroup", "g:Many\n", 3000);
        compare(rows().length, 101);
        compare(rows()[1].timeMs, 1797977574539);
        ctrl.loadOlder();
        tryVerify(function() { return rows().length === 102; }, 3000);
        compare(rows()[101].timeMs, 1797977474539);
        compare(calls("ListMessages").pop(), 'ListMessages "Many\\n" 1797977475539 1001 false false 50');
    }

    // ---- badge, two screens, settings ----

    function test_badge_as_today_data() {
        return [{ tag: "without the history", history: false }, { tag: "with the history", history: true }];
    }

    function test_badge_as_today(data) {
        failOnWarning(ourWarnings);
        if (data.history) {
            startAgent();
            ctrl = historyController();
        } else {
            ctrl = createController();
        }
        ctrl.markRead();
        wait(5);
        const ids = [];
        // The order in life: what has expired is older than the popups. Plasma relies on it when it
        // counts the expired ones as unread.
        for (const name of ["e1", "e2", "p1", "p2", "p3"]) {
            ids.push(send(name, name));
        }
        for (const id of [ids[0], ids[1]]) {
            plasma.expire(plasma.index(plasmaRow(id), 0));
        }
        if (data.history) {
            store(ids.map(function(id, i) { return message(i + 1, id, "x" + i); }));
        }
        tryCompare(ctrl, "unreadCount", 2, 3000);
        tryCompare(ctrl, "badgeCount", 5, 3000, "none twice");
        tryCompare(ctrl, "notifCount", 5, 3000);
        plasma.setData(plasma.index(plasmaRow(ids[2]), 0), true, NotificationManager.Notifications.ReadRole);
        tryCompare(ctrl, "badgeCount", 4, 3000);
        ctrl.onDrawerOpened();
        ctrl.panelOpen = true;
        tryCompare(ctrl, "badgeCount", 0, 3000);
    }

    function test_two_screens() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "A")] });
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationsController.qml"));
        const pair = function() {
            const made = [0, 1].map(function() {
                return comp.createObject(testCase,
                    { showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false });
            });
            tryVerify(function() { return made[0].usesHistory && made[1].usesHistory; }, 5000);
            for (const each of made) {
                each.panelOpen = true;
            }
            tryVerify(function() { return !made[0].loading && !made[1].loading; }, 3000);
            compare(made[0].readRows().length, 1);
            compare(made[1].readRows().length, 1);
            for (const each of made) {
                each.destroy();
            }
            wait(1);
        };
        const rules = function() {
            return Number(sh("python3 -B " + quoted(stageDir + "fake_agent.py") + " --match-rules"));
        };
        pair();
        wait(100);
        const before = rules();
        for (let i = 0; i < 20; ++i) {
            pair();
        }
        tryVerify(function() { return rules() === before; }, 3000, rules() + " match rules, before " + before);
    }

    function test_destroyed_while_waiting() {
        failOnWarning(ourWarnings);
        startAgent({ messages: [message(1, 0, "A")], hang: ["ListGroups"], delay_ms: { DeleteAll: 300 } });
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + "NotificationsController.qml"));
        const made = comp.createObject(testCase,
            { showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false });
        tryVerify(function() { return made.usesHistory; }, 5000);
        made.historySource.writeLimit = 100;
        made.panelOpen = true;
        made.clearAll();
        made.destroy();
        wait(600);
    }

    function test_days_setting() {
        failOnWarning(ourWarnings);
        startAgent({ days: 9 });
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/config/configGeneral.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        const page = createTemporaryObject(comp, testCase);
        const days = findChild(page, "historyDaysBox");
        verify(days, "no setting for the days to keep");
        const note = findChild(page, "historyDaysNote");
        verify(note);
        tryCompare(days, "enabled", true, 3000);
        tryCompare(days, "value", 9, 3000);
        compare(days.from, 0);
        compare(days.to, 30);
        compare(page.unsavedChanges, false);

        const choose = function(value) {
            days.value = value;
            days.valueModified();
        };
        choose(3);
        compare(page.unsavedChanges, true);
        wait(150);
        compare(calls("SetRetentionDays").length, 0, "written before Apply");
        page.saveConfig();
        compare(page.unsavedChanges, false);
        tryVerify(function() { return calls("SetRetentionDays").join() === "SetRetentionDays 3"; }, 3000);
        compare(days.value, 3);

        choose(0);
        verify(/delete/i.test(note.text), note.text);
        page.saveConfig();
        tryVerify(function() { return calls("SetRetentionDays").length === 2; }, 3000);
        compare(days.value, 0);
        compare(days.enabled, true, "cannot switch the history on again");
        choose(7);
        page.saveConfig();
        tryVerify(function() { return calls("SetRetentionDays").pop() === "SetRetentionDays 7"; }, 3000);
        tryCompare(page, "unsavedChanges", false, 3000);
        compare(days.value, 7);

        killAgent();
        tryCompare(days, "enabled", false, 3000);
        verify(note.visible || note.text.length > 0);
        verify(/macosglass-agent/.test(note.text), "does not say why: " + note.text);
        compare(page.unsavedChanges, false);
    }

    // A number chosen while an earlier one is being written is not yet written: it stays.
    function test_a_confirmation_keeps_a_newer_choice() {
        failOnWarning(ourWarnings);
        startAgent({ days: 9 });
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/config/configGeneral.qml"));
        verify(comp.status === Component.Ready, comp.errorString());
        const page = createTemporaryObject(comp, testCase);
        const days = findChild(page, "historyDaysBox");
        tryCompare(days, "value", 9, 3000);
        const choose = function(value) {
            days.value = value;
            days.valueModified();
        };
        choose(3);
        page.saveConfig();
        choose(5);
        tryVerify(function() { return page.history.retentionDays === 3; }, 3000);
        compare(days.value, 5, "the newer choice is gone");
        compare(page.unsavedChanges, true);
        page.saveConfig();
        tryVerify(function() { return page.history.retentionDays === 5; }, 3000);
        compare(days.value, 5);
        compare(page.unsavedChanges, false);
    }

    // ---- a message replaced since its card was made ----

    function replaced(number, summary) {
        send("Chat", summary, { replaces: number, actions: [["default", "Open"], ["reply", "Reply"]] });
        tryVerify(function() { return plasmaSummaries() === summary; }, 3000, plasmaSummaries());
    }

    // The card is of the first version, Plasma has the second and the history's page has not come.
    function test_a_replaced_message_is_not_acted_on_data() {
        return [{ tag: "default action", act: "open" }, { tag: "named action", act: "reply" }, { tag: "close", act: "close" }];
    }

    function test_a_replaced_message_is_not_acted_on(data) {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Chat", "one", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Chat")]);
        open(ctrl);
        tryVerify(function() { return row("h:1") !== undefined && row("h:1").hasDefaultAction; }, 3000, keys());
        const shown = row("h:1");
        updateAgent({ delay_ms: { ListGroups: 1500 } });
        replaced(number, "two");
        // What Plasma says of the change makes the row anew, with the text the history still has.
        compare(row("h:1").mark, shown.mark, "the card was given the mark of what it does not show");
        const pages = calls("ListGroups").length;
        if (data.act === "close") {
            ctrl.closeRow("h:1", shown.mark);
        } else {
            compare(ctrl.invokeAction("h:1", data.act === "open" ? null : "reply", null, shown.mark), false);
        }
        tryVerify(function() { return calls("ListGroups").length > pages; }, 3000, "the rows are not read again");
        wait(300);
        compare(calls("Delete").length, 0);
        compare(plasmaSummaries(), "two", "the new message was closed");
        compare(answer(number), "", "an action of the new message was invoked");
        verify(row("h:1") !== undefined, "the row is gone");
    }

    // The new version names another origin, so it is another application's for the history.
    function test_a_message_replaced_from_another_origin_is_not_deleted() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Chat", "one");
        store([message(1, number, "Chat"), message(2, 0, "Chat")]);
        open(ctrl);
        ctrl.toggleGroup("g:Chat\n");
        tryVerify(function() { return row("h:1") !== undefined && row("h:1").mark > 0; }, 3000, keys());
        const mark = row("h:1").mark;
        updateAgent({ delay_ms: { ListGroups: 1500, ListMessages: 1500 } });
        send("Chat", "two", { replaces: number, hints: { "x-kde-origin-name": "web.example" } });
        tryVerify(function() { return plasmaSummaries() === "two"; }, 3000, plasmaSummaries());
        ctrl.closeRow("h:1", mark);
        wait(300);
        compare(calls("Delete").length, 0);
        compare(plasmaSummaries(), "two", "the new message was closed");
        // Without a copy when the card was made, the number says nothing: it is another message's.
        ctrl.closeRow("h:2", 0);
        tryVerify(function() { return calls("Delete").join() === "Delete 2"; }, 3000, calls("Delete").join());
    }

    // After a restart of plasmashell its numbers are given again.
    function test_an_old_row_whose_number_another_message_has_can_be_deleted() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Other", "of today");
        store([message(1, number, "Chat")]);
        open(ctrl);
        tryVerify(function() { return row("h:1") !== undefined; }, 3000, keys());
        ctrl.closeRow("h:1", row("h:1").mark);
        tryVerify(function() { return calls("Delete").join() === "Delete 1"; }, 3000, calls("Delete").join());
        wait(200);
        compare(plasmaSummaries(), "of today");
    }

    function test_a_replaced_message_acts_once_the_history_shows_it() {
        failOnWarning(ourWarnings);
        startAgent();
        ctrl = historyController();
        const number = send("Chat", "one", { actions: [["default", "Open"], ["reply", "Reply"]] });
        store([message(1, number, "Chat")]);
        open(ctrl);
        tryVerify(function() { return row("h:1") !== undefined && row("h:1").hasDefaultAction; }, 3000, keys());
        const first = row("h:1").mark;
        replaced(number, "two");
        store([message(1, number, "Chat", { summary: "two", timeMs: base + 9000 })]);
        tryVerify(function() { return row("h:1") !== undefined && row("h:1").summary === "two"; }, 3000, summaries());
        verify(row("h:1").mark !== first, "the card keeps the old mark");
        compare(ctrl.invokeAction("h:1", "reply", null, row("h:1").mark), true);
        tryAnswer(number, "reply");
    }

    function test_a_replaced_message_of_plasmas_list_is_not_acted_on_data() {
        return test_a_replaced_message_is_not_acted_on_data();
    }

    function test_a_replaced_message_of_plasmas_list_is_not_acted_on(data) {
        failOnWarning(ourWarnings);
        ctrl = createController();
        const number = send("Chat", "one", { actions: [["default", "Open"], ["reply", "Reply"]] });
        tryVerify(function() { return rows().length === 1; }, 5000, keys());
        const shown = rows()[0];
        replaced(number, "two");
        const changed = signalSpy.createObject(testCase, { target: ctrl, signalName: "rowsChanged" });
        if (data.act === "close") {
            ctrl.closeRow(shown.key, shown.mark);
        } else {
            compare(ctrl.invokeAction(shown.key, data.act === "open" ? null : "reply", null, shown.mark), false);
        }
        verify(changed.count > 0, "the rows are not read again");
        changed.destroy();
        wait(300);
        compare(plasmaSummaries(), "two", "the new message was closed");
        compare(answer(number), "", "an action of the new message was invoked");
        // Read anew, the card is of what is there.
        if (data.act === "close") {
            ctrl.closeRow(shown.key, rows()[0].mark);
            tryVerify(function() { return plasma.count === 0; }, 3000, plasmaSummaries());
        } else {
            compare(ctrl.invokeAction(shown.key, data.act === "open" ? null : "reply", null, rows()[0].mark), true);
            tryAnswer(number, data.act === "open" ? "default" : "reply");
        }
    }

    // The view tells what is on screen; the controller hands that to the pager.
    Component {
        id: readerComponent

        QtObject {
            property var keys: []
            function keysOnScreen() { return keys; }
        }
    }

    function test_a_page_leaves_what_the_reader_sees() {
        failOnWarning(ourWarnings);
        startAgent({ generate: { app: "Many\n", count: 400 } });
        ctrl = historyController();
        open(ctrl);
        ctrl.toggleGroup("g:Many\n");
        const held = function() { return rows().filter(function(each) { return each.isInGroup; }); };
        tryVerify(function() { return held().length === 100; }, 3000, "no page");
        ctrl.loadOlder();
        tryVerify(function() { return held().length === 150; }, 3000, "no second page");
        const reader = createTemporaryObject(readerComponent, testCase, { keys: [held()[0].key] });
        ctrl.reader = reader;
        const before = held().map(function(each) { return each.key; }).join();
        const asked = calls("ListMessages").length;
        ctrl.loadOlder();
        tryVerify(function() { return calls("ListMessages").length === asked + 1; }, 3000);
        wait(300);
        compare(held().map(function(each) { return each.key; }).join(), before);
        // Once what is on screen stays, the page is used.
        reader.keys = [held()[60].key];
        ctrl.loadOlder();
        tryVerify(function() { return ctrl.newer === 50; }, 3000, "no page: " + ctrl.newer);
    }
}
