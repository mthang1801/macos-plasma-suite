    // Logs what the Dock knows about the trash.
    Timer {
        id: benchDriver
        property string last: ""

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
            const line = "agent=" + (trashCtrl.usingAgent === true) + " count=" + trashCtrl.itemCount
                + " program=" + (String(trashCtrl.program || "").length > 0) + " .";
            if (line !== last) {
                last = line;
                console.warn("SHOWN t=" + Date.now() + " screen=" + screen + " " + line);
            }
        }
    }
