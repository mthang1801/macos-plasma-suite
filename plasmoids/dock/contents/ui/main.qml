import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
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

    property Item hoveredDockItem: null
    property string hoveredTitle: ""
    property string hoveredSubtitle: ""
    property bool tooltipShown: false
    property Item pendingSwitcherItem: null
    property var pendingSwitcherInfo: null

    readonly property int baseIconSize: Math.max(32, Math.min(64, Plasmoid.configuration.iconSize))
    readonly property int effectiveIconSize: (root.inPanel && !root.popOutMode && fullRepresentationItem)
        ? Math.min(baseIconSize, Math.max(28, Math.floor(fullRepresentationItem.panelOrPreviewHeight - 10)))
        : baseIconSize
    readonly property int iconGap: Math.max(2, Math.min(14, Plasmoid.configuration.iconSpacing))
    readonly property int dividerSlotW: 10
    readonly property int slotRestWidth: effectiveIconSize + 4
    readonly property bool popOutMode: !inPanel || Plasmoid.configuration.backdropMode === 1
    readonly property real maxZoomFactor: Plasmoid.configuration.enableMagnification
        ? (Math.max(110, Math.min(160, Plasmoid.configuration.magnificationScale)) / 100.0)
        : 1.0
    readonly property bool hasRightUtility: Plasmoid.configuration.showDownloads || Plasmoid.configuration.showTrash
    readonly property int preferredShelfHeight: effectiveIconSize + 18

    Plasmoid.backgroundHints: PlasmaCore.Types.NoBackground
    Plasmoid.status: PlasmaCore.Types.ActiveStatus
    Plasmoid.icon: "preferences-desktop-launch-feedback"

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

    TrashController {
        id: trashCtrl
        onDefaultsLoadedChanged: {
            if (defaultsLoaded) {
                root.maybeSeedDefaultLaunchers();
            }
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
        filterByActivity: true
        activity: activityInfo.currentActivity
        filterByVirtualDesktop: Plasmoid.configuration.onlyCurrentDesktop
        virtualDesktop: virtualDesktopInfo.currentDesktop
        filterByScreen: root.inPanel
            && Plasmoid.configuration.onlyCurrentScreen
            && root.screenGeometry.width > 0
            && root.screenGeometry.height > 0
        screenGeometry: root.screenGeometry

        onLauncherListChanged: root.persistLaunchersFromModel()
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
        if (fullRepresentationItem.stageHoverRef && fullRepresentationItem.stageHoverRef.hovered) {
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
        anchorItem: fullRepresentationItem
        active: root.inPanel
        hidePanelBlurCompletely: Plasmoid.configuration.backdropMode === 1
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
        if (dockMenu.visible) {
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
    }

    function hideTooltipNow() {
        tooltipShowTimer.stop();
        tooltipShown = false;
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
            root.runCommand("qdbus org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass");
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
            root.runCommand("qdbus org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass");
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
            if (targetRow >= 0 && targetRow < tasksModel.count) {
                tasksModel.move(row, targetRow);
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

        readonly property int previewPadX: root.inPanel ? 0 : 28
        readonly property int previewMinW: root.inPanel ? 0 : 540
        readonly property int shelfPadX: root.popOutMode ? 10 : 2
        readonly property int panelOrPreviewHeight: root.inPanel ? Math.max(40, dockRoot.height) : 148
        readonly property int shelfHeight: root.popOutMode
            ? Math.min(root.preferredShelfHeight, Math.max(40, Math.round(panelOrPreviewHeight * 0.80)))
            : panelOrPreviewHeight

        onHeightChanged: root.schedulePublishGeometries()

        // Deterministic rest-layout dimensions so hover magnification never resizes the Wayland panel
        readonly property real launchpadSectionWidth: Plasmoid.configuration.showLaunchpad
            ? (root.slotRestWidth + root.iconGap
                + ((Plasmoid.configuration.showSeparators && (tasksModel.count > 0 || root.hasRightUtility))
                    ? (root.dividerSlotW + root.iconGap)
                    : 0))
            : 0

        readonly property real restTotalWidth: {
            const slots = [];
            const hasTasks = tasksModel.count > 0;
            const sep = Plasmoid.configuration.showSeparators;
            if (Plasmoid.configuration.showLaunchpad) {
                slots.push(root.slotRestWidth);
                if (sep && (hasTasks || root.hasRightUtility)) {
                    slots.push(root.dividerSlotW);
                }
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
            if (root.popOutMode) {
                return root.maxZoomFactor;
            }
            const maxSide = Math.max(root.effectiveIconSize, Math.floor(panelOrPreviewHeight - 10));
            return Math.min(root.maxZoomFactor, maxSide / Math.max(1, root.effectiveIconSize));
        }

        readonly property int waveBuffer: DockMath.maxWaveExtraWidth(
            root.effectiveIconSize,
            achievableMaxZoom,
            Plasmoid.configuration.enableMagnification
        )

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
            anchors.bottom: parent.bottom
            anchors.bottomMargin: root.inPanel ? 0 : 14
            width: Math.max(64, dockRoot.restTotalWidth + dockRoot.waveBuffer + (dockRoot.shelfPadX * 2))
            height: dockRoot.panelOrPreviewHeight
            implicitWidth: width
            implicitHeight: root.popOutMode
                ? (root.preferredShelfHeight + 24)
                : root.preferredShelfHeight

            HoverHandler {
                id: stageHover
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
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

                readonly property bool pointerActive: stageHover.hovered && !dockMenu.visible
                readonly property real pointerX: stageHover.point.position.x - ((dockStage.width - dockRoot.restTotalWidth) / 2.0)

                // 1. Optional Launchpad / Overview button
                DockItem {
                    id: launchpadItem
                    visible: Plasmoid.configuration.showLaunchpad
                    height: dockRow.height
                    isUtility: false
                    iconSource: "view-app-grid"
                    fallbackIcon: "view-app-grid-symbolic"
                    labelText: i18n("Launchpad")
                    subtitleText: i18n("Mission Control")
                    baseSize: root.effectiveIconSize
                    maxZoomCap: root.maxZoomFactor
                    popOutMode: root.popOutMode
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    showDot: false
                    targetScale: DockMath.computeScale(
                        root.slotRestWidth / 2,
                        dockRow.pointerX,
                        dockRow.pointerActive,
                        root.effectiveIconSize,
                        root.maxZoomFactor,
                        Plasmoid.configuration.enableMagnification
                    )
                    onActivated: {
                        root.hideTooltipNow();
                        dockMenu.closeMenu();
                        dockSwitcher.closeSwitcher();
                        launchpadItem.playBounce();
                        root.runCommand(Plasmoid.configuration.launchpadCommand);
                    }
                    onEnteredItem: root.onItemHovered(launchpadItem, labelText, subtitleText)
                    onExitedItem: root.onItemExited(launchpadItem)
                }

                // Hairline divider after Launchpad
                Item {
                    visible: Plasmoid.configuration.showLaunchpad
                        && Plasmoid.configuration.showSeparators
                        && (tasksModel.count > 0 || root.hasRightUtility)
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

                        width: taskRowLayout.implicitWidth
                        height: dockRow.height

                        onDelegateHasLauncherChanged: Qt.callLater(root.recomputeFirstUnpinned)
                        onDelegateIsWindowChanged: Qt.callLater(root.recomputeFirstUnpinned)
                        Component.onCompleted: Qt.callLater(root.recomputeFirstUnpinned)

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
                                glassIntensity: Plasmoid.configuration.glassIntensity
                                tintMode: Plasmoid.configuration.glassTintMode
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
                                    dockRow.pointerActive,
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
                                            root.runCommand("qdbus org.kde.kglobalaccel /component/kwin invokeShortcut ExposeClass");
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
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    showDot: false
                    targetScale: DockMath.computeScale(
                        dockRoot.rightUtilRestCenterX(0),
                        dockRow.pointerX,
                        dockRow.pointerActive,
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
                    glassIntensity: Plasmoid.configuration.glassIntensity
                    tintMode: Plasmoid.configuration.glassTintMode
                    showDot: false
                    targetScale: DockMath.computeScale(
                        dockRoot.rightUtilRestCenterX(Plasmoid.configuration.showDownloads ? 1 : 0),
                        dockRow.pointerX,
                        dockRow.pointerActive,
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
                    onEnteredItem: root.onItemHovered(trashItem, labelText, subtitleText)
                    onExitedItem: root.onItemExited(trashItem)
                }
            }
        }
    }
}

