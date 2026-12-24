import QtQuick
import QtTest
import "plasmoids/notifications/contents/ui" as Notifications

// The real NotificationCenterContent.qml, 348 x 700, with the history's controller, paged by the
// real HistoryPager from a store that lives here. This is what the files about the history's view
// share; each has to stay well under a minute.
TestCase {
    id: testCase
    when: windowShown
    visible: true
    width: 348
    height: 700

    readonly property var startTime: new Date(2026, 11, 22, 10, 0)

    property var content: null
    property var fake: null
    property var store: null

    function i18n(text, a) { return String(text).replace("%1", a); }
    function i18np(singular, plural, count) { return String(count === 1 ? singular : plural).replace("%1", count); }

    function init() {
        content = null;
    }

    // ---- the view ----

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
            desktopEntry: m.desktopEntry || "",
            linksJson: m.links ? JSON.stringify(m.links.map(function(a) { return { url: a[0], host: a[1] }; })) : ""
        };
    }

    function settle() {
        waitForPolish(testCase.Window.window);
        wait(20);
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

    // The cards of the list; one that waits in the pool to be used again is hidden.
    function cards() {
        return all(content, function(c) { return c.isGroupRow !== undefined && c.visible; });
    }

    function card(summary) {
        const found = cards().filter(function(c) { return textIn(c, summary) !== null; });
        return found.length > 0 ? found[0] : null;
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

    // ---- the history ----

    // What the agent stores and answers, oldest first. An answer comes `latency` ms after its call,
    // or with `held` only when a test releases it.
    Component {
        id: storeComponent

        QtObject {
            id: store

            property var apps: new Map()       // app -> list
            property var names: new Map()      // app -> its name, "Name <app>" without one
            property var pending: []
            property var log: []
            property bool held: false
            property int latency: 1
            property double clock: 1797977000000
            property int ids: 0

            property Timer answers: Timer {
                interval: store.latency
                onTriggered: {
                    while (!store.held && store.pending.length > 0) {
                        store.release();
                    }
                }
            }

            function compare(a, b) { return a.timeMs !== b.timeMs ? a.timeMs - b.timeMs : a.id - b.id; }

            // The first index at or after `at`, or with `after` the first one after it.
            function bound(list, at, after) {
                let low = 0, high = list.length;
                while (low < high) {
                    const middle = (low + high) >> 1;
                    const order = compare(list[middle], at);
                    if (order < 0 || (after && order === 0)) {
                        low = middle + 1;
                    } else {
                        high = middle;
                    }
                }
                return low;
            }

            // Newer than everything so far. Bodies of different lengths give cards of different heights.
            function add(app, count) {
                if (!apps.has(app)) {
                    apps.set(app, []);
                }
                for (let i = 0; i < (count || 1); ++i) {
                    const id = ++ids;
                    clock += 1000;
                    apps.get(app).push({ id: id, app: app, appName: nameOf(app), summary: "s" + id,
                        body: "Some words here. ".repeat(1 + (id * 7) % 6), timeMs: clock, createdMs: clock });
                }
                return ids;
            }

            function nameOf(app) { return names.get(app) || "Name " + app; }

            function order() {
                const found = [];
                for (const pair of apps) {
                    found.push({ app: pair[0], name: nameOf(pair[0]), count: pair[1].length,
                        newest: Object.assign({}, pair[1][pair[1].length - 1]) });
                }
                return found.sort(function(a, b) { return b.newest.timeMs - a.newest.timeMs; });
            }

            function page(app, timeMs, id, newer, inclusive, limit) {
                const stored = apps.get(app) || [];
                const at = { timeMs: timeMs, id: id };
                let from, to;
                if (newer) {
                    from = bound(stored, at, !inclusive);
                    to = Math.min(stored.length, from + limit);
                } else {
                    to = timeMs === 0 && id === 0 ? stored.length : bound(stored, at, inclusive);
                    from = Math.max(0, to - limit);
                }
                return { messages: stored.slice(from, to).reverse(), newer: stored.length - to, older: from };
            }

            function call(text, compute, cb) {
                log.push(text);
                pending.push({ cb: cb, compute: compute });
                if (!held) {
                    answers.start();
                }
            }

            function listGroups(limit, cb) {
                call("listGroups", function() {
                    const all = store.order();
                    return { groups: all.slice(0, limit), total: all.length };
                }, cb);
            }

            function listMessages(app, timeMs, id, newer, inclusive, limit, cb) {
                call(newer ? "newer" : timeMs > 0 && !inclusive ? "older" : "list", function() {
                    return store.page(app, timeMs, id, newer, inclusive, limit);
                }, cb);
            }

            function countNewer(timeMs, id, cb) {
                call("countNewer", function() {
                    let count = 0;
                    for (const list of store.apps.values()) {
                        count += list.length - store.bound(list, { timeMs: timeMs, id: id }, true);
                    }
                    return count;
                }, cb);
            }

            // The view takes the answer in the same event.
            function release() {
                const next = pending.shift();
                next.cb(next.compute());
            }

            function fail() {
                pending.shift().cb(null);
            }
        }
    }

    // The controller with the history in use.
    Component {
        id: historyController

        QtObject {
            id: ctl

            property var store: null
            property bool panelOpen: true
            property bool usesHistory: true
            property var plain: []             // the rows of Plasma's list
            property var calls: []
            property int reads: 0
            property int notifCount: 1
            property bool dndActive: false
            property var weatherData: ({})
            property bool hasBattery: false
            property int batteryPercent: 0
            property bool batteryPluggedIn: false
            property var btDevices: []
            property var kdeConnectDevices: []
            property var worldClockOffsets: ({})

            property alias viewAtTop: pages.viewAtTop
            property alias reader: pages.reader
            readonly property bool loading: pages.loading
            readonly property int newer: pages.newer
            readonly property int older: pages.older
            readonly property int newCount: pages.newCount
            readonly property string openGroup: pages.openApp === "" ? "" : "g:" + pages.openApp
            property string undoText: ""

            signal rowsChanged()
            signal rowsReady()
            signal failed()
            signal clickFailed(bool newest)

            property Notifications.HistoryPager pager: Notifications.HistoryPager {
                id: pages
                backend: ctl.store
                active: ctl.panelOpen && ctl.usesHistory
                onRowsReady: {
                    ctl.rowsChanged();
                    ctl.rowsReady();
                }
                onRowsChanged: ctl.rowsChanged()
                onFailed: ctl.failed()
                onClickFailed: function(newest) { ctl.clickFailed(newest); }
            }

            function readRows() {
                ++reads;
                if (!usesHistory) {
                    return plain;
                }
                return pages.entries().map(function(entry) {
                    const card = !entry.isGroup;
                    return { key: entry.key, isGroup: entry.isGroup, isInGroup: entry.isInGroup,
                        groupExpanded: entry.groupExpanded, groupCount: entry.groupCount, appName: entry.name,
                        summary: card ? entry.message.summary : "", body: card ? entry.message.body : "",
                        iconName: "preferences-desktop-notification-bell", timeMs: entry.message.timeMs,
                        createdMs: entry.message.createdMs, closable: true,
                        linksJson: card ? entry.message.linksJson || "" : "" };
                });
            }

            function loadOlder() { calls.push("loadOlder"); pages.loadOlder(); }
            function loadNewer() { calls.push("loadNewer"); pages.loadNewer(); }
            function loadMoreGroups() { calls.push("loadMoreGroups"); pages.loadMoreGroups(); }
            function toNewest() { calls.push("toNewest"); pages.toNewest(); }
            function toggleGroup(key) { calls.push("toggleGroup " + key); pages.toggle(key.slice(2)); }
            function undo() { calls.push("undo"); }
            function closeRow(key) { calls.push("closeRow " + key); }
            function clearAll() { calls.push("clearAll"); }
            function windowForEntry(desktopEntry) { return null; }
        }
    }

    function newStore() {
        store = createTemporaryObject(storeComponent, testCase);
        return store;
    }

    // The content with the history's controller, once its first page is there.
    function createHistory(properties) {
        fake = createTemporaryObject(historyController, testCase, { store: store });
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/NotificationCenterContent.qml"));
        verify(comp.status === Component.Ready, "content does not load: " + comp.errorString());
        content = createTemporaryObject(comp, testCase, Object.assign({
            notifCtrl: fake, panelOpen: true, nowDate: startTime, use24Hour: true, width: width, height: height,
            showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false
        }, properties || {}));
        verify(content !== null, "content was not created");
        if (!store.held) {
            idle();
        }
        return content;
    }

    function setPanel(open) {
        fake.panelOpen = open;
        content.panelOpen = open;
    }

    // Every request answered, and what it brought shown.
    function idle() {
        if (!store.held && store.pending.length > 0) {
            store.answers.start();        // what was held back is answered now
        }
        tryVerify(function() { return store.pending.length === 0; }, 3000, "requests are left");
        settle();
        wait(120);                             // a change that is shown "soon"
        tryVerify(function() { return store.pending.length === 0; }, 3000, "requests are left");
        settle();
    }

    function openGroup(app) {
        fake.pager.toggle(app);
        idle();
        compare(fake.pager.openApp, app);
    }

    // Pages down as a user does: to the last held message, `times` times.
    function older(times) {
        for (let i = 0; i < times; ++i) {
            show(indexOfKey(fake.openGroup) + heldCount(), ListView.End);
            idle();
        }
    }

    function count(call) {
        return fake.calls.filter(function(each) { return each === call; }).length;
    }

    // How often the store got a call of this kind.
    function asked(kind) {
        return store.log.filter(function(each) { return each === kind; }).length;
    }

    function heldCount() {
        return fake.pager.entries().filter(function(e) { return e.isInGroup && e.app === fake.pager.openApp; }).length;
    }

    function indexOfKey(key) {
        const model = scroller().model;
        for (let i = 0; i < model.count; ++i) {
            if (model.get(i).key === key) {
                return i;
            }
        }
        return -1;
    }

    // The row at the top of the view (or with `mode` elsewhere).
    function show(index, mode) {
        scroller().positionViewAtIndex(index, mode === undefined ? ListView.Beginning : mode);
        settle();
    }

    function cardOfKey(key) {
        return cards().filter(function(c) { return c.rowKey === key && c.visible; })[0] || null;
    }

    // The first message of the open group on screen.
    function readCard() {
        const found = cards().filter(function(c) {
            return !c.isGroupRow && c.isChildRow && c.groupExpanded && yOf(c) + c.height > 0 && yOf(c) < scroller().height;
        });
        found.sort(function(a, b) { return yOf(a) - yOf(b); });
        return found[0] || null;
    }

    function named(objectName) {
        return all(content, function(c) { return c.objectName === objectName; })[0] || null;
    }

    function shown(objectName) {
        const item = named(objectName);
        return item !== null && item.visible;
    }

    // Tabs until the item has the keyboard.
    function tabTo(objectName) {
        testCase.Window.window.requestActivate();
        content.forceActiveFocus();
        for (let i = 0; i < 40; ++i) {
            keyClick(Qt.Key_Tab);
            const item = named(objectName);
            if (item && item.activeFocus) {
                return item;
            }
        }
        fail(objectName + " cannot be reached with Tab");
    }

    function focusInContent() {
        for (let item = testCase.Window.window.activeFocusItem; item; item = item.parent) {
            if (item === content) {
                return true;
            }
        }
        return false;
    }
}
