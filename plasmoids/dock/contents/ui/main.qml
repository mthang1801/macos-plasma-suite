import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.taskmanager as TaskManager
import "shared" as Glass
import "DockMath.js" as DockMath

PlasmoidItem {
    id: root

    readonly property bool inPanel: Plasmoid.formFactor === PlasmaCore.Types.Horizontal
        || Plasmoid.formFactor === PlasmaCore.Types.Vertical

    property bool sandboxMode: false
    property bool syncingLaunchers: false
    property bool defaultsApplied: false
    property int firstUnpinnedIndex: -1
    property var lastGroupCycleByRow: ({})
    property double lastAppGridCloseMs: 0
    property int pinnedRevision: 0

    property Item hoveredDockItem: null
    property string hoveredTitle: ""
    property string hoveredSubtitle: ""
    property bool tooltipShown: false
    property Item pendingSwitcherItem: null
    property var pendingSwitcherInfo: null
    property var pendingFileManagerActivation: null

    property bool isDraggingTask: false
    property bool reorderAnimActive: false
    property Item draggedTaskWrapper: null
    property real dragStageX: 0
    property real dragAnchorOffsetX: 0
    property bool dragMovedAny: false

    readonly property int baseIconSize: Math.max(32, Math.min(64, Plasmoid.configuration.iconSize))
    readonly property int desiredPillHeight: baseIconSize + 16
    readonly property int effectiveIconSize: {
        if (root.inPanel && !root.popOutMode) {
            const panelThick = (panelBackdrop && panelBackdrop.panelThickness > 0)
                ? panelBackdrop.panelThickness
                : (fullRepresentationItem ? (fullRepresentationItem.panelOrPreviewHeight + 16) : (baseIconSize + 16));
            return Math.min(baseIconSize, Math.max(28, Math.floor(panelThick - 16)));
        }
        return baseIconSize;
    }
    readonly property int iconGap: Math.max(2, Math.min(14, Plasmoid.configuration.iconSpacing))
    readonly property int dividerSlotW: 10
    readonly property int slotRestWidth: effectiveIconSize + 4
    readonly property bool popOutMode: !inPanel || Plasmoid.configuration.backdropMode === 1
    readonly property real maxZoomFactor: Plasmoid.configuration.enableMagnification
        ? (Math.max(110, Math.min(165, Plasmoid.configuration.magnificationScale)) / 100.0)
        : 1.0
    readonly property bool hasRightUtility: Plasmoid.configuration.showDownloads || Plasmoid.configuration.showTrash
    readonly property int preferredShelfHeight: effectiveIconSize + 18
    readonly property bool supportsLaunchers: true

    function hasLauncher(url: url): bool {
        if (tasksModel.launcherPosition(url) !== -1) {
            return true;
        }
        const norm = DockMath.desktopPathToApplicationsUrl(url);
        if (norm.length > 0 && tasksModel.launcherPosition(norm) !== -1) {
            return true;
        }
        const cleaned = DockMath.cleanLauncherList(tasksModel.launcherList);
        return norm.length > 0 && cleaned.indexOf(norm) !== -1;
    }

    function addLauncher(url: url): void {
        if (Plasmoid.immutability === PlasmaCore.Types.SystemImmutable) {
            return;
        }
        if (hasLauncher(url)) {
            return;
        }
        if (!tasksModel.requestAddLauncher(url)) {
            const norm = DockMath.desktopPathToApplicationsUrl(url);
            if (norm.length > 0 && norm !== String(url)) {
                tasksModel.requestAddLauncher(norm);
            }
        }
    }

    function removeLauncher(url: url): void {
        if (Plasmoid.immutability === PlasmaCore.Types.SystemImmutable) {
            return;
        }
        if (!tasksModel.requestRemoveLauncher(url)) {
            const norm = DockMath.desktopPathToApplicationsUrl(url);
            if (norm.length > 0 && norm !== String(url)) {
                tasksModel.requestRemoveLauncher(norm);
            }
        }
    }

    function extractDroppableLauncherUrls(urls) {
        const out = [];
        if (!urls) {
            return out;
        }
        for (let i = 0; i < urls.length; ++i) {
            if (DockMath.isDroppableLauncherUrl(urls[i])) {
                out.push(urls[i]);
            }
        }
        return out;
    }

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "preferences-desktop-launch-feedback"

    activationTogglesExpanded: false
    preferredRepresentation: fullRepresentation

    Plasma5Support.DataSource {
        id: execEngine
        engine: "executable"
        connectedSources: []

        readonly property string sandboxCheckCmd: "sh -c 'printf \"%s\" \"${MACOS_GLASS_SANDBOX:-0}\"'"

        onNewData: function(sourceName, data) {
            if (sourceName === sandboxCheckCmd) {
                const val = String(data.stdout || "").trim();
                root.sandboxMode = (val === "1" || val.toLowerCase() === "true");
            }
            disconnectSource(sourceName);
        }

        Component.onCompleted: connectSource(sandboxCheckCmd)
    }

    function runCommand(cmd) {
        if (cmd && cmd.length > 0) {
            execEngine.connectSource(cmd);
        }
    }

    function resolveDockScreen() {
        if (fullRepresentationItem && fullRepresentationItem.Window && fullRepresentationItem.Window.window && fullRepresentationItem.Window.window.screen) {
            return fullRepresentationItem.Window.window.screen;
        }
        const screens = Qt.application.screens;
        const sg = root.screenGeometry;
        if (screens && screens.length > 0 && sg && sg.width > 0 && sg.height > 0) {
            const cx = sg.x + (sg.width / 2);
            const cy = sg.y + (sg.height / 2);
            for (let i = 0; i < screens.length; ++i) {
                const sc = screens[i];
                if (cx >= sc.virtualX && cx < (sc.virtualX + sc.width)
                        && cy >= sc.virtualY && cy < (sc.virtualY + sc.height)) {
                    return sc;
                }
            }
        }
        return null;
    }

    function toggleAppGridLauncher(fromGlobalShortcut) {
        hideTooltipNow();
        dockMenu.closeMenu();
        dockSwitcher.closeSwitcher();
        cancelSwitcherHover();

        if (Plasmoid.configuration.launcherMode === 1) {
            if (!fromGlobalShortcut) {
                runCommand(Plasmoid.configuration.launchpadCommand);
            }
            return;
        }

        if (appGridOverlay.visible) {
            appGridOverlay.closeOverlay();
            return;
        }

        if ((Date.now() - root.lastAppGridCloseMs) < 220) {
            return;
        }

        appGridCtrl.ensureFresh();
        if (fromGlobalShortcut) {
            appGridOverlay.openOnScreen(null, true);
        } else {
            appGridOverlay.openOnScreen(resolveDockScreen(), false);
        }
    }

    onExpandedChanged: function() {
        if (root.inPanel && root.expanded) {
            root.expanded = false;
        }
    }

    Connections {
        target: Plasmoid
        function onActivated() {
            root.toggleAppGridLauncher(true);
        }
    }

    AppGridController {
        id: appGridCtrl
        program: trashCtrl.program
    }

    AppGridOverlay {
        id: appGridOverlay
        appCtrl: appGridCtrl
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
        columns: Plasmoid.configuration.appGridColumns
        pinnedRevision: root.pinnedRevision
        isPinnedFn: function(launcherUrl) {
            return root.hasLauncher(launcherUrl);
        }
        onLaunchRequested: function(appEntry) {
            appGridCtrl.launchApp(appEntry);
        }
        onPinToggled: function(launcherUrl, shouldPin) {
            if (shouldPin) {
                root.addLauncher(launcherUrl);
            } else {
                root.removeLauncher(launcherUrl);
            }
        }
        onClosed: {
            root.lastAppGridCloseMs = Date.now();
        }
    }

    TrashController {
        id: trashCtrl
        onDefaultsLoadedChanged: {
            if (defaultsLoaded) {
                root.maybeSeedDefaultLaunchers();
            }
        }
        onTargetOpened: function(appId, pid, windowTitle, openedInExisting) {
            root.activateOpenedFileManager(appId, pid, windowTitle, openedInExisting);
        }
    }

    TaskManager.VirtualDesktopInfo {
        id: virtualDesktopInfo
    }

    TaskManager.ActivityInfo {
        id: activityInfo
    }

    TaskManager.TasksModel {
        id: tasksModel
        sortMode: TaskManager.TasksModel.SortManual
        groupMode: TaskManager.TasksModel.GroupApplications
        separateLaunchers: true
        launchInPlace: true
        hideActivatedLaunchers: true
        taskReorderingEnabled: true
        filterByActivity: true
        activity: activityInfo.currentActivity
        filterByVirtualDesktop: Plasmoid.configuration.onlyCurrentDesktop
        virtualDesktop: virtualDesktopInfo.currentDesktop
        filterByScreen: root.inPanel
            && Plasmoid.configuration.onlyCurrentScreen
            && root.screenGeometry.width > 0
            && root.screenGeometry.height > 0
        screenGeometry: root.screenGeometry

        onLauncherListChanged: {
            root.pinnedRevision += 1;
            root.persistLaunchersFromModel();
        }
        onCountChanged: {
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
        onRowsInserted: {
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
        onRowsRemoved: {
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
        onRowsMoved: {
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
        onModelReset: {
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
    }

    TaskManager.TasksModel {
        id: windowLookupModel
        sortMode: TaskManager.TasksModel.SortDisabled
        groupMode: TaskManager.TasksModel.GroupDisabled
        separateLaunchers: false
        filterByActivity: false
        filterByVirtualDesktop: false
        filterByScreen: false

        onRowsInserted: function(parent, first, last) {
            if (root.pendingFileManagerActivation) {
                root.tryActivatePendingFileManager(true);
            }
        }
    }

    Timer {
        id: pendingFileManagerTimer
        interval: 120
        repeat: true
        onTriggered: {
            if (!root.pendingFileManagerActivation) {
                stop();
                return;
            }
            const nextReq = Object.assign({}, root.pendingFileManagerActivation);
            nextReq.attempts = Number(nextReq.attempts || 0) + 1;
            root.pendingFileManagerActivation = nextReq;
            if (root.tryActivatePendingFileManager(false)) {
                stop();
                return;
            }
            if (nextReq.attempts >= 15) {
                root.pendingFileManagerActivation = null;
                stop();
            }
        }
    }

    Timer {
        id: reorderAnimCooldownTimer
        interval: 220
        repeat: false
        onTriggered: root.reorderAnimActive = false
    }

    Timer {
        id: publishGeomTimer
        interval: 450
        repeat: false
        onTriggered: root.publishAllTaskGeometries()
    }

    function schedulePublishGeometries() {
        publishGeomTimer.restart();
    }

    function publishAllTaskGeometries() {
        if (!fullRepresentationItem || !fullRepresentationItem.taskRepeaterRef) {
            return;
        }
        if (root.isDraggingTask
                || (fullRepresentationItem.stageHoverRef && fullRepresentationItem.stageHoverRef.hovered)
                || (fullRepresentationItem.dockRowRef && fullRepresentationItem.dockRowRef.effectivePointerActive)) {
            publishGeomTimer.restart();
            return;
        }
        const rep = fullRepresentationItem.taskRepeaterRef;
        for (let i = 0; i < rep.count; ++i) {
            const wrapper = rep.itemAt(i);
            if (wrapper && wrapper.publishGeometry) {
                wrapper.publishGeometry();
            }
        }
    }

    function findActiveChildIndex(row, childCount) {
        for (let c = 0; c < childCount; ++c) {
            const idx = tasksModel.makeModelIndex(row, c);
            if (tasksModel.data(idx, TaskManager.AbstractTasksModel.IsActive) === true) {
                return c;
            }
        }
        const activeIdx = tasksModel.activeTask;
        if (activeIdx && activeIdx.valid) {
            const parentIdx = tasksModel.makeModelIndex(row);
            if (activeIdx.parent === parentIdx && activeIdx.row >= 0 && activeIdx.row < childCount) {
                return activeIdx.row;
            }
        }
        return -1;
    }

    function findMostRecentChildIndex(row, childCount) {
        let bestChild = -1;
        let bestTime = -1;
        for (let c = 0; c < childCount; ++c) {
            const idx = tasksModel.makeModelIndex(row, c);
            const ts = tasksModel.data(idx, TaskManager.AbstractTasksModel.LastActivated);
            const ms = (ts instanceof Date) ? ts.getTime() : Number(ts || 0);
            if (ms > bestTime) {
                bestTime = ms;
                bestChild = c;
            }
        }
        if (bestChild >= 0) {
            return bestChild;
        }
        const prev = lastGroupCycleByRow[String(row)];
        if (prev !== undefined && Number(prev) >= 0 && Number(prev) < childCount) {
            return Number(prev);
        }
        return 0;
    }

    function cycleGroupWindow(row, childCount, delta) {
        if (childCount <= 0) {
            return;
        }
        const activeChild = findActiveChildIndex(row, childCount);
        let targetChild = 0;
        if (activeChild >= 0) {
            targetChild = (activeChild + delta + childCount) % childCount;
        } else {
            const prev = lastGroupCycleByRow[String(row)];
            if (prev !== undefined && Number(prev) >= 0 && Number(prev) < childCount) {
                targetChild = (Number(prev) + delta + childCount) % childCount;
            } else {
                targetChild = 0;
            }
        }
        const nextMap = Object.assign({}, lastGroupCycleByRow);
        nextMap[String(row)] = targetChild;
        lastGroupCycleByRow = nextMap;
        tasksModel.requestActivate(tasksModel.makeModelIndex(row, targetChild));
    }

    function activateOrCycleGroup(row, childCount, delta) {
        if (childCount <= 0) {
            return;
        }
        const activeChild = findActiveChildIndex(row, childCount);
        const targetChild = (activeChild >= 0)
            ? ((activeChild + delta + childCount) % childCount)
            : findMostRecentChildIndex(row, childCount);
        const nextMap = Object.assign({}, lastGroupCycleByRow);
        nextMap[String(row)] = targetChild;
        lastGroupCycleByRow = nextMap;
        tasksModel.requestActivate(tasksModel.makeModelIndex(row, targetChild));
    }

    function normalizeAppId(raw) {
        let s = String(raw || "").trim().toLowerCase();
        if (s.length === 0) {
            return "";
        }
        if (s.indexOf("applications:") === 0) {
            s = s.slice("applications:".length);
        }
        const slashIdx = s.lastIndexOf("/");
        if (slashIdx >= 0) {
            s = s.slice(slashIdx + 1);
        }
        if (s.endsWith(".desktop")) {
            s = s.slice(0, -".desktop".length);
        }
        return s;
    }

    function appIdsMatch(candidate, target) {
        if (!candidate || !target) {
            return false;
        }
        return candidate === target
            || target.endsWith("." + candidate)
            || candidate.endsWith("." + target);
    }

    function windowLookupKey(idx) {
        const winIds = windowLookupModel.data(idx, TaskManager.AbstractTasksModel.WinIdList);
        const rowPid = Number(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppPid) || 0);
        return String(winIds || "") + "|" + (isNaN(rowPid) ? 0 : rowPid);
    }

    function snapshotMatchingWindowKeys(appId) {
        const target = normalizeAppId(appId);
        const keys = {};
        if (target.length === 0) {
            return keys;
        }
        for (let r = 0; r < windowLookupModel.count; ++r) {
            const idx = windowLookupModel.makeModelIndex(r);
            if (windowLookupModel.data(idx, TaskManager.AbstractTasksModel.IsWindow) !== true) {
                continue;
            }
            const rowAppId = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppId));
            const rowLauncher = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.LauncherUrlWithoutIcon));
            if (appIdsMatch(rowAppId, target) || appIdsMatch(rowLauncher, target)) {
                keys[windowLookupKey(idx)] = true;
            }
        }
        return keys;
    }

    function findBestWindowRowForFileManager(appId, pid, windowTitle, excludeKeys, requirePid) {
        const targetAppId = normalizeAppId(appId);
        const targetPid = Number(pid || 0);
        const targetTitle = String(windowTitle || "").trim().toLowerCase();
        let bestRow = -1;
        let bestScore = -1;
        let bestTime = -1;

        for (let r = 0; r < windowLookupModel.count; ++r) {
            const idx = windowLookupModel.makeModelIndex(r);
            if (windowLookupModel.data(idx, TaskManager.AbstractTasksModel.IsWindow) !== true) {
                continue;
            }
            if (excludeKeys && excludeKeys[windowLookupKey(idx)] === true) {
                continue;
            }

            const rowPid = Number(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppPid) || 0);
            const pidMatches = (targetPid > 0 && rowPid === targetPid);
            if (requirePid && targetPid > 0 && !pidMatches) {
                continue;
            }

            const rowAppId = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppId));
            const rowLauncher = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.LauncherUrlWithoutIcon));
            const appMatches = targetAppId.length > 0
                && (appIdsMatch(rowAppId, targetAppId) || appIdsMatch(rowLauncher, targetAppId));

            if (!pidMatches && !appMatches) {
                continue;
            }

            let score = 0;
            if (pidMatches) {
                score += 100;
            }
            if (appMatches) {
                score += 20;
            }

            if (targetTitle.length > 0) {
                const rowTitle = String(windowLookupModel.data(idx, Qt.DisplayRole) || "").trim().toLowerCase();
                if (rowTitle.length > 0) {
                    if (rowTitle === targetTitle
                            || rowTitle.indexOf(targetTitle + " ") === 0
                            || rowTitle.indexOf(targetTitle + " —") === 0
                            || rowTitle.indexOf(targetTitle + " -") === 0) {
                        score += 50;
                    } else if (rowTitle.indexOf(targetTitle) !== -1 || targetTitle.indexOf(rowTitle) !== -1) {
                        score += 30;
                    }
                }
            }

            if (windowLookupModel.data(idx, TaskManager.AbstractTasksModel.IsDemandingAttention) === true) {
                score += 15;
            }

            const ts = windowLookupModel.data(idx, TaskManager.AbstractTasksModel.LastActivated);
            const lastActivated = (ts instanceof Date) ? ts.getTime() : Number(ts || 0);

            if (score > bestScore || (score === bestScore && lastActivated > bestTime)) {
                bestScore = score;
                bestTime = lastActivated;
                bestRow = r;
            }
        }
        return bestRow;
    }

    function activateOpenedFileManager(appId, pid, windowTitle, openedInExisting) {
        const normalizedPid = Number(pid || 0);
        const isExisting = openedInExisting === true;
        pendingFileManagerActivation = {
            appId: String(appId || ""),
            pid: isNaN(normalizedPid) ? 0 : normalizedPid,
            windowTitle: String(windowTitle || ""),
            openedInExisting: isExisting,
            baselineKeys: isExisting ? null : snapshotMatchingWindowKeys(appId),
            attempts: 0
        };
        if (tryActivatePendingFileManager(false)) {
            pendingFileManagerTimer.stop();
        } else {
            pendingFileManagerTimer.restart();
        }
    }

    function tryActivatePendingFileManager(fromInsert) {
        const req = pendingFileManagerActivation;
        if (!req) {
            return false;
        }
        let row = -1;
        if (req.openedInExisting) {
            row = findBestWindowRowForFileManager(req.appId, req.pid, req.windowTitle, null, false);
        } else if (req.pid > 0) {
            row = findBestWindowRowForFileManager(req.appId, req.pid, req.windowTitle, null, true);
        } else {
            row = findBestWindowRowForFileManager(req.appId, 0, req.windowTitle, req.baselineKeys, false);
            if (row < 0 && !fromInsert && Number(req.attempts || 0) >= 3) {
                row = findBestWindowRowForFileManager(req.appId, 0, req.windowTitle, null, false);
            }
        }
        if (row >= 0) {
            windowLookupModel.requestActivate(windowLookupModel.makeModelIndex(row));
            pendingFileManagerActivation = null;
            pendingFileManagerTimer.stop();
            return true;
        }
        return false;
    }

    function syncLaunchersFromConfig() {
        if (syncingLaunchers) {
            return;
        }
        const cfg = DockMath.cleanLauncherList(Plasmoid.configuration.launchers);
        if (cfg.length === 0) {
            maybeSeedDefaultLaunchers();
            return;
        }
        if (!DockMath.listsEqual(tasksModel.launcherList, cfg)) {
            syncingLaunchers = true;
            tasksModel.launcherList = cfg;
            syncingLaunchers = false;
        }
        Qt.callLater(recomputeFirstUnpinned);
    }

    function persistLaunchersFromModel() {
        if (syncingLaunchers) {
            return;
        }
        const cleaned = DockMath.cleanLauncherList(tasksModel.launcherList);
        if (!DockMath.listsEqual(Plasmoid.configuration.launchers, cleaned)) {
            syncingLaunchers = true;
            Plasmoid.configuration.launchers = cleaned;
            syncingLaunchers = false;
        }
        Qt.callLater(recomputeFirstUnpinned);
    }

    function maybeSeedDefaultLaunchers() {
        const existingCfg = DockMath.cleanLauncherList(Plasmoid.configuration.launchers);
        if (existingCfg.length > 0 || !trashCtrl.defaultsLoaded || defaultsApplied) {
            return;
        }
        const seed = DockMath.cleanLauncherList(trashCtrl.defaultLaunchers);
        if (seed.length === 0) {
            return;
        }
        defaultsApplied = true;
        syncingLaunchers = true;
        tasksModel.launcherList = seed;
        Plasmoid.configuration.launchers = seed;
        syncingLaunchers = false;
        Qt.callLater(recomputeFirstUnpinned);
    }

    function recomputeFirstUnpinned() {
        if (!fullRepresentationItem || !fullRepresentationItem.taskRepeaterRef) {
            return;
        }
        const rep = fullRepresentationItem.taskRepeaterRef;
        let seenPinned = false;
        let found = -1;
        for (let i = 0; i < rep.count; ++i) {
            const it = rep.itemAt(i);
            if (!it) {
                continue;
            }
            if (it.delegateHasLauncher) {
                seenPinned = true;
            } else if (it.delegateIsWindow && seenPinned) {
                found = i;
                break;
            }
        }
        root.firstUnpinnedIndex = found;
    }

    Connections {
        target: Plasmoid.configuration
        function onLaunchersChanged() {
            const cfg = DockMath.cleanLauncherList(Plasmoid.configuration.launchers);
            if (cfg.length === 0) {
                root.defaultsApplied = false;
                trashCtrl.fetchDefaultLaunchers();
            } else {
                root.syncLaunchersFromConfig();
            }
        }
    }

    Component.onCompleted: {
        Glass.GlassTokens.tintModeOverride = Qt.binding(function() {
            return Plasmoid.configuration.glassTintMode;
        });
        syncLaunchersFromConfig();
    }

    Glass.PanelGlassBackdrop {
        id: panelBackdrop
        anchorItem: fullRepresentationItem
        active: root.inPanel
        hidePanelBlurCompletely: Plasmoid.configuration.backdropMode === 1
        bottomAlignedHeight: (root.inPanel && Plasmoid.configuration.backdropMode === 0) ? root.desiredPillHeight : -1
        clearGlassRim: true
        customRadius: Math.max(10, Math.min(28, Plasmoid.configuration.cornerRadius))
        intensity: Plasmoid.configuration.glassIntensity
        glassOpacity: Plasmoid.configuration.glassOpacity / 100.0
        tintMode: Plasmoid.configuration.glassTintMode
    }

    Timer {
        id: tooltipShowTimer
        interval: 90
        repeat: false
        onTriggered: {
            if (root.hoveredDockItem && Plasmoid.configuration.showTooltips && !dockMenu.visible && !dockSwitcher.visible) {
                root.tooltipShown = true;
            }
        }
    }

    Timer {
        id: switcherShowTimer
        interval: 180
        repeat: false
        onTriggered: {
            if (!dockMenu.visible
                    && root.pendingSwitcherItem
                    && root.pendingSwitcherInfo
                    && root.hoveredDockItem === root.pendingSwitcherItem) {
                root.hideTooltipNow();
                dockSwitcher.openForTask(root.pendingSwitcherItem, root.pendingSwitcherInfo);
            }
        }
    }

    Timer {
        id: switcherHideTimer
        interval: 340
        repeat: false
        onTriggered: {
            if (!dockSwitcher.containsPointer && root.hoveredDockItem !== dockSwitcher.anchorItem) {
                dockSwitcher.closeSwitcher();
            }
        }
    }

    function cancelSwitcherHover() {
        switcherShowTimer.stop();
        switcherHideTimer.stop();
        pendingSwitcherItem = null;
        pendingSwitcherInfo = null;
    }

    function onItemHovered(item, title, subtitle, groupInfo) {
        if (dockMenu.visible || root.isDraggingTask) {
            return;
        }
        hoveredDockItem = item;
        hoveredTitle = String(title || "");
        hoveredSubtitle = String(subtitle || "");

        if (groupInfo && groupInfo.childCount > 1 && Plasmoid.configuration.hoverWindowSwitcher) {
            hideTooltipNow();
            switcherHideTimer.stop();
            pendingSwitcherItem = item;
            pendingSwitcherInfo = groupInfo;
            if (dockSwitcher.visible) {
                dockSwitcher.openForTask(item, groupInfo);
            } else {
                switcherShowTimer.restart();
            }
            return;
        }

        switcherShowTimer.stop();
        pendingSwitcherItem = null;
        pendingSwitcherInfo = null;
        if (dockSwitcher.visible) {
            dockSwitcher.closeSwitcher();
        }
        if (Plasmoid.configuration.showTooltips && hoveredTitle.length > 0) {
            if (tooltipShown) {
                // Move smoothly between adjacent dock icons once open
            } else {
                tooltipShowTimer.restart();
            }
        }
    }

    function onItemExited(item) {
        if (hoveredDockItem === item) {
            tooltipShowTimer.stop();
            tooltipShown = false;
            hoveredDockItem = null;
            hoveredTitle = "";
            hoveredSubtitle = "";
        }
        if (pendingSwitcherItem === item) {
            switcherShowTimer.stop();
            pendingSwitcherItem = null;
            pendingSwitcherInfo = null;
        }
        if (dockSwitcher.visible && dockSwitcher.anchorItem === item && !dockSwitcher.containsPointer) {
            switcherHideTimer.restart();
        }
        if (fullRepresentationItem && fullRepresentationItem.dockRowRef) {
            fullRepresentationItem.dockRowRef.schedulePointerClear();
        }
    }

    function hideTooltipNow() {
        tooltipShowTimer.stop();
        tooltipShown = false;
    }

    function isRowPinned(row) {
        if (row < 0 || row >= tasksModel.count) {
            return false;
        }
        const idx = tasksModel.makeModelIndex(row);
        return tasksModel.data(idx, TaskManager.AbstractTasksModel.HasLauncher) === true
            || tasksModel.data(idx, TaskManager.AbstractTasksModel.IsLauncher) === true;
    }

    function reorderRangeForRow(row) {
        const cnt = tasksModel.count;
        if (row < 0 || row >= cnt) {
            return { min: 0, max: -1 };
        }
        const pinned = isRowPinned(row);
        let minIdx = row;
        while (minIdx > 0 && isRowPinned(minIdx - 1) === pinned) {
            minIdx -= 1;
        }
        let maxIdx = row;
        while (maxIdx + 1 < cnt && isRowPinned(maxIdx + 1) === pinned) {
            maxIdx += 1;
        }
        return { min: minIdx, max: maxIdx };
    }

    function taskRestCenterInStage(row) {
        if (!fullRepresentationItem || !fullRepresentationItem.dockStageRef) {
            return 0;
        }
        const dockStageItem = fullRepresentationItem.dockStageRef;
        return ((dockStageItem.width - fullRepresentationItem.restTotalWidth) / 2.0)
            + fullRepresentationItem.taskRestCenterX(row);
    }

    function startTaskDrag(wrapper, sceneX) {
        if (!wrapper || !fullRepresentationItem || !fullRepresentationItem.dockStageRef) {
            return;
        }
        const dockStageItem = fullRepresentationItem.dockStageRef;
        const sx = dockStageItem.mapFromItem(null, sceneX, 0).x;
        if (!isFinite(sx)) {
            return;
        }
        hideTooltipNow();
        dockMenu.closeMenu();
        dockSwitcher.closeSwitcher();
        cancelSwitcherHover();
        reorderAnimCooldownTimer.stop();
        draggedTaskWrapper = wrapper;
        dragStageX = sx;
        const rawAnchor = sx - wrapper.liveCenterInStage;
        const maxAnchor = root.effectiveIconSize * 0.45;
        dragAnchorOffsetX = Math.max(-maxAnchor, Math.min(maxAnchor, rawAnchor));
        isDraggingTask = true;
        reorderAnimActive = true;
        dragMovedAny = false;
    }

    function updateTaskDrag(wrapper, sceneX) {
        if (!isDraggingTask || draggedTaskWrapper !== wrapper || !fullRepresentationItem || !fullRepresentationItem.dockStageRef) {
            return;
        }
        const dockStageItem = fullRepresentationItem.dockStageRef;
        const sx = dockStageItem.mapFromItem(null, sceneX, 0).x;
        if (!isFinite(sx)) {
            return;
        }
        const curIdx = wrapper.index;
        const range = reorderRangeForRow(curIdx);
        if (range.max < range.min) {
            dragStageX = sx;
            return;
        }
        const minStageX = taskRestCenterInStage(range.min) + dragAnchorOffsetX - 18;
        const maxStageX = taskRestCenterInStage(range.max) + dragAnchorOffsetX + 18;
        dragStageX = Math.max(minStageX, Math.min(maxStageX, sx));

        const stageOffset = (dockStageItem.width - fullRepresentationItem.restTotalWidth) / 2.0;
        const desiredCenterRestX = (dragStageX - dragAnchorOffsetX) - stageOffset;

        let targetIdx = curIdx;
        while (targetIdx < range.max) {
            const midRight = (fullRepresentationItem.taskRestCenterX(targetIdx)
                + fullRepresentationItem.taskRestCenterX(targetIdx + 1)) / 2.0;
            if (desiredCenterRestX > midRight + 5) {
                targetIdx += 1;
            } else {
                break;
            }
        }
        if (targetIdx === curIdx) {
            while (targetIdx > range.min) {
                const midLeft = (fullRepresentationItem.taskRestCenterX(targetIdx)
                    + fullRepresentationItem.taskRestCenterX(targetIdx - 1)) / 2.0;
                if (desiredCenterRestX < midLeft - 5) {
                    targetIdx -= 1;
                } else {
                    break;
                }
            }
        }
        if (targetIdx !== curIdx) {
            if (tasksModel.move(curIdx, targetIdx)) {
                dragMovedAny = true;
            }
        }
    }

    function endTaskDrag(wrapper) {
        if (!isDraggingTask || (wrapper && draggedTaskWrapper && draggedTaskWrapper !== wrapper)) {
            return;
        }
        const didMove = dragMovedAny;
        isDraggingTask = false;
        draggedTaskWrapper = null;
        dragAnchorOffsetX = 0;
        dragMovedAny = false;
        if (didMove) {
            tasksModel.syncLaunchers();
            Qt.callLater(root.recomputeFirstUnpinned);
            root.schedulePublishGeometries();
        }
        reorderAnimCooldownTimer.restart();
    }

    DockTooltip {
        id: dockTooltip
        anchorItem: root.hoveredDockItem
        titleText: root.hoveredTitle
        subtitleText: root.hoveredSubtitle
        shown: root.tooltipShown && Plasmoid.configuration.showTooltips && !dockMenu.visible && !dockSwitcher.visible
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
    }

    DockWindowSwitcher {
        id: dockSwitcher
        tasksModel: tasksModel
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
        menuOpacity: Math.max(0.28, Plasmoid.configuration.glassOpacity / 100.0)

        onContainsPointerChanged: {
            if (containsPointer) {
                switcherHideTimer.stop();
            } else if (visible && root.hoveredDockItem !== anchorItem) {
                switcherHideTimer.restart();
            }
        }
        onActivateChildRequested: function(row, childRow) {
            root.cancelSwitcherHover();
            const nextMap = Object.assign({}, root.lastGroupCycleByRow);
            nextMap[String(row)] = childRow;
            root.lastGroupCycleByRow = nextMap;
            tasksModel.requestActivate(tasksModel.makeModelIndex(row, childRow));
        }
        onCloseChildRequested: function(row, childRow) {
            tasksModel.requestClose(tasksModel.makeModelIndex(row, childRow));
        }
        onNewInstanceRequested: function(row) {
            tasksModel.requestNewInstance(tasksModel.makeModelIndex(row));
        }
        onExposeAppRequested: {
            root.runCommand("sh -c 'exec \"$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus)\" org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass'");
        }
    }

    DockMenu {
        id: dockMenu
        tasksModel: tasksModel
        glassIntensity: Plasmoid.configuration.glassIntensity
        tintMode: Plasmoid.configuration.glassTintMode
        menuOpacity: Math.max(0.28, Plasmoid.configuration.glassOpacity / 100.0)
        sandboxMode: root.sandboxMode

        onLaunchNewRequested: function(row) {
            tasksModel.requestNewInstance(tasksModel.makeModelIndex(row));
        }
        onExposeAppRequested: {
            root.runCommand("sh -c 'exec \"$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus)\" org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass'");
        }
        onToggleMinimizeRequested: function(row) {
            tasksModel.requestToggleMinimized(tasksModel.makeModelIndex(row));
        }
        onTogglePinRequested: function(url, currentlyPinned) {
            if (currentlyPinned) {
                tasksModel.requestRemoveLauncher(url);
            } else {
                tasksModel.requestAddLauncher(url);
            }
        }
        onMoveTaskRequested: function(row, targetRow) {
            const range = root.reorderRangeForRow(row);
            if (targetRow >= range.min && targetRow <= range.max && targetRow !== row) {
                root.reorderAnimActive = true;
                if (tasksModel.move(row, targetRow)) {
                    tasksModel.syncLaunchers();
                    Qt.callLater(root.recomputeFirstUnpinned);
                    root.schedulePublishGeometries();
                }
                reorderAnimCooldownTimer.restart();
            }
        }
        onCloseTaskRequested: function(row) {
            if (dockMenu.isGroupParent && dockMenu.childCount > 1) {
                for (let i = dockMenu.childCount - 1; i >= 0; --i) {
                    tasksModel.requestClose(tasksModel.makeModelIndex(row, i));
                }
            } else {
                tasksModel.requestClose(tasksModel.makeModelIndex(row));
            }
        }
        onActivateChildRequested: function(row, childRow) {
            tasksModel.requestActivate(tasksModel.makeModelIndex(row, childRow));
        }
        onCloseChildRequested: function(row, childRow) {
            tasksModel.requestClose(tasksModel.makeModelIndex(row, childRow));
        }
        onOpenTrashRequested: trashCtrl.openTrash()
        onEmptyTrashRequested: trashCtrl.emptyTrash()
        onOpenFolderRequested: function(folderKind) {
            trashCtrl.openFolder(folderKind);
        }
    }

    fullRepresentation: Item {
        id: dockRoot

        property alias taskRepeaterRef: taskRepeater
        property alias stageHoverRef: stageHover
        property alias dockRowRef: dockRow
        property alias dockStageRef: dockStage

        readonly property int previewPadX: root.inPanel ? 0 : 28
        readonly property int previewMinW: root.inPanel ? 0 : 540
        readonly property int shelfPadX: root.popOutMode ? 10 : 2
        readonly property int panelOrPreviewHeight: root.inPanel ? Math.max(40, dockRoot.height) : 148
        readonly property int topExtend: (root.inPanel && panelBackdrop.panelReady)
            ? Math.max(0, Math.round(panelBackdrop.anchorTopInPanel))
            : 0
        readonly property real targetBottomInPanel: (Plasmoid.configuration.backdropMode === 0 && panelBackdrop.glassPillBottom > 0)
            ? (panelBackdrop.glassPillBottom - 1)
            : (panelBackdrop.pillBottomY > 0 ? (panelBackdrop.pillBottomY - 1) : 0)
        readonly property int bottomExtend: (root.inPanel && panelBackdrop.panelReady && targetBottomInPanel > 0)
            ? Math.max(0, Math.round(targetBottomInPanel - (panelBackdrop.anchorTopInPanel + dockRoot.height)))
            : 0
        readonly property int stageHeight: root.inPanel
            ? Math.max(dockRoot.height, dockRoot.topExtend + dockRoot.height + dockRoot.bottomExtend)
            : 134
        readonly property int shelfHeight: root.popOutMode
            ? Math.min(root.desiredPillHeight, Math.max(40, Math.round(stageHeight * 0.72)))
            : Math.min(stageHeight, root.desiredPillHeight)

        onHeightChanged: root.schedulePublishGeometries()

        // Deterministic rest-layout dimensions so hover magnification never resizes the Wayland panel
        readonly property bool showLeadingDivider: (Plasmoid.configuration.showLaunchpad
            || Plasmoid.configuration.showLeadingSeparator)
            && Plasmoid.configuration.showSeparators
            && (tasksModel.count > 0 || root.hasRightUtility)

        readonly property real launchpadSectionWidth: (Plasmoid.configuration.showLaunchpad
                ? (root.slotRestWidth + root.iconGap)
                : 0)
            + (showLeadingDivider ? (root.dividerSlotW + root.iconGap) : 0)

        readonly property real restTotalWidth: {
            const slots = [];
            const hasTasks = tasksModel.count > 0;
            const sep = Plasmoid.configuration.showSeparators;
            if (Plasmoid.configuration.showLaunchpad) {
                slots.push(root.slotRestWidth);
            }
            if (dockRoot.showLeadingDivider) {
                slots.push(root.dividerSlotW);
            }
            for (let i = 0; i < tasksModel.count; ++i) {
                const extra = (sep && root.firstUnpinnedIndex > 0 && i === root.firstUnpinnedIndex)
                    ? (root.dividerSlotW + root.iconGap)
                    : 0;
                slots.push(root.slotRestWidth + extra);
            }
            if (root.hasRightUtility && sep && (Plasmoid.configuration.showLaunchpad || hasTasks)) {
                slots.push(root.dividerSlotW);
            }
            if (Plasmoid.configuration.showDownloads) {
                slots.push(root.slotRestWidth);
            }
            if (Plasmoid.configuration.showTrash) {
                slots.push(root.slotRestWidth);
            }
            if (slots.length === 0) {
                return 0;
            }
            let sum = (slots.length - 1) * root.iconGap;
            for (let j = 0; j < slots.length; ++j) {
                sum += slots[j];
            }
            return sum;
        }

        readonly property real achievableMaxZoom: {
            if (!Plasmoid.configuration.enableMagnification) {
                return 1.0;
            }
            const reserve = Plasmoid.configuration.enableHoverBounce ? 14 : 11;
            const maxSide = Math.max(root.effectiveIconSize, Math.floor(stageHeight - reserve));
            return Math.min(root.maxZoomFactor, maxSide / Math.max(1, root.effectiveIconSize));
        }

        readonly property real rawWaveBuffer: DockMath.maxWaveExtraWidth(
            root.effectiveIconSize,
            achievableMaxZoom,
            Plasmoid.configuration.enableMagnification
        )

        readonly property int waveBuffer: {
            if (!Plasmoid.configuration.enableMagnification || rawWaveBuffer <= 0) {
                return 0;
            }
            if (root.inPanel && !root.popOutMode) {
                const builtInPad = Math.min(10, Math.max(0, panelBackdrop.panelHorizPadding - 10));
                return Math.max(14, Math.round(rawWaveBuffer - builtInPad));
            }
            return Math.ceil(rawWaveBuffer);
        }

        function taskRestCenterX(idx) {
            const sepBefore = (Plasmoid.configuration.showSeparators
                && root.firstUnpinnedIndex > 0
                && idx >= root.firstUnpinnedIndex)
                ? (root.dividerSlotW + root.iconGap)
                : 0;
            return launchpadSectionWidth + sepBefore + (idx * (root.slotRestWidth + root.iconGap)) + (root.slotRestWidth / 2);
        }

        function rightUtilRestCenterX(utilIdx) {
            const sepBeforeUnpinned = (Plasmoid.configuration.showSeparators && root.firstUnpinnedIndex > 0)
                ? (root.dividerSlotW + root.iconGap)
                : 0;
            const sepBeforeUtils = (Plasmoid.configuration.showSeparators
                && (Plasmoid.configuration.showLaunchpad || tasksModel.count > 0))
                ? (root.dividerSlotW + root.iconGap)
                : 0;
            const tasksSpan = tasksModel.count * (root.slotRestWidth + root.iconGap);
            return launchpadSectionWidth
                + sepBeforeUnpinned
                + tasksSpan
                + sepBeforeUtils
                + (utilIdx * (root.slotRestWidth + root.iconGap))
                + (root.slotRestWidth / 2);
        }

        implicitWidth: root.inPanel
            ? dockStage.implicitWidth
            : Math.max(previewMinW, dockStage.implicitWidth + (previewPadX * 2))
        implicitHeight: root.inPanel ? (root.baseIconSize + 18) : 148

        Layout.fillWidth: false
        Layout.preferredWidth: implicitWidth
        Layout.minimumWidth: implicitWidth
        Layout.maximumWidth: implicitWidth
        Layout.fillHeight: root.inPanel

        // Tier 1 plasmawindowed preview gradient desktop backdrop
        Rectangle {
            visible: !root.inPanel
            anchors.fill: parent
            radius: 16
            gradient: Gradient {
                GradientStop { position: 0.0; color: "#0b1a36" }
                GradientStop { position: 0.55; color: "#153d7a" }
                GradientStop { position: 1.0; color: "#1f68a8" }
            }
            border.width: 1
            border.color: Qt.rgba(1, 1, 1, 0.14)
        }

        Item {
            id: dockStage
            anchors.horizontalCenter: parent.horizontalCenter
            y: root.inPanel ? -dockRoot.topExtend : Math.max(0, parent.height - height - 14)
            width: Math.max(64, dockRoot.restTotalWidth + dockRoot.waveBuffer + (dockRoot.shelfPadX * 2))
            height: dockRoot.stageHeight
            implicitWidth: width
            implicitHeight: root.popOutMode
                ? (root.preferredShelfHeight + 24)
                : root.preferredShelfHeight

            HoverHandler {
                id: stageHover
                onHoveredChanged: {
                    if (hovered) {
                        dockRow.updatePointerFromStage(point.position.x);
                    } else {
                        dockRow.schedulePointerClear();
                    }
                }
                onPointChanged: {
                    if (hovered) {
                        dockRow.updatePointerFromStage(point.position.x);
                    }
                }
            }

            DropArea {
                id: dockDropArea
                anchors.fill: parent

                onEntered: function(drag) {
                    drag.accepted = drag.hasUrls && root.extractDroppableLauncherUrls(drag.urls).length > 0;
                }

                onDropped: function(drop) {
                    if (!drop.hasUrls) {
                        drop.accepted = false;
                        return;
                    }
                    const urls = root.extractDroppableLauncherUrls(drop.urls);
                    if (urls.length === 0) {
                        drop.accepted = false;
                        return;
                    }
                    for (let i = 0; i < urls.length; ++i) {
                        root.addLauncher(urls[i]);
                    }
                    drop.accepted = true;
                }
            }

            // Inner Liquid Glass shelf (used in Mode 1 Pop-Out Capsule and Tier 1 Preview)
            Glass.GlassSurface {
                id: popOutShelf
                visible: root.popOutMode
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                width: Math.min(dockStage.width, Math.max(64, dockRow.implicitWidth + (dockRoot.shelfPadX * 2)))
                height: dockRoot.shelfHeight
                radius: Math.max(12, Math.min(28, Plasmoid.configuration.cornerRadius))
                clearGlassRim: true
                intensity: Plasmoid.configuration.glassIntensity
                fillOpacity: Math.max(0.14, Plasmoid.configuration.glassOpacity / 100.0)
                tintMode: Plasmoid.configuration.glassTintMode
                enablePointerSheen: false
                showChrome: true
            }

            Row {
                id: dockRow
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                height: dockStage.height
                spacing: root.iconGap

                move: Transition {
                    enabled: root.reorderAnimActive
                    NumberAnimation {
                        properties: "x"
                        duration: 160
                        easing.type: Easing.OutCubic
                    }
                }

                property bool pointerActive: false
                property real stagePointerX: 0

                Timer {
                    id: pointerExitTimer
                    interval: 45
                    repeat: false
                    onTriggered: {
                        if (!stageHover.hovered) {
                            dockRow.pointerActive = false;
                        }
                    }
                }

                function updatePointerFromStage(sx) {
                    pointerExitTimer.stop();
                    stagePointerX = sx;
                    pointerActive = true;
                }

                function updatePointerFromItem(item, localX) {
                    if (!item || !dockStage) {
                        return;
                    }
                    const pt = item.mapToItem(dockStage, localX, 0);
                    if (pt && isFinite(pt.x)) {
                        updatePointerFromStage(pt.x);
                    }
                }

                function schedulePointerClear() {
                    if (!stageHover.hovered) {
                        pointerExitTimer.restart();
                    }
                }

                readonly property bool effectivePointerActive: pointerActive && !dockMenu.visible && !root.isDraggingTask
                readonly property real pointerX: stagePointerX - ((dockStage.width - dockRoot.restTotalWidth) / 2.0)

                // 1. Optional Launchpad / Overview button
                DockItem {
                    id: launchpadItem
                    visible: Plasmoid.configuration.showLaunchpad
                    height: dockRow.height
                    isUtility: false
                    suppressHoverEffects: root.isDraggingTask
                    iconSource: "view-app-grid"
                    fallbackIcon: "applications-all"
                    labelText: i18n("Applications")
                    subtitleText: i18n("App Grid Launcher (Meta)")
                    baseSize: root.effectiveIconSize
                    maxZoomCap: root.maxZoomFactor
                    popOutMode: root.popOutMode
                    hoverBounceEnabled: Plasmoid.configuration.enableHoverBounce
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    showDot: false
                    targetScale: DockMath.computeScale(
                        root.slotRestWidth / 2,
                        dockRow.pointerX,
                        dockRow.effectivePointerActive,
                        root.effectiveIconSize,
                        root.maxZoomFactor,
                        Plasmoid.configuration.enableMagnification
                    )
                    onActivated: {
                        launchpadItem.playBounce();
                        root.toggleAppGridLauncher(false);
                    }
                    onPointerMoved: function(localX) { dockRow.updatePointerFromItem(launchpadItem, localX); }
                    onEnteredItem: root.onItemHovered(launchpadItem, labelText, subtitleText)
                    onExitedItem: root.onItemExited(launchpadItem)
                }

                // Hairline divider after AppGrid / Launchpad (or leading divider for external AppGrid)
                Item {
                    visible: dockRoot.showLeadingDivider
                    width: root.dividerSlotW
                    height: dockRoot.shelfHeight
                    anchors.bottom: parent.bottom

                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: Math.round(root.effectiveIconSize * 0.62)
                        radius: 0.5
                        color: Glass.GlassTokens.dividerColor(Plasmoid.configuration.glassIntensity)
                    }
                }

                // 2. Pinned Launchers + Running Applications via TasksModel
                Repeater {
                    id: taskRepeater
                    model: tasksModel

                    delegate: Item {
                        id: taskWrapper

                        required property int index
                        required property var model

                        readonly property bool delegateIsWindow: model.IsWindow === true
                        readonly property bool delegateIsLauncher: model.IsLauncher === true
                        readonly property bool delegateHasLauncher: model.HasLauncher === true
                        readonly property bool showLeadingDivider: Plasmoid.configuration.showSeparators
                            && root.firstUnpinnedIndex > 0
                            && index === root.firstUnpinnedIndex
                        readonly property bool isBeingDragged: root.isDraggingTask && root.draggedTaskWrapper === taskWrapper
                        readonly property real liveCenterInStage: dockRow.x
                            + taskWrapper.x
                            + (taskWrapper.showLeadingDivider ? (root.dividerSlotW + root.iconGap) : 0)
                            + (taskItem.width / 2.0)

                        width: taskRowLayout.implicitWidth
                        height: dockRow.height
                        z: isBeingDragged ? 100 : 0

                        onDelegateHasLauncherChanged: Qt.callLater(root.recomputeFirstUnpinned)
                        onDelegateIsWindowChanged: Qt.callLater(root.recomputeFirstUnpinned)
                        Component.onCompleted: Qt.callLater(root.recomputeFirstUnpinned)
                        Component.onDestruction: {
                            if (root.draggedTaskWrapper === taskWrapper) {
                                root.endTaskDrag(taskWrapper);
                            }
                        }

                        function publishGeometry() {
                            if (!taskItem.Window.window || !delegateIsWindow) {
                                return;
                            }
                            const topLeft = taskItem.mapToItem(null, 0, 0);
                            tasksModel.requestPublishDelegateGeometry(
                                tasksModel.makeModelIndex(index),
                                Qt.rect(Math.round(topLeft.x), Math.round(topLeft.y), Math.round(taskItem.width), Math.round(taskItem.height)),
                                taskItem
                            );
                        }

                        Row {
                            id: taskRowLayout
                            height: dockRow.height
                            spacing: root.iconGap

                            // Divider before first unpinned running window
                            Item {
                                visible: taskWrapper.showLeadingDivider
                                width: root.dividerSlotW
                                height: dockRoot.shelfHeight
                                anchors.bottom: parent.bottom

                                Rectangle {
                                    anchors.centerIn: parent
                                    width: 1
                                    height: Math.round(root.effectiveIconSize * 0.62)
                                    radius: 0.5
                                    color: Glass.GlassTokens.dividerColor(Plasmoid.configuration.glassIntensity)
                                }
                            }

                            DockItem {
                                id: taskItem
                                height: dockRow.height
                                iconSource: model.decoration || model.AppId || "application-x-executable"
                                labelText: String(model.AppName || model.display || "App")
                                subtitleText: (model.IsGroupParent === true && Number(model.ChildCount || 0) > 1)
                                    ? i18n("%1 windows", Number(model.ChildCount || 0))
                                    : (model.IsMinimized === true ? i18n("Minimized") : "")
                                baseSize: root.effectiveIconSize
                                maxZoomCap: root.maxZoomFactor
                                popOutMode: root.popOutMode
                                hoverBounceEnabled: Plasmoid.configuration.enableHoverBounce
                                glassIntensity: Plasmoid.configuration.glassIntensity
                                tintMode: Plasmoid.configuration.glassTintMode
                                reorderEnabled: tasksModel.count > 1 && Plasmoid.immutability !== PlasmaCore.Types.SystemImmutable
                                isBeingDragged: taskWrapper.isBeingDragged
                                suppressHoverEffects: root.isDraggingTask
                                dragOffsetX: taskWrapper.isBeingDragged
                                    ? ((root.dragStageX - root.dragAnchorOffsetX) - taskWrapper.liveCenterInStage)
                                    : 0
                                onReorderDragStarted: function(sceneX) { root.startTaskDrag(taskWrapper, sceneX); }
                                onReorderDragMoved: function(sceneX) { root.updateTaskDrag(taskWrapper, sceneX); }
                                onReorderDragEnded: root.endTaskDrag(taskWrapper)
                                isRunning: taskWrapper.delegateIsWindow
                                isActive: model.IsActive === true
                                isMinimized: model.IsMinimized === true
                                isDemandingAttention: model.IsDemandingAttention === true
                                windowCount: (model.IsGroupParent === true)
                                    ? Math.max(1, Number(model.ChildCount || 1))
                                    : (taskWrapper.delegateIsWindow ? 1 : 0)
                                targetScale: DockMath.computeScale(
                                    dockRoot.taskRestCenterX(taskWrapper.index),
                                    dockRow.pointerX,
                                    dockRow.effectivePointerActive,
                                    root.effectiveIconSize,
                                    root.maxZoomFactor,
                                    Plasmoid.configuration.enableMagnification
                                )

                                onActivated: {
                                    root.hideTooltipNow();
                                    dockMenu.closeMenu();
                                    const modelIdx = tasksModel.makeModelIndex(taskWrapper.index);
                                    const childCnt = Number(model.ChildCount || 0);
                                    if (model.IsGroupParent === true && childCnt > 1) {
                                        const actionMode = Plasmoid.configuration.clickGroupedAction;
                                        if (actionMode === 2) {
                                            root.cancelSwitcherHover();
                                            if (dockSwitcher.visible && dockSwitcher.taskRow === taskWrapper.index) {
                                                dockSwitcher.closeSwitcher();
                                            } else {
                                                dockSwitcher.openForTask(taskItem, {
                                                    row: taskWrapper.index,
                                                    appName: taskItem.labelText,
                                                    appIcon: taskItem.iconSource,
                                                    childCount: childCnt,
                                                    canLaunchNew: model.CanLaunchNewInstance === true
                                                });
                                            }
                                        } else if (actionMode === 1) {
                                            root.cancelSwitcherHover();
                                            dockSwitcher.closeSwitcher();
                                            root.runCommand("sh -c 'exec \"$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus)\" org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass'");
                                        } else {
                                            root.cancelSwitcherHover();
                                            dockSwitcher.closeSwitcher();
                                            root.activateOrCycleGroup(taskWrapper.index, childCnt, 1);
                                        }
                                        return;
                                    }

                                    root.cancelSwitcherHover();
                                    dockSwitcher.closeSwitcher();
                                    if (taskWrapper.delegateIsLauncher && !taskWrapper.delegateIsWindow) {
                                        taskItem.playBounce();
                                        tasksModel.requestNewInstance(modelIdx);
                                    } else if (model.IsActive === true && model.IsMinimizable !== false) {
                                        tasksModel.requestToggleMinimized(modelIdx);
                                    } else {
                                        tasksModel.requestActivate(modelIdx);
                                    }
                                }

                                onMiddleClicked: {
                                    root.hideTooltipNow();
                                    root.cancelSwitcherHover();
                                    dockMenu.closeMenu();
                                    dockSwitcher.closeSwitcher();
                                    taskItem.playBounce();
                                    tasksModel.requestNewInstance(tasksModel.makeModelIndex(taskWrapper.index));
                                }

                                onWheelCycled: function(delta) {
                                    const childCnt = Number(model.ChildCount || 0);
                                    if (model.IsGroupParent === true && childCnt > 1) {
                                        root.cycleGroupWindow(taskWrapper.index, childCnt, delta);
                                    }
                                }

                                onContextRequested: {
                                    root.hideTooltipNow();
                                    root.cancelSwitcherHover();
                                    dockSwitcher.closeSwitcher();
                                    dockMenu.openTaskMenu(taskItem, {
                                        row: taskWrapper.index,
                                        totalRows: tasksModel.count,
                                        appName: taskItem.labelText,
                                        appIcon: taskItem.iconSource,
                                        launcherUrl: model.LauncherUrlWithoutIcon,
                                        isWindow: taskWrapper.delegateIsWindow,
                                        isLauncher: taskWrapper.delegateIsLauncher,
                                        hasLauncher: taskWrapper.delegateHasLauncher,
                                        isGroupParent: model.IsGroupParent === true,
                                        childCount: Number(model.ChildCount || 0),
                                        canLaunchNew: model.CanLaunchNewInstance === true,
                                        isClosable: model.IsClosable === true,
                                        isMinimizable: model.IsMinimizable === true,
                                        isMinimized: model.IsMinimized === true
                                    });
                                }

                                onPointerMoved: function(localX) { dockRow.updatePointerFromItem(taskItem, localX); }
                                onEnteredItem: {
                                    const childCnt = Number(model.ChildCount || 0);
                                    const groupInfo = (model.IsGroupParent === true && childCnt > 1)
                                        ? {
                                            row: taskWrapper.index,
                                            appName: taskItem.labelText,
                                            appIcon: taskItem.iconSource,
                                            childCount: childCnt,
                                            canLaunchNew: model.CanLaunchNewInstance === true
                                        }
                                        : null;
                                    root.onItemHovered(taskItem, labelText, subtitleText, groupInfo);
                                }
                                onExitedItem: root.onItemExited(taskItem)
                            }
                        }
                    }
                }

                // Hairline divider before right utilities (Downloads + Trash)
                Item {
                    visible: root.hasRightUtility
                        && Plasmoid.configuration.showSeparators
                        && (Plasmoid.configuration.showLaunchpad || tasksModel.count > 0)
                    width: root.dividerSlotW
                    height: dockRoot.shelfHeight
                    anchors.bottom: parent.bottom

                    Rectangle {
                        anchors.centerIn: parent
                        width: 1
                        height: Math.round(root.effectiveIconSize * 0.62)
                        radius: 0.5
                        color: Glass.GlassTokens.dividerColor(Plasmoid.configuration.glassIntensity)
                    }
                }

                // 3. Downloads Folder Utility
                DockItem {
                    id: downloadsItem
                    visible: Plasmoid.configuration.showDownloads
                    height: dockRow.height
                    iconSource: "folder-downloads"
                    labelText: i18n("Downloads")
                    baseSize: root.effectiveIconSize
                    maxZoomCap: root.maxZoomFactor
                    popOutMode: root.popOutMode
                    hoverBounceEnabled: Plasmoid.configuration.enableHoverBounce
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    suppressHoverEffects: root.isDraggingTask
                    showDot: false
                    targetScale: DockMath.computeScale(
                        dockRoot.rightUtilRestCenterX(0),
                        dockRow.pointerX,
                        dockRow.effectivePointerActive,
                        root.effectiveIconSize,
                        root.maxZoomFactor,
                        Plasmoid.configuration.enableMagnification
                    )
                    onActivated: {
                        root.hideTooltipNow();
                        dockMenu.closeMenu();
                        dockSwitcher.closeSwitcher();
                        downloadsItem.playBounce();
                        trashCtrl.openFolder("downloads");
                    }
                    onContextRequested: {
                        root.hideTooltipNow();
                        root.cancelSwitcherHover();
                        dockSwitcher.closeSwitcher();
                        dockMenu.openDownloadsMenu(downloadsItem);
                    }
                    onPointerMoved: function(localX) { dockRow.updatePointerFromItem(downloadsItem, localX); }
                    onEnteredItem: root.onItemHovered(downloadsItem, labelText, "")
                    onExitedItem: root.onItemExited(downloadsItem)
                }

                // 4. Live Trash Utility
                DockItem {
                    id: trashItem
                    visible: Plasmoid.configuration.showTrash
                    height: dockRow.height
                    iconSource: trashCtrl.iconName
                    labelText: i18n("Trash")
                    subtitleText: trashCtrl.isEmpty
                        ? i18n("Empty")
                        : i18n("%1 items", trashCtrl.itemCount)
                    baseSize: root.effectiveIconSize
                    maxZoomCap: root.maxZoomFactor
                    popOutMode: root.popOutMode
                    hoverBounceEnabled: Plasmoid.configuration.enableHoverBounce
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    suppressHoverEffects: root.isDraggingTask
                    showDot: false
                    targetScale: DockMath.computeScale(
                        dockRoot.rightUtilRestCenterX(Plasmoid.configuration.showDownloads ? 1 : 0),
                        dockRow.pointerX,
                        dockRow.effectivePointerActive,
                        root.effectiveIconSize,
                        root.maxZoomFactor,
                        Plasmoid.configuration.enableMagnification
                    )
                    onActivated: {
                        root.hideTooltipNow();
                        dockMenu.closeMenu();
                        dockSwitcher.closeSwitcher();
                        trashItem.playBounce();
                        trashCtrl.openTrash();
                    }
                    onContextRequested: {
                        root.hideTooltipNow();
                        root.cancelSwitcherHover();
                        dockSwitcher.closeSwitcher();
                        dockMenu.openTrashMenu(trashItem, trashCtrl.itemCount, trashCtrl.isEmpty);
                    }
                    onPointerMoved: function(localX) { dockRow.updatePointerFromItem(trashItem, localX); }
                    onEnteredItem: root.onItemHovered(trashItem, labelText, subtitleText)
                    onExitedItem: root.onItemExited(trashItem)
                }
            }
        }
    }
}

