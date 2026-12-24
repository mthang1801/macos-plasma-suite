import QtQuick
import QtTest

// What the tests of commands share: the staged Python stub (stub_helper.py) and a program that stands in
// for the agent's. Both write down their arguments in CONTROL/log and answer from CONTROL/python.json.
ObjectCase {
    id: testCase

    property string uiDir: ""
    // As odd as a home directory can be.
    readonly property string program: controlDir + "/it's a \"$HOME\" `x`/macosglass-agent"
    property var answers: ({})

    // Plasma has this in every widget.
    function i18n(text, a) { return String(text).replace("%1", a); }

    function init() {
        failOnWarning(ourWarnings);
        const d = quoted(controlDir);
        sh("rm -rf " + d + " && mkdir -p " + quoted(program.replace(/\/[^\/]*$/, "")));
        put("python.json", JSON.stringify(answers));
        // CONTROL/refuse: the program does not know what it is asked, as an older one.
        const script = ["#!/usr/bin/python3 -B", "import json, os, sys", "d = " + JSON.stringify(controlDir),
            "a = sys.argv[1:]",
            "open(d + '/log', 'a').write('agent ' + json.dumps(a, ensure_ascii=False) + '\\n')",
            "if os.path.exists(d + '/refuse'): sys.exit(2)",
            "answers = json.load(open(d + '/python.json'))",
            "print(json.dumps(next((answers[key] for key in [' '.join(a)] + a[1:2] + a[:1] if key in answers), {})))"].join("\n");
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
        for (let i = 0; i < 60 && log() !== expected; ++i) {
            wait(50);
        }
        compare(log(), expected);
    }
}
