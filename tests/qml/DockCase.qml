import QtQuick
import QtTest

// What the tests of the Dock's two controllers share.
HelperCase {
    uiDir: "plasmoids/dock/contents/ui/"
    controlDir: "/tmp/macosglass-test-dock"
    answers: ({
        status: { ok: true, action: "status", count: 5, empty: false },
        empty: { ok: true, action: "empty", count: 0, empty: true },
        open: { ok: true, action: "open", appId: "org.kde.dolphin", pid: 42, windowTitle: "T", openedInExisting: true },
        "open-folder": { ok: true, action: "open-folder", appId: "x", pid: 0, windowTitle: "", openedInExisting: false },
        "default-launchers": { ok: true, action: "default-launchers", launchers: ["applications:a.desktop"] },
        list: { action: "list", cached: false, categories: ["All", "Media"], apps: [
            { id: "a.desktop", name: "Ä 'q'", category: "Media", searchText: "ä 'q'", desktopPath: "/a b/it's.desktop" }] },
        launch: { action: "launch", ok: true, id: "a.desktop", method: "exec" }
    })
}
