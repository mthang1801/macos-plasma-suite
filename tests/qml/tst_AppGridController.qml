import QtQuick
import QtTest

// AppGridController.qml with and without the agent's program.
DockCase {
    id: testCase
    name: "AppGridController"

    function test_app_list_is_the_same_from_both() {
        const found = [];
        for (const path of ["", program]) {
            const ctrl = create("AppGridController.qml", { program: path });
            ctrl.loadApps(true);
            compare(ctrl.loading, true);
            tryCompare(ctrl, "loaded", true, 3000);
            compare(ctrl.loading, false);
            compare(ctrl.categories.join(), "All,Media");
            compare(ctrl.filteredApps.length, 1);
            found.push(JSON.stringify(ctrl.allApps));
        }
        compare(found[0], found[1]);
        compare(log(), 'python ["list", "--refresh"]\nagent ["apps", "list", "--refresh"]');
    }

    function test_launches_with_the_program() {
        const ctrl = create("AppGridController.qml", { program: program });
        ctrl.launchApp(answers.list.apps[0]);
        tryLog('agent ["apps", "launch", "/a b/it\'s.desktop"]');
    }

    function test_launches_with_python() {
        const ctrl = create("AppGridController.qml", {});
        ctrl.launchApp(answers.list.apps[0]);
        tryLog('python ["launch", "/a b/it\'s.desktop"]');
    }

    function test_program_is_gone() {
        const ctrl = create("AppGridController.qml", { program: program + "-gone" });
        ctrl.loadApps(false);
        tryCompare(ctrl, "loaded", true, 3000);
        ctrl.launchApp(answers.list.apps[0]);
        tryLog('python ["list"]\npython ["launch", "/a b/it\'s.desktop"]');
    }

    function test_an_answer_that_cannot_be_read() {
        put("python.json", "{");
        const ctrl = create("AppGridController.qml", { program: program });
        ctrl.loadApps(false);
        tryCompare(ctrl, "loading", false, 3000);
        compare(ctrl.loaded, false);
    }
}
