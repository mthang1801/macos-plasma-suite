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

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null
    readonly property var hostWindow: popupRoot.Window.window
    readonly property Item effectiveVisualParent: (anchorPill && anchorPill.Window.window)
        ? anchorPill
        : ((fallbackAnchor && fallbackAnchor.Window.window) ? fallbackAnchor : null)

    signal closeRequested()
    signal runCommandRequested(string command)

    intensity: glassIntensity
    fillOpacity: menuOpacity
    showChrome: !popupHookAttached
    implicitWidth: Math.max(200, Math.min(380, popupWidth))
    implicitHeight: contentColumn.implicitHeight + (Glass.GlassTokens.paddingMenu * 2)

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

    onVisibleChanged: {
        if (visible) {
            Qt.callLater(tryAttachDialogGlass);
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
    Component.onDestruction: detachDialogGlass()

    onMenuModeChanged: sandboxNotice = ""

    function runSessionAction(actionLabel, callback) {
        if (popupRoot.sandboxMode) {
            popupRoot.sandboxNotice = i18n("Sandbox dry-run: blocked '%1'", actionLabel);
            console.info("[com.macosglass.topbar]", popupRoot.sandboxNotice);
            return;
        }
        popupRoot.closeRequested();
        callback();
    }

    ColumnLayout {
        id: contentColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: Glass.GlassTokens.paddingMenu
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
            visible: popupRoot.menuMode === "system"
            Layout.fillWidth: true
            spacing: 2

            Glass.GlassMenuItem {
                text: i18n("About This System")
                iconName: "help-about-symbolic"
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onTriggered: {
                    KCM.KCMLauncher.openInfoCenter("kcm_about-distro");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassMenuItem {
                text: i18n("System Settings…")
                iconName: "settings-configure-symbolic"
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onTriggered: {
                    KCM.KCMLauncher.openSystemSettings("");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassMenuItem {
                text: i18n("App Store (Discover)")
                iconName: "plasmadiscover"
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                onTriggered: {
                    popupRoot.runCommandRequested("kstart plasma-discover");
                    popupRoot.closeRequested();
                }
            }

            Glass.GlassDivider {
                intensity: popupRoot.glassIntensity
            }

            Glass.GlassMenuItem {
                text: i18n("Force Quit / System Monitor…")
                iconName: "utilities-system-monitor"
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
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
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canSuspend || popupRoot.sandboxMode
                onTriggered: popupRoot.runSessionAction("Sleep", function() {
                    sessionManagement.suspend();
                })
            }

            Glass.GlassMenuItem {
                visible: popupRoot.showPowerActions
                text: i18n("Restart…")
                iconName: "system-reboot-symbolic"
                showIcon: popupRoot.showMenuIcons
                destructive: true
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canReboot || popupRoot.sandboxMode
                onTriggered: popupRoot.runSessionAction("Restart", function() {
                    sessionManagement.requestReboot();
                })
            }

            Glass.GlassMenuItem {
                visible: popupRoot.showPowerActions
                text: i18n("Shut Down…")
                iconName: "system-shutdown-symbolic"
                showIcon: popupRoot.showMenuIcons
                destructive: true
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canShutdown || popupRoot.sandboxMode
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
                shortcutText: popupRoot.showMenuShortcuts ? "Meta+L" : ""
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canLock || popupRoot.sandboxMode
                onTriggered: popupRoot.runSessionAction("Lock Screen", function() {
                    sessionManagement.lock();
                })
            }

            Glass.GlassMenuItem {
                text: i18n("Log Out…")
                iconName: "system-log-out-symbolic"
                showIcon: popupRoot.showMenuIcons
                intensity: popupRoot.glassIntensity
                enabled: sessionManagement.canLogout || popupRoot.sandboxMode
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
                            : i18n("No active application window")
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
                visible: popupRoot.tracker.hasActiveWindow
                Layout.fillWidth: true
                spacing: 2

                Glass.GlassMenuItem {
                    text: i18n("New Window")
                    iconName: "window-new-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.canLaunchNewInstance
                    onTriggered: {
                        popupRoot.tracker.newWindow();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassDivider {
                    intensity: popupRoot.glassIntensity
                }

                Glass.GlassMenuItem {
                    text: i18n("Minimize")
                    iconName: "window-minimize-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isMinimizable
                    onTriggered: {
                        popupRoot.tracker.minimize();
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: popupRoot.tracker.isMaximized ? i18n("Restore") : i18n("Maximize")
                    iconName: "window-maximize-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isMaximizable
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
                    intensity: popupRoot.glassIntensity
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
                    destructive: true
                    intensity: popupRoot.glassIntensity
                    enabled: popupRoot.tracker.isClosable
                    onTriggered: {
                        popupRoot.tracker.closeWindow();
                        popupRoot.closeRequested();
                    }
                }
            }

            // Desktop fallback actions when no active window
            ColumnLayout {
                visible: !popupRoot.tracker.hasActiveWindow
                Layout.fillWidth: true
                spacing: 2

                Glass.GlassMenuItem {
                    text: i18n("Open File Manager")
                    iconName: "system-file-manager-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    onTriggered: {
                        popupRoot.runCommandRequested("kstart dolphin");
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("System Settings…")
                    iconName: "settings-configure-symbolic"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    onTriggered: {
                        KCM.KCMLauncher.openSystemSettings("");
                        popupRoot.closeRequested();
                    }
                }

                Glass.GlassMenuItem {
                    text: i18n("System Monitor")
                    iconName: "utilities-system-monitor"
                    showIcon: popupRoot.showMenuIcons
                    intensity: popupRoot.glassIntensity
                    onTriggered: {
                        popupRoot.runCommandRequested("kstart plasma-systemmonitor");
                        popupRoot.closeRequested();
                    }
                }
            }
        }

        // === Mode 3: Unified Global App Menu (Native DBusMenu + Smart Fallback) ===
        ColumnLayout {
            id: appMenuSection
            visible: popupRoot.menuMode === "appmenu"
            Layout.fillWidth: true
            spacing: 2

            // Submenu breadcrumb back row
            Glass.GlassMenuItem {
                visible: popupRoot.menuController ? popupRoot.menuController.submenuStack.length > 0 : false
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
                visible: popupRoot.menuController ? popupRoot.menuController.submenuStack.length > 0 : false
                intensity: popupRoot.glassIntensity
            }

            Label {
                visible: popupRoot.menuController ? popupRoot.menuController.loadingMenu : false
                Layout.fillWidth: true
                Layout.margins: 10
                text: i18n("Loading menu…")
                font.pixelSize: 12
                color: Glass.GlassTokens.textMuted
            }

            Flickable {
                id: menuFlickable
                readonly property int listHeight: Math.min(menuItemsCol.implicitHeight, 440)
                visible: Boolean(popupRoot.menuController
                    && !popupRoot.menuController.loadingMenu
                    && popupRoot.menuController.currentMenuItems.length > 0)
                Layout.fillWidth: true
                Layout.preferredHeight: listHeight
                Layout.minimumHeight: listHeight
                Layout.maximumHeight: listHeight
                implicitHeight: listHeight
                contentWidth: width
                contentHeight: menuItemsCol.implicitHeight
                clip: menuItemsCol.implicitHeight > 440
                boundsBehavior: Flickable.StopAtBounds

                Connections {
                    target: popupRoot.menuController
                    function onActiveMenuKeyChanged() { menuFlickable.contentY = 0; }
                    function onCurrentMenuItemsChanged() { menuFlickable.contentY = 0; }
                }

                ScrollBar.vertical: ScrollBar {
                    policy: ScrollBar.AsNeeded
                }

                Column {
                    id: menuItemsCol
                    width: menuFlickable.width
                    spacing: 2

                    Repeater {
                        model: popupRoot.menuController ? popupRoot.menuController.currentMenuItems : []

                        Item {
                            id: rowDelegate
                            required property var modelData
                            readonly property string entryType: (modelData && modelData.type) ? String(modelData.type) : "item"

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
                                iconName: String((rowDelegate.modelData && rowDelegate.modelData.iconName) || "")
                                shortcutText: popupRoot.showMenuShortcuts
                                    ? String((rowDelegate.modelData && rowDelegate.modelData.shortcut) || "")
                                    : ""
                                showIcon: popupRoot.showMenuIcons
                                destructive: Boolean(rowDelegate.modelData && rowDelegate.modelData.destructive === true)
                                checkable: Boolean(rowDelegate.modelData && rowDelegate.modelData.checkable === true)
                                checked: Boolean(rowDelegate.modelData && rowDelegate.modelData.checked === true)
                                hasSubmenu: Boolean(rowDelegate.modelData && rowDelegate.modelData.hasSubmenu === true)
                                enabled: !rowDelegate.modelData || rowDelegate.modelData.enabled !== false
                                intensity: popupRoot.glassIntensity
                                onTriggered: popupRoot.menuController.triggerItem(rowDelegate.modelData)
                            }
                        }
                    }
                }
            }

            Label {
                visible: !popupRoot.menuController
                    || (!popupRoot.menuController.loadingMenu
                        && popupRoot.menuController.currentMenuItems.length === 0)
                Layout.fillWidth: true
                Layout.margins: 10
                text: i18n("No menu items available")
                font.pixelSize: 12
                color: Glass.GlassTokens.textMuted
            }
        }
    }
}

