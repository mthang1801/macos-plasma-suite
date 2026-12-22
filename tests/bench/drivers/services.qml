    // Logs what the Control Center knows about the system services, and opens its popup.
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
                    console.warn("SERVICES no screen for " + panel);
                }
                return;
            }
            const screen = found[0].name;
            const c = servicesController;
            const line = "agent=" + (c.usingAgent === true) + " dot=" + c.dotCategory
                + " apps=" + c.activeServices.map(function(s) { return s.appName; }).sort().join(",")
                + " popup=" + root.dialogOpen;
            if (line !== last) {
                last = line;
                console.warn("SERVICES t=" + Date.now() + " screen=" + screen + " " + line);
            }
            const xhr = new XMLHttpRequest();
            xhr.open("GET", "file://" + benchDir + "/cmd", false);
            xhr.send();
            const command = String(xhr.responseText || "").trim();
            if (command !== lastCommand) {
                lastCommand = command;
                const words = command.split(" ");
                if (words[2] === screen) {
                    root.dialogOpen = words[1] === "open";
                }
            }
        }
    }
