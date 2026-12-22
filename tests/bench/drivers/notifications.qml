    Item {
        id: benchDriver
        visible: false

        // Commands for test_burst.sh come from the "cmd" file as "SEQ ACTION SCREEN". Each one
        // is answered with a "BENCH SEQ {state}" line. console.log is hidden, so console.warn.
        property string benchDir: "@BENCH_DIR@"
        property int lastSeq: 0
        property string readyScreen: ""
        property bool wasOpen: false
        property var roles: null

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
            const found = [];
            for (let row = 0; row < model.count; ++row) {
                const idx = model.index(row, 0);
                if (model.data(idx, modelRoles().group)) {
                    found.push(idx);
                }
            }
            return found;
        }

        function countCards(item) {
            let total = item.isGroupRow !== undefined ? 1 : 0;
            const kids = item.children;
            for (let i = 0; i < kids.length; ++i) {
                total += countCards(kids[i]);
            }
            return total;
        }

        function snapshot() {
            const model = notificationController.notificationsModel;
            return {
                open: panelOpen(),
                rows: model.count,
                cards: countCards(drawerWindow.contentItem),
                badge: notificationController.badgeCount,
                expanded: groupRows().some(idx => model.data(idx, modelRoles().expanded) === true)
            };
        }

        function runAction(action) {
            if (action === "open" && !panelOpen()) {
                root.toggleDrawer(false);
            } else if (action === "close") {
                drawerWindow.closeDrawer();
            } else if (action === "expand") {
                // The "expanded" case sends from one application, so there is one group.
                const model = notificationController.notificationsModel;
                const groups = groupRows();
                if (groups.length > 0) {
                    model.setData(groups[0], true, modelRoles().expanded);
                }
            } else if (action === "clear") {
                notificationController.clearAll();
            }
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
                    benchDriver.runAction(parts[1]);
                    console.warn("BENCH " + seq + " " + JSON.stringify(benchDriver.snapshot()));
                }
            }
        }
    }
