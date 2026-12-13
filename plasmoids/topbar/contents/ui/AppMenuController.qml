import QtQuick
import org.kde.plasma.plasma5support as Plasma5Support

Item {
    id: controller

    visible: false

    required property var tracker
    property bool enabled: true
    property bool fallbackEnabled: true
    property bool showFallbackNotice: true
    property int maxTopMenus: 8

    property bool isNativeMenu: false
    property var topMenus: []
    property string activeMenuKey: ""
    property string currentMenuTitle: ""
    property var currentMenuItems: []
    property var submenuStack: []
    property bool loadingMenu: false

    property int reqSeq: 0
    property int activeToplevelSeq: 0
    property int activeSubmenuSeq: 0
    property var pendingCommands: ({})
    property var desktopMetaCache: ({})
    property string currentDesktopFile: ""
    property string currentDesktopComment: ""
    property var currentDesktopActions: []
    property string lastSyncKey: ""

    signal closeRequested()
    signal runCommandRequested(string command)
    signal openAboutRequested()

    readonly property string bridgePath: decodeURIComponent(
        Qt.resolvedUrl("../code/appmenu_bridge.py").toString().replace(/^file:\/\//, "")
    )

    Plasma5Support.DataSource {
        id: bridgeEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const meta = controller.pendingCommands[sourceName];
            if (meta) {
                delete controller.pendingCommands[sourceName];
            }
            disconnectSource(sourceName);

            if (!meta) {
                return;
            }

            let parsed = null;
            const rawOut = String(data.stdout || "").trim();
            if (rawOut.length > 0) {
                try {
                    parsed = JSON.parse(rawOut);
                } catch (e) {
                    parsed = null;
                }
            }

            controller.handleBridgeReply(meta, parsed);
        }
    }

    function shQuote(val) {
        return "'" + String(val === undefined || val === null ? "" : val).replace(/'/g, "'\\''") + "'";
    }

    function runBridge(args, meta) {
        const seq = ++controller.reqSeq;
        meta.seq = seq;
        let cmd = "python3 " + shQuote(bridgePath);
        for (let i = 0; i < args.length; ++i) {
            cmd += " " + shQuote(args[i]);
        }
        cmd += " #req=" + seq;
        pendingCommands[cmd] = meta;
        bridgeEngine.connectSource(cmd);
        return seq;
    }

    function currentDesktopRef() {
        return tracker.launcherUrl.length > 0 ? tracker.launcherUrl : tracker.appId;
    }

    function applyDesktopMeta(parsed) {
        if (!parsed || !parsed.ok) {
            currentDesktopFile = "";
            currentDesktopComment = "";
            currentDesktopActions = [];
            return;
        }
        currentDesktopFile = String(parsed.desktopFile || "");
        currentDesktopComment = String(parsed.comment || "");
        currentDesktopActions = Array.isArray(parsed.actions) ? parsed.actions : [];
        if (activeMenuKey.indexOf("fb:") === 0) {
            rebuildFallbackMenu(activeMenuKey);
        }
    }

    function ensureDesktopActionsLoaded() {
        const ref = currentDesktopRef();
        if (!ref) {
            currentDesktopFile = "";
            currentDesktopComment = "";
            currentDesktopActions = [];
            return;
        }
        if (desktopMetaCache[ref] !== undefined) {
            applyDesktopMeta(desktopMetaCache[ref]);
            return;
        }
        currentDesktopFile = "";
        currentDesktopComment = "";
        currentDesktopActions = [];
        runBridge(["desktop-actions", ref], {
            kind: "desktop-actions",
            ref: ref
        });
    }

    function handleBridgeReply(meta, parsed) {
        if (meta.kind === "toplevel") {
            if (meta.seq !== activeToplevelSeq
                    || meta.service !== tracker.menuServiceName
                    || meta.path !== tracker.menuObjectPath) {
                return;
            }
            if (parsed && parsed.ok && Array.isArray(parsed.items) && parsed.items.length > 0) {
                const limit = Math.max(1, controller.maxTopMenus);
                const limited = parsed.items.slice(0, limit);
                const menus = [];
                for (let i = 0; i < limited.length; ++i) {
                    const it = limited[i];
                    menus.push({
                        key: "native:" + it.id,
                        id: it.id,
                        label: String(it.label || ""),
                        enabled: it.enabled !== false,
                        hasSubmenu: it.hasSubmenu === true,
                        kind: "native"
                    });
                }
                isNativeMenu = true;
                topMenus = menus;
            } else {
                activateFallbackMenus();
            }
            return;
        }

        if (meta.kind === "submenu") {
            if (meta.seq !== activeSubmenuSeq) {
                return;
            }
            loadingMenu = false;
            if (!parsed || !parsed.ok || !Array.isArray(parsed.items)) {
                currentMenuItems = [];
                return;
            }
            const normalized = [];
            for (let i = 0; i < parsed.items.length; ++i) {
                const it = parsed.items[i];
                if (it.type === "separator") {
                    normalized.push({ type: "separator", id: it.id });
                } else {
                    normalized.push({
                        id: it.id,
                        type: "item",
                        kind: "native",
                        label: String(it.label || ""),
                        iconName: String(it.iconName || ""),
                        shortcut: String(it.shortcut || ""),
                        enabled: it.enabled !== false,
                        checkable: it.checkable === true,
                        checked: it.checked === true,
                        hasSubmenu: it.hasSubmenu === true,
                        destructive: false
                    });
                }
            }
            currentMenuItems = normalized;
            return;
        }

        if (meta.kind === "desktop-actions") {
            desktopMetaCache[meta.ref] = parsed || { ok: false };
            if (meta.ref === currentDesktopRef() && !isNativeMenu) {
                applyDesktopMeta(desktopMetaCache[meta.ref]);
            }
        }
    }

    function activateFallbackMenus() {
        isNativeMenu = false;
        if (!fallbackEnabled || !tracker.hasActiveWindow) {
            topMenus = [];
            return;
        }
        topMenus = [
            { key: "fb:file", id: -1, label: i18n("File"), enabled: true, hasSubmenu: true, kind: "fallback-file" },
            { key: "fb:window", id: -2, label: i18n("Window"), enabled: true, hasSubmenu: true, kind: "fallback-window" },
            { key: "fb:help", id: -3, label: i18n("Help"), enabled: true, hasSubmenu: true, kind: "fallback-help" }
        ];
        ensureDesktopActionsLoaded();
    }

    function syncTopMenus(force) {
        const key = [
            enabled ? "1" : "0",
            fallbackEnabled ? "1" : "0",
            String(maxTopMenus),
            tracker.hasActiveWindow ? "1" : "0",
            tracker.appId,
            tracker.appName,
            tracker.menuServiceName,
            tracker.menuObjectPath,
            tracker.launcherUrl
        ].join("|");

        if (!force && key === lastSyncKey) {
            return;
        }
        lastSyncKey = key;

        if (!enabled || !tracker.hasActiveWindow) {
            isNativeMenu = false;
            topMenus = [];
            clearActiveMenu();
            return;
        }

        if (tracker.hasNativeAppMenu) {
            const svc = tracker.menuServiceName;
            const path = tracker.menuObjectPath;
            activeToplevelSeq = runBridge(["toplevel", svc, path], {
                kind: "toplevel",
                service: svc,
                path: path
            });
        } else {
            activateFallbackMenus();
        }
    }

    function rebuildFallbackMenu(key) {
        const items = [];
        if (key === "fb:file") {
            items.push({
                id: -101,
                type: "item",
                kind: "window-action",
                action: "newWindow",
                label: i18n("New Window"),
                iconName: "window-new-symbolic",
                shortcut: "",
                enabled: tracker.canLaunchNewInstance,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });

            if (currentDesktopActions.length > 0 && currentDesktopFile.length > 0) {
                items.push({ type: "separator", id: -102 });
                for (let i = 0; i < currentDesktopActions.length; ++i) {
                    const act = currentDesktopActions[i];
                    items.push({
                        id: -200 - i,
                        type: "item",
                        kind: "desktop-action",
                        desktopFile: currentDesktopFile,
                        actionId: act.id,
                        label: act.label,
                        iconName: act.iconName || "",
                        shortcut: "",
                        enabled: true,
                        checkable: false,
                        checked: false,
                        hasSubmenu: false,
                        destructive: false
                    });
                }
            }

            items.push({ type: "separator", id: -103 });
            items.push({
                id: -104,
                type: "item",
                kind: "window-action",
                action: "closeWindow",
                label: i18n("Quit %1", tracker.appName),
                iconName: "application-exit-symbolic",
                shortcut: "",
                enabled: tracker.isClosable,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: true
            });
        } else if (key === "fb:window") {
            items.push({
                id: -301,
                type: "item",
                kind: "window-action",
                action: "minimize",
                label: i18n("Minimize"),
                iconName: "window-minimize-symbolic",
                shortcut: "",
                enabled: tracker.isMinimizable,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -302,
                type: "item",
                kind: "window-action",
                action: "toggleMaximize",
                label: tracker.isMaximized ? i18n("Restore") : i18n("Maximize"),
                iconName: "window-maximize-symbolic",
                shortcut: "",
                enabled: tracker.isMaximizable,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -303,
                type: "item",
                kind: "window-action",
                action: "toggleFullScreen",
                label: tracker.isFullScreen ? i18n("Exit Full Screen") : i18n("Enter Full Screen"),
                iconName: "view-fullscreen-symbolic",
                shortcut: "",
                enabled: tracker.isFullScreenable,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({ type: "separator", id: -304 });
            items.push({
                id: -305,
                type: "item",
                kind: "window-action",
                action: "toggleKeepAbove",
                label: i18n("Keep Above Others"),
                iconName: "",
                shortcut: "",
                enabled: true,
                checkable: true,
                checked: tracker.isKeepAbove,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -306,
                type: "item",
                kind: "window-action",
                action: "toggleOnAllDesktops",
                label: i18n("Show on All Desktops"),
                iconName: "",
                shortcut: "",
                enabled: tracker.isVirtualDesktopsChangeable,
                checkable: true,
                checked: tracker.isOnAllVirtualDesktops,
                hasSubmenu: false,
                destructive: false
            });
            items.push({ type: "separator", id: -307 });
            items.push({
                id: -308,
                type: "item",
                kind: "window-action",
                action: "startMove",
                label: i18n("Move Window"),
                iconName: "transform-move-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -309,
                type: "item",
                kind: "window-action",
                action: "startResize",
                label: i18n("Resize Window"),
                iconName: "transform-scale-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
        } else if (key === "fb:help") {
            items.push({
                id: -401,
                type: "header",
                title: tracker.appName,
                subtitle: currentDesktopComment.length > 0 ? currentDesktopComment : tracker.appId
            });
            items.push({ type: "separator", id: -402 });
            items.push({
                id: -403,
                type: "item",
                kind: "command",
                command: "kstart plasma-systemmonitor",
                label: i18n("Force Quit / System Monitor…"),
                iconName: "utilities-system-monitor",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -404,
                type: "item",
                kind: "about",
                label: i18n("About This System"),
                iconName: "help-about-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            if (controller.showFallbackNotice) {
                items.push({ type: "separator", id: -405 });
                items.push({
                    id: -406,
                    type: "item",
                    kind: "info",
                    label: i18n("Smart Fallback (app does not export DBusMenu)"),
                    iconName: "",
                    shortcut: "",
                    enabled: false,
                    checkable: false,
                    checked: false,
                    hasSubmenu: false,
                    destructive: false
                });
            }
        }
        currentMenuItems = items;
    }

    function openTopMenu(entry) {
        if (!entry) {
            return;
        }
        activeMenuKey = entry.key;
        currentMenuTitle = entry.label;
        submenuStack = [];

        if (entry.kind === "native") {
            loadingMenu = true;
            currentMenuItems = [];
            activeSubmenuSeq = runBridge(
                ["submenu", tracker.menuServiceName, tracker.menuObjectPath, String(entry.id)],
                { kind: "submenu", parentId: entry.id }
            );
        } else {
            loadingMenu = false;
            rebuildFallbackMenu(entry.key);
        }
    }

    function enterSubmenu(item) {
        if (!item || !item.hasSubmenu) {
            return;
        }
        const nextStack = submenuStack.slice();
        nextStack.push({
            title: currentMenuTitle,
            items: currentMenuItems
        });
        submenuStack = nextStack;
        currentMenuTitle = item.label;
        loadingMenu = true;
        currentMenuItems = [];
        activeSubmenuSeq = runBridge(
            ["submenu", tracker.menuServiceName, tracker.menuObjectPath, String(item.id)],
            { kind: "submenu", parentId: item.id }
        );
    }

    function goBackSubmenu() {
        if (submenuStack.length === 0) {
            return;
        }
        const nextStack = submenuStack.slice();
        const prev = nextStack.pop();
        submenuStack = nextStack;
        loadingMenu = false;
        currentMenuTitle = prev.title;
        currentMenuItems = prev.items;
    }

    function clearActiveMenu() {
        activeMenuKey = "";
        currentMenuTitle = "";
        currentMenuItems = [];
        submenuStack = [];
        loadingMenu = false;
    }

    function triggerItem(item) {
        if (!item || item.enabled === false) {
            return;
        }
        if (item.hasSubmenu) {
            enterSubmenu(item);
            return;
        }
        if (item.kind === "native") {
            runBridge(
                ["trigger", tracker.menuServiceName, tracker.menuObjectPath, String(item.id)],
                { kind: "trigger", itemId: item.id }
            );
            closeRequested();
            return;
        }
        if (item.kind === "desktop-action") {
            runBridge(
                ["launch-action", item.desktopFile, item.actionId],
                { kind: "launch-action" }
            );
            closeRequested();
            return;
        }
        if (item.kind === "window-action") {
            if (typeof tracker[item.action] === "function") {
                tracker[item.action]();
            }
            closeRequested();
            return;
        }
        if (item.kind === "command") {
            runCommandRequested(item.command);
            closeRequested();
            return;
        }
        if (item.kind === "about") {
            openAboutRequested();
            closeRequested();
        }
    }

    onEnabledChanged: syncTopMenus(true)
    onFallbackEnabledChanged: syncTopMenus(true)
    onShowFallbackNoticeChanged: {
        if (activeMenuKey === "fb:help") {
            rebuildFallbackMenu("fb:help");
        }
    }
    onMaxTopMenusChanged: syncTopMenus(true)

    Connections {
        target: controller.tracker

        function onHasActiveWindowChanged() { controller.syncTopMenus(false); }
        function onAppIdChanged() { controller.syncTopMenus(false); }
        function onMenuServiceNameChanged() { controller.syncTopMenus(false); }
        function onMenuObjectPathChanged() { controller.syncTopMenus(false); }
        function onLauncherUrlChanged() { controller.syncTopMenus(false); }

        function onIsMaximizedChanged() {
            if (controller.activeMenuKey.indexOf("fb:") === 0) controller.rebuildFallbackMenu(controller.activeMenuKey);
        }
        function onIsFullScreenChanged() {
            if (controller.activeMenuKey.indexOf("fb:") === 0) controller.rebuildFallbackMenu(controller.activeMenuKey);
        }
        function onIsKeepAboveChanged() {
            if (controller.activeMenuKey.indexOf("fb:") === 0) controller.rebuildFallbackMenu(controller.activeMenuKey);
        }
        function onIsOnAllVirtualDesktopsChanged() {
            if (controller.activeMenuKey.indexOf("fb:") === 0) controller.rebuildFallbackMenu(controller.activeMenuKey);
        }
    }

    Component.onCompleted: syncTopMenus(true)
}

