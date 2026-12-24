import QtQuick
import QtTest

// What the tests of the Top Bar's menus share. Two applications, `:1.5 /a` and `:1.6 /b`; the answers about
// them are the same whether the stub bridge, its HTTP server or the fake agent gives them.
HelperCase {
    id: testCase

    uiDir: "plasmoids/topbar/contents/ui/"
    controlDir: "/tmp/macosglass-test-menu"

    function menuBar(names, first) {
        return { ok: true, revision: 1, items: names.map(function(name, i) {
            return { id: first + i, label: name, enabled: true, hasSubmenu: true };
        }) };
    }

    function row(id, label, more) {
        return Object.assign({ id: id, type: "item", label: label, enabled: true, checkable: false, checked: false,
            hasSubmenu: false, shortcut: "", iconName: "" }, more || {});
    }

    function rows(items) {
        return { ok: true, revision: 1, items: items };
    }

    answers: ({
        "toplevel :1.5 /a": menuBar(["File", "Edit", "Help"], 1),
        "toplevel :1.6 /b": menuBar(["Bild", "Fenster"], 1),
        "submenu :1.5 /a 1": rows([row(11, "New", { shortcut: "Ctrl+Shift+N", iconName: "document-new" }),
            { id: 12, type: "separator" }, row(13, "Recent", { hasSubmenu: true }),
            row(14, "Off", { enabled: false })]),
        "submenu :1.5 /a 13": rows([row(21, "One"), row(22, "More", { hasSubmenu: true })]),
        "submenu :1.5 /a 22": rows([row(31, "Two")]),
        "submenu :1.6 /b 1": rows([row(11, "Neu")]),
        "search :1.5 /a save 12": rows([row(15, "Save", { breadcrumb: "File" })]),
        "find-settings :1.5 /a": { ok: true, item: { id: 99, label: "Preferences…", shortcut: "Ctrl+," } },
        "find-settings": { ok: true, item: null },
        trigger: { ok: true },
        "recent-items": { ok: true, items: [{ path: "/x/a b.txt", label: "a b.txt", subtitle: "/x", iconName: "text" }] },
        recent: { ok: true, items: [{ path: "/x/a b.txt", label: "a b.txt", subtitle: "/x", iconName: "text" }] },
        "desktop-actions": { ok: true, desktopFile: "/d/it's.desktop", comment: "C", actions: [
            { id: "new", label: "New Thing", iconName: "i" }] },
        actions: { ok: true, desktopFile: "/d/it's.desktop", comment: "C", actions: [
            { id: "new", label: "New Thing", iconName: "i" }] },
        "launch-action": { ok: true, launched: "new" }, launch: { ok: true, launched: "new" },
        "open-path": { ok: true, opened: "p" }, open: { ok: true, opened: "p" }
    })

    // The same as the answers of the fake agent, by "Method arguments".
    function replies(more) {
        const names = { toplevel: "TopLevel", submenu: "SubMenu", search: "Search", "find-settings": "FindSettings",
            trigger: "Trigger" };
        const found = {};
        for (const key in answers) {
            const words = key.split(" ");
            if (names[words[0]]) {
                words[0] = names[words[0]];
                found[words.join(" ")] = { value: JSON.stringify(answers[key]) };
            }
        }
        return Object.assign(found, more || {});
    }

    // The log without the questions for the holder's address, whose number depends on the time.
    function log() {
        return linesOf("log").filter(function(line) { return line.indexOf("bridge-endpoint") === -1; }).join("\n");
    }

    // Processes of the bridge that hold the view.
    function holders() {
        return Number(sh("pgrep -fc 'appmenu_bridge.py hold-vie[w]' || true").trim());
    }

    function agentCalls() {
        return linesOf("agent.log").filter(function(line) { return line !== "getall"; }).map(function(line) {
            return JSON.parse(line);
        });
    }

    function callsOf(method) {
        return agentCalls().filter(function(call) { return call[0] === method; });
    }

    function cleanup() {
        killAgent();
    }
}
