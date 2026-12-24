    Item {
        id: benchDriver
        visible: false

        // Commands for test_burst.sh and test_history.sh come from the "cmd" file as
        // "SEQ ACTION SCREEN [ARGS...]". Each one is answered with a "BENCH SEQ {state}" line.
        // console.log is hidden, so console.warn.
        property string benchDir: "@BENCH_DIR@"
        property int lastSeq: 0
        property string readyScreen: ""
        property bool wasOpen: false
        property var roles: null
        property var timedOpen: null
        property var scrollState: null
        property Item foundListView: null
        property var watched: null      // the view's rows and their own read, while scrolling

        function hasHistory() {
            return notificationController.usesHistory === true;
        }

        function screenName() {
            const item = root.compactInstance;
            const screen = item && item.width > 0 ? root.resolvePanelScreen() : null;
            return screen && screen.name ? screen.name : "";
        }

        function panelOpen() {
            return drawerWindow.visible && drawerWindow.animOpen;
        }

        function notePanel() {
            const open = panelOpen();
            if (wasOpen && !open) {
                console.warn("BENCH-PANEL " + screenName() + " closed");
            }
            wasOpen = open;
        }

        // main.qml does not import the notification manager, so the role numbers come from here.
        function modelRoles() {
            if (!roles) {
                roles = Qt.createQmlObject("import QtQuick\n"
                    + "import org.kde.notificationmanager as NM\n"
                    + "QtObject {\n"
                    + "    readonly property int group: NM.Notifications.IsGroupRole\n"
                    + "    readonly property int expanded: NM.Notifications.IsGroupExpandedRole\n"
                    + "}", benchDriver);
            }
            return roles;
        }

        function groupRows() {
            const model = notificationController.notificationsModel;
            if (!model) {
                return [];
            }
            const found = [];
            for (let row = 0; row < model.count; ++row) {
                const idx = model.index(row, 0);
                if (model.data(idx, modelRoles().group)) {
                    found.push(idx);
                }
            }
            return found;
        }

        // With `onScreen`, a hidden card (one that waits in the list's pool) does not count.
        function countCards(item, onScreen) {
            if (!item) {
                return 0;
            }
            let total = item.isGroupRow !== undefined && (!onScreen || item.visible) ? 1 : 0;
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) {
                total += countCards(kids[i], onScreen);
            }
            return total;
        }

        function findListView(item) {
            if (!item) {
                return null;
            }
            if (item.contentY !== undefined && item.originY !== undefined
                    && item.contentHeight !== undefined && item.positionViewAtBeginning !== undefined
                    && item.model !== undefined) {
                return item;
            }
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) {
                const found = findListView(kids[i]);
                if (found) {
                    return found;
                }
            }
            return null;
        }

        // The tree is walked once, not at every step: the walk would count as time of the widget.
        function listView() {
            if (!foundListView) {
                foundListView = findListView(drawerWindow.contentItem);
            }
            return foundListView;
        }

        function findViewRows(item) {
            if (!item) {
                return null;
            }
            if (item.shown !== undefined && item.schedule !== undefined && item.read !== undefined) {
                return item;
            }
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) {
                const found = findViewRows(kids[i]);
                if (found) {
                    return found;
                }
            }
            return null;
        }

        // Looks at what the view reads, so that the rows are not built a second time for the checks.
        function watchRows() {
            const view = findViewRows(drawerWindow.contentItem);
            if (!view) {
                return false;
            }
            const read = view.read;
            view.read = function() {
                const rows = read();
                benchDriver.checkRows(rows);
                return rows;
            };
            watched = { view: view, read: read };
            return true;
        }

        function unwatchRows() {
            if (watched) {
                watched.view.read = watched.read;
                watched = null;
            }
        }

        // Held messages of the open group, and no key twice.
        function checkRows(rows) {
            const st = benchDriver.scrollState;
            if (!st || !st.recording) {
                return;
            }
            const openKey = String(notificationController.openGroup || "");
            let held = 0;
            let inOpen = false;
            const seen = new Set();
            for (let i = 0; i < rows.length; ++i) {
                const r = rows[i];
                if (seen.has(r.key)) {
                    st.duplicateKey = true;
                }
                seen.add(r.key);
                if (r.isGroup) {
                    inOpen = (openKey !== "" && r.key === openKey);
                } else if (inOpen && r.isInGroup) {
                    held += 1;
                }
            }
            if (held > st.maxHeld) st.maxHeld = held;
        }

        function isEmptyRow(lv, index) {
            if (!lv || !lv.model || index < 0 || index >= lv.count) {
                return true;
            }
            const row = lv.model.get ? lv.model.get(index) : null;
            return !row || row.key === "empty";
        }

        function isRowExpanded(lv, key) {
            if (!lv || !lv.model) {
                return false;
            }
            for (let i = 0; i < lv.count; ++i) {
                const row = lv.model.get ? lv.model.get(i) : null;
                if (row && row.key === key) {
                    return row.groupExpanded === true;
                }
            }
            return false;
        }

        function firstHistoryGroupKey() {
            const rows = notificationController.readRows();
            for (let i = 0; i < rows.length; ++i) {
                if (rows[i].isGroup) {
                    return rows[i].key;
                }
            }
            return "";
        }

        function historyRowsInfo(rows) {
            let groups = 0;
            let children = 0;
            const openKey = String(notificationController.openGroup || "");
            let heldInOpen = 0;
            let inOpen = false;
            for (let i = 0; i < rows.length; ++i) {
                const r = rows[i];
                if (r.isGroup) {
                    groups += 1;
                    inOpen = (openKey !== "" && r.key === openKey);
                } else if (r.isInGroup) {
                    children += 1;
                    if (inOpen) {
                        heldInOpen += 1;
                    }
                }
            }
            return { groups: groups, children: children, heldInOpen: heldInOpen };
        }

        function plasmaRowCount() {
            if (notificationController.plasmaModel !== undefined && notificationController.plasmaModel) {
                return Number(notificationController.plasmaModel.count || 0);
            }
            const model = notificationController.notificationsModel;
            return model ? Number(model.count || 0) : 0;
        }

        function snapshot(extra) {
            const hist = hasHistory();
            const base = {
                open: panelOpen(),
                // Closed, everything that is built counts.
                cards: countCards(drawerWindow.contentItem, panelOpen()),
                badge: notificationController.badgeCount,
                notifCount: Number(notificationController.notifCount || 0),
                plasmaRows: plasmaRowCount()
            };
            if (notificationController.usesHistory !== undefined) {
                base.usesHistory = hist;
            }
            if (hist) {
                const rows = notificationController.readRows();
                const info = historyRowsInfo(rows);
                base.rows = rows.length;
                base.groupRows = info.groups;
                base.childRows = info.children;
                base.heldInOpen = info.heldInOpen;
                base.openGroup = String(notificationController.openGroup || "");
                base.expanded = base.openGroup !== "";
                base.newer = Number(notificationController.newer || 0);
                base.older = Number(notificationController.older || 0);
                base.newCount = Number(notificationController.newCount || 0);
                base.loading = notificationController.loading === true;
                base.undoText = String(notificationController.undoText || "");
                base.closingLeft = Number(notificationController.closingLeft || 0);
            } else {
                const model = notificationController.notificationsModel;
                base.rows = model ? model.count : 0;
                base.expanded = groupRows().some(idx => model.data(idx, modelRoles().expanded) === true);
                if (notificationController.openGroup !== undefined) {
                    base.openGroup = String(notificationController.openGroup || "");
                    base.newer = Number(notificationController.newer || 0);
                    base.older = Number(notificationController.older || 0);
                    base.newCount = Number(notificationController.newCount || 0);
                    base.loading = notificationController.loading === true;
                    base.undoText = String(notificationController.undoText || "");
                    base.closingLeft = Number(notificationController.closingLeft || 0);
                }
            }
            if (extra) {
                for (const k in extra) {
                    base[k] = extra[k];
                }
            }
            return base;
        }

        function inspectMatches(needle) {
            const rows = notificationController.readRows();
            const q = String(needle || "");
            const matches = [];
            for (let i = 0; i < rows.length; ++i) {
                const r = rows[i];
                if (q !== "" && String(r.summary || "").indexOf(q) < 0 && String(r.appName || "").indexOf(q) < 0) {
                    continue;
                }
                let actions = [];
                try {
                    actions = JSON.parse(r.actionsJson || "[]");
                } catch (e) {
                    actions = [];
                }
                matches.push({
                    key: r.key,
                    isGroup: r.isGroup === true,
                    notificationId: Number(r.notificationId || 0),
                    appName: String(r.appName || ""),
                    summary: String(r.summary || ""),
                    hasDefaultAction: r.hasDefaultAction === true,
                    actionsCount: actions.length
                });
            }
            return matches;
        }

        function recordScrollSample() {
            const st = benchDriver.scrollState;
            if (!st || !st.recording) {
                return;
            }
            if (hasHistory()) {
                if (watched) {
                    checkRows(watched.view.shown);
                }
                const o = Number(notificationController.older || 0);
                const n = Number(notificationController.newer || 0);
                if (o < st.minOlder) st.minOlder = o;
                if (n > st.maxNewer) st.maxNewer = n;
                if (n < st.minNewer) st.minNewer = n;
                if (st.lastOlder >= 0 && (o !== st.lastOlder || n !== st.lastNewer)) {
                    st.pageChanges += 1;
                }
                st.lastOlder = o;
                st.lastNewer = n;
            }
            const lv = listView();
            if (lv && lv.count > st.maxListCount) {
                st.maxListCount = lv.count;
            }
        }

        function finishScroll(reason) {
            scrollTimer.stop();
            const st = benchDriver.scrollState;
            if (!st) {
                return;
            }
            recordScrollSample();
            st.recording = false;
            st.done = true;
            st.reason = reason;
            const elapsed = Math.max(1, Date.now() - st.startMs);
            st.elapsedMs = elapsed;
            st.pxPerSec = Math.round(st.totalPx * 1000 / elapsed);
            unwatchRows();
            console.warn("BENCH-SCROLL " + JSON.stringify(st));
        }

        function startScroll(dir, speedArg) {
            const speed = Number(speedArg) > 0 ? Math.min(12000, Number(speedArg)) : 11500;
            const lv = listView();
            const now = Date.now();
            const initOlder = hasHistory() ? Number(notificationController.older || 0) : 0;
            const initNewer = hasHistory() ? Number(notificationController.newer || 0) : 0;
            benchDriver.scrollState = {
                recording: true,
                done: false,
                reason: "",
                dir: dir === "up" ? "up" : "down",
                speed: speed,
                startMs: now,
                lastTickMs: 0,
                lastProgressMs: now,
                lastObservedOlder: initOlder,
                lastObservedNewer: initNewer,
                lastContentHeight: lv ? lv.contentHeight : 0,
                totalPx: 0,
                steps: 0,
                maxStepPx: 0,
                maxHeld: 0,
                maxListCount: lv ? lv.count : 0,
                duplicateKey: false,
                minOlder: initOlder,
                maxNewer: initNewer,
                minNewer: initNewer,
                lastOlder: -1,
                lastNewer: -1,
                pageChanges: 0
            };
            unwatchRows();
            if (hasHistory() && !watchRows()) {
                finishScroll("no_rows");
                return;
            }
            recordScrollSample();
            scrollTimer.start();
        }

        function checkTimedFrame() {
            const t = benchDriver.timedOpen;
            if (!t || t.done || !t.sawReady) {
                return;
            }
            const lv = listView();
            if (!lv) {
                return;
            }
            if (t.kind === "open") {
                if (!hasHistory() || (lv.count > 0 && !isEmptyRow(lv, 0))) {
                    t.frameMs = Date.now() - t.t0;
                    t.done = true;
                    console.warn("BENCH-OPEN " + JSON.stringify(t));
                }
            } else if (t.kind === "expand") {
                // The whole first page: the header and 100 messages, or all there are.
                const readyRows = !hasHistory()
                    ? (lv.count > t.prevCount)
                    : (lv.count >= Math.min(101, Number(notificationController.notifCount || 0) + 1)
                        && isRowExpanded(lv, t.targetGroup));
                if (readyRows) {
                    t.frameMs = Date.now() - t.t0;
                    t.done = true;
                    console.warn("BENCH-OPEN " + JSON.stringify(t));
                }
            }
        }

        function runAction(action, args) {
            if (action === "open" && !panelOpen()) {
                root.toggleDrawer(false);
            } else if (action === "open_timed") {
                if (!panelOpen()) {
                    const hist = hasHistory();
                    benchDriver.timedOpen = {
                        kind: "open",
                        t0: Date.now(),
                        sawReady: !hist,
                        rowsMs: hist ? -1 : 0,
                        frameMs: -1,
                        done: false
                    };
                    root.toggleDrawer(false);
                }
            } else if (action === "close") {
                drawerWindow.closeDrawer();
            } else if (action === "expand") {
                if (hasHistory()) {
                    const key = firstHistoryGroupKey();
                    if (key !== "" && String(notificationController.openGroup || "") !== key) {
                        notificationController.toggleGroup(key);
                    }
                } else {
                    // The "expanded" case sends from one application, so there is one group.
                    const model = notificationController.notificationsModel;
                    const groups = groupRows();
                    if (groups.length > 0) {
                        model.setData(groups[0], true, modelRoles().expanded);
                    }
                }
            } else if (action === "expand_timed") {
                const lv = benchDriver.listView();
                const hist = hasHistory();
                const key = hist ? firstHistoryGroupKey() : "";
                benchDriver.timedOpen = {
                    kind: "expand",
                    t0: Date.now(),
                    targetGroup: key,
                    prevCount: lv ? lv.count : 0,
                    sawReady: !hist,
                    rowsMs: hist ? -1 : 0,
                    frameMs: -1,
                    done: false
                };
                if (hist && key !== "") {
                    notificationController.toggleGroup(key);
                } else if (!hist) {
                    const model = notificationController.notificationsModel;
                    const groups = groupRows();
                    if (groups.length > 0) {
                        model.setData(groups[0], true, modelRoles().expanded);
                    }
                }
            } else if (action === "clear") {
                notificationController.clearAll();
            } else if (action === "scroll_start") {
                startScroll(args[0] || "down", args[1]);
            } else if (action === "scroll_stop") {
                finishScroll("stopped");
            } else if (action === "scroll_status") {
                return { scroll: benchDriver.scrollState };
            } else if (action === "inspect") {
                return { matches: inspectMatches(args[0] || "") };
            } else if (action === "report_timed") {
                return { timed: benchDriver.timedOpen };
            }
            return null;
        }

        function readCommand() {
            try {
                const xhr = new XMLHttpRequest();
                xhr.open("GET", "file://" + benchDir + "/cmd", false);
                xhr.send();
                return String(xhr.responseText || "").trim().split(/\s+/);
            } catch (e) {
                return [];
            }
        }

        Connections {
            target: drawerWindow
            function onVisibleChanged() { benchDriver.notePanel(); }
            function onAnimOpenChanged() { benchDriver.notePanel(); }
            function onFrameSwapped() { benchDriver.checkTimedFrame(); }
        }

        Connections {
            target: notificationController
            ignoreUnknownSignals: true
            function onRowsReady() {
                const t = benchDriver.timedOpen;
                if (t && !t.done && !t.sawReady) {
                    if (t.kind === "open" && notificationController.loading !== true) {
                        t.sawReady = true;
                        t.rowsMs = Date.now() - t.t0;
                    } else if (t.kind === "expand"
                            && String(notificationController.openGroup || "") === t.targetGroup) {
                        t.sawReady = true;
                        t.rowsMs = Date.now() - t.t0;
                    }
                }
                benchDriver.recordScrollSample();
            }
            function onRowsChanged() {
                benchDriver.recordScrollSample();
            }
        }

        Timer {
            id: scrollTimer
            interval: 16
            repeat: true
            running: false
            onTriggered: {
                const st = benchDriver.scrollState;
                if (!st || !st.recording) {
                    scrollTimer.stop();
                    return;
                }
                const lv = benchDriver.listView();
                if (!lv) {
                    benchDriver.finishScroll("no_listview");
                    return;
                }
                const now = Date.now();
                const dt = st.lastTickMs > 0 ? Math.max(1, Math.min(40, now - st.lastTickMs)) : 16;
                st.lastTickMs = now;
                const step = Math.max(1, Math.min(460, dt * st.speed / 1000));
                const olderVal = benchDriver.hasHistory() ? Number(notificationController.older || 0) : 0;
                const newerVal = benchDriver.hasHistory() ? Number(notificationController.newer || 0) : 0;
                if (olderVal !== st.lastObservedOlder || newerVal !== st.lastObservedNewer
                        || Math.abs(lv.contentHeight - st.lastContentHeight) > 0.5) {
                    st.lastProgressMs = now;
                    st.lastObservedOlder = olderVal;
                    st.lastObservedNewer = newerVal;
                    st.lastContentHeight = lv.contentHeight;
                }
                if (lv.count > st.maxListCount) {
                    st.maxListCount = lv.count;
                }
                if (st.dir === "down") {
                    const maxY = Math.max(lv.originY, lv.originY + lv.contentHeight - lv.height);
                    if (lv.contentY < maxY - 0.5) {
                        const target = Math.min(maxY, lv.contentY + step);
                        const delta = target - lv.contentY;
                        lv.contentY = target;
                        st.totalPx += delta;
                        st.steps += 1;
                        if (delta > st.maxStepPx) st.maxStepPx = delta;
                        st.lastProgressMs = now;
                    } else if (olderVal === 0 && (lv.atYEnd || lv.contentY >= maxY - 1.5)) {
                        benchDriver.finishScroll("end");
                        return;
                    }
                } else {
                    const minY = lv.originY;
                    if (lv.contentY > minY + 0.5) {
                        const target = Math.max(minY, lv.contentY - step);
                        const delta = lv.contentY - target;
                        lv.contentY = target;
                        st.totalPx += delta;
                        st.steps += 1;
                        if (delta > st.maxStepPx) st.maxStepPx = delta;
                        st.lastProgressMs = now;
                    } else if (newerVal === 0 && (lv.atYBeginning || lv.contentY <= minY + 1.5)) {
                        benchDriver.finishScroll("top");
                        return;
                    }
                }
                if (now - st.lastProgressMs > 15000) {
                    benchDriver.finishScroll("stalled");
                }
            }
        }

        Timer {
            interval: 200
            repeat: true
            running: true
            onTriggered: {
                const screen = benchDriver.screenName();
                if (screen && benchDriver.readyScreen !== screen) {
                    benchDriver.readyScreen = screen;
                    console.warn("DRIVER ready screen=" + screen);
                }
                const parts = benchDriver.readCommand();
                const seq = parseInt(parts[0], 10);
                if (screen && parts[2] === screen && seq > benchDriver.lastSeq) {
                    benchDriver.lastSeq = seq;
                    const extra = benchDriver.runAction(parts[1], parts.slice(3));
                    console.warn("BENCH " + seq + " " + JSON.stringify(benchDriver.snapshot(extra)));
                }
            }
        }
    }
