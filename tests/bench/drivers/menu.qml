    // Logs what the Top Bar shows, and clicks for the test: "N menu Virtual-0 TITLE" opens a menu,
    // "N item Virtual-0 LABEL" clicks in the open one. `_` stands for a space.
    Timer {
        id: benchDriver
        property string benchDir: "@BENCH_DIR@"
        property string last: ""
        property string lastCommand: ""

        interval: 50
        repeat: true
        running: true
        onTriggered: {
            const panel = Plasmoid.containment ? Plasmoid.containment.screenGeometry : null;
            const found = Qt.application.screens.filter(function(s) {
                return panel && s.virtualX === panel.x && s.virtualY === panel.y;
            });
            if (found.length !== 1) {
                if (last !== "lost") {
                    last = "lost";
                    console.warn("SHOWN no screen for " + panel);
                }
                return;
            }
            const screen = found[0].name;
            const c = appMenuController;
            const names = function(list) {
                return "[" + list.map(function(one) { return one.label; }).join("|") + "]";
            };
            const line = "native=" + c.isNativeMenu + " menus=" + names(c.topMenus) + " open=" + c.activeMenuKey
                + " items=" + names(c.currentMenuItems) + " .";
            if (line !== last) {
                last = line;
                console.warn("SHOWN t=" + Date.now() + " screen=" + screen + " " + line);
            }
            const xhr = new XMLHttpRequest();
            xhr.open("GET", "file://" + benchDir + "/cmd", false);
            xhr.send();
            const command = String(xhr.responseText || "").trim();
            if (command === lastCommand) {
                return;
            }
            lastCommand = command;
            const words = command.split(" ");
            if (words[2] !== screen) {
                return;
            }
            const wanted = String(words[3]).replace(/_/g, " ");
            const one = (words[1] === "menu" ? c.topMenus : c.currentMenuItems).find(function(entry) {
                return entry.label === wanted;
            });
            if (!one) {
                console.warn("DRIVER no " + wanted);
            } else if (words[1] === "menu") {
                c.openTopMenu(one, false);
            } else {
                c.triggerItem(one, false);
            }
        }
    }
