import QtQuick
import QtTest

// AppMenuController.qml with the agent, and what belongs to which window.
MenuCase {
    id: testCase
    name: "AppMenuWithAgent"

    property var ctrl: null
    property var tracker: null

    Component { id: trackerComponent; StubTracker {} }
    SignalSpy { id: ready; signalName: "primaryMenuReady" }

    function labels(items) {
        return items.map(function(item) { return item.type === "separator" ? "-" : item.label; }).join();
    }

    function start(more, properties) {
        startAgent({ menu: {}, tools: { Program: program }, replies: replies(more) });
        tracker = createTemporaryObject(trackerComponent, testCase);
        ctrl = create("AppMenuController.qml", Object.assign({ tracker: tracker }, properties || {}));
        ready.target = ctrl;
        ready.clear();
    }

    function tryTop(expected) {
        tryVerify(function() { return labels(ctrl.topMenus) === expected; }, 5000, labels(ctrl.topMenus));
    }

    function test_no_python_with_agent() {
        start({}, { registerAppMenuView: true });
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tracker.show("c");
        tryVerify(function() { return ctrl.currentDesktopActions.length === 1; }, 5000);
        ctrl.loadRecentItems(true);
        tryVerify(function() { return labels(ctrl.cascadingItems) === "a b.txt"; }, 5000);
        wait(1000);
        verify(linesOf("log").every(function(line) { return line.indexOf("agent ") === 0; }), log());
        compare(callsOf("HoldView").length, 1);
    }

    function test_menus_come_from_the_agent() {
        start();
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tryVerify(function() { return ctrl.nativeSettingsItem !== null; }, 3000);
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        tryCompare(ready, "count", 1, 3000);
        compare(labels(ctrl.currentMenuItems), "New,-,Recent,Off");
        ctrl.openCascadingSubmenu(ctrl.currentMenuItems[2]);
        tryVerify(function() { return labels(ctrl.cascadingItems) === "One,More"; }, 3000);
        ctrl.setSearchQuery("save");
        tryVerify(function() { return labels(ctrl.searchResults) === "Save"; }, 3000);
        ctrl.triggerItem(ctrl.searchResults[0], false);
        tryVerify(function() { return callsOf("Trigger").length === 1; }, 3000);
        compare(callsOf("Trigger")[0][1].join(), ":1.5,/a,15");
        ctrl.triggerNativeSettings();
        tryVerify(function() { return callsOf("Trigger").length === 2; }, 3000);
        compare(callsOf("Trigger")[1][1].join(), ":1.5,/a,99");
        compare(log(), "");
    }

    // The tracker sets service, path and the rest one after the other.
    function test_one_question_for_a_window() {
        start();
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tracker.show("b", ":1.6", "/b");
        tryTop("Bild,Fenster");
        tracker.showDesktop();
        tryTop("File,Go,Window,Help");
        wait(300);
        compare(callsOf("TopLevel").map(function(call) { return call[1].join(); }).join(" "), ":1.5,/a :1.6,/b");
        compare(log(), "");
    }

    function test_late_menu_of_another_window_is_dropped() {
        const old = { value: JSON.stringify(menuBar(["Old"], 1)), delay_ms: 700 };
        start({ "TopLevel :1.5 /a": old, "TopLevel :1.6 /slow": old });
        tracker.show("a", ":1.5", "/a");
        wait(100);
        tracker.show("b", ":1.6", "/b");
        tryTop("Bild,Fenster");
        wait(900);
        compare(labels(ctrl.topMenus), "Bild,Fenster");
        // Another menu of the same service.
        tracker.menuObjectPath = "/slow";
        tryVerify(function() { return callsOf("TopLevel").length === 3; }, 2000);
        tracker.menuObjectPath = "/b";
        wait(1000);
        compare(labels(ctrl.topMenus), "Bild,Fenster");
    }

    // A, B and A again: the first answer about A is not the last one.
    function test_an_answer_to_an_earlier_question_is_dropped() {
        start({ "FindSettings :1.5 /a": { value: JSON.stringify({ ok: true, item: { id: 1, label: "S", shortcut: "" } }),
            delay_ms: 600 } });
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tracker.show("b", ":1.6", "/b");
        tryTop("Bild,Fenster");
        wait(800);
        compare(ctrl.nativeSettingsItem, null);
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tryVerify(function() { return ctrl.nativeSettingsItem !== null; }, 3000);
    }

    function test_late_submenu_of_another_window_is_dropped() {
        start({ "SubMenu :1.5 /a 1": { value: JSON.stringify(answers["submenu :1.5 /a 1"]), delay_ms: 600 },
            "SubMenu :1.5 /a 13": { value: JSON.stringify(answers["submenu :1.5 /a 13"]), delay_ms: 600 } });
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        wait(100);
        tracker.show("b", ":1.6", "/b");
        tryTop("Bild,Fenster");
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        tryVerify(function() { return labels(ctrl.currentMenuItems) === "Neu"; }, 3000);
        wait(800);
        compare(labels(ctrl.currentMenuItems), "Neu");
        compare(ctrl.currentMenuTitle, "Bild");
    }

    // The bar shows the menus of A until those of B are there; what is clicked meanwhile is not B's.
    function test_an_old_entry_does_nothing() {
        start({ "TopLevel :1.6 /b": { value: JSON.stringify(menuBar(["Bild", "Fenster"], 1)), delay_ms: 700 } });
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,Help");
        tryVerify(function() { return ctrl.nativeSettingsItem !== null; }, 3000);
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        tryCompare(ready, "count", 1, 3000);
        const item = ctrl.currentMenuItems[0], sub = ctrl.currentMenuItems[2], bar = ctrl.topMenus[0];
        const settings = ctrl.nativeSettingsItem;
        compare(ctrl.isCurrent(bar), true);
        tracker.show("b", ":1.6", "/b");
        compare(labels(ctrl.topMenus), "File,Edit,Help", "stays until the new one is there");
        compare(ctrl.isCurrent(bar), false);
        compare(ctrl.isCurrent(null), false);
        wait(50);
        const before = callsOf("SubMenu").length;
        ctrl.openTopMenu(bar, false);
        compare(ctrl.activeMenuKey, "");
        compare(ctrl.fetchingPrimaryMenu, false);
        ctrl.enterSubmenu(sub);
        ctrl.openCascadingSubmenu(sub);
        ctrl.enterCascadingDeeper(sub);
        ctrl.triggerItem(item, false);
        ctrl.nativeSettingsItem = settings;
        ctrl.triggerNativeSettings();
        wait(300);
        compare(callsOf("SubMenu").length, before);
        compare(callsOf("Trigger").length, 0);
        compare(ctrl.cascadingOpen, false);
        tryTop("Bild,Fenster");
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        tryVerify(function() { return labels(ctrl.currentMenuItems) === "Neu"; }, 3000);
        compare(log(), "");
    }

    function test_old_overflow_does_nothing() {
        start({ "TopLevel :1.6 /b": { hang: true } }, { maxTopMenus: 2 });
        tracker.show("a", ":1.5", "/a");
        tryTop("File,Edit,»");
        const bar = ctrl.topMenus[2];
        tracker.show("b", ":1.6", "/b");
        wait(50);
        ctrl.openTopMenu(bar, false);
        compare(ctrl.activeMenuKey, "");
        compare(ready.count, 0);
        tracker.show("a", ":1.5", "/a");
        tryVerify(function() { return ctrl.isCurrent(ctrl.topMenus[2]); }, 3000);
        ctrl.openTopMenu(ctrl.topMenus[2], false);
        const help = ctrl.currentMenuItems[0];
        compare(help.label, "Help");
        ctrl.enterSubmenu(help);
        tryVerify(function() { return callsOf("SubMenu").length === 1; }, 3000);
    }
}
