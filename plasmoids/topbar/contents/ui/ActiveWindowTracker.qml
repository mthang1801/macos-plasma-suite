import QtQuick
import org.kde.taskmanager as TaskManager

Item {
    id: tracker

    visible: false

    property bool freezeUpdates: false
    property string fallbackLabel: "Desktop"
    property bool filterByScreen: true
    property rect screenGeometry: Qt.rect(0, 0, 0, 0)
    property bool keepLastScreenWindow: true

    property bool hasActiveWindow: false
    property bool isWindowActive: false
    property string appName: "Desktop"
    property string windowTitle: ""
    property string appId: ""
    property var appIcon: ""
    property bool isMaximized: false
    property bool isMinimized: false
    property bool isKeepAbove: false
    property bool isClosable: false
    property bool isMaximizable: false
    property bool isMinimizable: false
    property bool canLaunchNewInstance: false
    property string menuServiceName: ""
    property string menuObjectPath: ""
    readonly property bool hasNativeAppMenu: hasActiveWindow && menuServiceName.length > 0 && menuObjectPath.length > 0
    property string launcherUrl: ""
    property bool isFullScreen: false
    property bool isFullScreenable: false
    property bool isOnAllVirtualDesktops: false
    property bool isVirtualDesktopsChangeable: false
    property var sameAppWindows: []
    property bool hasOtherVisibleWindows: false
    property bool hasMinimizedWindows: false

    property var targetIndex: null
    property var targetWinIdList: null
    property var lastScreenWinIdList: null

    readonly property int roleDisplay: Qt.DisplayRole !== undefined ? Qt.DisplayRole : 0
    readonly property int roleDecoration: Qt.DecorationRole !== undefined ? Qt.DecorationRole : 1

    TaskManager.VirtualDesktopInfo {
        id: virtualDesktopInfo
    }

    TaskManager.ActivityInfo {
        id: activityInfo
    }

    TaskManager.TasksModel {
        id: tasksModel
        sortMode: TaskManager.TasksModel.SortLastActivated
        groupMode: TaskManager.TasksModel.GroupDisabled
        filterByVirtualDesktop: true
        filterByActivity: true
        filterByScreen: tracker.filterByScreen && tracker.screenGeometry.width > 0 && tracker.screenGeometry.height > 0
        screenGeometry: tracker.screenGeometry
        virtualDesktop: virtualDesktopInfo.currentDesktop
        activity: activityInfo.currentActivity

        onActiveTaskChanged: tracker.refresh(false)
        onDataChanged: tracker.refresh(false)
        onRowsInserted: tracker.refresh(false)
        onRowsRemoved: tracker.refresh(false)
        onModelReset: tracker.refresh(false)
    }

    onFreezeUpdatesChanged: {
        if (!freezeUpdates) {
            refresh(true);
        }
    }

    onFilterByScreenChanged: refresh(true)
    onScreenGeometryChanged: refresh(true)
    onKeepLastScreenWindowChanged: refresh(true)

    onFallbackLabelChanged: {
        if (!hasActiveWindow) {
            appName = fallbackLabel;
        }
    }

    Component.onCompleted: refresh(true)

    function isShellWindow(rawAppId, rawAppName) {
        const idStr = String(rawAppId || "").toLowerCase();
        const nameStr = String(rawAppName || "").toLowerCase();
        return idStr === "org.kde.plasmashell"
            || idStr === "plasmashell"
            || idStr === "org.kde.krunner"
            || nameStr === "plasma"
            || nameStr === "plasmashell";
    }

    function prettyAppName(rawAppName, genericName, rawAppId, displayTitle) {
        const nameTrimmed = String(rawAppName || "").trim();
        if (nameTrimmed.length > 0) {
            return nameTrimmed;
        }
        const genericTrimmed = String(genericName || "").trim();
        if (genericTrimmed.length > 0) {
            return genericTrimmed;
        }
        let idStr = String(rawAppId || "").trim();
        if (idStr.length > 0) {
            idStr = idStr.replace(/\.desktop$/i, "");
            const parts = idStr.split(".");
            const tail = parts[parts.length - 1];
            if (tail && tail.length > 0) {
                return tail.charAt(0).toUpperCase() + tail.slice(1);
            }
            return idStr;
        }
        const titleTrimmed = String(displayTitle || "").trim();
        if (titleTrimmed.length > 0) {
            return titleTrimmed;
        }
        return tracker.fallbackLabel;
    }

    function winIdListsMatch(a, b) {
        if (!a || !b || a.length === 0 || b.length === 0) {
            return false;
        }
        const firstA = String(a[0]);
        for (let i = 0; i < b.length; ++i) {
            if (String(b[i]) === firstA) {
                return true;
            }
        }
        return false;
    }

    function isIndexValidWindow(idx) {
        if (!idx || !idx.valid) {
            return false;
        }
        const isWin = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsWindow) === true;
        if (!isWin) {
            return false;
        }
        const rawId = tasksModel.data(idx, TaskManager.AbstractTasksModel.AppId);
        const rawName = tasksModel.data(idx, TaskManager.AbstractTasksModel.AppName);
        return !isShellWindow(rawId, rawName);
    }

    function findRowByWinIds(winIds) {
        if (!winIds || winIds.length === 0) {
            return null;
        }
        const count = tasksModel.rowCount();
        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            const rowWinIds = tasksModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
            if (winIdListsMatch(winIds, rowWinIds)) {
                return idx;
            }
        }
        return null;
    }

    function findActiveRow() {
        const count = tasksModel.rowCount();
        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.IsActive) === true) {
                return idx;
            }
        }
        return null;
    }

    function toTimestampMs(val) {
        if (val === undefined || val === null) {
            return -1;
        }
        if (val instanceof Date) {
            const ms = val.getTime();
            return isNaN(ms) ? -1 : ms;
        }
        if (typeof val === "number") {
            return isNaN(val) ? -1 : val;
        }
        const parsed = Date.parse(String(val));
        return isNaN(parsed) ? -1 : parsed;
    }

    function findTopVisibleRow() {
        const count = tasksModel.rowCount();
        let bestIdx = null;
        let bestTs = -1;
        let bestStack = -1;
        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true) {
                continue;
            }
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.SkipTaskbar) === true) {
                continue;
            }
            const ts = toTimestampMs(tasksModel.data(idx, TaskManager.AbstractTasksModel.LastActivated));
            const rawStack = Number(tasksModel.data(idx, TaskManager.AbstractTasksModel.StackingOrder));
            const stack = isNaN(rawStack) ? -1 : rawStack;
            if (bestIdx === null || ts > bestTs || (ts === bestTs && stack > bestStack)) {
                bestIdx = idx;
                bestTs = ts;
                bestStack = stack;
            }
        }
        return bestIdx;
    }

    function resolveTargetIndex() {
        if (targetWinIdList) {
            const matched = findRowByWinIds(targetWinIdList);
            if (matched) {
                targetIndex = matched;
                return matched;
            }
            return null;
        }
        if (isIndexValidWindow(targetIndex)) {
            return targetIndex;
        }
        const activeRow = findActiveRow();
        if (activeRow) {
            return activeRow;
        }
        if (!tasksModel.filterByScreen) {
            const activeIdx = tasksModel.activeTask;
            if (isIndexValidWindow(activeIdx)) {
                return activeIdx;
            }
        }
        return null;
    }

    function applyFromIndex(idx, activeFlag) {
        const rawId = tasksModel.data(idx, TaskManager.AbstractTasksModel.AppId);
        const rawName = tasksModel.data(idx, TaskManager.AbstractTasksModel.AppName);
        const genericName = tasksModel.data(idx, TaskManager.AbstractTasksModel.GenericName);
        const rawTitle = tasksModel.data(idx, roleDisplay);

        targetIndex = idx;
        targetWinIdList = tasksModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
        lastScreenWinIdList = targetWinIdList;
        hasActiveWindow = true;
        isWindowActive = activeFlag === true;
        appId = String(rawId || "");
        windowTitle = String(rawTitle || "");
        appName = prettyAppName(rawName, genericName, rawId, rawTitle);
        appIcon = tasksModel.data(idx, roleDecoration) || "application-x-executable";
        isMaximized = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMaximized) === true;
        isMinimized = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true;
        isKeepAbove = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsKeepAbove) === true;
        isClosable = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsClosable) === true;
        isMaximizable = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMaximizable) === true;
        isMinimizable = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMinimizable) === true;
        canLaunchNewInstance = tasksModel.data(idx, TaskManager.AbstractTasksModel.CanLaunchNewInstance) === true;
        menuServiceName = String(tasksModel.data(idx, TaskManager.AbstractTasksModel.ApplicationMenuServiceName) || "");
        menuObjectPath = String(tasksModel.data(idx, TaskManager.AbstractTasksModel.ApplicationMenuObjectPath) || "");
        const rawLauncherNoIcon = tasksModel.data(idx, TaskManager.AbstractTasksModel.LauncherUrlWithoutIcon);
        const rawLauncher = tasksModel.data(idx, TaskManager.AbstractTasksModel.LauncherUrl);
        launcherUrl = String(rawLauncherNoIcon || rawLauncher || "");
        isFullScreen = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsFullScreen) === true;
        isFullScreenable = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsFullScreenable) === true;
        isOnAllVirtualDesktops = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsOnAllVirtualDesktops) === true;
        isVirtualDesktopsChangeable = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsVirtualDesktopsChangeable) === true;
        refreshWindowOverview();
    }

    function sameWindowGroup(idx, currentAppId, currentWinIds) {
        if (currentAppId && currentAppId.length > 0) {
            const rowId = String(tasksModel.data(idx, TaskManager.AbstractTasksModel.AppId) || "");
            if (rowId.length > 0) {
                return rowId === currentAppId;
            }
        }
        const rowWinIds = tasksModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
        return winIdListsMatch(currentWinIds, rowWinIds);
    }

    function firstWinIdKey(idx) {
        const list = tasksModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
        return (list && list.length > 0) ? String(list[0]) : "";
    }

    function findRowByWinIdKey(winIdKey) {
        if (!winIdKey) {
            return null;
        }
        const target = String(winIdKey);
        const count = tasksModel.rowCount();
        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            const list = tasksModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
            if (list) {
                for (let i = 0; i < list.length; ++i) {
                    if (String(list[i]) === target) {
                        return idx;
                    }
                }
            }
        }
        return null;
    }

    function refreshWindowOverview() {
        const count = tasksModel.rowCount();
        const appWindows = [];
        let otherVisible = false;
        let anyMinimized = false;

        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.SkipTaskbar) === true) {
                continue;
            }
            const isMin = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true;
            if (isMin) {
                anyMinimized = true;
            }
            if (hasActiveWindow && sameWindowGroup(idx, appId, targetWinIdList)) {
                const key = firstWinIdKey(idx);
                if (key.length > 0) {
                    const disp = String(tasksModel.data(idx, roleDisplay) || "").trim();
                    appWindows.push({
                        winIdKey: key,
                        title: disp.length > 0 ? disp : appName,
                        isActive: tasksModel.data(idx, TaskManager.AbstractTasksModel.IsActive) === true,
                        isMinimized: isMin
                    });
                }
            } else if (!isMin) {
                otherVisible = true;
            }
        }

        sameAppWindows = appWindows;
        hasOtherVisibleWindows = otherVisible;
        hasMinimizedWindows = anyMinimized;
    }

    function clearActiveWindow() {
        targetIndex = null;
        targetWinIdList = null;
        lastScreenWinIdList = null;
        hasActiveWindow = false;
        isWindowActive = false;
        appId = "";
        windowTitle = "";
        appName = tracker.fallbackLabel;
        appIcon = "";
        isMaximized = false;
        isMinimized = false;
        isKeepAbove = false;
        isClosable = false;
        isMaximizable = false;
        isMinimizable = false;
        canLaunchNewInstance = false;
        menuServiceName = "";
        menuObjectPath = "";
        launcherUrl = "";
        isFullScreen = false;
        isFullScreenable = false;
        isOnAllVirtualDesktops = false;
        isVirtualDesktopsChangeable = false;
        sameAppWindows = [];
        hasOtherVisibleWindows = false;
        refreshWindowOverview();
    }

    function refresh(force) {
        if (freezeUpdates && !force) {
            // Keep cached target while interacting with panel/menu, unless its window closed or left this screen.
            if (hasActiveWindow && targetWinIdList) {
                const stillThere = findRowByWinIds(targetWinIdList);
                if (stillThere) {
                    const activeNow = tasksModel.data(stillThere, TaskManager.AbstractTasksModel.IsActive) === true;
                    applyFromIndex(stillThere, activeNow);
                } else {
                    clearActiveWindow();
                }
            }
            return;
        }

        let activeIdx = findActiveRow();
        if (!activeIdx && !tasksModel.filterByScreen) {
            const globalActive = tasksModel.activeTask;
            if (isIndexValidWindow(globalActive)) {
                activeIdx = globalActive;
            }
        }
        if (activeIdx && activeIdx.valid) {
            applyFromIndex(activeIdx, true);
            return;
        }

        if (tasksModel.filterByScreen && tracker.keepLastScreenWindow) {
            if (lastScreenWinIdList) {
                const remembered = findRowByWinIds(lastScreenWinIdList);
                if (remembered && tasksModel.data(remembered, TaskManager.AbstractTasksModel.IsMinimized) !== true) {
                    applyFromIndex(remembered, false);
                    return;
                }
            }
            const topRow = findTopVisibleRow();
            if (topRow && topRow.valid) {
                applyFromIndex(topRow, false);
                return;
            }
        }

        clearActiveWindow();
    }

    function newWindow() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestNewInstance(idx);
        }
    }

    function minimize() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestToggleMinimized(idx);
        }
    }

    function toggleMaximize() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestToggleMaximized(idx);
        }
    }

    function toggleKeepAbove() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestToggleKeepAbove(idx);
        }
    }

    function closeWindow() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestClose(idx);
        }
    }

    function toggleFullScreen() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestToggleFullScreen(idx);
        }
    }

    function toggleOnAllDesktops() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestVirtualDesktops(
                idx,
                isOnAllVirtualDesktops ? [virtualDesktopInfo.currentDesktop] : []
            );
        }
    }

    function startMove() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestMove(idx);
        }
    }

    function startResize() {
        const idx = resolveTargetIndex();
        if (idx && idx.valid) {
            tasksModel.requestResize(idx);
        }
    }

    function collectWindowKeys(filterFn) {
        const keys = [];
        const count = tasksModel.rowCount();
        for (let r = 0; r < count; ++r) {
            const idx = tasksModel.makeModelIndex(r);
            if (!isIndexValidWindow(idx)) {
                continue;
            }
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.SkipTaskbar) === true) {
                continue;
            }
            const isMin = tasksModel.data(idx, TaskManager.AbstractTasksModel.IsMinimized) === true;
            if (filterFn(idx, isMin)) {
                const k = firstWinIdKey(idx);
                if (k.length > 0) {
                    keys.push(k);
                }
            }
        }
        return keys;
    }

    function setWindowsMinimizedByKeys(keys, wantMinimized) {
        for (let i = 0; i < keys.length; ++i) {
            const targetIdx = findRowByWinIdKey(keys[i]);
            if (targetIdx && targetIdx.valid) {
                const isMin = tasksModel.data(targetIdx, TaskManager.AbstractTasksModel.IsMinimized) === true;
                if (isMin !== wantMinimized) {
                    tasksModel.requestToggleMinimized(targetIdx);
                }
            }
        }
    }

    function hideCurrentApp() {
        if (!hasActiveWindow) {
            return;
        }
        const keys = collectWindowKeys(function(idx, isMin) {
            return !isMin && sameWindowGroup(idx, appId, targetWinIdList);
        });
        setWindowsMinimizedByKeys(keys, true);
    }

    function hideOtherApps() {
        const keys = collectWindowKeys(function(idx, isMin) {
            return !isMin && (!hasActiveWindow || !sameWindowGroup(idx, appId, targetWinIdList));
        });
        setWindowsMinimizedByKeys(keys, true);
    }

    function showAllApps() {
        const keys = collectWindowKeys(function(_idx, isMin) {
            return isMin;
        });
        setWindowsMinimizedByKeys(keys, false);
    }

    function activateWindowByKey(winIdKey) {
        const targetIdx = findRowByWinIdKey(winIdKey);
        if (targetIdx && targetIdx.valid) {
            tasksModel.requestActivate(targetIdx);
        }
    }
}

