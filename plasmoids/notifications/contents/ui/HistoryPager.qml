import QtQuick
import "MessageLinks.js" as MessageLinks

// Which rows of the stored history are held: groups of messages, and of one open group a window of at
// most 150. It asks `backend` for them, one request at a time, and knows neither D-Bus nor the view.
QtObject {
    id: pager

    // { listGroups(limit, cb), listMessages(app, timeMs, id, newer, inclusive, limit, cb),
    //   countNewer(timeMs, id, cb) }; cb(null) when a call failed.
    property var backend: null
    property bool active: false
    // Set by the view: the list is at its very beginning.
    property bool viewAtTop: true
    // Set by the view, gone with it: keysOnScreen() gives the keys of the rows that are read.
    property QtObject reader: null

    readonly property bool following: viewAtTop && (d.open.app === "" || d.open.newer === 0)
    readonly property bool loading: active && !d.answered
    readonly property string openApp: d.open.app
    readonly property int newer: d.open.newer
    readonly property int older: d.open.older
    readonly property int newCount: d.newCount

    signal rowsReady()
    signal rowsChanged()
    signal failed()
    // What the user clicked will not come: the newest messages with `newest`, else a group.
    signal clickFailed(bool newest)

    readonly property int firstPage: 100
    readonly property int step: 50
    readonly property int mostHeld: 150
    readonly property int groupStep: 50
    readonly property int mostGroups: 500
    readonly property int mostPlaces: 50

    readonly property QtObject d: QtObject {
        // The open group's window, only ever replaced as a whole. `top` is where it last began.
        property var open: ({ app: "", held: [], newer: 0, older: 0, top: null })
        property int newCount: 0
        // An answer, good or not, has come since the opening.
        property bool answered: false

        // { app, name, count, newest, shown: the card of a closed group, single: one card without a
        // header, beyond: the open group, pushed out of the loaded ones }
        property var groups: []
        property bool opened: false        // the groups are filled
        property string pending: ""        // the group that was clicked and waits for its page
        property int asked: 50             // how many groups
        property bool allGroups: false     // loadMoreGroups() has nothing left to ask for
        property var cursor: null          // the last loaded group, where it was then
        property var seen: null            // the newest message when the list last followed

        property var places: new Map()     // app -> where a group was before drop()
        property var reopen: null          // the open group's window before drop()
        property bool droppedAll: false

        property var queue: []             // requests that wait, one of each type
        property var busy: null            // the one on its way
        property int generation: 0         // answers of another opening or backend count no more
        property int epoch: 0              // answers from before a drop() are asked for again
        property bool completed: false
    }

    onActiveChanged: {
        if (!d.completed) {
            return;
        }
        if (active) {
            want({ type: "fill", user: true });
        } else {
            forget();
        }
    }

    onBackendChanged: {
        if (!d.completed) {
            return;
        }
        // The old one may never answer: what it was asked for is asked for again.
        const lost = d.busy && d.busy.type ? d.busy : null;
        d.generation += 1;
        if (lost) {
            again(lost);
        } else {
            d.busy = null;
        }
        if (!lost || lost.type !== "fill") {
            want({ type: "fill", user: !d.answered });
        }
    }

    onFollowingChanged: {
        if (following) {
            // Not at once: after the last page upwards the view moves down again in this turn.
            Qt.callLater(followAgain);
        }
    }

    Component.onCompleted: {
        d.completed = true;
        if (active) {
            want({ type: "fill", user: true });
        }
    }

    // ---- what the view and the source call ----

    // In display order, for NotificationRows.
    function entries() {
        const open = d.open;
        // A key may appear only once, whatever the answers of different moments say.
        const taken = new Set(open.held.map(function(message) { return message.id; }));
        const rows = [];
        for (const group of d.groups) {
            const expanded = group.app === open.app;
            const row = function(key, message, isGroup, isInGroup) {
                rows.push({ key: key, app: group.app, name: group.name, isGroup: isGroup, isInGroup: isInGroup,
                    groupExpanded: expanded, groupCount: isGroup ? group.count : 0, message: message });
            };
            const card = function(message, isInGroup) {
                if (message && !taken.has(message.id)) {
                    taken.add(message.id);
                    row("h:" + message.id, message, false, isInGroup);
                }
            };
            if (group.single) {
                card(group.shown || group.newest, false);
                continue;
            }
            row("g:" + group.app, group.newest, true, false);
            if (expanded) {
                for (const message of open.held) {
                    row("h:" + message.id, message, false, true);
                }
            } else {
                card(group.shown, true);
            }
        }
        return rows;
    }

    function toggle(app) {
        if (!active) {
            return;
        }
        const target = d.pending || d.open.app;
        if (app !== target && app !== d.open.app) {
            const group = groupOf(app);
            if (group && !group.single) {
                d.reopen = null;
                d.pending = app;
                want({ type: "open", app: app });
            } else {
                rowsReady();               // the header that was clicked is no longer one
            }
            return;
        }
        // Closes the open group, or takes back a click that still waits for its page.
        d.pending = "";
        d.reopen = null;
        d.queue = d.queue.filter(function(op) { return op.type !== "open"; });
        if (app === target && d.open.app !== "") {
            collapse();
            d.open = closedWindow();
        }
        rowsReady();
    }

    function loadOlder() {
        if (active && d.open.app !== "" && d.open.older > 0) {
            want({ type: "older", app: d.open.app });
        }
    }

    function loadNewer() {
        if (active && d.open.app !== "" && d.open.newer > 0) {
            want({ type: "newer", app: d.open.app });
        }
    }

    function loadMoreGroups() {
        if (active && d.opened && !d.allGroups) {
            want({ type: "more", app: "" });
        }
    }

    function toNewest() {
        // The pages that wait belong to the place the user is leaving.
        d.queue = d.queue.filter(function(op) { return op.type !== "older" && op.type !== "newer"; });
        want({ type: "fill", user: true, newest: true });
    }

    function reload() {
        want({ type: "fill", user: true, reload: true });
    }

    function changed() {
        want({ type: "fill" });
    }

    function drop(key) {
        if (!active) {
            return;
        }
        d.epoch += 1;
        if (key === "") {
            dropAll();
        } else if (key.startsWith("g:")) {
            dropGroup(key.slice(2));
        } else if (key.startsWith("h:")) {
            dropMessage(Number(key.slice(2)));
        }
        rowsReady();
    }

    // ---- one request at a time ----

    function followAgain() {
        // While loading, the answer that is on its way shows the newest anyway.
        if (following && d.answered) {
            want({ type: "fill" });
        }
    }

    function want(op) {
        if (!active) {
            return;
        }
        const busy = d.busy;
        // What is on its way already is not asked for twice. A refresh is: it may be older than the
        // change that asks for it.
        if (busy && busy.type === op.type && op.type !== "fill"
                && busy.app === (op.type === "open" ? d.pending : op.app)) {
            return;
        }
        let at = d.queue.findIndex(function(each) { return each.type === op.type; });
        if (at >= 0) {
            join(op, d.queue.splice(at, 1)[0]);
        } else {
            at = d.queue.length;
        }
        d.queue.splice(at, 0, op);
        pump();
    }

    function join(op, other) {
        op.user = op.user || other.user;
        op.newest = op.newest || other.newest;
        op.reload = op.reload || other.reload;
    }

    function pump() {
        while (!d.busy && active && backend && d.queue.length > 0) {
            const op = d.queue.shift();
            op.epoch = d.epoch;
            d.busy = op;
            if (!start(op) && d.busy === op) {
                d.busy = null;
            }
        }
    }

    // false: there is nothing to ask any more.
    function start(op) {
        switch (op.type) {
        case "fill": return startFill(op);
        case "open": return startOpen(op);
        case "more": return startMore(op);
        default: return startPage(op);
        }
    }

    function ask(op, send, then) {
        const generation = d.generation;
        let answered = false;
        send(function(result) {
            if (answered || generation !== d.generation) {
                return;
            }
            answered = true;
            if (op.epoch !== d.epoch) {
                again(op);
            } else if (result === null || result === undefined) {
                if (op.type === "open" && d.pending === op.app) {
                    d.pending = "";
                    clickFailed(false);
                } else if (op.newest && !d.queue.some(function(each) { return each.newest; })) {
                    clickFailed(true);
                }
                finish("failed");
            } else {
                findLinks(op, result);
                then(result);
            }
        });
    }

    // The search for the addresses of a message; the tests count it.
    property var findAddresses: function(summary, body) {
        return MessageLinks.linksJson(summary, body);
    }

    // Once for each message, and they stay with it. A message that is at hand unchanged is not
    // searched again: the held rows, the cards of the groups and what this request has brought so
    // far. That list goes with the request.
    function findLinks(op, result) {
        if (!op.atHand) {
            op.atHand = new Map();         // id -> message
            const keep = function(message) {
                if (message) {
                    op.atHand.set(message.id, message);
                }
            };
            // The last one of an id wins: a card that stays while scrolled down is the oldest.
            d.groups.forEach(function(group) {
                keep(group.shown);
                keep(group.newest);
            });
            d.open.held.forEach(keep);
        }
        const note = function(message) {
            const known = op.atHand.get(message.id);
            const same = known !== undefined && known.timeMs === message.timeMs
                && known.summary === message.summary && known.body === message.body;
            message.linksJson = same ? known.linksJson
                : pager.findAddresses(message.summary, message.body);
            op.atHand.set(message.id, message);
        };
        // "messages" of the groups' answer is a count.
        if (Array.isArray(result.groups)) {
            result.groups.forEach(function(group) { note(group.newest); });
        }
        if (Array.isArray(result.messages)) {
            result.messages.forEach(note);
        }
    }

    // Before anything that waits.
    function again(op) {
        const at = d.queue.findIndex(function(each) { return each.type === op.type; });
        if (at >= 0) {
            const later = d.queue.splice(at, 1)[0];
            join(later, op);
            d.queue.unshift(later);
        } else {
            d.queue.unshift(op);
        }
        d.busy = null;
        pump();
    }

    function finish(outcome) {
        // What a handler of the signal asks for waits for its turn.
        const hold = { type: "" };
        d.busy = hold;
        d.answered = true;
        if (outcome === "ready") {
            rowsReady();
        } else if (outcome === "changed") {
            rowsChanged();
        } else if (outcome === "failed") {
            failed();
        }
        if (d.busy === hold) {
            d.busy = null;
        }
        pump();
    }

    // ---- a refresh: the groups, the open group and the count, shown in one step ----

    function startFill(op) {
        const first = !d.opened || (op.reload === true && d.droppedAll);
        const follow = op.newest === true || first || following;
        const limit = op.reload ? Math.min(mostGroups, d.asked + d.newCount) : d.asked;
        ask(op, function(cb) { backend.listGroups(limit, cb); }, function(groups) {
            const app = d.open.app || (op.reload && d.pending === "" && d.reopen ? d.reopen.app : "");
            const fill = { follow: follow, first: first, limit: limit, answer: groups, app: app, page: null,
                newCount: d.newCount };
            const count = function() {
                if (d.seen && !op.newest) {
                    ask(op, function(cb) { backend.countNewer(d.seen.timeMs, d.seen.id, cb); }, function(number) {
                        fill.newCount = Number(number);
                        apply(op, fill);
                    });
                } else {
                    apply(op, fill);
                }
            };
            if (app === "") {
                count();
            } else {
                askOpen(op, app, follow, function(page) {
                    fill.page = page;
                    count();
                });
            }
        });
        return true;
    }

    // Following: the newest messages. Otherwise the range that is held.
    function askOpen(op, app, follow, then) {
        const open = d.open.app === app ? d.open : null;
        const held = open ? open.held : [];
        const mark = op.reload && d.reopen && d.reopen.app === app ? d.reopen : null;
        const size = Math.min(mostHeld, Math.max(firstPage, held.length, mark ? mark.count : 0));
        let from = null;
        if (!follow) {
            from = held.length > 0 ? held[0] : open ? open.top : null;
            if (mark && mark.from && (!from || isNewer(mark.from, from))) {
                from = mark.from;
            }
        }
        const request = function(at, up, inclusive, limit, done) {
            ask(op, function(cb) {
                backend.listMessages(app, at.timeMs, at.id, up, inclusive, limit, cb);
            }, done);
        };
        if (!from) {
            request({ timeMs: 0, id: 0 }, false, false, op.newest ? firstPage : size, then);
            return;
        }
        request(from, false, true, size, function(range) {
            // All of the range is gone: the rows just above it.
            if (range.messages.length === 0 && range.newer > 0) {
                request(from, true, false, firstPage, then);
            } else {
                then(range);
            }
        });
    }

    function apply(op, fill) {
        if (fill.follow && !op.newest && !fill.first && !following) {
            again(op);                     // scrolled away meanwhile: nothing may move now
            return;
        }
        // The group may have been closed since its page was asked for.
        const usePage = fill.page !== null && (d.open.app === fill.app
            || (d.open.app === "" && d.pending === "" && d.reopen !== null && d.reopen.app === fill.app));
        if (fill.follow) {
            showNewest(fill, usePage ? fill.page : null);
        } else {
            keepPlace(op, fill, usePage ? fill.page : null);
        }
        if (op.reload) {
            d.places = new Map();
            d.reopen = null;
            d.droppedAll = false;
        }
        finish(op.user ? "ready" : "changed");
    }

    // The groups in the agent's order, and the newest of the open one.
    function showNewest(fill, page) {
        const answer = fill.answer;
        const groups = answer.groups.map(makeGroup);
        // What the agent still lists needs no place to come back to.
        for (const group of groups) {
            d.places.delete(group.app);
        }
        d.cursor = groups.length > 0 ? positionOfGroup(answer.groups[answer.groups.length - 1]) : null;
        let open = closedWindow();
        if (page) {
            const count = page.newer + page.messages.length + page.older;
            let at = groups.findIndex(function(group) { return group.app === fill.app; });
            if (count === 0) {
                if (at >= 0) {
                    groups.splice(at, 1);
                }
            } else {
                if (at < 0) {
                    // Pushed out of the newest ones: it stays, below them.
                    const old = groupOf(fill.app);
                    const group = makeGroup({ app: fill.app, count: count, newest: page.messages[0],
                        name: old ? old.name : page.messages[0].appName });
                    group.beyond = true;
                    at = groups.push(group) - 1;
                }
                open = fillGroup(groups[at], page);
            }
        }
        commit(groups, open);
        d.allGroups = answer.groups.length >= answer.total || fill.limit >= mostGroups;
        let seen = groups.length > 0 ? position(groups[0].newest) : { timeMs: 0, id: 0 };
        // Not always the first: groups of one time are listed by name, and the open one can have lost
        // its newest message since the list was made.
        for (const group of groups) {
            if (isNewer(group.newest, seen)) {
                seen = position(group.newest);
            }
        }
        if (open.newer === 0 && open.held.length > 0 && isNewer(open.held[0], seen)) {
            seen = position(open.held[0]);
        }
        d.seen = seen;
        d.newCount = 0;
        d.opened = true;
    }

    // Scrolled down: rows and the order of the groups stay.
    function keepPlace(op, fill, page) {
        const answer = fill.answer;
        const complete = answer.groups.length >= answer.total;
        const found = new Map(answer.groups.map(function(group) { return [group.app, group]; }));
        const openApp = page ? fill.app : "";
        const groups = d.groups.filter(function(group) {
            if (group.app === openApp) {
                return true;               // its own page decides
            }
            const now = found.get(group.app);
            if (now) {
                update(group, now);
            }
            return now !== undefined || !complete;
        });
        if (op.reload) {
            restore(groups, found, openApp, page);
        }
        let open = page ? closedWindow() : d.open;
        if (page) {
            const at = groups.findIndex(function(group) { return group.app === openApp; });
            if (at >= 0 && page.newer + page.messages.length + page.older === 0) {
                groups.splice(at, 1);
            } else if (at >= 0) {
                const now = found.get(openApp);
                if (now) {
                    groups[at].name = now.name;
                    groups[at].newest = now.newest;
                }
                open = fillGroup(groups[at], page);
            }
        }
        // A refresh here appends no groups, so it never says that there is nothing more to ask for.
        // It says that there is again, when a group below the last loaded one is not listed.
        const listed = new Set(groups.map(function(group) { return group.app; }));
        // With nothing loaded nothing is below it: what arrives then is new, above.
        if (d.cursor) {
            const unlisted = answer.groups.some(function(group) {
                return !listed.has(group.app) && listedBefore(d.cursor, positionOfGroup(group));
            });
            if (unlisted || !complete && fill.limit < mostGroups) {
                d.allGroups = false;
            }
        }
        commit(groups, open);
        d.newCount = fill.newCount;
    }

    function update(group, now) {
        const shown = group.shown;
        // The card stays while the user is scrolled down, unless it may be gone.
        if (!shown || now.newest.id === shown.id || isNewer(shown, now.newest) || now.count < group.count
                || now.count === 1) {
            group.shown = now.newest;
        }
        group.name = now.name;
        group.count = now.count;
        group.newest = now.newest;
        if (now.count === 1) {
            group.single = true;
        }
    }

    // What drop() took away comes back to its place, if the agent still has it.
    function restore(groups, found, openApp, page) {
        for (const place of Array.from(d.places.values()).reverse()) {
            let group = groups.find(function(each) { return each.app === place.app; });
            if (!group) {
                let now = found.get(place.app);
                if (!now && place.app === openApp && page.messages.length > 0) {
                    now = { app: openApp, name: page.messages[0].appName, newest: page.messages[0],
                        count: page.newer + page.messages.length + page.older };
                }
                if (!now) {
                    continue;
                }
                group = makeGroup(now);
                let at = 0;
                groups.forEach(function(each, i) {
                    if (place.before.has(each.app)) {
                        at = i + 1;
                    }
                });
                groups.splice(at, 0, group);
            }
            group.single = group.count === 1 || place.single;
            group.shown = group.shown || group.newest;
        }
    }

    // A group and the page of its messages; returns the window.
    function fillGroup(group, page) {
        const count = page.newer + page.messages.length + page.older;
        if (page.newer === 0 && page.messages.length > 0) {
            group.newest = page.messages[0];
        }
        group.count = count;
        group.shown = group.newest;
        group.single = count === 1;
        return count === 1 ? closedWindow()
            : windowOf(group.app, page.messages, page.newer, page.older, d.open.top);
    }

    // ---- one group, one page, more groups ----

    function startOpen(op) {
        const app = d.pending;
        if (app === "" || app === d.open.app) {
            return false;
        }
        op.app = app;
        ask(op, function(cb) { backend.listMessages(app, 0, 0, false, false, firstPage, cb); }, function(page) {
            if (d.pending !== app) {
                finish("");                // closed again, or another one was clicked
                return;
            }
            d.pending = "";
            show(app, page);
            finish("ready");
        });
        return true;
    }

    // The old group closes and the new one opens in one step.
    function show(app, page) {
        const groups = d.groups.slice();
        const at = groups.findIndex(function(group) { return group.app === app; });
        if (at < 0) {
            return;
        }
        collapse();
        let open = closedWindow();
        if (page.newer + page.messages.length + page.older === 0) {
            groups.splice(at, 1);
        } else {
            open = fillGroup(groups[at], page);
        }
        d.reopen = null;
        commit(groups, open);
    }

    // The card under a group that closes is its newest message.
    function collapse() {
        const open = d.open;
        const group = groupOf(open.app);
        if (group) {
            group.shown = open.newer === 0 && open.held.length > 0 ? open.held[0] : group.newest;
        }
    }

    function startPage(op) {
        const open = d.open;
        const up = op.type === "newer";
        if (open.app !== op.app || (up ? open.newer : open.older) === 0) {
            return false;
        }
        const from = open.held.length === 0 ? open.top : open.held[up ? 0 : open.held.length - 1];
        if (!from) {
            return false;
        }
        ask(op, function(cb) {
            backend.listMessages(op.app, from.timeMs, from.id, up, false, step, cb);
        }, function(page) {
            if (d.open.app !== op.app) {
                finish("");                // closed meanwhile
                return;
            }
            // Not used: nothing is told, and the view asks again when it is at that edge again.
            finish(addPage(up, page) ? "ready" : "");
        });
        return true;
    }

    // Merged by id, the fetched row wins; what is too much goes at the other end. false, and nothing
    // happens, when that would push out a row the reader has gone back to.
    function addPage(up, page) {
        const open = d.open;
        const fetched = new Set(page.messages.map(function(message) { return message.id; }));
        let held = open.held.filter(function(message) { return !fetched.has(message.id); })
            .concat(page.messages)
            .sort(function(a, b) { return isNewer(a, b) ? -1 : 1; });
        let newer = up ? page.newer : open.newer;
        let older = up ? open.older : page.older;
        const over = held.length - mostHeld;
        if (over > 0 && reader) {
            const read = new Set(reader.keysOnScreen());
            const gone = up ? held.slice(mostHeld) : held.slice(0, over);
            if (gone.some(function(message) { return read.has("h:" + message.id); })) {
                return false;
            }
        }
        if (over > 0 && up) {
            held = held.slice(0, mostHeld);
            older += over;
        } else if (over > 0) {
            held = held.slice(over);
            newer += over;
        }
        d.reopen = null;
        d.open = windowOf(open.app, held, newer, older, open.top);
        return true;
    }

    function startMore(op) {
        // What is retained while the view is scrolled down counts.
        if (!d.opened || d.allGroups || d.groups.length >= mostGroups) {
            return false;
        }
        askMore(op, Math.min(mostGroups, d.asked + groupStep));
        return true;
    }

    // The unknown groups that come after the last loaded one; new ones above it wait.
    function askMore(op, limit) {
        ask(op, function(cb) { backend.listGroups(limit, cb); }, function(answer) {
            d.asked = limit;
            d.allGroups = answer.groups.length >= answer.total || limit >= mostGroups;
            const known = new Map(d.groups.map(function(group) { return [group.app, group]; }));
            const below = answer.groups.filter(function(group) {
                return !d.cursor || listedBefore(d.cursor, positionOfGroup(group));
            });
            if (!d.allGroups && below.every(function(group) { return known.has(group.app); })) {
                askMore(op, Math.min(mostGroups, limit + groupStep));
                return;
            }
            // The open group that was pushed out finds its place again.
            const added = below.filter(function(group) {
                return !known.has(group.app) || known.get(group.app).beyond;
            }).map(function(group) {
                const old = known.get(group.app);
                if (old) {
                    old.beyond = false;
                }
                return old || makeGroup(group);
            });
            const moved = new Set(added.map(function(group) { return group.app; }));
            const rest = d.groups.filter(function(group) { return !moved.has(group.app); });
            if (below.length > 0) {
                d.cursor = positionOfGroup(below[below.length - 1]);
            }
            commit(rest.filter(function(group) { return !group.beyond; }).concat(added,
                rest.filter(function(group) { return group.beyond; })), d.open);
            finish("ready");
        });
    }

    // ---- deleting ----

    function dropAll() {
        d.groups = [];
        d.open = closedWindow();
        d.pending = "";
        d.newCount = 0;
        d.seen = null;
        d.cursor = null;
        d.places = new Map();
        d.reopen = null;
        d.opened = false;
        d.droppedAll = true;
        d.queue = d.queue.filter(function(op) { return op.type === "fill"; });
    }

    function dropGroup(app) {
        const at = d.groups.findIndex(function(group) { return group.app === app; });
        if (at < 0) {
            return;
        }
        rememberPlace(at);
        if (d.pending === app) {
            d.pending = "";
        }
        if (d.open.app === app) {
            rememberWindow();
            d.open = closedWindow();
        }
        d.groups.splice(at, 1);
    }

    function dropMessage(id) {
        const open = d.open;
        const index = open.held.findIndex(function(message) { return message.id === id; });
        if (index >= 0) {
            const at = d.groups.findIndex(function(group) { return group.app === open.app; });
            const group = d.groups[at];
            rememberPlace(at);
            const held = open.held.slice();
            held.splice(index, 1);
            group.count -= 1;
            if (index === 0 && open.newer === 0 && held.length > 0) {
                group.newest = held[0];
            }
            if (index === 0 || group.count < 2) {
                rememberWindow();
            }
            if (group.count >= 2) {
                d.open = windowOf(open.app, held, open.newer, open.older, open.top);
                return;
            }
            d.open = closedWindow();
            if (group.count === 1 && held.length === 1) {
                group.newest = held[0];
                group.shown = held[0];
                group.single = true;
            } else if (group.count < 1) {
                d.groups.splice(at, 1);
            }
            return;
        }
        // The card of a closed group, or a single one.
        const at = d.groups.findIndex(function(group) {
            const card = group.single ? group.shown || group.newest : group.shown;
            return group.app !== open.app && card !== null && card.id === id;
        });
        if (at < 0) {
            return;
        }
        const group = d.groups[at];
        rememberPlace(at);
        group.count -= 1;
        if (group.count < 1) {
            d.groups.splice(at, 1);
            return;
        }
        // What comes next is not known here: the header stays alone until the next refresh.
        group.shown = group.newest.id !== id ? group.newest : null;
        group.single = group.count === 1 && group.shown !== null;
    }

    function rememberPlace(at) {
        const group = d.groups[at];
        const first = d.places.get(group.app);
        // The last one removed is the first one put back.
        d.places.delete(group.app);
        d.places.set(group.app, { app: group.app, single: first ? first.single : group.single,
            before: new Set(d.groups.slice(0, at).map(function(each) { return each.app; })) });
        // Deleting group after group must not pile them up.
        if (d.places.size > mostPlaces) {
            d.places.delete(d.places.keys().next().value);
        }
    }

    function rememberWindow() {
        const open = d.open;
        if (!d.reopen || d.reopen.app !== open.app) {
            d.reopen = { app: open.app, count: open.held.length,
                from: open.held.length > 0 ? position(open.held[0]) : open.top };
        }
    }

    // ---- the rows ----

    function forget() {
        d.generation += 1;
        d.busy = null;
        d.queue = [];
        dropAll();
        d.droppedAll = false;
        d.answered = false;
        d.asked = 50;
        d.allGroups = false;
    }

    function commit(groups, open) {
        // Never more than mostGroups, however they got together: the last ones go, not the open one.
        // The cursor goes back with them, so that they can be asked for again.
        if (groups.length > mostGroups) {
            for (let i = groups.length - 1; groups.length > mostGroups; --i) {
                if (groups[i].app !== open.app) {
                    groups.splice(i, 1);
                }
            }
            let last = groups.length - 1;
            while (groups[last].beyond) {
                --last;
            }
            d.cursor = positionOfGroup(groups[last]);
        }
        // openApp is always a row with a header.
        const shown = open.app === "" || groups.some(function(group) {
            return group.app === open.app && !group.single;
        });
        d.groups = groups;
        d.open = shown ? open : closedWindow();
    }

    function groupOf(app) {
        return d.groups.find(function(group) { return group.app === app; });
    }

    function makeGroup(answer) {
        return { app: answer.app, name: answer.name, count: answer.count, newest: answer.newest,
            shown: answer.newest, single: answer.count === 1, beyond: false };
    }

    function closedWindow() {
        return { app: "", held: [], newer: 0, older: 0, top: null };
    }

    function windowOf(app, held, newer, older, top) {
        return { app: app, held: held, newer: newer, older: older,
            top: held.length > 0 ? position(held[0]) : top };
    }

    function position(message) {
        return { timeMs: message.timeMs, id: message.id };
    }

    // The order of messages: time, then id, descending.
    function isNewer(a, b) {
        return a.timeMs !== b.timeMs ? a.timeMs > b.timeMs : a.id > b.id;
    }

    function positionOfGroup(answer) {
        return { time: answer.newest.timeMs, name: answer.name, app: answer.app };
    }

    // The order of groups: time of the newest descending, then name, then app.
    function listedBefore(a, b) {
        if (a.time !== b.time) {
            return a.time > b.time;
        }
        return a.name !== b.name ? a.name < b.name : a.app < b.app;
    }
}
