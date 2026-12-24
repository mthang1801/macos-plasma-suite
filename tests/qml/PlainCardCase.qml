import QtQuick
import QtQuick.Controls
import QtTest

// The content over a list of rows that the test writes itself, and what its card tests share.
HistoryViewCase {
    id: testCase

    property int closeRequests: 0
    property var opened: []
    // Cards of the pool that is being watched; see newCards().
    property var known: new Set()

    Component {
        id: plainController

        QtObject {
            property var list: []
            property var calls: []
            property int notifCount: list.length
            property bool dndActive: false
            property var weatherData: ({})
            property bool hasBattery: false
            property int batteryPercent: 0
            property bool batteryPluggedIn: false
            property var btDevices: []
            property var kdeConnectDevices: []
            property var worldClockOffsets: ({})

            signal rowsChanged()

            function readRows() { return list; }
            function publish(next) { list = next; rowsChanged(); }
            property var marks: []
            function invokeAction(key, actionId, sourceWindow, mark) {
                calls.push("invoke " + key + " " + actionId);
                marks.push(mark);
                return true;
            }
            function closeRow(key, mark) {
                calls.push("close " + key);
                marks.push(mark);
            }
            function toggleGroup(key) { calls.push("toggle " + key); }
            function clearAll() { calls.push("clearAll"); }
            function windowForEntry(entry) { return entry === "focus.me" ? ({}) : null; }
            function focusApplication(entry) { calls.push("focus " + entry); return true; }
        }
    }

    // ---- the content ----

    function createPlain(rows, properties) {
        const ctl = createTemporaryObject(plainController, testCase);
        ctl.list = rows;
        const comp = Qt.createComponent(Qt.resolvedUrl("plasmoids/notifications/contents/ui/NotificationCenterContent.qml"));
        verify(comp.status === Component.Ready, "content does not load: " + comp.errorString());
        const made = createTemporaryObject(comp, testCase, Object.assign({
            notifCtrl: ctl, panelOpen: true, nowDate: startTime, use24Hour: true, width: width, height: height,
            showWeatherWidget: false, showDevicesWidget: false, showWorldClocksWidget: false
        }, properties || {}));
        verify(made !== null, "content was not created");
        made.closeRequested.connect(function() { testCase.closeRequests += 1; });
        made.openUrl = function(url) { testCase.opened.push(url); };
        content = made;
        fake = ctl;
        settle();
        return made;
    }

    function change(rows) {
        fake.publish(rows);
        wait(130);
        settle();
    }

    function view() { return scroller(); }

    function rows(from, to, make) {
        const list = [];
        for (let id = from; id <= to; ++id) {
            list.push(entryOf(Object.assign(message(id), make ? make(id) : {}), false));
        }
        return list;
    }

    // Every card there is, the pooled ones too (cards() has only those of the list).
    function allCards() {
        return all(content, function(c) { return c.isGroupRow !== undefined; });
    }

    function cardAt(index) {
        const slot = view().itemAtIndex(index);
        return slot ? all(slot, function(c) { return c.isGroupRow !== undefined; })[0] || null : null;
    }

    function expand(indexes) {
        for (const i of indexes) {
            view().model.setProperty(i, "detailsExpanded", true);
        }
        view().forceLayout();
        settle();
    }

    function init() {
        content = null;
        closeRequests = 0;
        opened = [];
        known = new Set();
        mouseMove(testCase, 1, 1);
    }

    // Every card has the same buttons, so that a reused card has a button where the old one had it.
    function same(kind) {
        return function(id) {
            const extra = { body: "One line " + id };
            if (kind === "body") extra.hasDefaultAction = true;
            if (kind === "action") extra.actions = [["reply", "Reply"], ["mark", "Mark"]];
            if (kind === "link") extra.links = [["https://example.org/" + id, "example.org"]];
            if (kind === "web" || kind === "details") extra.app = "iPhone · WhatsApp";
            return extra;
        };
    }

    function pressRows(kind, from) {
        const list = rows(from, from + 99, same(kind));
        if (kind === "expand") {
            for (const row of list) {
                Object.assign(row, { key: "g:" + row.notificationId, isGroup: true, groupCount: 3, summary: "Summary "
                    + row.notificationId, actionsJson: "" });
            }
        }
        return list;
    }

    function targetIn(kind, cardItem) {
        switch (kind) {
        case "body": return textIn(cardItem, "Summary " + cardItem.rowKey.slice(2));
        case "close": return textIn(cardItem, "×").parent;
        case "action": return textIn(cardItem, "Reply").parent;
        case "link": return all(cardItem, function(c) { return c.objectName === "linkButton"; })[0];
        case "web": return all(cardItem, function(c) { return c.objectName === "webButton"; })[0];
        case "details": return textIn(cardItem, "Details");
        default: return textIn(cardItem, "Expand (3)");
        }
    }

    // An id is not seen by the file that uses this one.
    property Component otherWindow: Component {
        Window {
            width: 50
            height: 50
            visible: true
            // Or the one behind it counts as active too.
            transientParent: null
        }
    }

    // Another window, to take the active one's place.
    function activate(window) {
        window.requestActivate();
        tryVerify(function() { return window.active; }, 2000, "the window did not become active");
    }

    function cardOf(item) {
        while (item && item.isGroupRow === undefined) {
            item = item.parent;
        }
        return item;
    }

    function expandAll() {
        const all = [];
        for (let i = 0; i < view().count; ++i) {
            all.push(i);
        }
        expand(all);
    }
}
