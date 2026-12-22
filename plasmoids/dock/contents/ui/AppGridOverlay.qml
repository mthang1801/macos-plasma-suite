import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.layershell as LayerShell
import "shared" as Glass

Window {
    id: overlayWin

    required property var appCtrl
    property int glassIntensity: 1
    property int tintMode: 0
    property int columns: 5
    property var isPinnedFn: null
    property int pinnedRevision: 0
    property bool useActiveScreen: true

    property bool animOpen: false
    property int selectedIndex: 0
    property var contextMenuApp: null
    property real contextMenuX: 24
    property real contextMenuY: 24

    readonly property int clampedColumns: Math.max(4, Math.min(7, Math.round(columns || 5)))
    readonly property int filteredCount: (appCtrl && appCtrl.filteredApps) ? appCtrl.filteredApps.length : 0
    readonly property real scrimAlpha: Glass.GlassTokens.isDark ? 0.24 : 0.14
    readonly property real cardSurfaceAlpha: Glass.GlassTokens.isDark ? 0.80 : 0.86

    signal launchRequested(var appEntry)
    signal pinToggled(string launcherUrl, bool shouldPin)
    signal closed()

    visible: false
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.NoDropShadowWindowHint

    LayerShell.Window.layer: LayerShell.Window.LayerOverlay
    LayerShell.Window.anchors: LayerShell.Window.AnchorTop
        | LayerShell.Window.AnchorBottom
        | LayerShell.Window.AnchorLeft
        | LayerShell.Window.AnchorRight
    LayerShell.Window.exclusionZone: -1
    LayerShell.Window.keyboardInteractivity: LayerShell.Window.KeyboardInteractivityOnDemand
    LayerShell.Window.activateOnShow: true
    LayerShell.Window.wantsToBeOnActiveScreen: overlayWin.useActiveScreen

    function isAppPinned(launcherUrl) {
        void pinnedRevision;
        if (typeof isPinnedFn !== "function" || !launcherUrl) {
            return false;
        }
        return isPinnedFn(String(launcherUrl)) === true;
    }

    function openOnScreen(targetScreen, preferActiveScreen) {
        if (closeHideTimer.running || (overlayWin.visible && !overlayWin.animOpen)) {
            closeHideTimer.stop();
            overlayWin.visible = false;
        }
        const activeMode = (preferActiveScreen === true) || !targetScreen;
        overlayWin.useActiveScreen = activeMode;
        if (!activeMode && targetScreen) {
            overlayWin.screen = targetScreen;
            // Set full target geometry before first show so the 0x0 window centre does not land on the wrong screen.
            overlayWin.width = targetScreen.width;
            overlayWin.height = targetScreen.height;
            overlayWin.x = targetScreen.virtualX;
            overlayWin.y = targetScreen.virtualY;
        }
        if (appCtrl) {
            appCtrl.resetFilters();
        }
        selectedIndex = 0;
        contextMenuApp = null;
        animOpen = false;
        overlayWin.visible = true;
        openGraceTimer.restart();
        Qt.callLater(function() {
            if (!overlayWin.visible) {
                return;
            }
            overlayWin.requestActivate();
            keyboardScope.forceActiveFocus();
            searchInput.forceActiveFocus();
            animOpen = true;
        });
    }

    function closeOverlay() {
        if (!overlayWin.visible) {
            return;
        }
        openGraceTimer.stop();
        contextMenuApp = null;
        animOpen = false;
        closeHideTimer.restart();
    }

    function launchSelectedOrFirst() {
        const list = (appCtrl && appCtrl.filteredApps) ? appCtrl.filteredApps : [];
        if (list.length === 0) {
            return;
        }
        const idx = (selectedIndex >= 0 && selectedIndex < list.length) ? selectedIndex : 0;
        const appEntry = list[idx];
        if (!appEntry) {
            return;
        }
        closeOverlay();
        launchRequested(appEntry);
    }

    function moveSelection(delta) {
        const cnt = filteredCount;
        if (cnt <= 0) {
            selectedIndex = 0;
            return;
        }
        contextMenuApp = null;
        const nextIdx = Math.max(0, Math.min(cnt - 1, selectedIndex + delta));
        selectedIndex = nextIdx;
        gridView.positionViewAtIndex(nextIdx, GridView.Contain);
    }

    function cycleCategory(delta) {
        if (!appCtrl || !appCtrl.categories || appCtrl.categories.length === 0) {
            return;
        }
        const cats = appCtrl.categories;
        const curIdx = Math.max(0, cats.indexOf(appCtrl.selectedCategory));
        const nextIdx = (curIdx + delta + cats.length) % cats.length;
        appCtrl.selectedCategory = cats[nextIdx];
        selectedIndex = 0;
        contextMenuApp = null;
    }

    function openContextMenuAt(appEntry, tileItem, localX, localY) {
        if (!appEntry || !tileItem) {
            return;
        }
        const pt = tileItem.mapToItem(glassCard, localX, localY);
        const menuW = 204;
        const menuH = 92;
        contextMenuX = Math.max(14, Math.min(glassCard.width - menuW - 14, (pt ? pt.x : localX)));
        contextMenuY = Math.max(14, Math.min(glassCard.height - menuH - 14, (pt ? pt.y : localY)));
        contextMenuApp = appEntry;
    }

    function handleEscape() {
        if (contextMenuApp !== null) {
            contextMenuApp = null;
            searchInput.forceActiveFocus();
            return true;
        }
        if (appCtrl && appCtrl.searchQuery.length > 0) {
            appCtrl.searchQuery = "";
            selectedIndex = 0;
            searchInput.forceActiveFocus();
            return true;
        }
        closeOverlay();
        return true;
    }

    Timer {
        id: openGraceTimer
        interval: 240
        repeat: false
    }

    Timer {
        id: closeHideTimer
        interval: 140
        repeat: false
        onTriggered: {
            overlayWin.visible = false;
            overlayWin.closed();
        }
    }

    onActiveChanged: {
        if (!overlayWin.active && overlayWin.visible && overlayWin.animOpen && !openGraceTimer.running) {
            closeOverlay();
        }
    }

    onFilteredCountChanged: {
        if (filteredCount <= 0) {
            selectedIndex = 0;
        } else if (selectedIndex >= filteredCount) {
            selectedIndex = filteredCount - 1;
        }
    }

    FocusScope {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) {
                event.accepted = overlayWin.handleEscape();
            } else if (event.key === Qt.Key_Down) {
                overlayWin.moveSelection(overlayWin.clampedColumns);
                event.accepted = true;
            } else if (event.key === Qt.Key_Up) {
                overlayWin.moveSelection(-overlayWin.clampedColumns);
                event.accepted = true;
            } else if (event.key === Qt.Key_Left && (!searchInput.activeFocus || searchInput.text.length === 0)) {
                overlayWin.moveSelection(-1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Right && (!searchInput.activeFocus || searchInput.text.length === 0)) {
                overlayWin.moveSelection(1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Tab) {
                overlayWin.cycleCategory(1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Backtab) {
                overlayWin.cycleCategory(-1);
                event.accepted = true;
            } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                overlayWin.launchSelectedOrFirst();
                event.accepted = true;
            }
        }

        // Full-screen translucent scrim
        Rectangle {
            anchors.fill: parent
            color: Qt.rgba(0.0, 0.0, 0.0, overlayWin.animOpen ? overlayWin.scrimAlpha : 0.0)

            Behavior on color {
                ColorAnimation {
                    duration: 160
                    easing.type: Easing.OutCubic
                }
            }

            MouseArea {
                anchors.fill: parent
                onClicked: overlayWin.closeOverlay()
            }
        }

        // Centered macOS 26 Tahoe Liquid Glass Card
        Item {
            id: cardContainer
            anchors.centerIn: parent
            anchors.verticalCenterOffset: -20
            width: Math.min(parent.width - 64, Math.max(580, (overlayWin.clampedColumns * 124) + 52))
            height: Math.min(parent.height - 150, 560)

            scale: overlayWin.animOpen ? 1.0 : 0.94
            opacity: overlayWin.animOpen ? 1.0 : 0.0

            Behavior on scale {
                SpringAnimation {
                    spring: 5.2
                    damping: 0.48
                    mass: 0.50
                }
            }

            Behavior on opacity {
                NumberAnimation {
                    duration: 150
                    easing.type: Easing.OutCubic
                }
            }

            // Ambient soft elevation shadow frame
            Rectangle {
                anchors.fill: glassCard
                anchors.margins: -3
                radius: glassCard.radius + 3
                color: "transparent"
                border.width: 3
                border.color: Qt.rgba(0.0, 0.0, 0.0, Glass.GlassTokens.isDark ? 0.34 : 0.14)
            }

            Glass.GlassSurface {
                id: glassCard
                anchors.fill: parent
                radius: 26
                intensity: overlayWin.glassIntensity
                tintMode: overlayWin.tintMode
                fillOpacity: overlayWin.cardSurfaceAlpha
                enablePointerSheen: false

                // Absorb clicks inside the glass card so scrim doesn't close it
                MouseArea {
                    anchors.fill: parent
                    onClicked: {
                        if (overlayWin.contextMenuApp !== null) {
                            overlayWin.contextMenuApp = null;
                        }
                        searchInput.forceActiveFocus();
                    }
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.margins: 18
                    spacing: 12

                    // 1. Search Header
                    Glass.GlassSurface {
                        Layout.fillWidth: true
                        implicitHeight: 44
                        radius: 14
                        intensity: overlayWin.glassIntensity
                        tintMode: overlayWin.tintMode
                        fillOpacity: Glass.GlassTokens.isDark ? 0.24 : 0.38
                        enablePointerSheen: false

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 10
                            spacing: 8

                            Kirigami.Icon {
                                source: "search"
                                implicitWidth: 18
                                implicitHeight: 18
                                isMask: true
                                color: Glass.GlassTokens.textSecondary
                                Layout.alignment: Qt.AlignVCenter
                            }

                            TextField {
                                id: searchInput
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                background: null
                                placeholderText: i18n("Applications")
                                placeholderTextColor: Glass.GlassTokens.textMuted
                                color: Glass.GlassTokens.textPrimary
                                font.pixelSize: 17
                                font.weight: Font.Medium
                                selectByMouse: true
                                text: overlayWin.appCtrl ? overlayWin.appCtrl.searchQuery : ""

                                onTextChanged: {
                                    if (overlayWin.appCtrl && overlayWin.appCtrl.searchQuery !== text) {
                                        overlayWin.appCtrl.searchQuery = text;
                                        overlayWin.selectedIndex = 0;
                                        overlayWin.contextMenuApp = null;
                                    }
                                }

                                Keys.onEscapePressed: function(event) {
                                    event.accepted = overlayWin.handleEscape();
                                }
                                Keys.onDownPressed: function(event) {
                                    overlayWin.moveSelection(overlayWin.clampedColumns);
                                    event.accepted = true;
                                }
                                Keys.onUpPressed: function(event) {
                                    overlayWin.moveSelection(-overlayWin.clampedColumns);
                                    event.accepted = true;
                                }
                                Keys.onLeftPressed: function(event) {
                                    if (text.length === 0) {
                                        overlayWin.moveSelection(-1);
                                        event.accepted = true;
                                    } else {
                                        event.accepted = false;
                                    }
                                }
                                Keys.onRightPressed: function(event) {
                                    if (text.length === 0) {
                                        overlayWin.moveSelection(1);
                                        event.accepted = true;
                                    } else {
                                        event.accepted = false;
                                    }
                                }
                                Keys.onTabPressed: function(event) {
                                    overlayWin.cycleCategory(1);
                                    event.accepted = true;
                                }
                                Keys.onBacktabPressed: function(event) {
                                    overlayWin.cycleCategory(-1);
                                    event.accepted = true;
                                }
                                Keys.onReturnPressed: function(event) {
                                    overlayWin.launchSelectedOrFirst();
                                    event.accepted = true;
                                }
                                Keys.onEnterPressed: function(event) {
                                    overlayWin.launchSelectedOrFirst();
                                    event.accepted = true;
                                }
                            }

                            // App count pill
                            Rectangle {
                                visible: overlayWin.filteredCount > 0
                                radius: 999
                                implicitWidth: countLabel.implicitWidth + 14
                                implicitHeight: 22
                                color: Qt.rgba(Glass.GlassTokens.textPrimary.r, Glass.GlassTokens.textPrimary.g, Glass.GlassTokens.textPrimary.b, 0.08)
                                Layout.alignment: Qt.AlignVCenter

                                Label {
                                    id: countLabel
                                    anchors.centerIn: parent
                                    text: String(overlayWin.filteredCount)
                                    font.pixelSize: 11
                                    font.weight: Font.DemiBold
                                    color: Glass.GlassTokens.textSecondary
                                }
                            }

                            // Clear search button
                            Glass.GlassPill {
                                visible: searchInput.text.length > 0
                                intensity: overlayWin.glassIntensity
                                horizontalPadding: 6
                                verticalPadding: 3
                                accessibleName: i18n("Clear search")
                                Layout.alignment: Qt.AlignVCenter
                                onClicked: {
                                    searchInput.text = "";
                                    searchInput.forceActiveFocus();
                                }

                                Kirigami.Icon {
                                    source: "edit-clear-symbolic"
                                    implicitWidth: 14
                                    implicitHeight: 14
                                    isMask: true
                                    color: Glass.GlassTokens.textSecondary
                                }
                            }

                            // Refresh app index button
                            Glass.GlassPill {
                                intensity: overlayWin.glassIntensity
                                horizontalPadding: 6
                                verticalPadding: 3
                                accessibleName: i18n("Refresh applications")
                                Layout.alignment: Qt.AlignVCenter
                                onClicked: {
                                    if (overlayWin.appCtrl) {
                                        overlayWin.appCtrl.loadApps(true);
                                    }
                                    searchInput.forceActiveFocus();
                                }

                                Kirigami.Icon {
                                    source: "view-refresh-symbolic"
                                    implicitWidth: 15
                                    implicitHeight: 15
                                    isMask: true
                                    color: Glass.GlassTokens.textSecondary
                                    opacity: (overlayWin.appCtrl && overlayWin.appCtrl.loading) ? 0.45 : 1.0
                                }
                            }
                        }
                    }

                    // 2. Category Filter Chip Strip
                    Flickable {
                        Layout.fillWidth: true
                        implicitHeight: 32
                        contentWidth: catRow.implicitWidth
                        contentHeight: height
                        clip: true
                        interactive: contentWidth > width
                        boundsBehavior: Flickable.StopAtBounds

                        Row {
                            id: catRow
                            spacing: 6
                            anchors.verticalCenter: parent.verticalCenter

                            Repeater {
                                model: (overlayWin.appCtrl && overlayWin.appCtrl.categories)
                                    ? overlayWin.appCtrl.categories
                                    : ["All"]

                                delegate: Glass.GlassPill {
                                    required property string modelData
                                    readonly property bool isCurrentCat: overlayWin.appCtrl
                                        && overlayWin.appCtrl.selectedCategory === modelData

                                    intensity: overlayWin.glassIntensity
                                    active: isCurrentCat
                                    horizontalPadding: 12
                                    verticalPadding: 4
                                    accessibleName: modelData
                                    onClicked: {
                                        if (overlayWin.appCtrl) {
                                            overlayWin.appCtrl.selectedCategory = modelData;
                                            overlayWin.selectedIndex = 0;
                                            overlayWin.contextMenuApp = null;
                                        }
                                        searchInput.forceActiveFocus();
                                    }

                                    Label {
                                        text: modelData
                                        font.pixelSize: 12
                                        font.weight: isCurrentCat ? Font.DemiBold : Font.Medium
                                        color: isCurrentCat ? Glass.GlassTokens.textPrimary : Glass.GlassTokens.textSecondary
                                    }
                                }
                            }
                        }
                    }

                    Glass.GlassDivider {
                        intensity: overlayWin.glassIntensity
                    }

                    // 3. Applications Grid + Empty State
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true

                        GridView {
                            id: gridView
                            anchors.fill: parent
                            clip: true
                            cellWidth: Math.max(96, Math.floor(width / overlayWin.clampedColumns))
                            cellHeight: 108
                            boundsBehavior: Flickable.StopAtBounds
                            model: (overlayWin.appCtrl && overlayWin.appCtrl.filteredApps)
                                ? overlayWin.appCtrl.filteredApps
                                : []

                            ScrollBar.vertical: ScrollBar {
                                policy: ScrollBar.AsNeeded
                            }

                            delegate: Item {
                                id: appTile
                                required property int index
                                required property var modelData

                                readonly property bool isSelected: index === overlayWin.selectedIndex
                                readonly property bool isHovered: tileMouse.containsMouse
                                readonly property bool isPinned: overlayWin.isAppPinned(modelData ? modelData.launcherUrl : "")

                                width: gridView.cellWidth
                                height: gridView.cellHeight

                                Rectangle {
                                    id: tileCard
                                    anchors.fill: parent
                                    anchors.margins: 4
                                    radius: 16
                                    color: (appTile.isSelected || appTile.isHovered)
                                        ? Glass.GlassTokens.pillHoverFill(overlayWin.glassIntensity)
                                        : "transparent"
                                    border.width: appTile.isSelected ? 1 : 0
                                    border.color: Glass.GlassTokens.specularTopColor(overlayWin.glassIntensity)
                                    scale: tileMouse.pressed ? 0.93 : 1.0

                                    Behavior on scale {
                                        NumberAnimation {
                                            duration: Glass.GlassTokens.animFast
                                            easing.type: Easing.OutCubic
                                        }
                                    }

                                    Behavior on color {
                                        ColorAnimation {
                                            duration: Glass.GlassTokens.animFast
                                            easing.type: Easing.OutCubic
                                        }
                                    }

                                    // Subtle Dock-pinned dot badge on hover or pinned state
                                    Rectangle {
                                        visible: appTile.isPinned && appTile.isHovered
                                        anchors.top: parent.top
                                        anchors.right: parent.right
                                        anchors.topMargin: 8
                                        anchors.rightMargin: 8
                                        width: 7
                                        height: 7
                                        radius: 3.5
                                        color: Glass.GlassTokens.accentColor
                                    }

                                    Column {
                                        anchors.centerIn: parent
                                        width: parent.width - 14
                                        spacing: 7

                                        Kirigami.Icon {
                                            anchors.horizontalCenter: parent.horizontalCenter
                                            implicitWidth: 52
                                            implicitHeight: 52
                                            roundToIconSize: false
                                            smooth: true
                                            source: (appTile.modelData && appTile.modelData.icon)
                                                ? appTile.modelData.icon
                                                : "application-x-executable"
                                            fallback: "application-x-executable"
                                        }

                                        Label {
                                            width: parent.width
                                            horizontalAlignment: Text.AlignHCenter
                                            text: (appTile.modelData && appTile.modelData.name) ? appTile.modelData.name : ""
                                            font.pixelSize: 12
                                            font.weight: appTile.isSelected ? Font.DemiBold : Font.Normal
                                            color: Glass.GlassTokens.textPrimary
                                            maximumLineCount: 2
                                            wrapMode: Text.WordWrap
                                            elide: Text.ElideRight
                                        }
                                    }

                                    MouseArea {
                                        id: tileMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        acceptedButtons: Qt.LeftButton | Qt.RightButton
                                        cursorShape: Qt.PointingHandCursor

                                        onEntered: {
                                            overlayWin.selectedIndex = appTile.index;
                                        }

                                        onClicked: function(mouse) {
                                            if (!appTile.modelData) {
                                                return;
                                            }
                                            if (mouse.button === Qt.RightButton) {
                                                overlayWin.selectedIndex = appTile.index;
                                                overlayWin.openContextMenuAt(appTile.modelData, appTile, mouse.x, mouse.y);
                                            } else {
                                                overlayWin.closeOverlay();
                                                overlayWin.launchRequested(appTile.modelData);
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Empty state
                        Column {
                            anchors.centerIn: parent
                            spacing: 8
                            visible: overlayWin.filteredCount === 0 && !(overlayWin.appCtrl && overlayWin.appCtrl.loading)

                            Kirigami.Icon {
                                anchors.horizontalCenter: parent.horizontalCenter
                                implicitWidth: 36
                                implicitHeight: 36
                                source: "view-app-grid"
                                isMask: true
                                color: Glass.GlassTokens.textMuted
                            }

                            Label {
                                anchors.horizontalCenter: parent.horizontalCenter
                                text: i18n("No matching applications")
                                font.pixelSize: 14
                                font.weight: Font.Medium
                                color: Glass.GlassTokens.textSecondary
                            }
                        }

                        // Loading state
                        BusyIndicator {
                            anchors.centerIn: parent
                            running: overlayWin.appCtrl && overlayWin.appCtrl.loading && overlayWin.filteredCount === 0
                            visible: running
                        }
                    }
                }

                // Backdrop click catcher when inline context menu is visible
                MouseArea {
                    anchors.fill: parent
                    visible: overlayWin.contextMenuApp !== null
                    onClicked: {
                        overlayWin.contextMenuApp = null;
                        searchInput.forceActiveFocus();
                    }
                }

                // Inline Liquid Glass Context Menu (Open / Pin to Dock / Unpin)
                Glass.GlassSurface {
                    id: contextCard
                    visible: overlayWin.contextMenuApp !== null
                    x: overlayWin.contextMenuX
                    y: overlayWin.contextMenuY
                    width: 204
                    height: contextCol.implicitHeight + 12
                    radius: 14
                    intensity: overlayWin.glassIntensity
                    tintMode: overlayWin.tintMode
                    fillOpacity: Glass.GlassTokens.isDark ? 0.88 : 0.92
                    enablePointerSheen: false

                    readonly property bool targetPinned: overlayWin.contextMenuApp
                        ? overlayWin.isAppPinned(overlayWin.contextMenuApp.launcherUrl)
                        : false

                    ColumnLayout {
                        id: contextCol
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 4

                        Label {
                            Layout.fillWidth: true
                            Layout.leftMargin: 8
                            Layout.rightMargin: 8
                            Layout.topMargin: 2
                            text: overlayWin.contextMenuApp ? overlayWin.contextMenuApp.name : ""
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }

                        Glass.GlassMenuItem {
                            Layout.fillWidth: true
                            text: i18n("Open Application")
                            iconName: "system-run-symbolic"
                            intensity: overlayWin.glassIntensity
                            onTriggered: {
                                const target = overlayWin.contextMenuApp;
                                overlayWin.contextMenuApp = null;
                                if (target) {
                                    overlayWin.closeOverlay();
                                    overlayWin.launchRequested(target);
                                }
                            }
                        }

                        Glass.GlassMenuItem {
                            Layout.fillWidth: true
                            text: contextCard.targetPinned ? i18n("Unpin from Dock") : i18n("Pin to Dock")
                            iconName: contextCard.targetPinned ? "window-unpin-symbolic" : "pin-symbolic"
                            intensity: overlayWin.glassIntensity
                            onTriggered: {
                                const target = overlayWin.contextMenuApp;
                                const shouldPin = !contextCard.targetPinned;
                                overlayWin.contextMenuApp = null;
                                if (target && target.launcherUrl) {
                                    overlayWin.pinToggled(target.launcherUrl, shouldPin);
                                }
                                searchInput.forceActiveFocus();
                            }
                        }
                    }
                }
            }
        }
    }
}
