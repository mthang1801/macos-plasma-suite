import QtQuick

// Stands in for ActiveWindowTracker.qml.
QtObject {
    property bool hasActiveWindow: false
    property string appId: ""
    property string appName: "Desktop"
    property string menuServiceName: ""
    property string menuObjectPath: ""
    readonly property bool hasNativeAppMenu: hasActiveWindow && menuServiceName.length > 0 && menuObjectPath.length > 0
    property string launcherUrl: ""
    property bool canLaunchNewInstance: true
    property bool hasMinimizedWindows: false
    property bool isClosable: true
    property bool isFullScreen: false
    property bool isFullScreenable: true
    property bool isKeepAbove: false
    property bool isMaximizable: true
    property bool isMaximized: false
    property bool isMinimizable: true
    property bool isOnAllVirtualDesktops: false
    property bool isVirtualDesktopsChangeable: true
    property var sameAppWindows: []
    property var done: []

    function activateWindowByKey(key) { done.push("activate " + key); }
    function newWindow() { done.push("newWindow"); }

    // A window of the application with that menu; without a service one that has none. In the order of the
    // real tracker.
    function show(app, service, path) {
        hasActiveWindow = true;
        appId = app;
        appName = app;
        menuServiceName = service || "";
        menuObjectPath = path || "";
        launcherUrl = "applications:" + app + ".desktop";
    }

    function showDesktop() {
        hasActiveWindow = false;
        appId = "";
        appName = "Desktop";
        menuServiceName = "";
        menuObjectPath = "";
        launcherUrl = "";
    }
}
