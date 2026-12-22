    Item {
        id: benchDriver
        visible: false
        width: 0
        height: 0

        property string benchDir: "@BENCH_DIR@"
        property int lastSeq: 0
        property bool initialized: false
        property string readyScreen: ""

        function currentPanelScreen() {
            if (root.compactInstance && root.compactInstance.Window.window && root.compactInstance.Window.window.screen) {
                return root.compactInstance.Window.window.screen;
            }
            const sg = root.screenGeometry;
            const screens = Qt.application.screens;
            if (screens && screens.length > 0 && sg && sg.width > 0 && sg.height > 0) {
                const cx = sg.x + (sg.width / 2);
                const cy = sg.y + (sg.height / 2);
                for (let i = 0; i < screens.length; ++i) {
                    const sc = screens[i];
                    if (cx >= sc.virtualX && cx < (sc.virtualX + sc.width)
                            && cy >= sc.virtualY && cy < (sc.virtualY + sc.height)) {
                        return sc;
                    }
                }
            }
            return null;
        }

        function currentPillCentre() {
            if (!root.compactInstance) {
                return 0;
            }
            const pill = root.compactInstance.mainPillItem || root.compactInstance;
            const pt = pill.mapToItem(null, 0, 0);
            const w = pill.width > 0 ? pill.width : 68;
            return (pt && isFinite(pt.x)) ? (pt.x + w / 2) : 0;
        }

        function readCommandsText() {
            try {
                const xhr = new XMLHttpRequest();
                xhr.open("GET", "file://" + benchDriver.benchDir + "/cmd", false);
                xhr.send();
                if (xhr.status === 200 || xhr.status === 0) {
                    return xhr.responseText || "";
                }
            } catch (e) {
                return "";
            }
            return "";
        }

        function handleCommandText(text) {
            const lines = text.split(/\r?\n/);
            if (!benchDriver.initialized) {
                let maxSeq = 0;
                for (let i = 0; i < lines.length; i++) {
                    const line = lines[i].trim();
                    if (!line) continue;
                    const parts = line.split(/\s+/);
                    const seq = parseInt(parts[0], 10);
                    if (!isNaN(seq) && seq > maxSeq) {
                        maxSeq = seq;
                    }
                }
                benchDriver.lastSeq = maxSeq;
                benchDriver.initialized = true;
                return;
            }

            const scr = currentPanelScreen();
            const scrName = scr ? scr.name : "";
            for (let i = 0; i < lines.length; i++) {
                const line = lines[i].trim();
                if (!line) continue;
                const parts = line.split(/\s+/);
                const seq = parseInt(parts[0], 10);
                if (isNaN(seq) || seq <= benchDriver.lastSeq) {
                    continue;
                }
                benchDriver.lastSeq = seq;
                const action = parts[1] || "";
                const target = parts[2] || "";
                const openId = parts[3] || String(seq);

                if (action === "open" && target === scrName) {
                    const pill = currentPillCentre();
                    console.warn("t=" + Date.now() + " OPEN " + openId + " screen=" + scrName + " pill=" + pill);
                    root.openTab("media");
                } else if (action === "close" && (target === scrName || target === "all" || target === "*")) {
                    morphOverlay.collapse();
                }
            }
        }

        Timer {
            interval: 200
            repeat: true
            running: true
            onTriggered: {
                const text = benchDriver.readCommandsText();
                benchDriver.handleCommandText(text);
                const scr = benchDriver.currentPanelScreen();
                const pill = root.compactInstance ? (root.compactInstance.mainPillItem || root.compactInstance) : null;
                const isReady = scr && scr.name && pill && pill.width > 0;
                if (isReady) {
                    if (benchDriver.readyScreen !== scr.name) {
                        benchDriver.readyScreen = scr.name;
                        console.warn("DRIVER ready screen=" + scr.name);
                    }
                } else {
                    benchDriver.readyScreen = "";
                }
            }
        }
    }
