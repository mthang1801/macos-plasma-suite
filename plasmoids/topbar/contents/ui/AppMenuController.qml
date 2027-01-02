import QtQuick

// The menus in the bar: those of the application in front, or some of the bar's own when it has none.
// What an application answers belongs to its service and path; entries of another one do nothing.
Item {
    id: controller

    visible: false

    required property var tracker
    property bool enabled: true
    property bool registerAppMenuView: false
    readonly property bool shouldHoldAppMenuView: enabled && registerAppMenuView
    property bool fallbackEnabled: true
    property bool showFallbackNotice: true
    property bool enableDesktopMenu: true
    property int maxTopMenus: 8
    property int shortcutStyle: 0

    property bool isNativeMenu: false
    property var topMenus: []
    property var overflowMenus: []
    property string activeMenuKey: ""
    property string pendingMenuKey: ""
    property string pendingMenuTitle: ""
    property bool fetchingPrimaryMenu: false
    readonly property string highlightedMenuKey: pendingMenuKey.length > 0 ? pendingMenuKey : activeMenuKey
    property string currentMenuTitle: ""
    property var currentMenuItems: []
    property var submenuStack: []
    property bool loadingMenu: false

    // Cascading side-panel submenu state
    property bool cascadingOpen: false
    property int cascadingParentId: -1
    property string cascadingParentKey: ""
    property string cascadingTitle: ""
    property var cascadingItems: []
    property var cascadingStack: []
    property bool cascadingLoading: false
    property int activeCascadingSeq: 0

    // Help menu search state
    readonly property bool isHelpMenuActive: activeMenuKey === "fb:help"
        || activeMenuKey === "desk:help"
        || (currentMenuTitle.trim().toLowerCase() === "help" && activeMenuKey !== "" && activeMenuKey !== "native:overflow")
        || currentMenuTitle.trim().toLowerCase() === "trợ giúp"
    property string searchQuery: ""
    property var searchResults: []
    property bool searchLoading: false
    property int activeSearchSeq: 0

    // Discovered native app Preferences/Settings item & recent files
    property var nativeSettingsItem: null
    property var recentItems: []

    property int reqSeq: 0
    property int activeToplevelSeq: 0
    property int activeSubmenuSeq: 0
    property int activeFindSettingsSeq: 0
    property var desktopMetaCache: ({})
    property string currentDesktopFile: ""
    property string currentDesktopComment: ""
    property var currentDesktopActions: []
    property string lastSyncKey: ""
    property string lastWindowTargetKey: ""
    property int toplevelRetryCount: 0

    signal closeRequested()
    signal runCommandRequested(string command)
    signal openAboutRequested()
    signal openSettingsRequested()
    signal primaryMenuReady(string menuKey)

    MenuBridge {
        id: bridge
        hold: controller.shouldHoldAppMenuView
    }

    Timer {
        id: loadingDelayTimer
        interval: 110
        repeat: false
        onTriggered: {
            if (controller.pendingMenuKey.length > 0) {
                controller.activeMenuKey = controller.pendingMenuKey;
                controller.currentMenuTitle = controller.pendingMenuTitle;
                controller.currentMenuItems = [];
            }
            controller.loadingMenu = true;
        }
    }

    Timer {
        id: cascadingDelayTimer
        interval: 120
        repeat: false
        onTriggered: controller.cascadingLoading = true
    }

    Timer {
        id: searchDebounceTimer
        interval: 110
        repeat: false
        onTriggered: controller.dispatchHelpSearch()
    }

    Timer {
        id: toplevelRetryTimer
        interval: 250
        repeat: false
        onTriggered: {
            if (controller.enabled && controller.hasNativeMenu()) {
                controller.fetchNativeTopMenus();
            }
        }
    }

    function formatDisplayShortcut(rawShortcut) {
        const s = String(rawShortcut || "").trim();
        if (s.length === 0 || controller.shortcutStyle !== 1) {
            return s;
        }
        const tokens = s.split("+");
        const glyphMap = {
            "Ctrl": "⌃",
            "Control": "⌃",
            "Shift": "⇧",
            "Alt": "⌥",
            "Meta": "⌘",
            "Enter": "↩",
            "Return": "↩",
            "Backspace": "⌫",
            "Del": "⌦",
            "Delete": "⌦",
            "Esc": "⎋",
            "Escape": "⎋",
            "Tab": "⇥",
            "Space": "␣"
        };
        let out = "";
        for (let i = 0; i < tokens.length; ++i) {
            const tok = tokens[i];
            if (!tok) {
                continue;
            }
            out += (glyphMap[tok] !== undefined ? glyphMap[tok] : tok);
        }
        return out;
    }

    // Not tracker.hasNativeAppMenu: in a handler of what it is made of it can still have its last value.
    function hasNativeMenu() {
        return Boolean(tracker) && tracker.hasActiveWindow
            && tracker.menuServiceName.length > 0 && tracker.menuObjectPath.length > 0;
    }

    // An entry of the bar's own, or one of the application that is in front now.
    function isCurrent(entry) {
        if (!entry) {
            return false;
        }
        return entry.service === undefined
            || (entry.service === tracker.menuServiceName && entry.path === tracker.menuObjectPath);
    }

    // The number of the request: only the last one of its kind is of interest.
    function request(kind, args, meta) {
        meta.kind = kind;
        meta.seq = ++reqSeq;
        bridge.ask(kind, args, function(answer) { controller.takeAnswer(meta, answer); });
        return meta.seq;
    }

    // About the application in front.
    function requestMenu(kind, args, meta) {
        meta.service = tracker.menuServiceName;
        meta.path = tracker.menuObjectPath;
        return request(kind, [meta.service, meta.path].concat(args), meta);
    }

    // First the popup closes, which lets the bar follow the windows again: then another one may be in front.
    function click(entry) {
        const wanted = hasNativeMenu() && isCurrent(entry);
        closeRequested();
        if (wanted) {
            request("trigger", [entry.service, entry.path, entry.id], {});
        }
    }

    function fetchNativeTopMenus() {
        if (!tracker) {
            return;
        }
        if (!hasNativeMenu()) {
            activateFallbackMenus();
            return;
        }
        activeToplevelSeq = requestMenu("toplevel", [], {});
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

    function normalizeNativeItems(rawItems, service, path) {
        const normalized = [];
        for (let i = 0; i < rawItems.length; ++i) {
            const it = rawItems[i];
            if (it.type === "separator") {
                normalized.push({ type: "separator", id: it.id });
            } else {
                const rawSc = String(it.shortcut || "");
                normalized.push({
                    id: it.id,
                    type: "item",
                    kind: "native",
                    service: service,
                    path: path,
                    label: String(it.label || ""),
                    subtitle: String(it.breadcrumb || ""),
                    iconName: String(it.iconName || ""),
                    rawShortcut: rawSc,
                    shortcut: formatDisplayShortcut(rawSc),
                    enabled: it.enabled !== false,
                    checkable: it.checkable === true,
                    checked: it.checked === true,
                    hasSubmenu: it.hasSubmenu === true,
                    destructive: false
                });
            }
        }
        return normalized;
    }

    function mapRecentItemsToMenu(items) {
        const out = [];
        if (!Array.isArray(items) || items.length === 0) {
            out.push({
                id: -801,
                type: "item",
                kind: "info",
                label: i18n("No recent files"),
                subtitle: "",
                iconName: "",
                shortcut: "",
                enabled: false,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            return out;
        }
        for (let i = 0; i < items.length; ++i) {
            const r = items[i];
            out.push({
                id: -820 - i,
                type: "item",
                kind: "open-path",
                path: String(r.path || ""),
                label: String(r.label || ""),
                subtitle: String(r.subtitle || ""),
                iconName: String(r.iconName || "document-open-recent-symbolic"),
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
        }
        return out;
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
        request("actions", [ref], { ref: ref });
    }

    function takeAnswer(meta, parsed) {
        if (meta.kind === "toplevel") {
            if (meta.seq !== activeToplevelSeq
                    || meta.service !== tracker.menuServiceName
                    || meta.path !== tracker.menuObjectPath) {
                return;
            }
            if (parsed && parsed.ok && Array.isArray(parsed.items) && parsed.items.length > 0) {
                toplevelRetryCount = 0;
                toplevelRetryTimer.stop();
                const limit = Math.max(1, controller.maxTopMenus);
                const limited = parsed.items.slice(0, limit);
                overflowMenus = parsed.items.length > limit ? parsed.items.slice(limit) : [];
                const menus = [];
                for (let i = 0; i < limited.length; ++i) {
                    const it = limited[i];
                    menus.push({
                        key: "native:" + it.id,
                        id: it.id,
                        label: String(it.label || ""),
                        enabled: it.enabled !== false,
                        hasSubmenu: it.hasSubmenu === true,
                        kind: "native",
                        service: meta.service,
                        path: meta.path
                    });
                }
                if (overflowMenus.length > 0) {
                    menus.push({
                        key: "native:overflow",
                        id: -999,
                        label: "»",
                        enabled: true,
                        hasSubmenu: true,
                        kind: "overflow",
                        service: meta.service,
                        path: meta.path
                    });
                }
                isNativeMenu = true;
                topMenus = menus;
                activeFindSettingsSeq = requestMenu("find-settings", [], {});
            } else if (hasNativeMenu() && toplevelRetryCount < 2) {
                toplevelRetryCount += 1;
                toplevelRetryTimer.restart();
            } else {
                toplevelRetryCount = 0;
                toplevelRetryTimer.stop();
                activateFallbackMenus();
            }
            return;
        }

        if (meta.kind === "find-settings") {
            if (meta.seq !== activeFindSettingsSeq
                    || meta.service !== tracker.menuServiceName
                    || meta.path !== tracker.menuObjectPath) {
                return;
            }
            nativeSettingsItem = (parsed && parsed.ok && parsed.item)
                ? Object.assign({}, parsed.item, { service: meta.service, path: meta.path }) : null;
            return;
        }

        if (meta.kind === "submenu") {
            const items = (parsed && parsed.ok && Array.isArray(parsed.items))
                ? normalizeNativeItems(parsed.items, meta.service, meta.path)
                : [];
            if (meta.target === "cascading") {
                if (meta.seq !== activeCascadingSeq) {
                    return;
                }
                cascadingDelayTimer.stop();
                cascadingLoading = false;
                cascadingItems = items;
                return;
            }
            if (meta.seq !== activeSubmenuSeq) {
                return;
            }
            loadingDelayTimer.stop();
            fetchingPrimaryMenu = false;
            loadingMenu = false;
            if (meta.menuKey !== undefined) {
                activeMenuKey = String(meta.menuKey);
            }
            if (meta.menuTitle !== undefined) {
                currentMenuTitle = String(meta.menuTitle);
            }
            pendingMenuKey = "";
            pendingMenuTitle = "";
            currentMenuItems = items;
            primaryMenuReady(activeMenuKey);
            return;
        }

        if (meta.kind === "search") {
            if (meta.seq !== activeSearchSeq
                    || meta.service !== tracker.menuServiceName
                    || meta.path !== tracker.menuObjectPath) {
                return;
            }
            searchLoading = false;
            searchResults = (parsed && parsed.ok && Array.isArray(parsed.items))
                ? normalizeNativeItems(parsed.items, meta.service, meta.path)
                : [];
            return;
        }

        if (meta.kind === "recent") {
            const rawRecent = (parsed && parsed.ok && Array.isArray(parsed.items)) ? parsed.items : [];
            recentItems = rawRecent;
            if (meta.forCascading && cascadingParentKey === "recent-items") {
                cascadingDelayTimer.stop();
                cascadingLoading = false;
                cascadingItems = mapRecentItemsToMenu(rawRecent);
            }
            return;
        }

        if (meta.kind === "actions") {
            desktopMetaCache[meta.ref] = parsed || { ok: false };
            if (meta.ref === currentDesktopRef() && !isNativeMenu) {
                applyDesktopMeta(desktopMetaCache[meta.ref]);
            }
        }
    }

    function activateDesktopMenus() {
        activeToplevelSeq = 0;
        isNativeMenu = false;
        overflowMenus = [];
        nativeSettingsItem = null;
        if (!enableDesktopMenu) {
            topMenus = [];
            return;
        }
        topMenus = [
            { key: "desk:file", id: -11, label: i18n("File"), enabled: true, hasSubmenu: true, kind: "desktop-file" },
            { key: "desk:go", id: -12, label: i18n("Go"), enabled: true, hasSubmenu: true, kind: "desktop-go" },
            { key: "desk:window", id: -13, label: i18n("Window"), enabled: true, hasSubmenu: true, kind: "desktop-window" },
            { key: "desk:help", id: -14, label: i18n("Help"), enabled: true, hasSubmenu: true, kind: "desktop-help" }
        ];
    }

    function activateFallbackMenus() {
        activeToplevelSeq = 0;
        isNativeMenu = false;
        overflowMenus = [];
        nativeSettingsItem = null;
        if (!tracker || !fallbackEnabled || !tracker.hasActiveWindow) {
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

    // The tracker sets one property after the other: one question for all of them, and none about a mixture
    // of two windows.
    function syncSoon() {
        Qt.callLater(syncTopMenus, false);
    }

    function syncTopMenus(force) {
        if (!tracker) {
            return;
        }
        const targetKey = [
            tracker.hasActiveWindow ? "1" : "0",
            tracker.appId,
            tracker.menuServiceName,
            tracker.menuObjectPath
        ].join("|");
        if (targetKey !== lastWindowTargetKey) {
            lastWindowTargetKey = targetKey;
            toplevelRetryCount = 0;
            toplevelRetryTimer.stop();
            nativeSettingsItem = null;
            activeFindSettingsSeq = 0;
            if (activeMenuKey.length > 0 || cascadingOpen) {
                clearActiveMenu();
            }
        }

        const key = [
            enabled ? "1" : "0",
            fallbackEnabled ? "1" : "0",
            enableDesktopMenu ? "1" : "0",
            String(maxTopMenus),
            String(shortcutStyle),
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

        if (!enabled) {
            activeToplevelSeq = 0;
            toplevelRetryCount = 0;
            toplevelRetryTimer.stop();
            isNativeMenu = false;
            overflowMenus = [];
            nativeSettingsItem = null;
            topMenus = [];
            clearActiveMenu();
            return;
        }

        if (!tracker.hasActiveWindow) {
            toplevelRetryCount = 0;
            toplevelRetryTimer.stop();
            activateDesktopMenus();
            return;
        }

        if (hasNativeMenu()) {
            toplevelRetryCount = 0;
            toplevelRetryTimer.stop();
            fetchNativeTopMenus();
        } else {
            toplevelRetryCount = 0;
            toplevelRetryTimer.stop();
            activateFallbackMenus();
        }
    }

    function buildFallbackItems(key) {
        const items = [];
        if (key === "fb:file") {
            items.push({
                id: -101,
                type: "item",
                kind: "window-action",
                action: "newWindow",
                label: i18n("New Window"),
                subtitle: "",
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
                        subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                subtitle: "",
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
                    subtitle: "",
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
        return items;
    }

    function buildDesktopItems(key) {
        const items = [];
        if (key === "desk:file") {
            items.push({
                id: -501,
                type: "item",
                kind: "command",
                command: "kstart dolphin",
                label: i18n("New File Manager Window"),
                subtitle: "",
                iconName: "system-file-manager-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -502,
                type: "item",
                kind: "command",
                command: "kstart konsole",
                label: i18n("Open Terminal"),
                subtitle: "",
                iconName: "utilities-terminal-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({ type: "separator", id: -503 });
            items.push({
                id: -504,
                type: "item",
                kind: "settings",
                label: i18n("System Settings…"),
                subtitle: "",
                iconName: "settings-configure-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
        } else if (key === "desk:go") {
            const folders = [
                { id: -521, path: "~", label: i18n("Home"), icon: "user-home-symbolic" },
                { id: -522, path: "~/Desktop", label: i18n("Desktop"), icon: "user-desktop-symbolic" },
                { id: -523, path: "~/Documents", label: i18n("Documents"), icon: "folder-documents-symbolic" },
                { id: -524, path: "~/Downloads", label: i18n("Downloads"), icon: "folder-downloads-symbolic" },
                { id: -525, path: "~/Pictures", label: i18n("Pictures"), icon: "folder-pictures-symbolic" }
            ];
            for (let i = 0; i < folders.length; ++i) {
                const f = folders[i];
                items.push({
                    id: f.id,
                    type: "item",
                    kind: "open-path",
                    path: f.path,
                    label: f.label,
                    subtitle: "",
                    iconName: f.icon,
                    shortcut: "",
                    enabled: true,
                    checkable: false,
                    checked: false,
                    hasSubmenu: false,
                    destructive: false
                });
            }
            items.push({ type: "separator", id: -526 });
            items.push({
                id: -527,
                type: "item",
                kind: "recent-items",
                label: i18n("Recent Items"),
                subtitle: "",
                iconName: "document-open-recent-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: true,
                destructive: false
            });
        } else if (key === "desk:window") {
            items.push({
                id: -541,
                type: "item",
                kind: "window-action",
                action: "showAllApps",
                label: i18n("Show All Windows"),
                subtitle: "",
                iconName: "window-duplicate-symbolic",
                shortcut: "",
                enabled: tracker.hasMinimizedWindows,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -542,
                type: "item",
                kind: "command",
                command: "sh -c 'exec \"$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus)\" org.kde.kglobalaccel /component/kwin invokeShortcut Overview'",
                label: i18n("Mission Control / Overview"),
                subtitle: "",
                iconName: "preferences-system-windows-effect-overview-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
        } else if (key === "desk:help") {
            items.push({
                id: -561,
                type: "item",
                kind: "about",
                label: i18n("About This System"),
                subtitle: "",
                iconName: "help-about-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -562,
                type: "item",
                kind: "command",
                command: "kstart plasma-systemmonitor",
                label: i18n("System Monitor"),
                subtitle: "",
                iconName: "utilities-system-monitor",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
            items.push({
                id: -563,
                type: "item",
                kind: "settings",
                label: i18n("System Settings…"),
                subtitle: "",
                iconName: "settings-configure-symbolic",
                shortcut: "",
                enabled: true,
                checkable: false,
                checked: false,
                hasSubmenu: false,
                destructive: false
            });
        }
        return items;
    }

    function rebuildFallbackMenu(key) {
        if (key.indexOf("desk:") === 0) {
            currentMenuItems = buildDesktopItems(key);
        } else {
            currentMenuItems = buildFallbackItems(key);
        }
    }

    function openTopMenu(entry, keepPreviousWhileFetching) {
        if (!isCurrent(entry)) {
            return;
        }
        closeCascading();
        clearSearchState();
        submenuStack = [];

        if (entry.kind === "overflow") {
            pendingMenuKey = "";
            pendingMenuTitle = "";
            fetchingPrimaryMenu = false;
            activeSubmenuSeq = 0;
            loadingDelayTimer.stop();
            loadingMenu = false;
            activeMenuKey = entry.key;
            currentMenuTitle = entry.label;
            const list = [];
            for (let i = 0; i < overflowMenus.length; ++i) {
                const it = overflowMenus[i];
                list.push({
                    id: it.id,
                    type: "item",
                    kind: "native",
                    service: entry.service,
                    path: entry.path,
                    label: String(it.label || ""),
                    subtitle: "",
                    iconName: "",
                    shortcut: "",
                    enabled: it.enabled !== false,
                    checkable: false,
                    checked: false,
                    hasSubmenu: true,
                    destructive: false
                });
            }
            currentMenuItems = list;
            primaryMenuReady(activeMenuKey);
            return;
        }

        if (entry.kind === "native") {
            const keepPrev = keepPreviousWhileFetching === true && currentMenuItems.length > 0;
            pendingMenuKey = entry.key;
            pendingMenuTitle = entry.label;
            fetchingPrimaryMenu = true;
            if (!keepPrev) {
                activeMenuKey = entry.key;
                currentMenuTitle = entry.label;
                currentMenuItems = [];
            }
            loadingMenu = false;
            loadingDelayTimer.restart();
            activeSubmenuSeq = requestMenu("submenu", [entry.id],
                { target: "primary", menuKey: entry.key, menuTitle: entry.label });
        } else {
            pendingMenuKey = "";
            pendingMenuTitle = "";
            fetchingPrimaryMenu = false;
            activeSubmenuSeq = 0;
            loadingDelayTimer.stop();
            loadingMenu = false;
            activeMenuKey = entry.key;
            currentMenuTitle = entry.label;
            rebuildFallbackMenu(entry.key);
            primaryMenuReady(activeMenuKey);
        }
    }

    function enterSubmenu(item) {
        if (!isCurrent(item) || !item.hasSubmenu) {
            return;
        }
        const nextStack = submenuStack.slice();
        nextStack.push({
            title: currentMenuTitle,
            items: currentMenuItems
        });
        submenuStack = nextStack;
        pendingMenuKey = "";
        pendingMenuTitle = "";
        fetchingPrimaryMenu = true;
        currentMenuTitle = item.label;
        currentMenuItems = [];
        loadingMenu = false;
        loadingDelayTimer.restart();
        activeSubmenuSeq = requestMenu("submenu", [item.id],
            { target: "primary", menuKey: activeMenuKey, menuTitle: item.label });
    }

    function goBackSubmenu() {
        if (submenuStack.length === 0) {
            return;
        }
        activeSubmenuSeq = 0;
        loadingDelayTimer.stop();
        fetchingPrimaryMenu = false;
        pendingMenuKey = "";
        pendingMenuTitle = "";
        const nextStack = submenuStack.slice();
        const prev = nextStack.pop();
        submenuStack = nextStack;
        loadingMenu = false;
        currentMenuTitle = prev.title;
        currentMenuItems = prev.items;
    }

    function cascadingKeyForItem(item) {
        if (!item) {
            return "";
        }
        if (item.kind === "recent-items") {
            return "recent-items";
        }
        if (item.kind === "same-app-windows") {
            return "same-app-windows";
        }
        return "native:" + item.id;
    }

    function loadRecentItems(forCascading) {
        if (forCascading) {
            cascadingOpen = true;
            cascadingParentId = -888;
            cascadingParentKey = "recent-items";
            cascadingTitle = i18n("Recent Items");
            cascadingStack = [];
            if (recentItems.length > 0) {
                cascadingDelayTimer.stop();
                cascadingLoading = false;
                cascadingItems = mapRecentItemsToMenu(recentItems);
            } else {
                cascadingItems = [];
                cascadingLoading = false;
                cascadingDelayTimer.restart();
            }
        }
        request("recent", [10], { forCascading: forCascading === true });
    }

    function openCascadingSubmenu(item) {
        if (!isCurrent(item) || !item.hasSubmenu) {
            return;
        }
        const key = cascadingKeyForItem(item);
        if (cascadingOpen && cascadingParentKey === key && cascadingStack.length === 0) {
            return;
        }
        if (item.kind === "recent-items") {
            activeCascadingSeq = 0;
            loadRecentItems(true);
            return;
        }
        if (item.kind === "same-app-windows") {
            activeCascadingSeq = 0;
            cascadingDelayTimer.stop();
            cascadingLoading = false;
            cascadingOpen = true;
            cascadingParentId = -777;
            cascadingParentKey = "same-app-windows";
            cascadingTitle = item.label;
            cascadingStack = [];
            const rows = [];
            const wins = tracker.sameAppWindows || [];
            for (let i = 0; i < wins.length; ++i) {
                const w = wins[i];
                rows.push({
                    id: -700 - i,
                    type: "item",
                    kind: "activate-window",
                    winIdKey: w.winIdKey,
                    label: w.title,
                    subtitle: "",
                    iconName: w.isMinimized ? "window-minimize-symbolic" : "",
                    shortcut: "",
                    enabled: true,
                    checkable: true,
                    checked: w.isActive === true,
                    hasSubmenu: false,
                    destructive: false
                });
            }
            cascadingItems = rows;
            return;
        }
        if (item.kind !== "native") {
            return;
        }
        if (!hasNativeMenu()) {
            return;
        }
        cascadingOpen = true;
        cascadingParentId = item.id;
        cascadingParentKey = key;
        cascadingTitle = item.label;
        cascadingStack = [];
        cascadingItems = [];
        cascadingLoading = false;
        cascadingDelayTimer.restart();
        activeCascadingSeq = requestMenu("submenu", [item.id], { target: "cascading" });
    }

    function enterCascadingDeeper(item) {
        if (!isCurrent(item) || !item.hasSubmenu || item.kind !== "native") {
            return;
        }
        const nextStack = cascadingStack.slice();
        nextStack.push({
            title: cascadingTitle,
            parentId: cascadingParentId,
            items: cascadingItems
        });
        cascadingStack = nextStack;
        cascadingParentId = item.id;
        cascadingTitle = item.label;
        cascadingItems = [];
        cascadingLoading = false;
        cascadingDelayTimer.restart();
        activeCascadingSeq = requestMenu("submenu", [item.id], { target: "cascading" });
    }

    function goBackCascading() {
        activeCascadingSeq = 0;
        cascadingDelayTimer.stop();
        cascadingLoading = false;
        if (cascadingStack.length === 0) {
            closeCascading();
            return;
        }
        const nextStack = cascadingStack.slice();
        const prev = nextStack.pop();
        cascadingStack = nextStack;
        cascadingParentId = prev.parentId;
        cascadingTitle = prev.title;
        cascadingItems = prev.items;
    }

    function closeCascading() {
        activeCascadingSeq = 0;
        cascadingDelayTimer.stop();
        cascadingOpen = false;
        cascadingParentId = -1;
        cascadingParentKey = "";
        cascadingTitle = "";
        cascadingItems = [];
        cascadingStack = [];
        cascadingLoading = false;
    }

    function clearSearchState() {
        searchDebounceTimer.stop();
        activeSearchSeq = 0;
        searchQuery = "";
        searchResults = [];
        searchLoading = false;
    }

    function setSearchQuery(q) {
        const cleaned = String(q || "");
        if (cleaned === searchQuery) {
            return;
        }
        searchQuery = cleaned;
        const trimmed = cleaned.trim();
        if (trimmed.length === 0) {
            searchDebounceTimer.stop();
            activeSearchSeq = 0;
            searchResults = [];
            searchLoading = false;
            return;
        }
        if (isNativeMenu) {
            searchLoading = searchResults.length === 0;
            searchDebounceTimer.restart();
        } else {
            searchLoading = false;
            runLocalMenuSearch(trimmed);
        }
    }

    function runLocalMenuSearch(queryText) {
        const q = queryText.toLowerCase();
        const sourceSpecs = activeMenuKey.indexOf("desk:") === 0
            ? [
                { key: "desk:file", label: i18n("File") },
                { key: "desk:go", label: i18n("Go") },
                { key: "desk:window", label: i18n("Window") },
                { key: "desk:help", label: i18n("Help") }
            ]
            : [
                { key: "fb:file", label: i18n("File") },
                { key: "fb:window", label: i18n("Window") },
                { key: "fb:help", label: i18n("Help") }
            ];
        const found = [];
        for (let s = 0; s < sourceSpecs.length; ++s) {
            const spec = sourceSpecs[s];
            const rows = spec.key.indexOf("desk:") === 0
                ? buildDesktopItems(spec.key)
                : buildFallbackItems(spec.key);
            for (let i = 0; i < rows.length; ++i) {
                const it = rows[i];
                if (!it || it.type !== "item" || it.enabled === false || it.hasSubmenu) {
                    continue;
                }
                if (String(it.label || "").toLowerCase().indexOf(q) !== -1
                        || spec.label.toLowerCase().indexOf(q) !== -1) {
                    const copy = Object.assign({}, it, { subtitle: spec.label });
                    found.push(copy);
                }
            }
        }
        searchResults = found.slice(0, 12);
    }

    function dispatchHelpSearch() {
        const q = searchQuery.trim();
        if (q.length === 0 || !isNativeMenu) {
            return;
        }
        if (!hasNativeMenu()) {
            searchLoading = false;
            searchResults = [];
            return;
        }
        activeSearchSeq = requestMenu("search", [q, 12], {});
    }

    function clearActiveMenu() {
        activeSubmenuSeq = 0;
        loadingDelayTimer.stop();
        fetchingPrimaryMenu = false;
        pendingMenuKey = "";
        pendingMenuTitle = "";
        activeMenuKey = "";
        currentMenuTitle = "";
        currentMenuItems = [];
        submenuStack = [];
        loadingMenu = false;
        closeCascading();
        clearSearchState();
    }

    function triggerNativeSettings() {
        if (nativeSettingsItem && hasNativeMenu()) {
            click(nativeSettingsItem);
        }
    }

    function triggerItem(item, fromCascading) {
        if (!item || item.enabled === false) {
            return;
        }
        if (item.hasSubmenu) {
            if (fromCascading) {
                enterCascadingDeeper(item);
            } else {
                openCascadingSubmenu(item);
            }
            return;
        }
        if (item.kind === "native") {
            click(item);
            return;
        }
        if (item.kind === "open-path") {
            closeRequested();
            request("open", [item.path], {});
            return;
        }
        if (item.kind === "activate-window") {
            closeRequested();
            tracker.activateWindowByKey(item.winIdKey);
            return;
        }
        if (item.kind === "desktop-action") {
            closeRequested();
            request("launch", [item.desktopFile, item.actionId], {});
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
            return;
        }
        if (item.kind === "settings") {
            openSettingsRequested();
            closeRequested();
        }
    }

    onEnabledChanged: syncTopMenus(true)
    onTrackerChanged: syncTopMenus(true)
    onFallbackEnabledChanged: syncTopMenus(true)
    onEnableDesktopMenuChanged: syncTopMenus(true)
    onShortcutStyleChanged: {
        syncTopMenus(true);
        if (currentMenuItems.length > 0) {
            const updated = [];
            for (let i = 0; i < currentMenuItems.length; ++i) {
                const it = currentMenuItems[i];
                if (it && it.rawShortcut !== undefined) {
                    updated.push(Object.assign({}, it, { shortcut: formatDisplayShortcut(it.rawShortcut) }));
                } else {
                    updated.push(it);
                }
            }
            currentMenuItems = updated;
        }
    }
    onShowFallbackNoticeChanged: {
        if (activeMenuKey === "fb:help") {
            rebuildFallbackMenu("fb:help");
        }
    }
    onMaxTopMenusChanged: syncTopMenus(true)

    Connections {
        target: controller.tracker

        function onHasActiveWindowChanged() { controller.syncSoon(); }
        function onAppIdChanged() { controller.syncSoon(); }
        function onMenuServiceNameChanged() { controller.syncSoon(); }
        function onMenuObjectPathChanged() { controller.syncSoon(); }
        function onLauncherUrlChanged() { controller.syncSoon(); }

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
        function onHasMinimizedWindowsChanged() {
            if (controller.activeMenuKey === "desk:window") controller.rebuildFallbackMenu("desk:window");
        }
    }

    Component.onCompleted: syncTopMenus(true)
}

