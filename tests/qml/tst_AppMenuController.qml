import QtQuick
import QtTest

// AppMenuController.qml on the Python bridge alone, without an agent: what it has always done.
MenuCase {
    id: testCase
    name: "AppMenuController"

    property var ctrl: null
    property var tracker: null

    Component { id: trackerComponent; StubTracker {} }
    SignalSpy { id: closed; signalName: "closeRequested" }
    SignalSpy { id: ready; signalName: "primaryMenuReady" }
    SignalSpy { id: ran; signalName: "runCommandRequested" }

    function make(properties) {
        tracker = createTemporaryObject(trackerComponent, testCase);
        ctrl = create("AppMenuController.qml", Object.assign({ tracker: tracker }, properties || {}));
        for (const spy of [closed, ready, ran]) {
            spy.target = ctrl;
            spy.clear();
        }
        return ctrl;
    }

    function labels(items) {
        return items.map(function(item) { return item.type === "separator" ? "-" : item.label; }).join();
    }

    function showA(properties) {
        make(properties);
        tracker.show("a", ":1.5", "/a");
        tryVerify(function() { return labels(ctrl.topMenus).indexOf("File,Edit") === 0; }, 5000);
        return ctrl;
    }

    function openFile() {
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        tryCompare(ready, "count", 1, 5000);
        compare(ready.signalArguments[0][0], "native:1");
    }

    function test_top_level_and_settings() {
        showA();
        compare(ctrl.isNativeMenu, true);
        compare(labels(ctrl.topMenus), "File,Edit,Help");
        compare(ctrl.topMenus[1].key, "native:2");
        compare(ctrl.topMenus[1].kind, "native");
        tryVerify(function() { return ctrl.nativeSettingsItem !== null; }, 5000);
        compare(ctrl.nativeSettingsItem.label, "Preferences…");
        ctrl.triggerNativeSettings();
        compare(closed.count, 1);
        tryVerify(function() { return log().indexOf('["trigger", ":1.5", "/a", "99"]') !== -1; }, 5000);
        tracker.show("b", ":1.6", "/b");
        tryCompare(ctrl, "nativeSettingsItem", null, 1000);
        tryVerify(function() { return labels(ctrl.topMenus) === "Bild,Fenster"; }, 5000);
    }

    function test_overflow() {
        showA({ maxTopMenus: 2 });
        compare(labels(ctrl.topMenus), "File,Edit,»");
        ctrl.openTopMenu(ctrl.topMenus[2], false);
        compare(ready.count, 1);
        compare(ctrl.activeMenuKey, "native:overflow");
        compare(labels(ctrl.currentMenuItems), "Help");
        compare(ctrl.currentMenuItems[0].hasSubmenu, true);
    }

    // Applications tell their menu only after their window is there.
    function test_menu_that_comes_after_the_window() {
        make();
        tracker.show("a");
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Window,Help"; }, 1000);
        tracker.menuServiceName = ":1.5";
        tracker.menuObjectPath = "/a";
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Edit,Help"; }, 3000);
    }

    function test_retries_then_falls_back() {
        make();
        tracker.show("c", ":1.7", "/c");
        const asked = function() {
            return linesOf("log").filter(function(l) { return l.indexOf('"toplevel"') !== -1; }).length;
        };
        tryVerify(function() { return asked() === 3; }, 5000);
        wait(600);
        compare(asked(), 3);
        compare(labels(ctrl.topMenus), "File,Window,Help");
        compare(ctrl.isNativeMenu, false);
    }

    function test_desktop_and_fallback_menus() {
        make();
        compare(labels(ctrl.topMenus), "File,Go,Window,Help");
        ctrl.openTopMenu(ctrl.topMenus[1], false);
        compare(labels(ctrl.currentMenuItems), "Home,Desktop,Documents,Downloads,Pictures,-,Recent Items");
        ctrl.triggerItem(ctrl.currentMenuItems[3], false);
        compare(closed.count, 1);
        tryVerify(function() { return log().indexOf('["open-path", "~/Downloads"]') !== -1; }, 5000);

        tracker.show("c");
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Window,Help"; }, 1000);
        tryVerify(function() { return ctrl.currentDesktopActions.length === 1; }, 5000);
        ctrl.openTopMenu(ctrl.topMenus[0], false);
        verify(labels(ctrl.currentMenuItems).indexOf("New Window,-,New Thing") === 0, labels(ctrl.currentMenuItems));
        ctrl.triggerItem(ctrl.currentMenuItems[2], false);
        tryVerify(function() { return log().indexOf('["launch-action", "/d/it\'s.desktop", "new"]') !== -1; }, 5000);
        ctrl.triggerItem(ctrl.currentMenuItems[0], false);
        compare(tracker.done.join(), "newWindow");
        // Asked once for each application.
        const before = log();
        tracker.showDesktop();
        wait(50);
        compare(labels(ctrl.topMenus), "File,Go,Window,Help");
        tracker.show("c");
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Window,Help"; }, 1000);
        compare(ctrl.currentDesktopActions.length, 1);
        wait(300);
        compare(log(), before);
    }

    function test_submenus() {
        showA();
        openFile();
        compare(ctrl.activeMenuKey, "native:1");
        compare(ctrl.currentMenuTitle, "File");
        compare(ctrl.loadingMenu, false);
        compare(labels(ctrl.currentMenuItems), "New,-,Recent,Off");
        compare(ctrl.currentMenuItems[0].kind, "native");
        compare(ctrl.currentMenuItems[0].shortcut, "Ctrl+Shift+N");
        ctrl.enterSubmenu(ctrl.currentMenuItems[2]);
        tryVerify(function() { return labels(ctrl.currentMenuItems) === "One,More"; }, 5000);
        compare(ctrl.currentMenuTitle, "Recent");
        compare(ctrl.submenuStack.length, 1);
        ctrl.goBackSubmenu();
        compare(labels(ctrl.currentMenuItems), "New,-,Recent,Off");
        compare(ctrl.currentMenuTitle, "File");
    }

    function test_cascading() {
        showA();
        openFile();
        ctrl.triggerItem(ctrl.currentMenuItems[2], false);
        compare(ctrl.cascadingOpen, true);
        compare(ctrl.cascadingParentKey, "native:13");
        tryVerify(function() { return labels(ctrl.cascadingItems) === "One,More"; }, 5000);
        ctrl.triggerItem(ctrl.cascadingItems[1], true);
        tryVerify(function() { return labels(ctrl.cascadingItems) === "Two"; }, 5000);
        compare(ctrl.cascadingTitle, "More");
        ctrl.goBackCascading();
        compare(labels(ctrl.cascadingItems), "One,More");
        ctrl.goBackCascading();
        compare(ctrl.cascadingOpen, false);
        compare(labels(ctrl.currentMenuItems), "New,-,Recent,Off");
    }

    function test_recent_files() {
        make();
        ctrl.openTopMenu(ctrl.topMenus[1], false);
        ctrl.openCascadingSubmenu(ctrl.currentMenuItems[6]);
        tryVerify(function() { return labels(ctrl.cascadingItems) === "a b.txt"; }, 5000);
        compare(ctrl.cascadingLoading, false);
        ctrl.triggerItem(ctrl.cascadingItems[0], true);
        tryLog('python ["recent-items", "10"]\npython ["open-path", "/x/a b.txt"]');
    }

    function test_search() {
        showA();
        ctrl.openTopMenu(ctrl.topMenus[2], false);
        tryCompare(ready, "count", 1, 5000);
        compare(ctrl.isHelpMenuActive, true);
        ctrl.setSearchQuery("sa");
        compare(ctrl.searchLoading, true);
        ctrl.setSearchQuery("save");
        tryVerify(function() { return labels(ctrl.searchResults) === "Save"; }, 5000);
        compare(ctrl.searchResults[0].subtitle, "File");
        compare(ctrl.searchLoading, false);
        verify(log().indexOf('"sa"') === -1, "asked before the pause");
        ctrl.setSearchQuery("");
        compare(ctrl.searchResults.length, 0);
    }

    function test_click() {
        showA();
        openFile();
        ctrl.triggerItem(ctrl.currentMenuItems[3], false);
        compare(closed.count, 0);
        ctrl.triggerItem(ctrl.currentMenuItems[0], false);
        compare(closed.count, 1);
        tryVerify(function() { return log().indexOf('["trigger", ":1.5", "/a", "11"]') !== -1; }, 5000);
        wait(300);
        compare(log().split('"trigger"').length - 1, 1);
    }

    function test_shortcut_style() {
        showA();
        openFile();
        ctrl.shortcutStyle = 1;
        compare(ctrl.currentMenuItems[0].shortcut, "⌃⇧N");
        ctrl.shortcutStyle = 0;
        compare(ctrl.currentMenuItems[0].shortcut, "Ctrl+Shift+N");
    }

    function test_turned_off() {
        showA();
        ctrl.enabled = false;
        compare(ctrl.topMenus.length, 0);
        compare(ctrl.isNativeMenu, false);
        ctrl.enabled = true;
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Edit,Help"; }, 5000);
    }

    // With a view to hold, the bridge stays and answers over HTTP.
    function test_answers_over_http() {
        make({ registerAppMenuView: true });
        tryVerify(function() { return holders() === 1; }, 5000);
        wait(1500);
        tracker.show("a", ":1.5", "/a");
        tryVerify(function() { return labels(ctrl.topMenus) === "File,Edit,Help"; }, 5000);
        verify(log().indexOf('http ["toplevel", ":1.5", "/a"]') !== -1, log());
        verify(log().indexOf('python ["toplevel"') === -1, log());
        openFile();
        ctrl.setSearchQuery("save");
        tryVerify(function() { return log().indexOf('http ["search", ":1.5", "/a", "save", "12"]') !== -1; }, 5000);
        ctrl.registerAppMenuView = false;
        tryVerify(function() { return holders() === 0; }, 5000);
    }
}
