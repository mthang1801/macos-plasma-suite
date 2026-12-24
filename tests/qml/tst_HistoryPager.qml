import QtQuick
import QtTest
import "plasmoids/notifications/contents/ui" as Notifications

// HistoryPager.qml against a fake backend that pages like the agent's store does and keeps every
// answer back until the test releases it.
TestCase {
    id: testCase
    name: "HistoryPager"

    property var fake: null
    property var pager: null
    property int ready: 0
    property int soft: 0
    property int failures: 0

    Component {
        id: pagerComponent
        Notifications.HistoryPager {}
    }

    // Messages are kept oldest first, so that a new one is a push. Pages are newest first.
    Component {
        id: backendComponent

        QtObject {
            id: backend

            property var apps: new Map()       // app -> { name, list }
            property var byId: new Map()
            property var pending: []           // calls without an answer
            property var log: []
            property bool early: false         // answer with what was stored at the time of the call
            property int lastLimit: 0          // of listGroups
            property int clock: 1000000
            property int ids: 0

            function position(timeMs, id) { return { timeMs: timeMs, id: id }; }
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

            function put(message) {
                let entry = apps.get(message.app);
                if (!entry) {
                    entry = { name: message.appName, list: [] };
                    apps.set(message.app, entry);
                }
                entry.list.splice(bound(entry.list, message, false), 0, message);
                byId.set(message.id, message);
            }

            function take(id) {
                const message = byId.get(id);
                if (!message) {
                    return null;
                }
                const list = apps.get(message.app).list;
                list.splice(bound(list, message, false), 1);
                byId.delete(id);
                return message;
            }

            function add(app, timeMs, name) {
                const time = timeMs === undefined ? (clock += 1000) : timeMs;
                const id = ++ids;
                const entry = apps.get(app);
                put({ id: id, plasmaId: id, app: app, appName: name || (entry ? entry.name : "App " + app),
                    desktopEntry: app, icon: "", summary: "s" + id, body: "b" + id, critical: false,
                    timeMs: time, createdMs: time });
                return id;
            }

            function addMany(app, count, name) {
                for (let i = 0; i < count; ++i) {
                    add(app, undefined, name);
                }
            }

            function replace(id, timeMs) {
                const message = take(id);
                put(Object.assign({}, message, { summary: message.summary + "'",
                    timeMs: timeMs === undefined ? (clock += 1000) : timeMs }));
            }

            function remove(id) { return take(id); }

            // The ids of an app, newest first.
            function list(app) {
                const entry = apps.get(app);
                return entry ? entry.list.map(function(m) { return m.id; }).reverse() : [];
            }

            function copy(message) { return Object.assign({}, message); }

            function order() {
                const groups = [];
                for (const pair of apps) {
                    const stored = pair[1].list;
                    if (stored.length > 0) {
                        groups.push({ app: pair[0], name: pair[1].name, count: stored.length,
                            newest: stored[stored.length - 1] });
                    }
                }
                return groups.sort(function(a, b) {
                    return b.newest.timeMs - a.newest.timeMs
                        || (a.name < b.name ? -1 : a.name > b.name ? 1 : 0)
                        || (a.app < b.app ? -1 : a.app > b.app ? 1 : 0);
                });
            }

            function orderedApps() { return order().map(function(group) { return group.app; }); }

            function groupsAnswer(limit) {
                const all = order();
                return {
                    groups: all.slice(0, Math.min(limit, 500)).map(function(group) {
                        return Object.assign({}, group, { newest: copy(group.newest) });
                    }),
                    total: all.length,
                    messages: byId.size
                };
            }

            function pageAnswer(app, timeMs, id, newer, inclusive, limit) {
                const entry = apps.get(app);
                const stored = entry ? entry.list : [];
                const at = position(timeMs, id);
                const most = Math.min(limit, 150);
                let from, to;
                if (newer) {
                    from = bound(stored, at, !inclusive);
                    to = Math.min(stored.length, from + most);
                } else {
                    to = timeMs === 0 && id === 0 ? stored.length : bound(stored, at, inclusive);
                    from = Math.max(0, to - most);
                }
                return { messages: stored.slice(from, to).reverse().map(copy),
                    newer: stored.length - to, older: from };
            }

            function newerCount(timeMs, id) {
                let count = 0;
                for (const pair of apps) {
                    count += pair[1].list.length - bound(pair[1].list, position(timeMs, id), true);
                }
                return count;
            }

            function call(text, compute, cb) {
                log.push(text);
                const value = early ? compute() : undefined;
                pending.push({ text: text, cb: cb, value: function() {
                    return value === undefined ? compute() : value;
                } });
            }

            function listGroups(limit, cb) {
                lastLimit = limit;
                call("listGroups(" + limit + ")", function() { return backend.groupsAnswer(limit); }, cb);
            }

            function listMessages(app, timeMs, id, newer, inclusive, limit, cb) {
                call("listMessages(" + [app, timeMs, id, newer, inclusive, limit].join(",") + ")", function() {
                    return backend.pageAnswer(app, timeMs, id, newer, inclusive, limit);
                }, cb);
            }

            function countNewer(timeMs, id, cb) {
                call("countNewer(" + timeMs + "," + id + ")", function() {
                    return backend.newerCount(timeMs, id);
                }, cb);
            }

            function release() {
                const next = pending.shift();
                next.cb(next.value());
                return next.text;
            }

            function fail() {
                const next = pending.shift();
                next.cb(null);
                return next.text;
            }
        }
    }

    // ---- helpers ----

    function init() {
        fake = createTemporaryObject(backendComponent, testCase);
        pager = createTemporaryObject(pagerComponent, testCase, { backend: fake });
        verify(fake !== null && pager !== null);
        ready = 0;
        soft = 0;
        failures = 0;
        pager.rowsReady.connect(function() { ++testCase.ready; });
        pager.rowsChanged.connect(function() { ++testCase.soft; });
        pager.failed.connect(function() { ++testCase.failures; });
    }

    // 5,000 messages; the newest group is "big", then "mail", "term" and the single "solo".
    function standard() {
        fake.addMany("solo", 1);
        fake.addMany("term", 29);
        fake.addMany("mail", 70);
        fake.addMany("big", 4900);
    }

    // `count` groups of `each` messages: "a000" is the oldest.
    function manyGroups(count, each, prefix) {
        for (let i = 0; i < count; ++i) {
            fake.addMany((prefix || "a") + String(i).padStart(3, "0"), each);
        }
    }

    function releaseAll() {
        for (let i = 0; fake.pending.length > 0; ++i) {
            verify(i < 2000, "the requests do not end: " + fake.log.slice(-5).join(" "));
            fake.release();
        }
    }

    // Also what only runs on the next turn of the event loop.
    function settle() {
        releaseAll();
        wait(0);
        releaseAll();
    }

    function openPanel() {
        pager.active = true;
        releaseAll();
    }

    function openGroup(app) {
        pager.toggle(app);
        releaseAll();
        compare(pager.openApp, app);
    }

    function older(times) {
        for (let i = 0; i < times; ++i) {
            pager.loadOlder();
            releaseAll();
        }
    }

    // Pages down (or up) until there is nothing more to ask for.
    function pageToEnd(up, each) {
        for (let i = 0; i < 200; ++i) {
            if (up) {
                pager.loadNewer();
            } else {
                pager.loadOlder();
            }
            if (fake.pending.length === 0) {
                return;
            }
            releaseAll();
            if (each) {
                each();
            }
        }
        fail("paging never ends");
    }

    function changed() {
        pager.changed();
        releaseAll();
    }

    function keys() {
        return pager.entries().map(function(row) { return row.key; });
    }

    // The apps of the list, in display order.
    function shownApps() {
        return Array.from(new Set(pager.entries().map(function(row) { return row.app; })));
    }

    function rowsOf(app) {
        return pager.entries().filter(function(row) { return row.app === app; });
    }

    // The ids of the messages under an app, in display order.
    function idsOf(app) {
        return rowsOf(app).filter(function(row) { return !row.isGroup; })
            .map(function(row) { return row.message.id; });
    }

    function held() {
        return pager.openApp === "" ? [] : idsOf(pager.openApp);
    }

    function calls(prefix) {
        return fake.log.filter(function(text) { return text.startsWith(prefix); }).length;
    }

    function countOf(app) {
        const row = rowsOf(app)[0];
        return row && row.isGroup ? row.groupCount : -1;
    }

    // The held rows are one run of what is stored.
    function checkRun(app, from, length) {
        compare(JSON.stringify(held()), JSON.stringify(fake.list(app).slice(from, from + length)));
        compare(pager.newer, from);
    }

    // ---- the fake itself ----

    function test_fake_backend() {
        fake.add("a", 10, "B");
        fake.add("b", 20, "B");
        fake.add("c", 20, "A");
        for (let i = 0; i < 5; ++i) {
            fake.add("d", 5);                              // ids 4..8, all at the same time
        }
        compare(fake.orderedApps().join(), "c,b,a,d");
        let groups = fake.groupsAnswer(2);
        compare(groups.total, 4);
        compare(groups.messages, 8);
        compare(groups.groups.length, 2);
        compare(groups.groups[0].newest.id, 3);

        let page = fake.pageAnswer("d", 0, 0, false, false, 2);
        compare(page.messages.map(function(m) { return m.id; }).join(), "8,7");
        compare([page.newer, page.older].join(), "0,3");
        page = fake.pageAnswer("d", 5, 7, false, false, 2);
        compare(page.messages.map(function(m) { return m.id; }).join(), "6,5");
        compare([page.newer, page.older].join(), "2,1");
        page = fake.pageAnswer("d", 5, 7, false, true, 2);
        compare(page.messages.map(function(m) { return m.id; }).join(), "7,6");
        page = fake.pageAnswer("d", 5, 5, true, false, 2);
        compare(page.messages.map(function(m) { return m.id; }).join(), "7,6");
        compare([page.newer, page.older].join(), "1,2");
        page = fake.pageAnswer("d", 1, 0, false, true, 2);
        compare([page.messages.length, page.newer, page.older].join(), "0,5,0");
        compare(fake.pageAnswer("d", 0, 0, false, false, 999).messages.length, 5);
        compare(fake.newerCount(10, 1), 2);

        const answers = [];
        fake.listGroups(1, function(result) { answers.push(result.total); });
        fake.countNewer(0, 0, function(result) { answers.push(result); });
        compare(answers.length, 0);
        fake.remove(1);
        compare(fake.release(), "listGroups(1)");
        fake.fail();
        compare(JSON.stringify(answers), "[3,null]");
        fake.early = true;
        fake.countNewer(0, 0, function(result) { answers.push(result); });
        fake.remove(2);
        fake.release();
        compare(answers[2], 7);
    }

    // ---- opening, pages ----

    function test_opening_loads_groups_only() {
        standard();
        pager.active = true;
        compare(JSON.stringify(fake.log), JSON.stringify(["listGroups(50)"]));
        verify(pager.loading);
        compare(pager.entries().length, 0);
        releaseAll();
        verify(!pager.loading);
        compare(fake.log.length, 1);
        compare(ready, 1);
        compare(keys().join(), ["g:big", "h:" + fake.list("big")[0], "g:mail", "h:" + fake.list("mail")[0],
            "g:term", "h:" + fake.list("term")[0], "h:" + fake.list("solo")[0]].join());
        const rows = pager.entries();
        compare(rows[0].name, "App big");
        compare(rows[0].isGroup, true);
        compare(rows[0].groupCount, 4900);
        compare(rows[0].groupExpanded, false);
        compare(rows[0].message.id, fake.list("big")[0]);
        compare(rows[1].isInGroup, true);
        compare(rows[1].isGroup, false);
        compare(rows[6].isInGroup, false);
        compare(rows[6].isGroup, false);
        compare(pager.openApp, "");
        compare(pager.newCount, 0);
    }

    function test_opening_with_the_backend_later() {
        standard();
        pager.backend = null;
        pager.active = true;
        verify(pager.loading);
        compare(fake.log.length, 0);
        pager.backend = fake;
        releaseAll();
        compare(shownApps().join(), "big,mail,term,solo");
    }

    function test_replaced_backend_is_asked_again() {
        standard();
        pager.active = true;
        const other = createTemporaryObject(backendComponent, testCase);
        other.addMany("new", 2);
        pager.backend = other;
        compare(other.pending.length, 1);
        fake.release();                                    // the old one's answer counts no more
        compare(pager.entries().length, 0);
        other.release();
        compare(shownApps().join(), "new");
    }

    function test_click_survives_a_replaced_backend() {
        standard();
        openPanel();
        pager.toggle("mail");
        const other = createTemporaryObject(backendComponent, testCase);
        other.addMany("mail", 3);
        pager.backend = other;                             // the old one never answers
        for (let i = 0; other.pending.length > 0 && i < 20; ++i) {
            other.release();
        }
        compare(pager.openApp, "mail");
        compare(held().length, 3);
    }

    function test_window() {
        standard();
        openPanel();
        openGroup("big");
        checkRun("big", 0, 100);
        compare(rowsOf("big")[0].groupExpanded, true);
        compare(rowsOf("big")[1].isInGroup, true);
        older(1);
        checkRun("big", 0, 150);
        older(1);
        checkRun("big", 50, 150);
        for (let i = 0; i < 20; ++i) {
            older(1);
            verify(held().length <= 150);
        }
        checkRun("big", 1050, 150);
        pager.loadNewer();
        releaseAll();
        checkRun("big", 1000, 150);
    }

    function test_walk_through_all() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        openGroup("big");
        const all = fake.list("big");
        const down = held();
        const seenDown = new Set(down);
        pageToEnd(false, function() {
            verify(held().length <= 150);
            for (const id of held()) {
                if (!seenDown.has(id)) {
                    seenDown.add(id);
                    down.push(id);
                }
            }
        });
        compare(down.length, all.length);
        compare(JSON.stringify(down), JSON.stringify(all));
        const up = held().slice().reverse();
        const seenUp = new Set(up);
        pageToEnd(true, function() {
            verify(held().length <= 150);
            for (const id of held().slice().reverse()) {
                if (!seenUp.has(id)) {
                    seenUp.add(id);
                    up.push(id);
                }
            }
        });
        compare(JSON.stringify(up), JSON.stringify(all.slice().reverse()));
        verify(held().length >= 100);
        checkRun("big", 0, held().length);
    }

    function test_one_request_at_a_time() {
        standard();
        openPanel();
        openGroup("big");
        for (let i = 0; i < 10; ++i) {
            pager.loadOlder();
        }
        compare(fake.pending.length, 1);
        fake.release();
        compare(fake.pending.length, 0);
        checkRun("big", 0, 150);
        pager.loadOlder();
        compare(fake.pending.length, 1);
        releaseAll();
        checkRun("big", 50, 150);
    }

    function test_a_page_waits_for_the_request_before_it() {
        standard();
        openPanel();
        openGroup("big");
        older(2);
        pager.viewAtTop = false;
        pager.changed();
        pager.loadOlder();
        pager.loadNewer();
        compare(fake.pending.length, 1);
        releaseAll();
        compare(calls("listMessages(big"), 6);             // open, 2 pages, the refresh, 2 pages
        checkRun("big", 50, 150);
    }

    // ---- one open group ----

    function test_late_answer_is_dropped() {
        standard();
        openPanel();
        pager.toggle("big");
        pager.toggle("mail");
        compare(fake.pending.length, 1);
        fake.release();                                    // the page of big
        compare(pager.openApp, "");
        compare(idsOf("big").length, 1);
        compare(fake.pending.length, 1);
        fake.release();
        compare(pager.openApp, "mail");
        compare(JSON.stringify(held()), JSON.stringify(fake.list("mail")));
        compare(idsOf("big").length, 1);
    }

    function test_page_of_a_closed_group_is_dropped_data() {
        return [{ tag: "older", up: false }, { tag: "newer", up: true }];
    }

    function test_page_of_a_closed_group_is_dropped(data) {
        standard();
        openPanel();
        openGroup("big");
        older(3);
        if (data.up) {
            pager.loadNewer();
        } else {
            pager.loadOlder();
        }
        pager.toggle("big");
        releaseAll();
        compare(pager.openApp, "");
        compare(pager.newer, 0);
        compare(idsOf("big").length, 1);
    }

    function test_groups_change_in_one_step() {
        standard();
        openPanel();
        openGroup("big");
        const before = JSON.stringify(keys());
        ready = 0;
        const seen = [];
        pager.rowsReady.connect(function() { seen.push(pager.openApp + " " + idsOf("big").length); });
        pager.toggle("mail");
        compare(pager.openApp, "big");
        compare(JSON.stringify(keys()), before);
        compare(ready, 0);
        releaseAll();
        compare(ready, 1);
        compare(seen.join(), "mail 1");
        compare(held().length, 70);
        compare(rowsOf("big")[0].groupExpanded, false);
        compare(rowsOf("mail")[0].groupExpanded, true);
    }

    function test_toggle_twice_closes() {
        standard();
        openPanel();
        openGroup("big");
        ready = 0;
        pager.toggle("big");
        compare(pager.openApp, "");
        compare(ready, 1);
        compare(fake.pending.length, 0);
        compare(idsOf("big").length, 1);

        pager.toggle("big");
        pager.toggle("big");
        releaseAll();
        compare(pager.openApp, "");
        compare(idsOf("big").length, 1);

        openGroup("term");
        pager.toggle("mail");
        pager.toggle("mail");
        releaseAll();
        compare(pager.openApp, "");

        // Back to the open one before the other has arrived.
        openGroup("term");
        pager.toggle("mail");
        pager.toggle("term");
        releaseAll();
        compare(pager.openApp, "term");
        compare(held().length, 29);
    }

    function test_replaced_while_loading_data() {
        return [
            { tag: "older", newer: false, early: false, at: 70 },
            { tag: "older, answered before", newer: false, early: true, at: 70 },
            { tag: "older, the last held", newer: false, early: false, at: 149 },
            { tag: "newer", newer: true, early: false, at: 70 },
            { tag: "newer, answered before", newer: true, early: true, at: 70 },
            { tag: "newer, the first held", newer: true, early: false, at: 0 }
        ];
    }

    function test_replaced_while_loading(data) {
        standard();
        pager.viewAtTop = false;
        openPanel();
        openGroup("big");
        older(2);                                          // 50 above, 150 held
        for (const id of fake.list("big").slice(0, 30)) {
            fake.remove(id);
        }
        changed();
        checkRun("big", 20, 150);                          // a page upwards reaches the top
        fake.early = data.early;
        if (data.newer) {
            pager.loadNewer();
        } else {
            pager.loadOlder();
        }
        fake.replace(held()[data.at]);
        fake.release();
        fake.early = false;
        compare(new Set(keys()).size, keys().length);
        changed();
        compare(new Set(keys()).size, keys().length);
        verify(held().length <= 150);
        checkRun("big", pager.newer, held().length);
    }

    function test_deleted_rows_leave_the_window() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        openGroup("big");
        older(2);
        const before = held();
        const gone = before.filter(function(id, i) { return i % 10 === 0; });
        for (const id of gone) {
            fake.remove(id);
        }
        fake.remove(fake.list("big")[3]);                  // one above the window
        changed();
        const now = new Set(held());
        for (const id of before) {
            compare(now.has(id), gone.indexOf(id) < 0, "message " + id);
        }
        checkRun("big", 49, 150);

        // At the end of the group there is nothing below to fill up with.
        pageToEnd(false);
        const last = held();
        compare(last.length, 150);
        for (const id of last.slice(30)) {
            fake.remove(id);
        }
        changed();
        compare(JSON.stringify(held()), JSON.stringify(last.slice(0, 30)));
        pager.loadNewer();
        releaseAll();
        compare(held().length, 80);
        compare(JSON.stringify(held().slice(50)), JSON.stringify(last.slice(0, 30)));
    }

    function test_held_range_is_gone() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        openGroup("big");
        pageToEnd(false);
        const expired = held();
        compare(expired.length, 150);
        compare(expired[149], fake.list("big")[4899]);
        fake.addMany("big", 150);
        for (const id of expired) {
            fake.remove(id);
        }
        changed();
        compare(held().length, 100);
        checkRun("big", 4800, 100);
    }

    // ---- at the top and scrolled down ----

    function test_at_the_top_new_ones_appear() {
        standard();
        openPanel();
        openGroup("big");
        verify(pager.following);
        fake.addMany("mail", 2);
        fake.add("big");
        fake.add("term");
        soft = 0;
        changed();
        compare(soft, 1);
        compare(shownApps().join(), "term,big,mail,solo");
        checkRun("big", 0, 100);
        compare(countOf("mail"), 72);
        compare(idsOf("mail")[0], fake.list("mail")[0]);
        compare(pager.newCount, 0);
    }

    function test_scrolled_down_nothing_moves() {
        standard();
        openPanel();
        openGroup("big");
        pager.viewAtTop = false;
        older(3);
        verify(!pager.following);
        const before = JSON.stringify(keys());
        fake.addMany("big", 2);
        fake.addMany("solo", 2);                           // a single card stays a single card
        fake.add("fresh");
        changed();
        compare(JSON.stringify(keys()), before);
        compare(countOf("big"), 4902);
        compare(pager.newer, 102);
        compare(pager.newCount, 5);
        changed();
        compare(pager.newCount, 5);
        fake.remove(fake.list("mail")[5]);
        changed();
        compare(pager.newCount, 5);
        compare(countOf("mail"), 69);
        compare(JSON.stringify(keys()), before);

        ready = 0;
        pager.toNewest();
        releaseAll();
        compare(ready, 1);
        compare(shownApps().join(), "fresh,solo,big,mail,term");
        checkRun("big", 0, 100);
        compare(countOf("solo"), 3);
        compare(pager.newCount, 0);
        pager.viewAtTop = true;
        settle();
        verify(pager.following);
        checkRun("big", 0, 100);
    }

    function test_closed_card_that_is_deleted_gives_way() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        const card = idsOf("mail")[0];
        fake.remove(card);
        changed();
        compare(JSON.stringify(idsOf("mail")), JSON.stringify([fake.list("mail")[0]]));
        compare(countOf("mail"), 69);
    }

    function test_closed_card_that_is_replaced_is_refreshed() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        const card = idsOf("mail")[0];
        fake.replace(card);
        changed();
        compare(rowsOf("mail")[1].key, "h:" + card);
        compare(rowsOf("mail")[1].message.summary, "s" + card + "'");
    }

    function test_gone_group_leaves_while_scrolled_down() {
        standard();
        pager.viewAtTop = false;
        openPanel();
        for (const id of fake.list("mail")) {
            fake.remove(id);
        }
        changed();
        compare(shownApps().join(), "big,term,solo");
    }

    function test_beginning_above_a_gap_is_not_the_top() {
        standard();
        openPanel();
        openGroup("big");
        pager.viewAtTop = false;
        older(2);
        pager.viewAtTop = true;
        verify(!pager.following);
        wait(0);
        compare(fake.pending.length, 0);
        const before = JSON.stringify(held());
        const id = fake.add("big");
        changed();
        compare(JSON.stringify(held()), before);
        compare(pager.newer, 51);
        verify(!pager.following);
        fake.remove(id);
        changed();
        compare(pager.newer, 50);

        // The view moves the read card down as soon as the last page is there.
        const down = function() { pager.viewAtTop = false; };
        pager.rowsReady.connect(down);
        const groups = calls("listGroups");
        pager.loadNewer();
        settle();
        pager.rowsReady.disconnect(down);
        compare(pager.newer, 0);
        compare(held().length, 150);
        compare(calls("listGroups"), groups);

        // Left at the beginning, one refresh follows.
        older(1);
        pager.viewAtTop = true;
        compare(pager.newer, 50);
        pager.loadNewer();
        fake.release();
        wait(0);
        compare(pager.newer, 0);
        compare(calls("listGroups"), groups + 1);
        settle();
        compare(calls("listGroups"), groups + 1);
        checkRun("big", 0, 150);
    }

    function test_reaching_the_top_during_a_refresh() {
        standard();
        openPanel();
        openGroup("big");
        pager.viewAtTop = false;
        fake.addMany("mail", 3);
        pager.changed();
        const groups = calls("listGroups");
        pager.viewAtTop = true;
        wait(0);
        compare(fake.pending.length, 1);
        settle();
        compare(calls("listGroups"), groups + 1);
        compare(pager.newCount, 0);
        compare(shownApps().join(), "mail,big,term,solo");
    }

    function test_scrolling_away_during_a_refresh_moves_nothing() {
        standard();
        openPanel();
        openGroup("big");
        const before = JSON.stringify(keys());
        fake.add("big");
        fake.add("fresh");
        pager.changed();
        fake.release();
        pager.viewAtTop = false;
        settle();
        compare(JSON.stringify(keys()), before);
        compare(pager.newer, 1);
        compare(pager.newCount, 2);
    }

    function test_opening_with_the_view_far_down() {
        standard();
        openPanel();
        pager.viewAtTop = false;
        pager.active = false;
        fake.add("fresh");
        fake.add("mail");
        openPanel();
        compare(shownApps().join(), "mail,fresh,big,term,solo");
        compare(pager.newCount, 0);
        verify(!pager.following);
    }

    // ---- groups ----

    function loadEveryGroup() {
        for (let i = 0; i < 20; ++i) {
            pager.loadMoreGroups();
            if (fake.pending.length === 0) {
                return;
            }
            releaseAll();
        }
        fail("loadMoreGroups() never ends");
    }

    function test_open_group_is_pushed_out_data() {
        return [{ tag: "at the top", atTop: true }, { tag: "scrolled down", atTop: false }];
    }

    function test_open_group_is_pushed_out(data) {
        manyGroups(60, 3);
        openPanel();
        compare(shownApps().length, 50);
        const app = shownApps()[49];
        openGroup(app);
        pager.viewAtTop = data.atTop;
        manyGroups(5, 2, "n");
        changed();
        compare(pager.openApp, app);
        compare(held().length, 3);
        compare(shownApps()[shownApps().length - 1], app);
        compare(shownApps().length, data.atTop ? 51 : 50);
        const before = shownApps();
        loadEveryGroup();
        const expected = fake.orderedApps();
        compare(shownApps().join(), (data.atTop ? expected : expected.slice(5)).join());
        compare(new Set(keys()).size, keys().length);
        compare(pager.openApp, app);
        compare(before.filter(function(a) { return shownApps().indexOf(a) < 0; }).length, 0);
    }

    function test_more_groups_than_loaded() {
        manyGroups(55, 2);
        openPanel();
        pager.viewAtTop = false;
        manyGroups(60, 1, "n");
        changed();
        compare(shownApps().length, 50);
        fake.log = [];
        ready = 0;
        pager.loadMoreGroups();
        pager.loadMoreGroups();
        compare(fake.pending.length, 1);
        releaseAll();
        compare(JSON.stringify(fake.log), JSON.stringify(["listGroups(100)", "listGroups(150)"]));
        compare(ready, 1);
        compare(shownApps().join(), fake.orderedApps().slice(60).join());
        pager.loadMoreGroups();
        compare(fake.pending.length, 0);
    }

    // Scrolled down, a refresh never appends groups: what it has not listed stays to be asked for.
    function loadedAll() {
        pager.loadMoreGroups();
        releaseAll();
        compare(shownApps().join(), fake.orderedApps().join());
    }

    function test_groups_that_go_leave_the_unloaded_ones_reachable() {
        manyGroups(60, 1);
        openPanel();
        pager.viewAtTop = false;
        for (const app of shownApps().slice(0, 15)) {
            fake.remove(fake.list(app)[0]);
        }
        changed();
        compare(shownApps().length, 35);
        loadedAll();
    }

    function test_a_reload_that_asks_for_more_leaves_the_unloaded_ones_reachable() {
        manyGroups(55, 2);
        openPanel();
        pager.viewAtTop = false;
        for (const app of shownApps().slice(0, 5)) {
            fake.add(app);
        }
        changed();
        compare(pager.newCount, 5);
        pager.reload();
        releaseAll();
        compare(shownApps().length, 50);
        pager.loadMoreGroups();
        releaseAll();
        compare(shownApps().length, 55);
    }

    // As when older messages of other applications are filled in.
    function test_older_groups_that_turn_up_after_all_were_loaded_are_reachable() {
        manyGroups(10, 1);
        openPanel();
        pager.viewAtTop = false;
        for (let i = 0; i < 3; ++i) {
            fake.add("old" + i, 500 + i);
        }
        changed();
        compare(shownApps().length, 10);
        loadedAll();
    }

    function test_groups_with_the_same_time_at_the_border() {
        // 48 newer ones, then five with one time, two of them with one name.
        const shared = [["t2", "B"], ["t1", "B"], ["t3", "A"], ["t5", "D"], ["t4", "C"]];
        for (const group of shared) {
            fake.add(group[0], 500, group[1]);
            fake.add(group[0], 400, group[1]);
        }
        manyGroups(48, 2);
        openPanel();
        compare(shownApps().slice(48).join(), "t3,t1");
        loadEveryGroup();
        compare(shownApps().join(), fake.orderedApps().join());
    }

    function test_at_most_500_groups() {
        manyGroups(600, 1);
        openPanel();
        loadEveryGroup();
        compare(shownApps().length, 500);
        compare(fake.lastLimit, 500);
        pager.loadMoreGroups();
        compare(fake.pending.length, 0);
        changed();
        compare(fake.lastLimit, 500);
        pager.loadMoreGroups();
        compare(fake.pending.length, 0);
    }

    // ---- never more than 500 groups ----

    function newestId(app) { return fake.list(app)[0]; }

    function full(count) {
        manyGroups(count || 600, 1);
        openPanel();
        loadEveryGroup();
        compare(shownApps().length, 500);
        pager.viewAtTop = false;
    }

    // What is deleted elsewhere stays while scrolled down, and counts.
    function test_retained_groups_count_to_the_500() {
        full();
        const gone = shownApps().slice(0, 5);
        for (const app of gone) {
            fake.remove(newestId(app));
            changed();
            loadEveryGroup();
            compare(shownApps().length, 500);
            compare(pager.entries().length, 500);
        }
        // At the top again the gone ones go, and there is room.
        pager.viewAtTop = true;
        settle();
        loadEveryGroup();
        compare(shownApps().join(), fake.orderedApps().slice(0, 500).join());
    }

    // Short of 500, a further page brings more than there is room for.
    function test_a_page_of_groups_stops_at_500() {
        manyGroups(600, 1);
        openPanel();
        for (let i = 0; i < 8; ++i) {
            pager.loadMoreGroups();
            releaseAll();
        }
        compare(shownApps().length, 450);
        pager.viewAtTop = false;
        for (const app of shownApps().slice(0, 20)) {
            fake.remove(newestId(app));
        }
        changed();
        compare(shownApps().length, 450);
        loadEveryGroup();
        compare(shownApps().length, 500);
        compare(shownApps().slice(20).join(), fake.orderedApps().slice(0, 480).join());
    }

    function test_the_open_group_that_is_pushed_out_counts() {
        full();
        const app = shownApps()[499];
        fake.add(app, fake.byId.get(newestId(app)).timeMs - 1);
        pager.viewAtTop = true;
        changed();
        openGroup(app);
        fake.addMany("new", 1);
        changed();
        compare(pager.openApp, app);
        compare(shownApps().length, 500);
        compare(shownApps()[0], "new");
        compare(shownApps()[499], app);
    }

    function test_a_group_that_comes_back_after_a_failed_delete_counts() {
        full();
        const dropped = shownApps()[10];
        pager.drop("h:" + newestId(dropped));
        // Another one is deleted elsewhere, so that there is room for one more.
        fake.remove(newestId(shownApps()[0]));
        changed();
        loadEveryGroup();
        pager.reload();                                    // the Delete failed
        releaseAll();
        verify(shownApps().indexOf(dropped) >= 0, "it does not come back");
        verify(shownApps().length <= 500, shownApps().length + " groups");
    }

    // Two groups with the newest message at one time: the list puts the one of the lower id first.
    function test_a_tie_in_time_is_not_counted_as_new() {
        fake.add("old", 100);
        fake.add("old", 101);
        fake.add("a", 500);
        fake.add("b", 500);
        openPanel();
        compare(shownApps().join(), "a,b,old");
        pager.viewAtTop = false;
        fake.remove(fake.list("old")[1]);
        changed();
        compare(pager.newCount, 0);
    }

    // The newest message of the open group goes between the two answers of one request: the group is
    // still first in the list, and no longer the newest.
    function test_a_listed_group_is_not_new_after_the_open_one_lost_its_newest() {
        fake.add("a", 100);
        fake.add("b", 200);
        fake.add("a", 300);
        openPanel();
        openGroup("a");
        pager.changed();
        verify(fake.release().startsWith("listGroups"));
        fake.remove(fake.list("a")[0]);
        releaseAll();
        compare(shownApps().join(), "a,b");
        pager.viewAtTop = false;
        changed();
        compare(pager.newCount, 0);
    }

    function test_changed_during_a_request() {
        standard();
        openPanel();
        openGroup("big");
        fake.log = [];
        pager.changed();
        pager.changed();
        pager.changed();
        fake.release();
        pager.changed();
        releaseAll();
        compare(calls("listGroups"), 2);
        compare(calls("listMessages"), 2);
        compare(calls("countNewer"), 2);
    }

    function test_group_goes_while_open() {
        standard();
        fake.addMany("few", 3);
        openPanel();
        openGroup("few");
        for (const id of fake.list("few")) {
            fake.remove(id);
        }
        changed();
        compare(rowsOf("few").length, 0);
        compare(pager.openApp, "");

        openGroup("term");
        for (const id of fake.list("term").slice(1)) {
            fake.remove(id);
        }
        changed();
        compare(pager.openApp, "");
        compare(rowsOf("term").length, 1);
        compare(rowsOf("term")[0].key, "h:" + fake.list("term")[0]);
        compare(rowsOf("term")[0].isInGroup, false);
        ready = 0;
        pager.toggle("term");                              // a single card does not open
        compare(fake.pending.length, 0);
        compare(ready, 1);                                 // the view lets go of the header
        fake.add("term");
        changed();
        compare(pager.openApp, "");
        compare(rowsOf("term").length, 2);
        compare(rowsOf("term")[0].isGroup, true);
    }

    // ---- deleting ----

    function test_drop() {
        standard();
        openPanel();
        openGroup("big");
        const all = JSON.stringify(keys());

        const id = held()[0];
        ready = 0;
        pager.drop("h:" + id);
        compare(ready, 1);
        compare(held().length, 99);
        compare(countOf("big"), 4899);
        verify(held().indexOf(id) < 0);
        pager.reload();
        releaseAll();
        compare(JSON.stringify(keys()), all);

        pager.drop("g:mail");
        compare(rowsOf("mail").length, 0);
        pager.reload();
        releaseAll();
        compare(JSON.stringify(keys()), all);

        pager.drop("h:" + idsOf("solo")[0]);
        compare(rowsOf("solo").length, 0);
        pager.reload();
        releaseAll();
        compare(JSON.stringify(keys()), all);

        pager.drop("g:big");
        compare(pager.openApp, "");
        compare(rowsOf("big").length, 0);
        pager.reload();
        releaseAll();
        compare(pager.openApp, "big");
        compare(JSON.stringify(keys()), all);

        pager.drop("");
        compare(pager.entries().length, 0);
        compare(pager.openApp, "");
        pager.reload();
        releaseAll();
        compare(shownApps().join(), "big,mail,term,solo");
        compare(pager.openApp, "");
    }

    function test_drop_stays_when_the_agent_deleted() {
        standard();
        openPanel();
        openGroup("big");
        const id = held()[0];
        fake.remove(id);
        pager.drop("h:" + id);
        changed();
        pager.reload();
        releaseAll();
        checkRun("big", 0, held().length);
        for (const each of fake.list("mail")) {
            fake.remove(each);
        }
        pager.drop("g:mail");
        pager.reload();
        releaseAll();
        compare(shownApps().join(), "big,term,solo");
    }

    function test_drop_while_a_request_is_on_its_way() {
        standard();
        openPanel();
        fake.early = true;                                 // answers from before the deletion
        pager.changed();
        for (const each of fake.list("mail")) {
            fake.remove(each);
        }
        pager.drop("g:mail");
        fake.early = false;
        fake.release();
        compare(rowsOf("mail").length, 0);
        releaseAll();
        compare(shownApps().join(), "big,term,solo");
    }

    // 49 groups of 2 and "big" at the top, scrolled down, then 10 new apps.
    function scrolledDownAfterNewApps() {
        manyGroups(49, 2);
        fake.addMany("big", 400);
        openPanel();
        openGroup("big");
        pager.viewAtTop = false;
        older(3);
        checkRun("big", 100, 150);
        manyGroups(10, 1, "n");
        changed();
        compare(pager.newCount, 10);
    }

    function test_drop_scrolled_down_data() {
        return [{ tag: "first held" }, { tag: "45th group" }, { tag: "open group" }, { tag: "all" }];
    }

    function test_drop_scrolled_down(data) {
        scrolledDownAfterNewApps();
        const all = JSON.stringify(keys());
        const key = data.tag === "first held" ? "h:" + held()[0]
            : data.tag === "45th group" ? "g:" + shownApps()[44]
            : data.tag === "open group" ? "g:big" : "";
        pager.drop(key);
        verify(keys().indexOf(key) < 0);
        if (key === "") {
            compare(pager.entries().length, 0);
        }
        changed();                                         // the agent's signal for the hidden rows
        pager.reload();
        releaseAll();
        if (key === "") {
            // All is gone and comes back: the answer counts as the first of an opening.
            compare(shownApps().join(), fake.orderedApps().slice(0, 50).join());
            compare(pager.newCount, 0);
            return;
        }
        compare(JSON.stringify(keys()), all);
        compare(pager.openApp, "big");
        compare(pager.newCount, 10);
        checkRun("big", 100, 150);
    }

    function test_drop_group_hidden_while_scrolled_down() {
        scrolledDownAfterNewApps();
        const all = JSON.stringify(keys());
        const app = shownApps()[44];
        const rows = fake.list(app).map(function(id) { return fake.byId.get(id); });
        const first = shownApps()[3];
        const firstRows = fake.list(first).map(function(id) { return fake.byId.get(id); });
        for (const row of rows.concat(firstRows)) {
            fake.remove(row.id);
        }
        pager.drop("g:" + first);
        pager.drop("g:" + app);
        changed();
        for (const row of rows.concat(firstRows)) {
            fake.put(row);                                 // Undo
        }
        pager.reload();
        releaseAll();
        compare(JSON.stringify(keys()), all);
    }

    function test_drop_in_the_50th_group_data() {
        return [{ tag: "at the top", atTop: true }, { tag: "scrolled down", atTop: false }];
    }

    function test_drop_in_the_50th_group(data) {
        manyGroups(50, 3);
        openPanel();
        const app = shownApps()[49];
        openGroup(app);
        pager.viewAtTop = data.atTop;
        manyGroups(10, 1, "n");
        changed();
        const before = JSON.stringify(held());
        pager.drop("h:" + held()[1]);
        pager.reload();                                    // Delete failed
        releaseAll();
        compare(pager.openApp, app);
        compare(JSON.stringify(held()), before);
    }

    // A group deleted long ago is back with new messages: a later, unrelated reload must not give it
    // the shape it had then.
    function test_reload_forgets_old_deletions() {
        standard();
        openPanel();
        for (const id of fake.list("solo")) {
            fake.remove(id);
        }
        pager.drop("h:" + idsOf("solo")[0]);
        changed();
        fake.addMany("solo", 3);
        changed();
        compare(rowsOf("solo")[0].isGroup, true);
        pager.viewAtTop = false;
        pager.reload();
        releaseAll();
        compare(rowsOf("solo")[0].isGroup, true);
        compare(rowsOf("solo")[0].groupCount, 3);
    }

    function test_drop_down_to_one() {
        standard();
        fake.addMany("two", 2);
        openPanel();
        openGroup("two");
        pager.drop("h:" + held()[1]);
        compare(pager.openApp, "");
        compare(rowsOf("two").length, 1);
        compare(rowsOf("two")[0].isInGroup, false);
        pager.reload();
        releaseAll();
        compare(pager.openApp, "two");
        compare(held().length, 2);
        fake.remove(held()[0]);
        pager.drop("h:" + held()[0]);
        pager.reload();
        releaseAll();
        compare(pager.openApp, "");
        compare(rowsOf("two").length, 1);
    }

    function test_reload_asks_for_the_new_ones_too() {
        scrolledDownAfterNewApps();
        fake.log = [];
        pager.reload();
        compare(fake.log[0], "listGroups(60)");
        releaseAll();
    }

    // ---- failures, closing ----

    function test_failure() {
        standard();
        pager.active = true;
        fake.fail();
        compare(failures, 1);
        verify(!pager.loading);
        changed();
        compare(shownApps().join(), "big,mail,term,solo");

        const groups = JSON.stringify(keys());
        pager.toggle("big");
        fake.fail();
        compare(failures, 2);
        compare(pager.openApp, "");
        compare(JSON.stringify(keys()), groups);
        openGroup("big");

        const rows = JSON.stringify(keys());
        pager.loadOlder();
        fake.fail();
        compare(failures, 3);
        compare(JSON.stringify(keys()), rows);
        older(1);
        checkRun("big", 0, 150);

        // Each of the three calls of a refresh.
        for (let good = 0; good < 3; ++good) {
            const before = JSON.stringify(keys());
            fake.add("mail");
            pager.changed();
            for (let i = 0; i < good; ++i) {
                fake.release();
            }
            fake.fail();
            compare(fake.pending.length, 0);
            compare(JSON.stringify(keys()), before);
        }
        compare(failures, 6);
        changed();
        compare(shownApps()[0], "mail");

        pager.loadMoreGroups();                            // nothing more: no request
        compare(fake.pending.length, 0);
    }

    function test_failed_more_groups_can_be_asked_again() {
        manyGroups(60, 1);
        openPanel();
        pager.loadMoreGroups();
        fake.fail();
        compare(failures, 1);
        pager.loadMoreGroups();
        releaseAll();
        compare(shownApps().length, 60);
    }

    function test_inactive_frees_everything() {
        standard();
        openPanel();
        openGroup("big");
        pager.loadOlder();
        pager.changed();
        pager.active = false;
        compare(pager.entries().length, 0);
        compare(pager.openApp, "");
        compare(pager.newer, 0);
        compare(pager.newCount, 0);
        verify(!pager.loading);
        ready = 0;
        soft = 0;
        releaseAll();
        compare(pager.entries().length, 0);
        pager.changed();
        pager.toggle("big");
        pager.loadOlder();
        pager.loadNewer();
        pager.loadMoreGroups();
        pager.toNewest();
        pager.reload();
        pager.drop("");
        pager.viewAtTop = false;
        pager.viewAtTop = true;
        wait(0);
        compare(fake.pending.length, 0);
        compare(ready + soft, 0);

        pager.active = true;
        compare(fake.pending.length, 1);
        releaseAll();
        compare(pager.openApp, "");
        compare(shownApps().join(), "big,mail,term,solo");

        // A late answer of the opening before, with what was stored then.
        fake.early = true;
        pager.changed();
        fake.early = false;
        pager.active = false;
        fake.add("fresh");
        pager.active = true;
        fake.release();
        verify(pager.loading);
        compare(pager.entries().length, 0);
        releaseAll();
        compare(shownApps().join(), "fresh,big,mail,term,solo");

        pager.toggle("big");
        pager.active = false;
        pager.active = true;
        releaseAll();
        compare(pager.openApp, "");
        compare(idsOf("big").length, 1);
    }

    // ---- random walk ----

    function mulberry(seed) {
        let a = seed >>> 0;
        return function() {
            a = (a + 0x6D2B79F5) >>> 0;
            let t = a;
            t = Math.imul(t ^ (t >>> 15), t | 1);
            t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
            return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
        };
    }

    function walkData(random) {
        for (let i = 0; i < 62; ++i) {
            fake.addMany("a" + String(i).padStart(3, "0"), 1 + Math.floor(random() * 4));
        }
        fake.addMany("huge", 600);
        fake.addMany("large", 330);
        for (let i = 0; i < 6; ++i) {
            fake.add(random() < 0.5 ? "huge" : "a" + String(Math.floor(random() * 62)).padStart(3, "0"));
        }
    }

    // What must hold after every step. `walk.open` is the open group of the step before.
    function checkRows(walk) {
        const rows = pager.entries();
        const at = walk.at;
        const seen = new Set();
        let expanded = "";
        let previous = null;
        let count = 0;
        for (const row of rows) {
            if (seen.has(row.key)) {
                fail(at + "key twice: " + row.key);
            }
            seen.add(row.key);
            if (row.app !== row.message.app) {
                fail(at + "a message of " + row.message.app + " under " + row.app);
            }
            if (row.isGroup) {
                if (row.groupExpanded) {
                    if (expanded !== "") {
                        fail(at + "two groups are open");
                    }
                    expanded = row.app;
                }
            } else if (row.app === pager.openApp) {
                ++count;
                const message = row.message;
                if (previous && !(previous.timeMs > message.timeMs
                        || (previous.timeMs === message.timeMs && previous.id > message.id))) {
                    fail(at + "out of order: " + previous.id + " before " + message.id);
                }
                previous = message;
            }
        }
        if (count > 150) {
            fail(at + count + " held");
        }
        if (pager.openApp !== expanded) {
            fail(at + "openApp is " + pager.openApp + ", the open row " + expanded);
        }
        // Only what was clicked opens, or what a reload after a deletion opens again.
        if (pager.openApp !== walk.open && pager.openApp !== "" && pager.openApp !== walk.wanted
                && pager.openApp !== walk.restorable) {
            fail(at + "opened " + pager.openApp + " although " + (walk.wanted || "nothing") + " was asked for");
        }
        walk.open = pager.openApp;
        if (pager.newer < 0 || pager.newCount < 0 || pager.openApp === "" && pager.newer !== 0) {
            fail(at + "newer " + pager.newer + ", newCount " + pager.newCount);
        }
        if (!pager.active && rows.length > 0) {
            fail(at + "rows while inactive");
        }
    }

    // After a refresh in a quiet moment.
    function checkSettled(walk) {
        if (!pager.active) {
            return;
        }
        settle();                                          // what the user asked for comes first
        const wasFollowing = pager.following;
        const before = shownApps();
        const hadRows = pager.entries().length > 0;
        pager.changed();
        settle();
        const at = walk.at + "settled: ";
        const app = pager.openApp;
        if (app !== "") {
            const stored = fake.list(app);
            const ids = held();
            if (JSON.stringify(ids) !== JSON.stringify(stored.slice(pager.newer, pager.newer + ids.length))) {
                fail(at + "held rows of " + app + " are not a run at " + pager.newer + ": " + JSON.stringify(ids)
                    + " of " + JSON.stringify(stored));
            }
            if (ids.length < Math.min(100, stored.length - pager.newer)) {
                fail(at + "only " + ids.length + " of " + app + " are held");
            }
            if (countOf(app) !== stored.length) {
                fail(at + "count of " + app);
            }
        }
        // An answer with every group in it: what is not there is gone.
        if (fake.order().length <= fake.lastLimit) {
            for (const each of shownApps()) {
                if (fake.list(each).length === 0) {
                    fail(at + each + " is gone and still listed");
                }
            }
        }
        if (pager.following) {
            const limit = fake.lastLimit;
            const expected = fake.orderedApps().slice(0, limit);
            if (app !== "" && expected.indexOf(app) < 0) {
                expected.push(app);
            }
            // loadMoreGroups() may have put more below.
            const shown = shownApps().slice(0, expected.length);
            if (wasFollowing && shown.join() !== expected.join()) {
                fail(at + "groups " + shown.join() + " instead of " + expected.join());
            }
            if (wasFollowing) {
                const byApp = new Map();
                for (const row of pager.entries()) {
                    if (!byApp.has(row.app)) {
                        byApp.set(row.app, []);
                    }
                    byApp.get(row.app).push(row);
                }
                for (const group of fake.order().slice(0, limit)) {
                    if (group.app === app) {
                        continue;
                    }
                    const rows = byApp.get(group.app) || [];
                    const card = rows[rows.length - 1];
                    if (rows.length !== (group.count === 1 ? 1 : 2) || card.message.id !== group.newest.id
                            || rows[0].isGroup && rows[0].groupCount !== group.count) {
                        fail(at + "the card of " + group.app);
                    }
                }
                if (pager.newCount !== 0) {
                    fail(at + "newCount " + pager.newCount);
                }
            }
        } else if (!wasFollowing && hadRows) {
            // Rows stay where they are: nothing new, nothing reordered.
            const now = shownApps();
            const left = before.filter(function(each) { return now.indexOf(each) >= 0; });
            if (left.join() !== now.join()) {
                fail(at + "groups moved while scrolled down: " + before.join() + " -> " + now.join());
            }
        }
        walk.open = pager.openApp;
    }

    // A deletion that fails: what was dropped comes back where it was.
    function dropAndReload(walk, random) {
        checkSettled(walk);
        const rows = pager.entries();
        if (rows.length === 0) {
            return;
        }
        const own = rows.filter(function(row) { return row.app === pager.openApp; });
        const pool = own.length > 0 && random() < 0.5 ? own : rows;
        const row = random() < 0.2 ? pool[0] : pool[Math.floor(random() * pool.length)];
        const before = shownApps();
        const open = pager.openApp;
        const message = !row.isGroup && row.app === open ? row.message.id : 0;
        const rank = fake.orderedApps().indexOf(row.app);
        const limit = Math.min(500, fake.lastLimit + pager.newCount);
        walk.restorable = open;
        walk.wanted = open;
        pager.drop(row.key);
        if (keys().indexOf(row.key) >= 0) {
            fail(walk.at + "dropped but shown: " + row.key);
        }
        walk.open = pager.openApp;
        pager.reload();
        settle();
        const at = walk.at + "dropped " + row.key + " and reloaded: ";
        if (rank >= limit) {
            return;
        }
        const after = shownApps();
        if (after.indexOf(row.app) < 0) {
            fail(at + "the group is missing");
        }
        if (!pager.following) {
            const kept = before.filter(function(each) { return after.indexOf(each) >= 0; });
            const same = after.filter(function(each) { return before.indexOf(each) >= 0; });
            if (kept.join() !== same.join()) {
                fail(at + "groups moved: " + before.join() + " -> " + after.join());
            }
        }
        if (open === row.app) {
            if (pager.openApp !== open) {
                fail(at + "it is closed now");
            }
            if (message && held().indexOf(message) < 0) {
                fail(at + "the message is missing");
            }
        }
    }

    function walkStep(walk, random) {
        const pick = function(list) { return list[Math.floor(random() * list.length)]; };
        const rows = pager.entries();
        const apps = Array.from(fake.apps.keys());
        const anyId = function() {
            const own = held();
            if (own.length > 0 && random() < 0.7) {
                return random() < 0.3 ? own[0] : pick(own);
            }
            return fake.byId.size > 0 ? pick(Array.from(fake.byId.keys())) : 0;
        };
        const tell = function() {
            if (random() < 0.75) {
                pager.changed();
                walk.dirty = false;
            } else {
                walk.dirty = true;
            }
        };
        const dice = Math.floor(random() * 100);
        fake.early = random() < 0.4;

        if (dice < 25) {
            if (fake.pending.length > 0) {
                walk.action = "release " + fake.release();
            }
        } else if (dice < 28) {
            if (fake.pending.length > 0) {
                walk.action = "fail " + fake.fail();
            }
        } else if (dice < 31) {
            walk.action = "release all";
            releaseAll();
        } else if (dice < 40) {
            const headers = rows.filter(function(row) { return row.isGroup; });
            if (headers.length > 0) {
                let app = pick(headers).app;
                if (random() < 0.6) {
                    app = pick(["huge", "large"]);
                }
                if (pager.openApp !== "" && random() < (app === pager.openApp ? 0.7 : 0.4)) {
                    return;                                // reading on
                }
                if (headers.some(function(row) { return row.app === app; })) {
                    walk.action = "toggle " + app;
                    walk.wanted = walk.wanted === app ? "" : app;
                    walk.restorable = "";
                    pager.toggle(app);
                }
            }
        } else if (dice < 49) {
            walk.action = "loadOlder";
            if (random() < 0.8) {
                pager.viewAtTop = false;                   // scrolling down
            }
            pager.loadOlder();
        } else if (dice < 56) {
            walk.action = "loadNewer";
            pager.loadNewer();
        } else if (dice < 59) {
            walk.action = "loadMoreGroups";
            pager.loadMoreGroups();
        } else if (dice < 64) {
            walk.action = "viewAtTop " + !pager.viewAtTop;
            pager.viewAtTop = !pager.viewAtTop;
        } else if (dice < 66) {
            walk.action = "toNewest";
            walk.restorable = "";
            pager.toNewest();
        } else if (dice < 71) {
            const app = random() < 0.15 ? "n" + (++walk.named) : random() < 0.5 && pager.openApp !== ""
                ? pager.openApp : pick(apps);
            walk.action = "new in " + app;
            if (random() < 0.08) {
                fake.addMany(random() < 0.5 ? "huge" : "large", 40 + Math.floor(random() * 120));
            }
            // Sometimes with a time that is already there, or one from the past.
            fake.add(app, random() < 0.1 ? fake.clock - Math.floor(random() * 4) * 1000 : undefined);
            tell();
        } else if (dice < 76) {
            const id = anyId();
            if (fake.byId.has(id)) {
                walk.action = "replace " + id;
                const own = held();
                if (own.length > 0 && fake.byId.has(own[own.length - 1]) && random() < 0.35) {
                    // The clock was set back: it lands just below the held rows.
                    fake.replace(id, fake.byId.get(own[own.length - 1]).timeMs - 1);
                } else {
                    fake.replace(id);
                }
                tell();
            }
        } else if (dice < 80) {
            const id = anyId();
            if (id) {
                walk.action = "delete " + id;
                fake.remove(id);
                tell();
            }
        } else if (dice < 82) {
            // Many go at once: expired, or closed by their app.
            const own = random() < 0.6 ? held() : fake.list(pick(apps));
            const from = Math.floor(random() * own.length);
            const gone = random() < 0.1 ? own : own.slice(from, from + 1 + Math.floor(random() * 60));
            walk.action = "expire " + gone.length;
            for (const id of gone) {
                fake.remove(id);
            }
            tell();
        } else if (dice < 86) {
            if (rows.length > 0) {
                const row = pick(rows);
                walk.action = "user deletes " + row.key;
                const gone = row.isGroup ? fake.list(row.app) : [row.message.id];
                const taken = gone.map(function(id) { return fake.remove(id); })
                    .filter(function(message) { return message !== null; });
                // Deleting the group takes a click on it back.
                const clicked = row.isGroup && walk.wanted !== pager.openApp && walk.wanted === row.app;
                if (pager.openApp !== "") {
                    walk.restorable = pager.openApp;
                }
                pager.drop(row.key);
                if (row.isGroup) {
                    walk.hidden = taken;
                }
                if (clicked) {
                    walk.wanted = pager.openApp;
                }
                tell();
            }
        } else if (dice < 87 && random() < 0.3) {
            walk.action = "user deletes all";
            walk.hidden = Array.from(fake.byId.keys()).map(function(id) { return fake.remove(id); });
            walk.wanted = "";
            walk.restorable = "";
            pager.drop("");
            tell();
        } else if (dice < 90) {
            if (walk.hidden.length > 0) {
                walk.action = "undo";
                for (const message of walk.hidden) {
                    if (!fake.byId.has(message.id)) {
                        fake.put(message);
                    }
                }
                walk.hidden = [];
                pager.reload();
                tell();
            }
        } else if (dice < 93) {
            if (pager.active) {
                walk.action = "failed delete";
                dropAndReload(walk, random);
            }
        } else if (dice < 98) {
            walk.action = "changed";
            pager.changed();
            walk.dirty = false;
        } else if (dice < 99 && (!pager.active || random() < 0.4)) {
            walk.action = "close or open";
            pager.active = !pager.active;
            walk.wanted = "";
            walk.restorable = "";
        } else if (pager.active) {
            walk.action = "settled";
            checkSettled(walk);
        }
        if (walk.dirty && random() < 0.4) {
            pager.changed();
            walk.dirty = false;
        }
        wait(0);
    }

    // Everything the agent has can still be reached.
    function checkReachable(walk) {
        walk.at = "seed " + walk.seed + ", at the end: ";
        pager.active = true;
        pager.viewAtTop = true;
        settle();
        pager.toNewest();
        settle();
        if (pager.openApp !== "") {
            pager.toggle(pager.openApp);
            walk.wanted = "";
        }
        changed();
        loadEveryGroup();
        settle();
        const expected = fake.orderedApps();
        compare(shownApps().join(), expected.join(), walk.at + "groups");
        const groups = fake.order();
        for (let i = 0; i < groups.length; ++i) {
            const app = groups[i].app;
            const stored = fake.list(app);
            const rows = rowsOf(app);
            if (stored.length === 1) {
                compare(rows.length, 1, walk.at + app);
                compare(rows[0].message.id, stored[0], walk.at + app);
                continue;
            }
            compare(rows[0].groupCount, stored.length, walk.at + app);
            if (stored.length < 5 && i % 6 !== 0) {
                continue;
            }
            openGroup(app);
            const seen = new Set(held());
            pageToEnd(false, function() {
                for (const id of held()) {
                    seen.add(id);
                }
            });
            compare(JSON.stringify(Array.from(seen)), JSON.stringify(stored), walk.at + app);
        }
    }

    function test_random_walk_data() {
        const rows = [];
        for (let seed = 1; seed <= 20; ++seed) {
            rows.push({ tag: "seed " + seed, seed: seed });
        }
        return rows;
    }

    function test_random_walk(data) {
        const random = mulberry(data.seed);
        walkData(random);
        const walk = { seed: data.seed, at: "", action: "", open: "", wanted: "", restorable: "",
            dirty: false, hidden: [], named: 0 };
        pager.active = true;
        for (let step = 0; step < 300; ++step) {
            walk.action = "nothing";
            walk.at = "seed " + data.seed + ", step " + step + ": ";
            walkStep(walk, random);
            walk.at = "seed " + data.seed + ", step " + step + " (" + walk.action + "): ";
            checkRows(walk);
        }
        checkReachable(walk);
    }

    // With nothing loaded there is nothing to ask for below it: what arrives is new, above.
    function test_the_first_messages_below_the_top_are_only_counted_data() {
        return [{ tag: "one application", apps: 1 }, { tag: "more than are listed", apps: 60 }];
    }

    function test_the_first_messages_below_the_top_are_only_counted(data) {
        openPanel();
        pager.viewAtTop = false;
        manyGroups(data.apps, 1);
        changed();
        compare(pager.newCount, data.apps);
        compare(keys(), []);
        pager.loadMoreGroups();
        compare(fake.pending.length, 0, "asked for what is below nothing");
        compare(keys(), []);
        compare(pager.newCount, data.apps);
    }

    // ---- the addresses of a message ----

    function linksOf(key) {
        const row = pager.entries().find(function(each) { return each.key === key; });
        return row.message.linksJson;
    }

    // Sets fields of a stored message, as the agent would have it.
    function write(id, fields) {
        Object.assign(fake.byId.get(id), fields);
    }

    function link(host) {
        return JSON.stringify([{ url: "https://" + host + "/x", host: host }]);
    }

    function test_addresses_are_found_when_a_message_arrives() {
        fake.addMany("big", 200);
        fake.add("solo");
        write(150, { body: "see https://card.example/x" });
        write(200, { summary: "https://newest.example/x" });
        write(201, { body: "<a href=\"https://solo.example/x\">here</a>" });
        openPanel();
        compare(linksOf("g:big"), link("newest.example"), "the newest of a group, with the groups");
        compare(linksOf("h:200"), link("newest.example"));
        compare(linksOf("h:201"), link("solo.example"));
        openGroup("big");
        compare(linksOf("h:150"), link("card.example"), "a message of a page");
        compare(linksOf("h:149"), "");
        older(1);
        write(60, { body: "https://older.example/x" });
        pager.toNewest();
        releaseAll();
        older(1);
        compare(linksOf("h:60"), link("older.example"), "a message of an older page");
    }

    function test_a_replaced_message_brings_its_own_addresses() {
        fake.addMany("big", 5);
        write(3, { body: "https://first.example/x" });
        openPanel();
        openGroup("big");
        compare(linksOf("h:3"), link("first.example"));
        write(3, { body: "https://second.example/x" });
        fake.replace(3);
        changed();
        compare(linksOf("h:3"), link("second.example"));
        write(3, { body: "no more" });
        fake.replace(3);
        changed();
        compare(linksOf("h:3"), "");
    }

    // The rows are read at every refresh of the view; the search happens once, at arrival.
    function test_the_rows_do_not_search_again() {
        fake.addMany("big", 2);
        write(2, { body: "https://first.example/x" });
        openPanel();
        const message = pager.entries()[0].message;
        compare(message.linksJson, link("first.example"));
        message.body = "https://other.example/x";
        compare(linksOf("g:big"), link("first.example"));
    }

    function test_a_message_of_the_iphone_that_was_cut_has_no_address() {
        // The phone service ends what the phone has cut with the sign.
        const cut = "x ".repeat(245) + "https://example.com";
        fake.add("phone", undefined, "iPhone · Zalo");
        fake.add("whole", undefined, "iPhone · Zalo");
        write(1, { body: cut + "…" });
        write(2, { body: cut });
        openPanel();
        compare(linksOf("h:1"), "");
        compare(linksOf("h:2"), link("example.com").replace("/x", ""));
    }

    // What the pager searches from now on, by the summaries.
    function countSearches() {
        const searched = [];
        const search = pager.findAddresses;
        pager.findAddresses = function(summary, body) {
            searched.push(summary);
            return search(summary, body);
        };
        return searched;
    }

    // A burst refreshes the list up to four times a second, on the thread of the shell.
    function test_a_message_is_searched_once() {
        fake.add("solo");                                                // 1
        fake.addMany("two", 2);                                          // 2, 3
        fake.addMany("big", 150);                                        // 4 to 153
        write(1, { body: "https://solo.example/x" });
        write(100, { body: "https://held.example/x" });
        openPanel();
        let searched = countSearches();
        openGroup("big");
        compare(searched.length, 99, "a page of 100, its newest already at hand");
        searched.length = 0;
        older(1);
        compare(searched.length, 50, "the page below");
        compare(held().length, 150);
        searched.length = 0;
        changed();
        changed();
        compare(searched, [], "a refresh of 150 held messages and the cards of the closed groups");
        compare(linksOf("h:100"), link("held.example"), "kept over the refresh");
        compare(linksOf("h:1"), link("solo.example"));

        const added = fake.add("big");
        write(added, { body: "https://new.example/x" });
        changed();
        compare(searched, ["s" + added], "a new one, once though two answers bring it");
        compare(linksOf("h:" + added), link("new.example"));

        searched.length = 0;
        write(100, { body: "https://replaced.example/x" });
        fake.replace(100);
        changed();
        compare(searched, ["s100'"], "a replaced one");
        compare(linksOf("h:100"), link("replaced.example"));
    }

    function test_a_changed_message_is_searched_anew_data() {
        return [
            { tag: "the body at the same time", fields: { body: "https://changed.example/x" }, hosts: ["changed.example"] },
            { tag: "the summary at the same time", fields: { summary: "https://titled.example/x" }, hosts: ["titled.example", "first.example"] },
            { tag: "the time alone", fields: {}, hosts: ["first.example"] }
        ];
    }

    function test_a_changed_message_is_searched_anew(data) {
        fake.addMany("big", 5);
        const body = "x ".repeat(245) + "https://first.example/x";
        write(3, { body: body });
        openPanel();
        openGroup("big");
        compare(linksOf("h:3"), link("first.example"));
        const searched = countSearches();
        if (data.tag === "the time alone") {
            fake.replace(3);
            write(3, { summary: "s3" });
        } else {
            write(3, data.fields);
        }
        changed();
        compare(searched.length, 1);
        const found = JSON.parse(linksOf("h:3") || "[]").map(function(each) { return each.host; });
        compare(found, data.hosts);
    }

    function test_the_cards_of_closed_groups_are_searched_once() {
        manyGroups(60, 1);
        fake.addMany("two", 3);
        openPanel();
        const searched = countSearches();
        changed();
        compare(searched, []);
        pager.loadMoreGroups();
        releaseAll();
        compare(searched.length, 11, "only the groups that are new");
        // Scrolled down the card stays, and the group has a newer message beside it.
        searched.length = 0;
        pager.viewAtTop = false;
        fake.add("two");
        changed();
        compare(searched.length, 1);
        changed();
        compare(searched.length, 1, "searched once though it has no card yet");
        searched.length = 0;
        openGroup("two");
        compare(searched.length, 2, "the card's message and the newest are at hand, two others are not");
    }

    // Every limit in ms is one of an idle machine: see Machine.qml.
    Machine { id: machine }

    // The answer of one page of 150 messages, taken in and laid out as rows.
    function pageCost(withAddresses) {
        fake = createTemporaryObject(backendComponent, testCase);
        pager = createTemporaryObject(pagerComponent, testCase, { backend: fake });
        fake.addMany("big", 150);
        if (withAddresses) {
            for (let id = 1; id <= 150; ++id) {
                write(id, { body: "Some words here https://example.com/a" + id + "?x=1&amp;y=2 and "
                    + "https://b.example.org/p/" + id + " then http://c.example.net:8080/" + id + " and the end." });
            }
        }
        pager.active = true;
        releaseAll();
        openGroup("big");
        older(1);
        compare(held().length, 150);
        compare(JSON.parse(linksOf("h:1") || "[]").length, withAddresses ? 3 : 0);
        const searched = countSearches();
        const taken = machine.cost(function() {
            releaseAll();
            compare(pager.entries().length, 151);
        }, 30, function() {
            // Held messages are not searched again: every one arrives changed.
            for (let id = 1; id <= 150; ++id) {
                fake.byId.get(id).body += " ";
            }
            pager.changed();
        });
        compare(searched.length, 30 * 150, "what is timed is the search of the whole page");
        return taken;
    }

    function test_a_page_with_addresses_is_read_fast() {
        const without = pageCost(false);
        const found = pageCost(true);
        console.log("a page of 150: " + without + " ms without addresses, " + found + " ms with three each");
        // It may take 10 ms more. 5 ms is what it takes: 9 also catches a search that costs twice that.
        verify(found - without <= 9, "without " + without + " ms, with addresses " + found + " ms");
    }
}
