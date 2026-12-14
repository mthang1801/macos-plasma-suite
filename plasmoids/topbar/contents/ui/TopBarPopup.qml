import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import org.kde.plasma.private.sessions as Sessions
import "shared" as Glass

Glass.GlassSurface {
    id: popupRoot

    property string menuMode: "system"
    required property var tracker
    required property var menuController
    property Item anchorPill: null
    property Item fallbackAnchor: null
    property bool sandboxMode: false
    property int glassIntensity: 1
    property real menuOpacity: 0.34
    property int popupWidth: 264
    property bool attachWindowGlass: false
    property bool showMenuIcons: true
    property bool showMenuShortcuts: true
    property bool showPowerActions: true
    property string sandboxNotice: ""

    readonly property int clampedPopupWidth: Math.max(200, Math.min(380, popupWidth))
    readonly property int cascadingPaneWidth: Math.max(220, Math.min(340, clampedPopupWidth - 12))
    readonly property bool showCascading: Boolean(menuController && menuController.cascadingOpen)
    readonly property bool isHelpSearchVisible: Boolean(
        menuMode === "appmenu" && menuController && menuController.isHelpMenuActive
    )
    readonly property bool isSearchActive: Boolean(
        isHelpSearchVisible && menuController && menuController.searchQuery.trim().length > 0
    )
    readonly property var displayedPrimaryItems: {
        if (!menuController) {
            return [];
        }
        return isSearchActive ? menuController.searchResults : menuController.currentMenuItems;
    }
    readonly property bool primaryMenuHasIcons: hasVisibleIconsInModel(displayedPrimaryItems)
    readonly property bool cascadingMenuHasIcons: menuController
        ? hasVisibleIconsInModel(menuController.cascadingItems)
        : false

    property int primaryNavIdx: -1
    property int cascadingNavIdx: -1
    property bool navInCascading: false
    property var hoveredSubmenuMeta: null

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null
    readonly property var hostWindow: popupRoot.Window.window
    property int windowSizeSyncRetries: 0
    property int lastSyncedTargetW: 0
    property int lastSyncedTargetH: 0
    readonly property Item effectiveVisualParent: (anchorPill && anchorPill.Window.window)
        ? anchorPill
        : ((fallbackAnchor && fallbackAnchor.Window.window) ? fallbackAnchor : null)

    signal closeRequested()
    signal runCommandRequested(string command)
    signal switchPillRequested(int delta)

    intensity: glassIntensity
    fillOpacity: menuOpacity
    showChrome: !popupHookAttached
    implicitWidth: mainRow.implicitWidth + (Glass.GlassTokens.paddingMenu * 2)
    implicitHeight: mainRow.implicitHeight + (Glass.GlassTokens.paddingMenu * 2)

    Sessions.SessionManagement {
        id: sessionManagement
    }

    // Replace AppletPopup's opaque FrameSvgItem visually while keeping visible=true for KWin Blur
    Binding {
        target: popupRoot.dialogBgItem
        property: "opacity"
        value: 0
        when: popupRoot.popupHookAttached && popupRoot.attachWindowGlass
        restoreMode: Binding.RestoreBindingOrValue
    }

    // Anchor Plasma popup directly beneath the active top-bar pill (Logo, App Name, File, Edit...)
    Binding {
        target: popupRoot.hostWindow
        property: "visualParent"
        value: popupRoot.effectiveVisualParent
        when: popupRoot.attachWindowGlass && popupRoot.hostWindow !== null && popupRoot.effectiveVisualParent !== null
        restoreMode: Binding.RestoreBindingOrValue
    }

    Component {
        id: dialogGlassComponent

        Glass.GlassSurface {
            anchors.fill: popupRoot.dialogBgItem
            z: -100
            radius: 10
            intensity: popupRoot.glassIntensity
            fillOpacity: popupRoot.menuOpacity
            tintMode: popupRoot.tintMode
            enablePointerSheen: false
            visible: popupRoot.dialogBgItem !== null && popupRoot.attachWindowGlass && popupRoot.visible
        }
    }

    function findDialogBackground(item, depth) {
        if (!item || depth > 2) {
            return null;
        }
        const kids = item.children;
        if (!kids) {
            return null;
        }
        for (let i = 0; i < kids.length; ++i) {
            const child = kids[i];
            if (child && child.imagePath !== undefined) {
                const pathStr = String(child.imagePath);
                if (pathStr.indexOf("widgets/background") !== -1
                        || pathStr.indexOf("dialogs/background") !== -1) {
                    return child;
                }
            }
        }
        for (let i = 0; i < kids.length; ++i) {
            const nested = findDialogBackground(kids[i], depth + 1);
            if (nested) {
                return nested;
            }
        }
        return null;
    }

    function detachDialogGlass() {
        if (dialogGlassBackdrop) {
            dialogGlassBackdrop.destroy();
            dialogGlassBackdrop = null;
        }
        dialogBgItem = null;
    }

    function tryAttachDialogGlass() {
        if (!attachWindowGlass || !visible || !hostWindow || !hostWindow.contentItem) {
            return;
        }
        if (popupHookAttached) {
            return;
        }
        const bg = findDialogBackground(hostWindow.contentItem, 0);
        if (bg && bg.parent) {
            dialogBgItem = bg;
            dialogGlassBackdrop = dialogGlassComponent.createObject(bg.parent);
        }
    }

    function desiredWindowSize() {
        const w = hostWindow;
        if (!w || !attachWindowGlass || !w.visible) {
            return null;
        }
        const minW = Math.round(w.minimumWidth || 0);
        const maxW = Math.round(w.maximumWidth || 0);
        const minH = Math.round(w.minimumHeight || 0);
        const maxH = Math.round(w.maximumHeight || 0);
        if (minW <= 0 || minH <= 0) {
            return null;
        }
        const targetW = (maxW > 0 && maxW < minW) ? maxW : minW;
        const targetH = (maxH > 0 && maxH < minH) ? maxH : minH;
        return { w: targetW, h: targetH };
    }

    function scheduleWindowSizeSync() {
        const target = desiredWindowSize();
        const w = hostWindow;
        if (!target || !w) {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
            return;
        }
        if (target.w !== lastSyncedTargetW || target.h !== lastSyncedTargetH) {
            lastSyncedTargetW = target.w;
            lastSyncedTargetH = target.h;
            windowSizeSyncRetries = 0;
        }
        if (Math.abs(w.width - target.w) > 1 || Math.abs(w.height - target.h) > 1) {
            if (windowSizeSyncRetries < 4) {
                windowSizeSyncTimer.restart();
            }
        } else {
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
        }
    }

    Timer {
        id: windowSizeSyncTimer
        interval: 20
        repeat: false
        onTriggered: {
            const target = popupRoot.desiredWindowSize();
            const w = popupRoot.hostWindow;
            if (!target || !w || popupRoot.windowSizeSyncRetries >= 4) {
                return;
            }
            if (Math.abs(w.width - target.w) > 1 || Math.abs(w.height - target.h) > 1) {
                popupRoot.windowSizeSyncRetries += 1;
                w.width = target.w;
                w.height = target.h;
            }
        }
    }

    Connections {
        target: popupRoot.hostWindow
        function onWidthChanged() {
            popupRoot.scheduleWindowSizeSync();
        }
        function onHeightChanged() {
            popupRoot.scheduleWindowSizeSync();
        }
        function onVisibleChanged() {
            if (popupRoot.hostWindow && popupRoot.hostWindow.visible) {
                popupRoot.windowSizeSyncRetries = 0;
                popupRoot.lastSyncedTargetW = 0;
                popupRoot.lastSyncedTargetH = 0;
                popupRoot.scheduleWindowSizeSync();
            } else {
                windowSizeSyncTimer.stop();
            }
        }
    }

    onVisibleChanged: {
        if (visible) {
            Qt.callLater(tryAttachDialogGlass);
            resetNavigationState();
            Qt.callLater(function() { keyboardScope.forceActiveFocus(); });
        } else {
            hoverSubmenuTimer.stop();
            hoverCloseCascadingTimer.stop();
            windowSizeSyncTimer.stop();
            windowSizeSyncRetries = 0;
            lastSyncedTargetW = 0;
            lastSyncedTargetH = 0;
            hoveredSubmenuMeta = null;
        }
    }
    onHostWindowChanged: Qt.callLater(tryAttachDialogGlass)
    onAttachWindowGlassChanged: {
        if (!attachWindowGlass) {
            detachDialogGlass();
        } else {
            Qt.callLater(tryAttachDialogGlass);
        }
    }
    Component.onCompleted: Qt.callLater(tryAttachDialogGlass)
    Component.onDestruction: {
        windowSizeSyncTimer.stop();
        detachDialogGlass();
    }

    onMenuModeChanged: {
        sandboxNotice = "";
        resetNavigationState();
    }

    function hasVisibleIconsInModel(items) {
        if (!items || items.length === 0) {
            return false;
        }
        for (let i = 0; i < items.length; ++i) {
            const it = items[i];
            if (!it || it.type === "separator" || it.type === "header") {
                continue;
            }
            if (it.checkable === true) {
                return true;
            }
            if (showMenuIcons && String(it.iconName || "").length > 0) {
                return true;
            }
        }
        return false;
    }

    function resetNavigationState() {
        primaryNavIdx = -1;
        cascadingNavIdx = -1;
        navInCascading = false;
        hoveredSubmenuMeta = null;
        hoverSubmenuTimer.stop();
        hoverCloseCascadingTimer.stop();
    }

    function currentStaticContainer() {
        if (menuMode === "system") {
            return systemColumn;
        }
        if (menuMode === "app") {
            return tracker.hasActiveWindow ? appActiveColumn : appDesktopColumn;
        }
        return null;
    }

    function currentStaticItems() {
        const container = currentStaticContainer();
        if (!container) {
            return [];
        }
        const out = [];
        const kids = container.children;
        for (let i = 0; i < kids.length; ++i) {
            const c = kids[i];
            if (c && c.visible && c.enabled && typeof c.triggered === "function") {
                out.push(c);
            }
        }
        return out;
    }

    function syncStaticKeyHighlights() {
        const container = currentStaticContainer();
        if (!container) {
            return;
        }
        const kids = container.children;
        let navIdx = 0;
        for (let i = 0; i < kids.length; ++i) {
            const c = kids[i];
            if (!c || typeof c.triggered !== "function" || c.keyboardHighlighted === undefined) {
                continue;
            }
            if (c.visible && c.enabled) {
                const isNav = !navInCascading && (navIdx === primaryNavIdx);
                const isCascadeRec = (c === sysRecentItem) && showCascading
                    && menuController && menuController.cascadingParentKey === "recent-items";
                const isCascadeWin = (c === appWindowsItem) && showCascading
                    && menuController && menuController.cascadingParentKey === "same-app-windows";
                c.keyboardHighlighted = isNav || isCascadeRec || isCascadeWin;
                navIdx += 1;
            } else {
                c.keyboardHighlighted = false;
            }
        }
    }

    function ensureRowVisible(flick, col, rowIdx) {
        if (!flick || !col || rowIdx < 0 || rowIdx >= col.children.length) {
            return;
        }
        const row = col.children[rowIdx];
        if (!row) {
            return;
        }
        const top = row.y;
        const bottom = row.y + row.height;
        if (top < flick.contentY) {
            flick.contentY = top;
        } else if (bottom > flick.contentY + flick.height) {
            flick.contentY = Math.max(0, bottom - flick.height);
        }
    }

    onPrimaryNavIdxChanged: {
        syncStaticKeyHighlights();
        if (menuMode === "appmenu") {
            ensureRowVisible(menuFlickable, menuItemsCol, primaryNavIdx);
        }
    }
    onCascadingNavIdxChanged: ensureRowVisible(cascadingFlickable, cascadingCol, cascadingNavIdx)
    onNavInCascadingChanged: syncStaticKeyHighlights()
    onShowCascadingChanged: syncStaticKeyHighlights()

    function stepModelIndex(items, curIdx, delta) {
        if (!items || items.length === 0) {
            return -1;
        }
        const n = items.length;
        let idx = curIdx < 0 || curIdx >= n ? (delta > 0 ? -1 : 0) : curIdx;
        for (let step = 0; step < n; ++step) {
            idx = (idx + delta + n) % n;
            const it = items[idx];
            if (it && it.type !== "separator" && it.type !== "header" && it.enabled !== false) {
                return idx;
            }
        }
        return -1;
    }

    function scheduleHoverSubmenu(meta) {
        hoveredSubmenuMeta = meta;
        hoverCloseCascadingTimer.stop();
        hoverSubmenuTimer.restart();
    }

    function handleNonSubmenuHover() {
        hoveredSubmenuMeta = null;
        hoverSubmenuTimer.stop();
        if (menuController && menuController.cascadingOpen && !cascadingAreaHover.hovered) {
            hoverCloseCascadingTimer.restart();
        }
    }

    function handleStaticKeyboardRight(itemObj) {
        if (itemObj === sysRecentItem) {
            menuController.openCascadingSubmenu({ kind: "recent-items", hasSubmenu: true, label: i18n("Recent Items") });
            navInCascading = true;
            cascadingNavIdx = stepModelIndex(menuController.cascadingItems, -1, 1);
            return;
        }
        if (itemObj === appWindowsItem) {
            menuController.openCascadingSubmenu({ kind: "same-app-windows", hasSubmenu: true, label: appWindowsItem.text });
            navInCascading = true;
            cascadingNavIdx = stepModelIndex(menuController.cascadingItems, -1, 1);
            return;
        }
        switchPillRequested(1);
    }

    function handleKeyNavigation(event) {
        const key = event.key;
        if (key === Qt.Key_Escape) {
            if (navInCascading) {
                navInCascading = false;
                cascadingNavIdx = -1;
                menuController.closeCascading();
            } else if (isSearchActive) {
                helpSearchField.text = "";
                menuController.setSearchQuery("");
            } else if (menuMode === "appmenu" && menuController && menuController.submenuStack.length > 0) {
                menuController.goBackSubmenu();
            } else {
                closeRequested();
            }
            event.accepted = true;
            return;
        }

        if (key === Qt.Key_Up || key === Qt.Key_Down) {
            const delta = key === Qt.Key_Down ? 1 : -1;
            if (navInCascading && showCascading) {
                cascadingNavIdx = stepModelIndex(menuController.cascadingItems, cascadingNavIdx, delta);
            } else if (menuMode === "appmenu") {
                primaryNavIdx = stepModelIndex(displayedPrimaryItems, primaryNavIdx, delta);
            } else {
                const items = currentStaticItems();
                if (items.length > 0) {
                    const base = primaryNavIdx < 0 || primaryNavIdx >= items.length ? (delta > 0 ? -1 : 0) : primaryNavIdx;
                    primaryNavIdx = (base + delta + items.length) % items.length;
                }
            }
            event.accepted = true;
            return;
        }

        if (key === Qt.Key_Left) {
            if (navInCascading && showCascading) {
                if (menuController.cascadingStack.length > 0) {
                    menuController.goBackCascading();
                    cascadingNavIdx = stepModelIndex(menuController.cascadingItems, -1, 1);
                } else {
                    navInCascading = false;
                    cascadingNavIdx = -1;
                    menuController.closeCascading();
                }
            } else {
                resetNavigationState();
                switchPillRequested(-1);
            }
            event.accepted = true;
            return;
        }

        if (key === Qt.Key_Right) {
            if (navInCascading && showCascading) {
                const cItems = menuController.cascadingItems;
                if (cascadingNavIdx >= 0 && cascadingNavIdx < cItems.length) {
                    const ci = cItems[cascadingNavIdx];
                    if (ci && ci.hasSubmenu) {
                        menuController.enterCascadingDeeper(ci);
                        return;
                    }
                }
                resetNavigationState();
                switchPillRequested(1);
                return;
            }

            if (menuMode === "appmenu" && primaryNavIdx >= 0 && primaryNavIdx < displayedPrimaryItems.length) {
                const pi = displayedPrimaryItems[primaryNavIdx];
                if (pi && pi.hasSubmenu) {
                    menuController.openCascadingSubmenu(pi);
                    navInCascading = true;
                    cascadingNavIdx = stepModelIndex(menuController.cascadingItems, -1, 1);
                    event.accepted = true;
                    return;
                }
            } else if (menuMode !== "appmenu" && primaryNavIdx >= 0) {
                const sItems = currentStaticItems();
                if (primaryNavIdx < sItems.length) {
                    handleStaticKeyboardRight(sItems[primaryNavIdx]);
                    event.accepted = true;
                    return;
                }
            }
            resetNavigationState();
            switchPillRequested(1);
            event.accepted = true;
            return;
        }

        if (key === Qt.Key_Return || key === Qt.Key_Enter) {
            if (navInCascading && showCascading) {
                const cItems = menuController.cascadingItems;
                if (cascadingNavIdx >= 0 && cascadingNavIdx < cItems.length) {
                    menuController.triggerItem(cItems[cascadingNavIdx], true);
                }
            } else if (menuMode === "appmenu") {
                if (primaryNavIdx >= 0 && primaryNavIdx < displayedPrimaryItems.length) {
                    menuController.triggerItem(displayedPrimaryItems[primaryNavIdx], false);
                } else if (isSearchActive && displayedPrimaryItems.length > 0) {
                    const firstValid = stepModelIndex(displayedPrimaryItems, -1, 1);
                    if (firstValid >= 0) {
                        menuController.triggerItem(displayedPrimaryItems[firstValid], false);
                    }
                }
            } else {
                const sItems = currentStaticItems();
                if (primaryNavIdx >= 0 && primaryNavIdx < sItems.length) {
                    sItems[primaryNavIdx].triggered();
                }
            }
            event.accepted = true;
            return;
        }

        // Quick-type straight into Help Search box when Help menu is open
        if (isHelpSearchVisible && !helpSearchField.activeFocus && event.text && event.text.trim().length > 0
                && !(event.modifiers & Qt.ControlModifier) && !(event.modifiers & Qt.AltModifier)) {
            helpSearchField.forceActiveFocus();
            helpSearchField.text = helpSearchField.text + event.text;
            menuController.setSearchQuery(helpSearchField.text);
            event.accepted = true;
        }
    }

    Timer {
        id: hoverSubmenuTimer
        interval: 140
        repeat: false
        onTriggered: {
            if (popupRoot.hoveredSubmenuMeta && popupRoot.menuController) {
                popupRoot.menuController.openCascadingSubmenu(popupRoot.hoveredSubmenuMeta);
            }
        }
    }

    Timer {
        id: hoverCloseCascadingTimer
        interval: 220
        repeat: false
        onTriggered: {
            if (popupRoot.menuController && !cascadingAreaHover.hovered && !popupRoot.navInCascading) {
                popupRoot.menuController.closeCascading();
            }
        }
    }

    Connections {
        target: popupRoot.menuController
        function onActiveMenuKeyChanged() {
            popupRoot.primaryNavIdx = -1;
            popupRoot.cascadingNavIdx = -1;
            popupRoot.navInCascading = false;
            popupRoot.hoveredSubmenuMeta = null;
            hoverSubmenuTimer.stop();
            hoverCloseCascadingTimer.stop();
            if (!popupRoot.menuController.isHelpMenuActive && helpSearchField.text.length > 0) {
                helpSearchField.text = "";
            }
        }
        function onCurrentMenuItemsChanged() {
            menuFlickable.contentY = 0;
            popupRoot.primaryNavIdx = -1;
        }
        function onCascadingItemsChanged() {
            cascadingFlickable.contentY = 0;
            if (popupRoot.navInCascading) {
                popupRoot.cascadingNavIdx = popupRoot.stepModelIndex(popupRoot.menuController.cascadingItems, -1, 1);
            } else {
                popupRoot.cascadingNavIdx = -1;
            }
        }
    }

    function runSessionAction(actionLabel, callback) {
        if (popupRoot.sandboxMode) {
            popupRoot.sandboxNotice = i18n("Sandbox dry-run: blocked '%1'", actionLabel);
            console.info("[com.macosglass.topbar]", popupRoot.sandboxNotice);
            return;
        }
        popupRoot.closeRequested();
        callback();
    }

    FocusScope {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onPressed: function(event) {
            popupRoot.handleKeyNavigation(event);
        }

        RowLayout {
            id: mainRow
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.margins: Glass.GlassTokens.paddingMenu
            spacing: 0

            ColumnLayout {
                id: contentColumn
                Layout.preferredWidth: popupRoot.clampedPopupWidth
                Layout.minimumWidth: popupRoot.clampedPopupWidth
                Layout.maximumWidth: popupRoot.clampedPopupWidth
                Layout.alignment: Qt.AlignTop
                spacing: 2

        // Sandbox safety indicator (only shown when MACOS_GLASS_SANDBOX=1 or dry-run triggered)
        Rectangle {
            visible: popupRoot.sandboxMode || popupRoot.sandboxNotice.length > 0
            Layout.fillWidth: true
            Layout.bottomMargin: 4
            implicitHeight: sandboxRow.implicitHeight + 8
            radius: Glass.GlassTokens.radiusItem
            color: Glass.GlassTokens.warningFill
            border.width: 1
            border.color: Glass.GlassTokens.warningBorder

            RowLayout {
                id: sandboxRow
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                spacing: 6

                Label {
                    Layout.fillWidth: true
                    text: popupRoot.sandboxNotice.length > 0
                        ? popupRoot.sandboxNotice
                        : i18n("SANDBOX MODE — power actions dry-run")
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    color: Glass.GlassTokens.warningColor
                    wrapMode: Text.WordWrap
                }

                ToolButton {
                    visible: popupRoot.sandboxNotice.length > 0
                    text: "×"
                    implicitWidth: 20
                    implicitHeight: 20
                    flat: true
                    onClicked: popupRoot.sandboxNotice = ""
                }
            }
        }

        // === Mode 1: System Menu (Logo Pill) ===
        ColumnLayout {
            id: systemColumn
            visible: popupRoot.menuMode === "system"
            Layout.fillWidth: true
            spacing: 2

            Glass.GlassMenuItem {
                text: i18n("About This System")
                iconName: "help-about-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: {
                    KCM.KCMLauncher.openInfoCenter("kcm_about-distro");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassDivider {
                intensity: popupRoot.glassIntensity
            }

            Glass.GlassMenuItem {
                text: i18n("System Settings…")
                iconName: "settings-configure-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: {
                    KCM.KCMLauncher.openSystemSettings("");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassMenuItem {
                text: i18n("App Store (Discover)")
                iconName: "plasmadiscover"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: {
                    popupRoot.runCommandRequested("kstart plasma-discover");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassMenuItem {
                id: sysRecentItem
                text: i18n("Recent Items")
                iconName: "document-open-recent-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                hasSubmenu: true
                intensity: popupRoot.glassIntensity
                onHoveredChangedItem: function(hov) {
                    if (hov) {
                        popupRoot.scheduleHoverSubmenu({
                            kind: "recent-items",
                            hasSubmenu: true,
                            label: i18n("Recent Items")
                        });
                    }
                }
                onTriggered: popupRoot.menuController.openCascadingSubmenu({
                    kind: "recent-items",
                    hasSubmenu: true,
                    label: i18n("Recent Items")
                })
            }

            Glass.GlassDivider {
                intensity: popupRoot.glassIntensity
            }

            Glass.GlassMenuItem {
                text: i18n("Force Quit / System Monitor…")
                iconName: "utilities-system-monitor"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: {
                    popupRoot.runCommandRequested("kstart plasma-systemmonitor");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassDivider {
                visible: popupRoot.showPowerActions
                intensity: popupRoot.glassIntensity
            }

            Glass.GlassMenuItem {
                visible: popupRoot.showPowerActions
                text: i18n("Sleep")
                iconName: "system-suspend-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canSuspend || popupRoot.sandboxMode
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: popupRoot.runSessionAction("Sleep", function() {
                    sessionManagement.suspend();
                })
            }

            Glass.GlassMenuItem {
                visible: popupRoot.showPowerActions
                text: i18n("Restart…")
                iconName: "system-reboot-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canReboot || popupRoot.sandboxMode
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: popupRoot.runSessionAction("Restart", function() {
                    sessionManagement.requestReboot();
                })
            }

            Glass.GlassMenuItem {
                visible: popupRoot.showPowerActions
                text: i18n("Shut Down…")
                iconName: "system-shutdown-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canShutdown || popupRoot.sandboxMode
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: popupRoot.runSessionAction("Shut Down", function() {
                    sessionManagement.requestShutdown();
                })
            }

            Glass.GlassDivider {
                intensity: popupRoot.glassIntensity
            }

            Glass.GlassMenuItem {
                text: i18n("Lock Screen")
                iconName: "system-lock-screen-symbolic"
                shortcutText: (popupRoot.showMenuShortcuts && popupRoot.menuController)
                    ? popupRoot.menuController.formatDisplayShortcut("Meta+L")
                    : ""
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canLock || popupRoot.sandboxMode
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: popupRoot.runSessionAction("Lock Screen", function() {
                    sessionManagement.lock();
                })
            }

            Glass.GlassMenuItem {
                text: i18n("Log Out…")
                iconName: "system-log-out-symbolic"
                showIcon: popupRoot.showMenuIcons
                reserveIconSpace: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canLogout || popupRoot.sandboxMode
                onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                onTriggered: popupRoot.runSessionAction("Log Out", function() {
                    sessionManagement.requestLogout();
                })
            }
        }

        // === Mode 2: Active App Menu (App Name Pill) ===
        ColumnLayout {
            visible: popupRoot.menuMode === "app"
            Layout.fillWidth: true
            spacing: 2

            // Header: active app or Desktop fallback
            RowLayout {
                Layout.fillWidth: true
                Layout.leftMargin: 8
                Layout.rightMargin: 8
                Layout.topMargin: 4
                Layout.bottomMargin: 2
                spacing: 8

                Kirigami.Icon {
                    implicitWidth: 20
                    implicitHeight: 20
                    source: popupRoot.tracker.hasActiveWindow
                        ? popupRoot.tracker.appIcon
                        : "user-desktop"
                    Layout.alignment: Qt.AlignVCenter
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    Label {
                        Layout.fillWidth: true
                        text: popupRoot.tracker.appName
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                        elide: Text.ElideRight
                    }

                    Label {
                        Layout.fillWidth: true
                        text: popupRoot.tracker.hasActiveWindow
                            ? (popupRoot.tracker.windowTitle.length > 0
                                ? popupRoot.tracker.windowTitle
                                : popupRoot.tracker.appId)
                            : i18n("Finder-style Desktop space")
                        font.pixelSize: 11
                        color: Glass.GlassTokens.textMuted
                        elide: Text.ElideRight
                    }
                }
            }

            Glass.GlassDivider {
                intensity: popupRoot.glassIntensity
            }

            // Active window actions
            ColumnLayout {
                id: appActiveColumn
                visible: popupRoot.tracker.hasActiveWindow
                Layout.fillWidth: true
                spacing: 2

                Glass.GlassMenuItem {
                    visible: Boolean(popupRoot.menuController && popupRoot.menuController.nativeSettingsItem)
                    text: (popupRoot.menuController && popupRoot.menuController.nativeSettingsItem)
                        ? String(popupRoot.menuController.nativeSettingsItem.label || i18n("Settings…"))
                        : i18n("Settings…")
                    iconName: "settings-configure-symbolic"
                    shortcutText: (popupRoot.showMenuShortcuts
                            && popupRoot.menuController
                            && popupRoot.menuController.nativeSettingsItem)
                        ? popupRoot.menuController.formatDisplayShortcut(popupRoot.menuController.nativeSettingsItem.shortcut)
                        : ""
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: popupRoot.menuController.triggerNativeSettings()
                }

                Glass.GlassDivider {
                    visible: Boolean(popupRoot.menuController && popupRoot.menuController.nativeSettingsItem)
                    intensity: popupRoot.glassIntensity
                }

                Glass.GlassMenuItem {
                    text: i18n("New Window")
                    iconName: "window-new-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.canLaunchNewInstance
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.newWindow();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassDivider {
                    intensity: popupRoot.glassIntensity
                }

                Glass.GlassMenuItem {
                    text: i18n("Hide %1", popupRoot.tracker.appName)
                    iconName: ""
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isMinimizable
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.hideCurrentApp();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("Hide Others")
                    iconName: ""
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.hasOtherVisibleWindows
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.hideOtherApps();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("Show All")
                    iconName: ""
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.hasMinimizedWindows
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.showAllApps();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassDivider {
                    intensity: popupRoot.glassIntensity
                }

                Glass.GlassMenuItem {
                    id: appWindowsItem
                    visible: popupRoot.tracker.sameAppWindows.length >= 2
                    text: i18n("Windows (%1)", popupRoot.tracker.sameAppWindows.length)
                    iconName: "window-duplicate-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    hasSubmenu: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) {
                        if (hov) {
                            popupRoot.scheduleHoverSubmenu({
                                kind: "same-app-windows",
                                hasSubmenu: true,
                                label: appWindowsItem.text
                            });
                        }
                    }
                    onTriggered: popupRoot.menuController.openCascadingSubmenu({
                        kind: "same-app-windows",
                        hasSubmenu: true,
                        label: appWindowsItem.text
                    })
                }

                Glass.GlassMenuItem {
                    text: i18n("Minimize")
                    iconName: "window-minimize-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isMinimizable
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.minimize();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: popupRoot.tracker.isMaximized ? i18n("Restore") : i18n("Maximize")
                    iconName: "window-maximize-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isMaximizable
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.toggleMaximize();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("Keep Above Others")
                    checkable: true
                    checked: popupRoot.tracker.isKeepAbove
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.toggleKeepAbove();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassDivider {
                    intensity: popupRoot.glassIntensity
                }

                Glass.GlassMenuItem {
                    text: i18n("Quit %1", popupRoot.tracker.appName)
                    iconName: "application-exit-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    destructive: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isClosable
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.tracker.closeWindow();
                        popupRoot.closeRequested();
                    }
                }
            }

            // Desktop fallback actions when no active window
            ColumnLayout {
                id: appDesktopColumn
                visible: !popupRoot.tracker.hasActiveWindow
                Layout.fillWidth: true
                spacing: 2

                Glass.GlassMenuItem {
                    text: i18n("Open File Manager")
                    iconName: "system-file-manager-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.runCommandRequested("kstart dolphin");
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("Open Terminal")
                    iconName: "utilities-terminal-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.runCommandRequested("kstart konsole");
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("System Settings…")
                    iconName: "settings-configure-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        KCM.KCMLauncher.openSystemSettings("");
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("System Monitor")
                    iconName: "utilities-system-monitor"
                    showIcon: popupRoot.showMenuIcons
                    reserveIconSpace: true
                    intensity: popupRoot.glassIntensity
                    onHoveredChangedItem: function(hov) { if (hov) popupRoot.handleNonSubmenuHover(); }
                    onTriggered: {
                        popupRoot.runCommandRequested("kstart plasma-systemmonitor");
                        popupRoot.closeRequested();
                    }
                }
            }
        }

        // === Mode 3: Unified Global App Menu (Native DBusMenu + Desktop + Smart Fallback) ===
        ColumnLayout {
            id: appMenuSection
            visible: popupRoot.menuMode === "appmenu"
            Layout.fillWidth: true
            spacing: 2

            // Help menu interactive command search (macOS Help Search)
            Rectangle {
                visible: popupRoot.isHelpSearchVisible
                Layout.fillWidth: true
                Layout.leftMargin: 4
                Layout.rightMargin: 4
                Layout.topMargin: 2
                Layout.bottomMargin: 4
                Layout.preferredHeight: 30
                Layout.minimumHeight: 30
                Layout.maximumHeight: 30
                implicitHeight: 30
                radius: Glass.GlassTokens.radiusItem
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.08)
                    : Qt.rgba(0.0, 0.0, 0.0, 0.06)
                border.width: 1
                border.color: helpSearchField.activeFocus
                    ? Glass.GlassTokens.accentColor
                    : Glass.GlassTokens.outerBorderColor(popupRoot.glassIntensity)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 6
                    spacing: 6

                    Kirigami.Icon {
                        implicitWidth: 14
                        implicitHeight: 14
                        source: "edit-find-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textMuted
                        Layout.alignment: Qt.AlignVCenter
                    }

                    TextInput {
                        id: helpSearchField
                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        color: Glass.GlassTokens.textPrimary
                        selectionColor: Glass.GlassTokens.accentColor
                        font.pixelSize: 12
                        clip: true

                        onTextEdited: {
                            if (popupRoot.menuController) {
                                popupRoot.menuController.setSearchQuery(text);
                            }
                        }

                        Keys.onPressed: function(event) {
                            if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                                keyboardScope.forceActiveFocus();
                                popupRoot.handleKeyNavigation(event);
                            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                popupRoot.handleKeyNavigation(event);
                            } else if (event.key === Qt.Key_Escape) {
                                if (text.length > 0) {
                                    text = "";
                                    popupRoot.menuController.setSearchQuery("");
                                } else {
                                    popupRoot.closeRequested();
                                }
                                event.accepted = true;
                            }
                        }

                        Label {
                            visible: helpSearchField.text.length === 0
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left
                            text: i18n("Search menus…")
                            font.pixelSize: 12
                            color: Glass.GlassTokens.textMuted
                        }
                    }

                    ToolButton {
                        visible: helpSearchField.text.length > 0
                        text: "×"
                        flat: true
                        implicitWidth: 18
                        implicitHeight: 18
                        onClicked: {
                            helpSearchField.text = "";
                            if (popupRoot.menuController) {
                                popupRoot.menuController.setSearchQuery("");
                            }
                        }
                    }
                }
            }

            // Submenu breadcrumb back row (fallback for non-cascading click depth)
            Glass.GlassMenuItem {
                visible: !popupRoot.isSearchActive && popupRoot.menuController ? popupRoot.menuController.submenuStack.length > 0 : false
                text: "← " + (popupRoot.menuController ? popupRoot.menuController.currentMenuTitle : "")
                showIcon: false
                intensity: popupRoot.glassIntensity
                onTriggered: {
                    if (popupRoot.menuController) {
                        popupRoot.menuController.goBackSubmenu();
                    }
                }
            }

            Glass.GlassDivider {
                visible: !popupRoot.isSearchActive && popupRoot.menuController ? popupRoot.menuController.submenuStack.length > 0 : false
                intensity: popupRoot.glassIntensity
            }

            Label {
                visible: (popupRoot.isSearchActive && popupRoot.menuController && popupRoot.menuController.searchLoading)
                    || (!popupRoot.isSearchActive && popupRoot.menuController && popupRoot.menuController.loadingMenu)
                Layout.fillWidth: true
                Layout.margins: 10
                text: popupRoot.isSearchActive ? i18n("Searching…") : i18n("Loading menu…")
                font.pixelSize: 12
                color: Glass.GlassTokens.textMuted
            }

            Flickable {
                id: menuFlickable
                readonly property int listHeight: Math.min(menuItemsCol.implicitHeight, 440)
                readonly property bool showList: Boolean(popupRoot.menuController
                    && ((popupRoot.isSearchActive && !popupRoot.menuController.searchLoading)
                        || (!popupRoot.isSearchActive && !popupRoot.menuController.loadingMenu))
                    && popupRoot.displayedPrimaryItems.length > 0)
                visible: showList
                Layout.fillWidth: true
                Layout.preferredHeight: listHeight
                Layout.minimumHeight: listHeight
                Layout.maximumHeight: listHeight
                implicitHeight: listHeight
                contentWidth: width
                contentHeight: menuItemsCol.implicitHeight
                clip: menuItemsCol.implicitHeight > 440
                boundsBehavior: Flickable.StopAtBounds

                ScrollBar.vertical: ScrollBar {
                    id: primaryScrollBar
                    policy: ScrollBar.AsNeeded
                    implicitWidth: 6
                    contentItem: Rectangle {
                        implicitWidth: 4
                        radius: 2
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(1.0, 1.0, 1.0, primaryScrollBar.pressed || primaryScrollBar.hovered ? 0.50 : 0.28)
                            : Qt.rgba(0.0, 0.0, 0.0, primaryScrollBar.pressed || primaryScrollBar.hovered ? 0.44 : 0.24)
                    }
                    background: Item {}
                }

                Column {
                    id: menuItemsCol
                    width: primaryScrollBar.visible
                        ? Math.max(0, menuFlickable.width - 10)
                        : menuFlickable.width
                    spacing: 2

                    Repeater {
                        model: popupRoot.displayedPrimaryItems

                        Item {
                            id: rowDelegate
                            required property var modelData
                            required property int index
                            readonly property string entryType: (modelData && modelData.type) ? String(modelData.type) : "item"
                            readonly property bool isCascadeActive: Boolean(
                                popupRoot.showCascading
                                && popupRoot.menuController
                                && modelData
                                && modelData.hasSubmenu
                                && popupRoot.menuController.cascadingParentKey === popupRoot.menuController.cascadingKeyForItem(modelData)
                            )

                            width: menuItemsCol.width
                            implicitHeight: entryType === "separator"
                                ? sepItem.implicitHeight
                                : (entryType === "header" ? headerBox.implicitHeight : actionItem.implicitHeight)
                            height: implicitHeight

                            Glass.GlassDivider {
                                id: sepItem
                                visible: rowDelegate.entryType === "separator"
                                width: parent.width
                                intensity: popupRoot.glassIntensity
                            }

                            Item {
                                id: headerBox
                                visible: rowDelegate.entryType === "header"
                                width: parent.width
                                implicitHeight: headerRow.implicitHeight + 8
                                height: implicitHeight

                                RowLayout {
                                    id: headerRow
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.leftMargin: 8
                                    anchors.rightMargin: 8
                                    spacing: 8

                                    Kirigami.Icon {
                                        implicitWidth: 20
                                        implicitHeight: 20
                                        source: popupRoot.tracker.hasActiveWindow
                                            ? popupRoot.tracker.appIcon
                                            : "user-desktop"
                                        Layout.alignment: Qt.AlignVCenter
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1

                                        Label {
                                            Layout.fillWidth: true
                                            text: String((rowDelegate.modelData && rowDelegate.modelData.title) || popupRoot.tracker.appName)
                                            font.pixelSize: 13
                                            font.weight: Font.DemiBold
                                            color: Glass.GlassTokens.textPrimary
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            visible: String((rowDelegate.modelData && rowDelegate.modelData.subtitle) || "").length > 0
                                            Layout.fillWidth: true
                                            text: String((rowDelegate.modelData && rowDelegate.modelData.subtitle) || "")
                                            font.pixelSize: 11
                                            color: Glass.GlassTokens.textMuted
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }

                            Glass.GlassMenuItem {
                                id: actionItem
                                visible: rowDelegate.entryType !== "separator" && rowDelegate.entryType !== "header"
                                width: parent.width
                                height: implicitHeight
                                text: String((rowDelegate.modelData && rowDelegate.modelData.label) || "")
                                subtitleText: String((rowDelegate.modelData && rowDelegate.modelData.subtitle) || "")
                                iconName: String((rowDelegate.modelData && rowDelegate.modelData.iconName) || "")
                                shortcutText: popupRoot.showMenuShortcuts
                                    ? String((rowDelegate.modelData && rowDelegate.modelData.shortcut) || "")
                                    : ""
                                showIcon: popupRoot.showMenuIcons
                                reserveIconSpace: popupRoot.primaryMenuHasIcons
                                keyboardHighlighted: (!popupRoot.navInCascading && popupRoot.primaryNavIdx === rowDelegate.index)
                                    || rowDelegate.isCascadeActive
                                destructive: Boolean(rowDelegate.modelData && rowDelegate.modelData.destructive === true)
                                checkable: Boolean(rowDelegate.modelData && rowDelegate.modelData.checkable === true)
                                checked: Boolean(rowDelegate.modelData && rowDelegate.modelData.checked === true)
                                hasSubmenu: Boolean(rowDelegate.modelData && rowDelegate.modelData.hasSubmenu === true)
                                enabled: !rowDelegate.modelData || rowDelegate.modelData.enabled !== false
                                intensity: popupRoot.glassIntensity
                                onHoveredChangedItem: function(hov) {
                                    if (!hov) {
                                        return;
                                    }
                                    if (rowDelegate.modelData && rowDelegate.modelData.hasSubmenu) {
                                        popupRoot.scheduleHoverSubmenu(rowDelegate.modelData);
                                    } else {
                                        popupRoot.handleNonSubmenuHover();
                                    }
                                }
                                onTriggered: popupRoot.menuController.triggerItem(rowDelegate.modelData, false)
                            }
                        }
                    }
                }
            }

            Label {
                visible: !popupRoot.menuController
                    || (popupRoot.isSearchActive && !popupRoot.menuController.searchLoading && popupRoot.displayedPrimaryItems.length === 0)
                    || (!popupRoot.isSearchActive && !popupRoot.menuController.loadingMenu && !popupRoot.menuController.fetchingPrimaryMenu && popupRoot.displayedPrimaryItems.length === 0)
                Layout.fillWidth: true
                Layout.margins: 10
                text: popupRoot.isSearchActive ? i18n("No matching menu items") : i18n("No menu items available")
                font.pixelSize: 12
                color: Glass.GlassTokens.textMuted
            }
        }
            }

            // Vertical divider before cascading side panel
            Rectangle {
                visible: popupRoot.showCascading
                Layout.fillHeight: true
                Layout.preferredWidth: 1
                Layout.topMargin: 4
                Layout.bottomMargin: 4
                Layout.leftMargin: 5
                Layout.rightMargin: 5
                color: Glass.GlassTokens.dividerColor(popupRoot.glassIntensity)
            }

            // === Cascading Side-by-Side Submenu Panel ===
            ColumnLayout {
                id: cascadingPane
                visible: popupRoot.showCascading
                Layout.preferredWidth: popupRoot.cascadingPaneWidth
                Layout.minimumWidth: popupRoot.cascadingPaneWidth
                Layout.maximumWidth: popupRoot.cascadingPaneWidth
                Layout.alignment: Qt.AlignTop
                spacing: 2

                HoverHandler {
                    id: cascadingAreaHover
                    onHoveredChanged: {
                        if (hovered) {
                            hoverCloseCascadingTimer.stop();
                        }
                    }
                }

                // Submenu title header or deeper-level back button
                RowLayout {
                    Layout.fillWidth: true
                    Layout.leftMargin: 6
                    Layout.rightMargin: 6
                    Layout.topMargin: 2
                    Layout.bottomMargin: 2
                    spacing: 4

                    Glass.GlassMenuItem {
                        visible: popupRoot.menuController ? popupRoot.menuController.cascadingStack.length > 0 : false
                        text: "← " + (popupRoot.menuController ? popupRoot.menuController.cascadingTitle : "")
                        showIcon: false
                        intensity: popupRoot.glassIntensity
                        onTriggered: {
                            if (popupRoot.menuController) {
                                popupRoot.menuController.goBackCascading();
                            }
                        }
                    }

                    Label {
                        visible: popupRoot.menuController ? popupRoot.menuController.cascadingStack.length === 0 : false
                        Layout.fillWidth: true
                        Layout.leftMargin: 4
                        Layout.topMargin: 2
                        Layout.bottomMargin: 2
                        text: popupRoot.menuController ? popupRoot.menuController.cascadingTitle : ""
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textMuted
                        elide: Text.ElideRight
                    }
                }

                Glass.GlassDivider {
                    intensity: popupRoot.glassIntensity
                }

                Label {
                    visible: popupRoot.menuController ? popupRoot.menuController.cascadingLoading : false
                    Layout.fillWidth: true
                    Layout.margins: 10
                    text: i18n("Loading submenu…")
                    font.pixelSize: 12
                    color: Glass.GlassTokens.textMuted
                }

                Flickable {
                    id: cascadingFlickable
                    readonly property int listHeight: Math.min(cascadingCol.implicitHeight, 440)
                    visible: Boolean(popupRoot.menuController
                        && !popupRoot.menuController.cascadingLoading
                        && popupRoot.menuController.cascadingItems.length > 0)
                    Layout.fillWidth: true
                    Layout.preferredHeight: listHeight
                    Layout.minimumHeight: listHeight
                    Layout.maximumHeight: listHeight
                    implicitHeight: listHeight
                    contentWidth: width
                    contentHeight: cascadingCol.implicitHeight
                    clip: cascadingCol.implicitHeight > 440
                    boundsBehavior: Flickable.StopAtBounds

                    ScrollBar.vertical: ScrollBar {
                        id: cascadingScrollBar
                        policy: ScrollBar.AsNeeded
                        implicitWidth: 6
                        contentItem: Rectangle {
                            implicitWidth: 4
                            radius: 2
                            color: Glass.GlassTokens.isDark
                                ? Qt.rgba(1.0, 1.0, 1.0, cascadingScrollBar.pressed || cascadingScrollBar.hovered ? 0.50 : 0.28)
                                : Qt.rgba(0.0, 0.0, 0.0, cascadingScrollBar.pressed || cascadingScrollBar.hovered ? 0.44 : 0.24)
                        }
                        background: Item {}
                    }

                    Column {
                        id: cascadingCol
                        width: cascadingScrollBar.visible
                            ? Math.max(0, cascadingFlickable.width - 10)
                            : cascadingFlickable.width
                        spacing: 2

                        Repeater {
                            model: popupRoot.menuController ? popupRoot.menuController.cascadingItems : []

                            Item {
                                id: cascadeRow
                                required property var modelData
                                required property int index
                                readonly property string entryType: (modelData && modelData.type) ? String(modelData.type) : "item"

                                width: cascadingCol.width
                                implicitHeight: entryType === "separator" ? cascadeSep.implicitHeight : cascadeAction.implicitHeight
                                height: implicitHeight

                                Glass.GlassDivider {
                                    id: cascadeSep
                                    visible: cascadeRow.entryType === "separator"
                                    width: parent.width
                                    intensity: popupRoot.glassIntensity
                                }

                                Glass.GlassMenuItem {
                                    id: cascadeAction
                                    visible: cascadeRow.entryType !== "separator"
                                    width: parent.width
                                    height: implicitHeight
                                    text: String((cascadeRow.modelData && cascadeRow.modelData.label) || "")
                                    subtitleText: String((cascadeRow.modelData && cascadeRow.modelData.subtitle) || "")
                                    iconName: String((cascadeRow.modelData && cascadeRow.modelData.iconName) || "")
                                    shortcutText: popupRoot.showMenuShortcuts
                                        ? String((cascadeRow.modelData && cascadeRow.modelData.shortcut) || "")
                                        : ""
                                    showIcon: popupRoot.showMenuIcons
                                    reserveIconSpace: popupRoot.cascadingMenuHasIcons
                                    keyboardHighlighted: popupRoot.navInCascading && popupRoot.cascadingNavIdx === cascadeRow.index
                                    destructive: Boolean(cascadeRow.modelData && cascadeRow.modelData.destructive === true)
                                    checkable: Boolean(cascadeRow.modelData && cascadeRow.modelData.checkable === true)
                                    checked: Boolean(cascadeRow.modelData && cascadeRow.modelData.checked === true)
                                    hasSubmenu: Boolean(cascadeRow.modelData && cascadeRow.modelData.hasSubmenu === true)
                                    enabled: !cascadeRow.modelData || cascadeRow.modelData.enabled !== false
                                    intensity: popupRoot.glassIntensity
                                    onTriggered: popupRoot.menuController.triggerItem(cascadeRow.modelData, true)
                                }
                            }
                        }
                    }
                }

                Label {
                    visible: !popupRoot.menuController
                        || (!popupRoot.menuController.cascadingLoading
                            && popupRoot.menuController.cascadingItems.length === 0)
                    Layout.fillWidth: true
                    Layout.margins: 10
                    text: i18n("Empty")
                    font.pixelSize: 12
                    color: Glass.GlassTokens.textMuted
                }
            }
        }
    }
}

