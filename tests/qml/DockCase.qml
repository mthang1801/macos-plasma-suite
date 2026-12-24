import QtQuick
import QtTest

// What the tests of the Dock's two controllers share: the staged Python stub and a program that stands
// in for the agent's. Both write down their arguments in CONTROL/log.
ObjectCase {
    id: testCase

    readonly property string uiDir: "plasmoids/dock/contents/ui/"
    // As odd as a home directory can be.
    readonly property string program: controlDir + "/it's a \"$HOME\" `x`/macosglass-agent"
    readonly property var answers: ({
        status: { ok: true, action: "status", count: 5, empty: false },
        empty: { ok: true, action: "empty", count: 0, empty: true },
        open: { ok: true, action: "open", appId: "org.kde.dolphin", pid: 42, windowTitle: "T", openedInExisting: true },
        "open-folder": { ok: true, action: "open-folder", appId: "x", pid: 0, windowTitle: "", openedInExisting: false },
        "default-launchers": { ok: true, action: "default-launchers", launchers: ["applications:a.desktop"] },
        list: { action: "list", cached: false, categories: ["All", "Media"], apps: [
            { id: "a.desktop", name: "Ä 'q'", category: "Media", searchText: "ä 'q'", desktopPath: "/a b/it's.desktop" }] },
        launch: { action: "launch", ok: true, id: "a.desktop", method: "exec" }
    })

    function initTestCase() {
        controlDir = "/tmp/macosglass-test-dock";
    }

    function init() {
        failOnWarning(ourWarnings);
        const d = quoted(controlDir);
        sh("rm -rf " + d + " && mkdir -p " + quoted(program.replace(/\/[^\/]*$/, "")));
        put("python.json", JSON.stringify(answers));
        const script = ["#!/usr/bin/python3 -B", "import json, sys", "d = " + JSON.stringify(controlDir),
            "a = sys.argv[1:]", "open(d + '/log', 'a').write('agent ' + json.dumps(a) + '\\n')",
            "print(json.dumps(json.load(open(d + '/python.json')).get(a[1], {})))"].join("\n");
        sh("printf '%s\\n' " + quoted(script) + " > " + quoted(program) + " && chmod +x " + quoted(program));
    }

    function cleanupTestCase() {
        sh("rm -rf " + quoted(controlDir));
    }

    function create(file, properties) {
        const comp = Qt.createComponent(Qt.resolvedUrl(uiDir + file));
        verify(comp.status === Component.Ready, comp.errorString());
        return createTemporaryObject(comp, testCase, properties);
    }

    function log() {
        return linesOf("log").join("\n");
    }

    function tryLog(expected) {
        for (let i = 0; i < 40 && log() !== expected; ++i) {
            wait(50);
        }
        compare(log(), expected);
    }
}
