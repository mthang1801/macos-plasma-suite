import QtQuick
import QtTest

// The real NotificationCenterContent.qml, 348 x 700, with a fake controller.
TestCase {
    id: testCase
    name: "NotificationCenter"
    when: windowShown
    visible: true
    width: 348
    height: 700

    readonly property var startTime: new Date(2026, 11, 22, 10, 0)

    property var content: null
    property var fake: null
    property int closeRequests: 0

    function i18n(text, a) { return String(text).replace("%1", a); }
    function i18np(singular, plural, count) { return String(count === 1 ? singular : plural).replace("%1", count); }

    // One row with the role names of Plasma's model.
    Component {
        id: plasmaRow

        QtObject {
            property bool isGroup
            property bool isInGroup
            property bool isGroupExpanded
            property int groupChildrenCount
            property string applicationName
            property string summary
            property string body
            property string iconName
            property var created
            property int urgency: 1
            property bool closable
            property bool hasDefaultAction
            property var actionNames
            property var actionLabels
            property string desktopEntry
        }
    }

    // The controller of the plan's contract. `items` are messages and groups ({ app, children }),
    // newest first; a collapsed group shows its newest child, as Plasma does with groupLimit 1.
    Component {
        id: fakeController

        QtObject {
            id: ctl

            property var items: []
            property var calls: []
            property int reads: 0
            property int notifCount: 0
            property bool dndActive: false
            property var weatherData: ({})
            property bool hasBattery: false
            property int batteryPercent: 0
            property bool batteryPluggedIn: false
            property var btDevices: []
            property var kdeConnectDevices: []
            property var worldClockOffsets: ({})
            // Only today's view reads this. It is replaced as a whole on every change, which is what
            // Plasma's layoutChanged does to a view.
            property list<QtObject> notificationsModel

            signal rowsChanged()

            // Plasma removes a closed row a little later, not inside close().
            property var remaining: []
            property Timer removal: Timer {
                interval: 60
                onTriggered: ctl.publish(ctl.remaining)
            }

            function publishLater(next) {
                remaining = next;
                removal.restart();
            }

            function entries() {
                const list = [];
                for (const item of items) {
                    if (!item.children) {
                        list.push(testCase.entryOf(item, false));
                        continue;
                    }
                    const newest = item.children[0];
                    list.push(testCase.entryOf({ id: newest.id, app: item.app }, false));
                    Object.assign(list[list.length - 1], {
                        key: "g:" + item.app + "|", isGroup: true, groupExpanded: item.expanded === true,
                        groupCount: item.children.length, summary: "", body: "", actionsJson: ""
                    });
                    for (const child of item.expanded ? item.children : [newest]) {
                        list.push(testCase.entryOf(child, true));
                        list[list.length - 1].groupExpanded = item.expanded === true;
                        list[list.length - 1].groupCount = item.children.length;
                    }
                }
                return list;
            }

            function publish(next) {
                items = next;
                const old = [];
                for (let i = 0; i < notificationsModel.length; ++i) {
                    old.push(notificationsModel[i]);
                }
                notificationsModel = entries().map(function(e) {
                    const actions = JSON.parse(e.actionsJson || "[]");
                    return plasmaRow.createObject(ctl, {
                        isGroup: e.isGroup, isInGroup: e.isInGroup, isGroupExpanded: e.groupExpanded,
                        groupChildrenCount: e.groupCount, applicationName: e.appName, summary: e.summary,
                        body: e.body, iconName: e.iconName, created: new Date(e.createdMs), closable: e.closable,
                        hasDefaultAction: e.hasDefaultAction, desktopEntry: e.desktopEntry,
                        actionNames: actions.map(function(a) { return a.name; }),
                        actionLabels: actions.map(function(a) { return a.label; })
                    });
                });
                for (const row of old) {
                    row.destroy();
                }
                notifCount = items.reduce(function(sum, item) { return sum + (item.children ? item.children.length : 1); }, 0);
                rowsChanged();
            }

            function readRows() {
                reads += 1;
                return entries();
            }

            function rowForKey(key) {
                return entries().findIndex(function(e) { return e.key === key; });
            }

            function without(key) {
                const next = [];
                for (const item of items) {
                    if (item.children) {
                        if ("g:" + item.app + "|" === key) continue;
                        const children = item.children.filter(function(c) { return "n:" + c.id !== key; });
                        next.push(Object.assign({}, item, { children: children }));
                    } else if ("n:" + item.id !== key) {
                        next.push(item);
                    }
                }
                return next;
            }

            function closeRow(key) {
                calls.push(["closeRow", key]);
                if (rowForKey(key) >= 0) publishLater(without(key));
            }

            function invokeAction(key, actionId, sourceWindow) {
                calls.push(["invokeAction", key, actionId, sourceWindow]);
                const row = entries()[rowForKey(key)];
                if (!row || row.isGroup) return false;
                publishLater(without(key));
                return true;
            }

            function toggleGroup(key) {
                calls.push(["toggleGroup", key]);
                publish(items.map(function(item) {
                    return item.children && "g:" + item.app + "|" === key
                        ? Object.assign({}, item, { expanded: !item.expanded }) : item;
                }));
            }

            function clearAll() {
                calls.push(["clearAll"]);
                publishLater([]);
            }

            function windowForEntry(desktopEntry) { return desktopEntry === "focus.me" ? ({}) : null; }
            function focusApplication(desktopEntry) {
                calls.push(["focusApplication", desktopEntry]);
                return true;
            }
            function toggleDnd() { dndActive = !dndActive; }
            function runCommand(command) { calls.push(["runCommand", command]); }
            function refreshWeather(force) { calls.push(["refreshWeather", force]); }
        }
    }

    // ---- data ----

    function message(id, extra) {
        return Object.assign({ id: id, app: "App " + id, summary: "Summary " + id }, extra || {});
    }

    function messages(first, last) {
        const list = [];
        for (let id = first; id <= last; ++id) {
            list.push(message(id));
        }
        return list;
    }

    function entryOf(m, inGroup) {
        const time = m.createdMs || startTime.getTime() - 5 * 60 * 1000;
        const actions = m.actions || [];
        return {
            key: "n:" + m.id, notificationId: m.id, isGroup: false, isInGroup: inGroup, groupExpanded: false,
            groupCount: 0, appName: m.app, summary: m.summary || "", body: m.body || "Body " + m.id,
            iconName: "preferences-desktop-notification-bell", timeMs: time, createdMs: time, critical: false,
            closable: m.closable !== false, hasDefaultAction: m.hasDefaultAction === true,
            actionsJson: JSON.stringify(actions.map(function(a) { return { name: a[0], label: a[1] }; })),
            desktopEntry: m.desktopEntry || ""
        };
    }

    // ---- the view ----

    function createContent(items, properties) {
        fake.publish(items);
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/NotificationCenterContent.qml"));
        verify(comp.status === Component.Ready, "content does not load: " + comp.errorString());
        content = createTemporaryObject(comp, testCase, Object.assign({
            notifCtrl: fake, panelOpen: true, nowDate: startTime, use24Hour: true, width: width, height: height,
            showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false
        }, properties || {}));
        verify(content !== null, "content was not created");
        content.closeRequested.connect(function() { testCase.closeRequests += 1; });
        settle();
        return content;
    }

    // Without the property the behaviour checks of the test fail.
    function setOpen(open) {
        if (content.panelOpen !== undefined) {
            content.panelOpen = open;
        }
    }

    function settle() {
        waitForPolish(testCase.Window.window);
        wait(20);
    }

    // Changes the messages and waits until a view that reads them has done so (at most 300 ms).
    function change(items) {
        const reads = fake.reads;
        fake.publish(items);
        for (let i = 0; i < 30 && fake.reads === reads; ++i) {
            wait(10);
        }
        settle();
        wait(30);
    }

    function walk(item, visit) {
        for (let i = 0; i < item.children.length; ++i) {
            visit(item.children[i]);
            walk(item.children[i], visit);
        }
    }

    function all(item, matches) {
        const found = [];
        walk(item, function(child) {
            if (matches(child)) found.push(child);
        });
        return found;
    }

    function textIn(item, text) {
        const found = all(item, function(c) { return c.text === text && c.visible; });
        return found.length > 0 ? found[0] : null;
    }

    // Every card there is, those that wait in the pool to be used again too.
    function allCards() {
        return all(content, function(c) { return c.isGroupRow !== undefined; });
    }

    // The cards of the list; one in the pool is hidden.
    function cards() {
        return allCards().filter(function(c) { return c.visible; });
    }

    function card(summary) {
        const found = cards().filter(function(c) { return textIn(c, summary) !== null; });
        return found.length > 0 ? found[0] : null;
    }

    function headerCard() {
        return cards().filter(function(c) { return c.isGroupRow; })[0] || null;
    }

    function scroller() {
        return all(content, function(c) { return c.contentY !== undefined && c.flickableDirection !== undefined; })[0];
    }

    function yOf(item) {
        return item.mapToItem(scroller(), 0, 0).y;
    }

    function scrollBy(dy) {
        const view = scroller();
        view.contentY += dy;
        view.returnToBounds();
        settle();
    }

    // Scrolls until the card of `summary` starts at `y` in the viewport.
    function scrollTo(summary, y) {
        for (let i = 0; i < 200 && !card(summary); ++i) {
            scrollBy(200);
        }
        verify(card(summary) !== null, "no card for " + summary);
        for (let i = 0; i < 3; ++i) {
            scrollBy(yOf(card(summary)) - y);
        }
        verify(Math.abs(yOf(card(summary)) - y) <= 1, summary + " is at " + yOf(card(summary)) + ", not " + y);
    }

    function firstVisibleCard() {
        const visible = cards().filter(function(c) { return yOf(c) + c.height > 0 && yOf(c) < scroller().height; });
        visible.sort(function(a, b) { return yOf(a) - yOf(b); });
        return visible[0];
    }

    // Clicks the middle of the text, or the top margin of a card.
    function click(item) {
        verify(item !== null && item !== undefined, "nothing to click");
        if (item.isGroupRow !== undefined) {
            mouseClick(item, item.width / 2, 4);
        } else {
            mouseClick(item);
        }
    }

    // The calls of the controller, without the window.
    function calls() {
        return JSON.stringify(fake.calls.map(function(c) { return c.slice(0, 3); }));
    }

    function init() {
        closeRequests = 0;
        content = null;
        fake = createTemporaryObject(fakeController, testCase);
    }

    // ---- what is new ----

    function test_closed_has_no_cards() {
        createContent(messages(1, 200), { panelOpen: false });
        wait(250);
        compare(allCards().length, 0, "cards while the panel is closed");
        compare(fake.reads, 0, "rows were read while the panel is closed");
        change(messages(0, 200));
        compare(allCards().length, 0, "cards while the panel is closed, after a message");
        compare(fake.reads, 0, "rows were read while the panel is closed, after a message");
        setOpen(true);
        tryVerify(function() { return card("Summary 0") !== null; }, 1000, "no card after opening");
        setOpen(false);
        tryVerify(function() { return allCards().length === 0; }, 1000, "cards left after closing");
    }

    function test_only_visible_cards() {
        createContent(messages(1, 200));
        tryVerify(function() { return allCards().length >= 3; }, 1000, "fewer than 3 cards");
        verify(allCards().length <= 25, allCards().length + " cards for 200 rows");
        const seen = new Set();
        let most = 0;
        for (let i = 0; i < 300; ++i) {
            most = Math.max(most, allCards().length);
            for (const c of cards()) {
                if (yOf(c) + c.height > 0 && yOf(c) < scroller().height) {
                    for (const label of all(c, function(t) { return /^Summary \d+$/.test(t.text); })) {
                        seen.add(label.text);
                    }
                }
            }
            if (scroller().atYEnd) break;
            scrollBy(300);
        }
        verify(most <= 25, most + " cards while scrolling");
        compare(seen.size, 200, "rows that can be reached by scrolling");
        const widgets = textIn(content, "Widgets");
        verify(widgets !== null, "no widgets at the end");
        verify(card("Summary 200") !== null, "no card for the last row");
        verify(yOf(widgets) >= yOf(card("Summary 200")) + card("Summary 200").height, "the widgets are not after the last row");
        verify(yOf(widgets) < scroller().height, "the widgets cannot be reached");
    }

    function test_card_survives_new_message() {
        const phone = message(1, { app: "iPhone · Mail", body: "A long text. ".repeat(30) });
        createContent([phone].concat(messages(2, 4)));
        const before = card("Summary 1");
        click(textIn(before, "Details"));
        tryVerify(function() { return textIn(before, "Show less") !== null; }, 1000, "Details did not open");
        change([message(5), phone].concat(messages(2, 4)));
        verify(card("Summary 5") !== null, "the new message is not shown");
        verify(card("Summary 1") === before, "the card was rebuilt");
        verify(textIn(card("Summary 1"), "Show less") !== null, "the card closed its details");
    }

    function test_scroll_position_data() {
        return [
            { tag: "new message at the top" },
            { tag: "insert above", anchor: "Summary 25" },
            { tag: "insert just above", anchor: "Summary 25" },
            { tag: "text grows just above", anchor: "Summary 25" },
            { tag: "insert above, inside a group", anchor: "Summary 110" },
            { tag: "removal above", anchor: "Summary 25" },
            { tag: "move above", anchor: "Summary 25" },
            { tag: "the first visible card goes", anchor: "Summary 25", next: "Summary 26" }
        ];
    }

    function test_scroll_position(data) {
        const group = { app: "Chat", expanded: true, children: messages(101, 120).map(function(m) {
            m.app = "Chat";
            return m;
        }) };
        const before = messages(1, 5).concat([group]).concat(messages(21, 45));
        createContent(before);
        if (!data.anchor) {
            change([message(900)].concat(before));
            const added = card("Summary 900");
            verify(added !== null, "the new message is not shown");
            const title = textIn(content, "Notifications");
            verify(title !== null, "the title is out of view");
            verify(yOf(added) >= yOf(title) + title.height, "the new card is not under the title");
            verify(yOf(added) + added.height <= scroller().height, "the new card is not in view");
            compare(scroller().atYBeginning, true);
            return;
        }
        scrollTo(data.anchor, -20);
        verify(firstVisibleCard() === card(data.anchor), "the anchor is not the first visible card");
        const kept = data.next || data.anchor;
        // The next card moves up into the place of a closed one, so the next "×" is under the pointer.
        const place = yOf(card(data.anchor));
        let after = before.slice();
        if (data.tag === "insert above") {
            after = [message(900)].concat(before);
        } else if (data.tag === "insert just above") {
            after.splice(10, 0, message(900));
        } else if (data.tag === "text grows just above") {
            after[9] = message(24, { body: "A long text. ".repeat(20) });
        } else if (data.tag === "insert above, inside a group") {
            const children = group.children.slice();
            children.splice(2, 0, message(900, { app: "Chat" }));
            after[5] = Object.assign({}, group, { children: children });
        } else if (data.tag === "removal above") {
            after.splice(1, 1);
        } else if (data.tag === "move above") {
            after.unshift(after.pop());
        } else {
            after = [message(900), message(901)].concat(before.filter(function(m) { return m.summary !== data.anchor; }));
        }
        change(after);
        verify(card(kept) !== null, "the card of " + kept + " is gone");
        verify(Math.abs(yOf(card(kept)) - place) <= 1, kept + " moved by " + Math.round(yOf(card(kept)) - place) + " px");
    }

    // The next card left is far below the view, so it takes the place of the one that went.
    function test_a_group_goes_from_the_view() {
        const group = { app: "Chat", expanded: true, children: messages(101, 120).map(function(m) {
            m.app = "Chat";
            return m;
        }) };
        createContent(messages(1, 5).concat([group]).concat(messages(21, 45)));
        scrollTo("Summary 105", -20);
        change(messages(1, 5).concat(messages(21, 45)));
        const next = card("Summary 21");
        verify(next !== null && firstVisibleCard() === next, "first in view: "
            + (firstVisibleCard() ? firstVisibleCard().summaryText : "none"));
        verify(Math.abs(yOf(next) + 20) <= 1, "Summary 21 is at " + yOf(next) + ", not -20");
    }

    // Cards of different heights get their height while they are built.
    function test_scrolling_does_not_jump() {
        createContent(messages(1, 60).map(function(m) {
            if (m.id === 1) m.app = "iPhone · Mail";
            m.body = "Some words here. ".repeat((m.id * 7) % 11 + 1);
            if (m.id % 4 === 0) m.actions = [["reply", "Reply"]];
            // Enough buttons for a second and third line.
            if (m.id % 8 === 0) m.actions = [1, 2, 3, 4, 5, 6].map(function(n) { return ["a" + n, "A long action " + n]; });
            return m;
        }));
        // An open card, built anew when it comes back into view.
        click(textIn(card("Summary 1"), "Details"));
        tryVerify(function() { return textIn(card("Summary 1"), "Show less") !== null; }, 1000, "Details did not open");
        settle();
        const jumps = [];
        for (const step of [40, -40]) {
            for (let i = 0; i < 400 && !(step > 0 ? scroller().atYEnd : scroller().atYBeginning); ++i) {
                const reference = firstVisibleCard();
                if (!reference) break;
                const y = yOf(reference);
                const from = scroller().contentY;
                scroller().contentY += step;
                scroller().returnToBounds();
                const asked = scroller().contentY - from;
                settle();
                if (Math.abs(y - yOf(reference) - asked) > 1) {
                    jumps.push(Math.round(y - yOf(reference) - asked) + " px at step " + i + (step > 0 ? " down" : " up"));
                }
            }
        }
        compare(jumps.length, 0, jumps.slice(0, 8).join(", "));
        verify(textIn(card("Summary 1"), "Show less") !== null, "the card closed while it was out of view");
    }

    function test_opening_starts_at_the_top() {
        createContent(messages(1, 40), { panelOpen: false });
        for (let round = 0; round < 2; ++round) {
            setOpen(true);
            settle();
            const title = textIn(content, "Notifications");
            verify(title !== null && yOf(title) >= 0 && yOf(title) < 30, "the title is not at the top, round " + round);
            verify(card("Summary 1") !== null && firstVisibleCard() === card("Summary 1"), "not the newest card first");
            for (let i = 0; i < 100 && !scroller().atYEnd; ++i) {
                scrollBy(400);
            }
            setOpen(false);
            settle();
        }
    }

    // Scrolled past the last card, there is no card to hold on to.
    function test_widgets_keep_their_place() {
        createContent(messages(1, 25), { height: 260 });
        for (let i = 0; i < 100 && !scroller().atYEnd; ++i) {
            scrollBy(200);
        }
        compare(cards().filter(function(c) { return yOf(c) + c.height > 0 && yOf(c) < scroller().height; }).length, 0,
            "a card is still in view");
        const place = yOf(textIn(content, "Widgets"));
        change(messages(0, 25));
        verify(Math.abs(yOf(textIn(content, "Widgets")) - place) <= 1,
            "the widgets moved by " + Math.round(yOf(textIn(content, "Widgets")) - place) + " px");
    }

    function test_time_stops_while_closed() {
        createContent([message(1)]);
        verify(textIn(content, "10:00") !== null, "no time in the header");
        content.nowDate = new Date(2026, 11, 22, 10, 1);
        settle();
        verify(textIn(content, "10:01") !== null, "the time does not follow while open");
        verify(textIn(card("Summary 1"), "6m ago") !== null, "the card's time does not follow while open");
        setOpen(false);
        content.nowDate = new Date(2026, 11, 22, 10, 5);
        settle();
        verify(textIn(content, "10:05") === null, "the time still moves while the panel is closed");
        setOpen(true);
        verify(textIn(content, "10:05") !== null, "the current time is not there at once on opening");
        tryVerify(function() { return card("Summary 1") !== null && textIn(card("Summary 1"), "10m ago") !== null; },
            1000, "the card does not show the current time");
    }

    function test_header_and_empty_state() {
        createContent(messages(1, 3));
        verify(textIn(content, "No New Notifications") === null);
        // Plasma's counts run ahead of the list, which is read later.
        fake.notifCount = 0;
        settle();
        compare(cards().length, 3);
        verify(textIn(content, "No New Notifications") === null, "the empty card shows together with cards");
        fake.notifCount = 3;
        settle();

        click(textIn(content, "Clear All"));
        compare(calls(), JSON.stringify([["clearAll"]]));
        verify(textIn(content, "No New Notifications") === null || cards().length === 0,
            "the empty card shows together with cards");
        tryVerify(function() { return cards().length === 0; }, 1000, "cards left after Clear All");
        tryVerify(function() { return textIn(content, "No New Notifications") !== null; }, 1000,
            "no empty card after Clear All");
        verify(textIn(content, "Clear All") === null);

        // The count can also lag behind: the empty card follows the list.
        fake.notifCount = 2;
        settle();
        verify(textIn(content, "No New Notifications") !== null, "the empty card does not follow the list");
    }

    function test_buttons_data() {
        return [
            { tag: "close", press: "×", expect: ["closeRow", "n:1"], closes: 0 },
            { tag: "default action", extra: { hasDefaultAction: true }, expect: ["invokeAction", "n:1", null], closes: 1 },
            { tag: "named action", extra: { actions: [["reply", "Reply"]] }, press: "Reply",
                expect: ["invokeAction", "n:1", "reply"], closes: 0 },
            { tag: "open action button", extra: { actions: [["open-message", "Show it"]] }, press: "Show it",
                expect: ["invokeAction", "n:1", "open-message"], closes: 1 },
            { tag: "card with an open action", extra: { actions: [["open-message", "Show it"]] },
                expect: ["invokeAction", "n:1", "open-message"], closes: 1 },
            { tag: "focus the application", extra: { desktopEntry: "focus.me" },
                expect: ["focusApplication", "focus.me"], closes: 1 },
            { tag: "iPhone Details", extra: { app: "iPhone · Mail" }, press: "Details", closes: 0 }
        ];
    }

    function test_buttons(data) {
        const target = message(1, data.extra);
        createContent([target, message(2)]);
        // Another message comes first, so the card is no longer at the row it started in.
        change([message(3), target, message(2)]);
        const under = card("Summary 1");
        click(data.press ? textIn(under, data.press) : under);
        compare(calls(), JSON.stringify(data.expect ? [data.expect] : []));
        compare(closeRequests, data.closes, "closeRequested");
        if (!data.expect) {
            tryVerify(function() { return textIn(card("Summary 1"), "Show less") !== null; }, 1000);
            click(card("Summary 1"));
            tryVerify(function() { return textIn(card("Summary 1"), "Details") !== null; }, 1000);
            return;
        }
        if (data.expect[0] === "invokeAction") {
            verify(fake.calls[0][3] === content.Window.window && content.Window.window !== null, "the window of the click");
        }
        if (data.expect[0] !== "focusApplication") {
            tryVerify(function() { return card("Summary 1") === null; }, 1000, "the card is still there");
        }
    }

    function test_group_header_button() {
        const group = { app: "Chat", children: [message(11, { app: "Chat" }), message(12, { app: "Chat" })] };
        createContent([group, message(2)]);
        change([message(3), group, message(2)]);
        click(headerCard());
        compare(calls(), JSON.stringify([["toggleGroup", "g:Chat|"]]));
        if (scroller().count !== undefined) {
            compare(scroller().count, 5, "the list is not updated at once after opening the group");
        }
        tryVerify(function() { return card("Summary 12") !== null; }, 1000, "the group did not open");
        settle();
        click(textIn(headerCard(), "Collapse"));
        compare(calls(), JSON.stringify([["toggleGroup", "g:Chat|"], ["toggleGroup", "g:Chat|"]]));
        tryVerify(function() { return card("Summary 12") === null; }, 1000, "the group did not close");
    }

    // ---- what must stay as it is ----

    function test_header_texts() {
        createContent(messages(1, 3));
        const title = textIn(content, "Notifications");
        verify(title !== null);
        verify(textIn(title.parent, "3") !== null, "no count");
        verify(textIn(content, "Clear All") !== null);
        verify(textIn(content, "No New Notifications") === null);
        verify(textIn(content, "Focus") !== null);
        fake.dndActive = true;
        verify(textIn(content, "Focus On") !== null);

        fake.dndActive = false;
        change([]);
        tryVerify(function() { return textIn(content, "No New Notifications") !== null; }, 1000, "no empty card");
        verify(textIn(content, "Recent desktop alerts will stack here") !== null);
        verify(textIn(content, "Clear All") === null);
        verify(textIn(textIn(content, "Notifications").parent, "0") === null, "a count without messages");
        fake.dndActive = true;
        verify(textIn(content, "Focus is silencing desktop alerts") !== null);
        verify(textIn(content, "Widgets") !== null);
    }

    // Never "0m ago": it is "now" until a whole minute has gone.
    function test_no_count_of_minutes_before_the_first_data() {
        return [{ tag: "44 s", seconds: 44, text: "now" }, { tag: "45 s", seconds: 45, text: "now" },
            { tag: "59 s", seconds: 59, text: "now" }, { tag: "60 s", seconds: 60, text: "1m ago" },
            { tag: "119 s", seconds: 119, text: "1m ago" }];
    }

    function test_no_count_of_minutes_before_the_first(data) {
        createContent([message(1, { createdMs: startTime.getTime() - data.seconds * 1000 })]);
        verify(textIn(card("Summary 1"), data.text) !== null, "the card does not say " + data.text);
    }

    function test_card_texts() {
        const group = { app: "Chat", children: [message(11, { app: "Chat" }), message(12, { app: "Chat" })] };
        createContent([
            message(1, { body: "line one\nline two", actions: [["reply", "Reply"]] }),
            message(2, { app: "iPhone · Mail", closable: false }),
            group
        ]);
        const first = card("Summary 1");
        for (const text of ["App 1", "line one\nline two", "5m ago", "Reply", "×"]) {
            verify(textIn(first, text) !== null, "the card does not show " + text);
        }
        verify(textIn(first, "Details") === null);
        verify(textIn(card("Summary 2"), "Details") !== null);
        verify(textIn(card("Summary 2"), "×") === null, "close button on a card that cannot be closed");
        verify(textIn(headerCard(), "Expand (2)") !== null);
        verify(textIn(headerCard(), "Chat") !== null);
        verify(card("Summary 12") === null);
    }

    function test_opening_after_the_widgets_starts_at_the_top() {
        createContent([], { height: 200 });
        scrollBy(1000);
        verify(!scroller().atYBeginning, "nothing to scroll");
        setOpen(false);
        change(messages(1, 5));
        setOpen(true);
        settle();
        compare(scroller().atYBeginning, true, "at the top after opening");
        verify(card("Summary 1") !== null, "the first card is not in view");
    }

    function test_last_message_goes_while_looking_at_the_widgets() {
        createContent([message(1)], { height: 200 });
        const title = textIn(content, "Widgets");
        scrollBy(yOf(title) - 5);
        const place = yOf(title);
        verify(!scroller().atYBeginning && yOf(card("Summary 1")) + card("Summary 1").height <= 0, "the card is still in view");
        change([]);
        verify(Math.abs(yOf(textIn(content, "Widgets")) - place) <= 1, "the widgets moved");
    }

    // ListView goes to its beginning at every layout while it has no rows.
    function test_widgets_stay_without_messages() {
        createContent([], { height: 200 });
        const title = textIn(content, "Widgets");
        scrollBy(yOf(title) - 5);
        const place = yOf(title);
        verify(!scroller().atYBeginning, "nothing to scroll");
        content.showDevicesWidget = true;
        settle();
        scroller().forceLayout();
        settle();
        verify(Math.abs(yOf(textIn(content, "Widgets")) - place) <= 1, "the widgets moved");
    }

    function test_first_messages_come_while_looking_at_the_widgets() {
        createContent([], { height: 200 });
        scrollBy(40);
        verify(!scroller().atYBeginning, "nothing to scroll");
        const place = yOf(textIn(content, "Widgets"));
        change(messages(1, 5));
        const title = textIn(content, "Widgets");
        verify(title !== null && Math.abs(yOf(title) - place) <= 1, "the widgets moved");
    }

    function test_everything_from_here_is_replaced() {
        createContent(messages(1, 40));
        scrollTo("Summary 6", -20);
        const offset = scroller().contentY - scroller().originY;
        change(messages(1, 5).concat(messages(101, 135)));
        verify(Math.abs(scroller().contentY - scroller().originY - offset) <= 1, "the view jumped");
        verify(card("Summary 101") !== null, "the new cards are not in view");
    }

    // A window that is not laid out yet, or not any more.
    function test_no_height() {
        failOnWarning(/TypeError|ReferenceError/);
        createContent(messages(1, 40));
        scrollTo("Summary 25", -20);
        content.height = 0;
        settle();
        compare(scroller().height, 0);
        change(messages(30, 60));
        change([]);
        change(messages(1, 40));
        content.height = height;
        settle();
        verify(cards().length > 0, "no cards after the window is back");
    }

    // Without a scroll bar the cards use the whole width.
    function test_width() {
        createContent([message(1)], { showCalendarWidget: false });
        const right = function(c) { return Math.round(c.mapToItem(content, c.width, 0).x); };
        compare(right(card("Summary 1")), width - 2, "right edge without a scroll bar");
        change(messages(1, 40));
        tryVerify(function() { return right(card("Summary 1")) < width - 6; }, 1000, "no room for the scroll bar");
        compare(scroller().atYBeginning, true);
        change([message(1)]);
        tryVerify(function() { return right(card("Summary 1")) === width - 2; }, 1000, "the width does not come back");
    }

    function test_spacing() {
        const group = { app: "Chat", expanded: true,
            children: [message(11, { app: "Chat" }), message(12, { app: "Chat" })] };
        createContent([message(1), group, message(2)]);
        const list = [card("Summary 1"), headerCard(), card("Summary 11"), card("Summary 12"), card("Summary 2")];
        const clear = textIn(content, "Clear All").parent;
        compare(Math.round(yOf(list[0]) - yOf(clear) - clear.height), 10, "gap under the title");
        for (let i = 1; i < list.length; ++i) {
            compare(Math.round(yOf(list[i]) - yOf(list[i - 1]) - list[i - 1].height), 10, "gap above card " + i);
        }
        compare(Math.round(yOf(textIn(content, "Widgets")) - yOf(list[4]) - list[4].height), 12, "gap above the widgets");
        const x = list.map(function(c) { return Math.round(c.mapToItem(content, 0, 0).x); });
        const right = list.map(function(c) { return Math.round(c.mapToItem(content, c.width, 0).x); });
        compare(x.join(), [x[0], x[0], x[0] + 10, x[0] + 10, x[0]].join(), "indent of grouped cards");
        compare(right.join(), [right[0], right[0], right[0], right[0], right[0]].join(), "right edges");
    }
}
