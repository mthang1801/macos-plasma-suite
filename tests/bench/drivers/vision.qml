    // Logs what Visual Intelligence knows, and works it for the test: "N go Virtual-0" takes a picture,
    // chooses the upper half and copies the text.
    Timer {
        id: benchDriver
        property string benchDir: "@BENCH_DIR@"
        property string last: ""
        property string lastCommand: ""
        property double begun: 0

        interval: 50
        repeat: true
        running: true
        onTriggered: {
            const screen = root.resolvePanelScreen();
            const name = screen ? screen.name : "";
            const c = viController;
            const line = "phase=" + c.phase + " overlay=" + captureOverlay.visible + " langs=" + (c.availableLangs || []).join("+")
                + " crop=" + c.cropWidth + "x" + c.cropHeight + " codes=" + (c.qrCodes || []).length
                + " backend=" + c.ocrBackend + " toast=" + c.statusToast.replace(/ /g, "_")
                + " text=" + c.ocrText.slice(0, 40).replace(/\s+/g, "_") + " .";
            if (line !== last) {
                last = line;
                console.warn("SHOWN t=" + Date.now() + " screen=" + name + " " + line);
            }
            if (begun > 0 && c.phase === "selecting") {
                c.analyzeRegionNorm(0, 0, 1, 0.5);
            } else if (begun > 0 && c.phase === "results") {
                console.warn("TOOK screen=" + name + " " + (Date.now() - begun) + " ms");
                begun = 0;
                c.copyText(c.ocrText);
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
            if (words[1] === "go" && words[2] === name) {
                begun = Date.now();
                root.launchCapture(false);
            } else if (words[1] === "close") {
                captureOverlay.closeOverlay();
            }
        }
    }
