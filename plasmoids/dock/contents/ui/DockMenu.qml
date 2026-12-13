import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import QtQml.Models
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid
import "shared" as Glass

PlasmaCore.Dialog {
    id: menuDlg

    property Item anchorItem: null
    property var tasksModel: null
    property int glassIntensity: 1
    property int tintMode: 0
    property real menuOpacity: 0.34
    property bool sandboxMode: false

    // Menu state
    property string menuKind: "task" // "task" | "downloads" | "trash"
    property int taskRow: -1
    property int totalTaskRows: 0
    property string appName: ""
    property var appIcon: ""
    property var launcherUrl: ""
    property bool isWindow: false
    property bool isLauncher: false
    property bool hasLauncher: false
    property bool isGroupParent: false
    property int childCount: 0
    property bool canLaunchNew: false
    property bool isClosable: false
    property bool isMinimizable: false
    property bool isMinimized: false
    property bool trashEmpty: true
    property int trashCount: 0
    property string noticeText: ""

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null

    signal launchNewRequested(int row)
    signal toggleMinimizeRequested(int row)
    signal togglePinRequested(var url, bool currentlyPinned)
    signal moveTaskRequested(int row, int targetRow)
    signal closeTaskRequested(int row)
    signal activateChildRequested(int row, int childRow)
    signal closeChildRequested(int row, int childRow)
    signal exposeAppRequested()
    signal openTrashRequested()
    signal emptyTrashRequested()
    signal openFolderRequested(string folderKind)

    visible: false
    visualParent: (anchorItem && anchorItem.Window.window) ? anchorItem : null
    location: Plasmoid.location !== PlasmaCore.Types.Floating
        ? Plasmoid.location
        : PlasmaCore.Types.BottomEdge
    type: PlasmaCore.Dialog.PopupMenu
    hideOnWindowDeactivate: true
    backgroundHints: PlasmaCore.Dialog.StandardBackground

    function openTaskMenu(item, info) {
        if (!item || !item.Window.window || !info) {
            return;
        }
        anchorItem = item;
        menuKind = "task";
        taskRow = info.row;
        totalTaskRows = info.totalRows;
        appName = String(info.appName || i18n("Application"));
        appIcon = info.appIcon || "application-x-executable";
        launcherUrl = info.launcherUrl || "";
        isWindow = info.isWindow === true;
        isLauncher = info.isLauncher === true;
        hasLauncher = info.hasLauncher === true;
        isGroupParent = info.isGroupParent === true;
        childCount = Number(info.childCount || 0);
        canLaunchNew = info.canLaunchNew === true;
        isClosable = info.isClosable === true;
        isMinimizable = info.isMinimizable === true;
        isMinimized = info.isMinimized === true;
        noticeText = "";
        Qt.callLater(function() {
            menuDlg.visible = true;
            Qt.callLater(menuDlg.tryAttachDialogGlass);
        });
    }

    function openTrashMenu(item, count, isEmptyFlag) {
        if (!item || !item.Window.window) {
            return;
        }
        anchorItem = item;
        menuKind = "trash";
        taskRow = -1;
        trashCount = Number(count || 0);
        trashEmpty = isEmptyFlag === true;
        noticeText = "";
        Qt.callLater(function() {
            menuDlg.visible = true;
            Qt.callLater(menuDlg.tryAttachDialogGlass);
        });
    }

    function openDownloadsMenu(item) {
        if (!item || !item.Window.window) {
            return;
        }
        anchorItem = item;
        menuKind = "downloads";
        taskRow = -1;
        noticeText = "";
        Qt.callLater(function() {
            menuDlg.visible = true;
            Qt.callLater(menuDlg.tryAttachDialogGlass);
        });
    }

    function closeMenu() {
        visible = false;
    }

    function findDialogBackground(item, depth) {
        if (!item || depth > 3) {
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
        if (!visible) {
            return;
        }
        if (popupHookAttached) {
            return;
        }
        const rootSearch = menuDlg.contentItem || (menuDlg.mainItem ? menuDlg.mainItem.parent : null);
        const bg = findDialogBackground(rootSearch, 0);
        if (bg && bg.parent) {
            dialogBgItem = bg;
            dialogGlassBackdrop = dialogGlassComponent.createObject(bg.parent);
        }
    }

    onVisibleChanged: function() {
        if (menuDlg.visible) {
            Qt.callLater(tryAttachDialogGlass);
        } else {
            menuDlg.noticeText = "";
        }
    }
    Component.onDestruction: detachDialogGlass()

    mainItem: Glass.GlassSurface {
        id: contentSurface

        // Non-visual helpers live inside mainItem because PlasmaCore.Dialog's default property is QQuickItem* mainItem
        Binding {
            target: menuDlg.dialogBgItem
            property: "opacity"
            value: 0
            when: menuDlg.popupHookAttached
            restoreMode: Binding.RestoreBindingOrValue
        }

        Component {
            id: dialogGlassComponent

            Glass.GlassSurface {
                anchors.fill: menuDlg.dialogBgItem
                z: -100
                radius: 12
                intensity: menuDlg.glassIntensity
                fillOpacity: menuDlg.menuOpacity
                tintMode: menuDlg.tintMode
                enablePointerSheen: false
                visible: menuDlg.dialogBgItem !== null && menuDlg.visible
            }
        }

        DelegateModel {
            id: childWindowsModel
            model: (menuDlg.visible
                    && menuDlg.menuKind === "task"
                    && menuDlg.isGroupParent
                    && menuDlg.taskRow >= 0
                    && menuDlg.tasksModel)
                ? menuDlg.tasksModel
                : null
            rootIndex: (model && menuDlg.taskRow >= 0)
                ? menuDlg.tasksModel.makeModelIndex(menuDlg.taskRow)
                : undefined
        }

        intensity: menuDlg.glassIntensity
        fillOpacity: menuDlg.menuOpacity
        tintMode: menuDlg.tintMode
        showChrome: !menuDlg.popupHookAttached
        radius: 12
        enablePointerSheen: false

        implicitWidth: Math.max(228, Math.min(340, menuCol.implicitWidth + 16))
        implicitHeight: menuCol.implicitHeight + 16
        Layout.preferredWidth: implicitWidth
        Layout.preferredHeight: implicitHeight
        Layout.minimumWidth: implicitWidth
        Layout.minimumHeight: implicitHeight

        ColumnLayout {
            id: menuCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 8
            spacing: 3

            Label {
                visible: menuDlg.noticeText.length > 0
                Layout.fillWidth: true
                text: menuDlg.noticeText
                font.pixelSize: 11
                color: "#FF9F0A"
                wrapMode: Text.WordWrap
                leftPadding: 6
                rightPadding: 6
            }

            // === TASK MENU ===
            RowLayout {
                visible: menuDlg.menuKind === "task"
                Layout.fillWidth: true
                Layout.leftMargin: 8
                Layout.rightMargin: 8
                Layout.topMargin: 2
                Layout.bottomMargin: 2
                spacing: 8

                Kirigami.Icon {
                    implicitWidth: 18
                    implicitHeight: 18
                    source: menuDlg.appIcon || "application-x-executable"
                    roundToIconSize: false
                }

                Label {
                    Layout.fillWidth: true
                    text: menuDlg.appName
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                }
            }

            // Grouped child windows list
            Repeater {
                model: (menuDlg.menuKind === "task" && menuDlg.isGroupParent) ? childWindowsModel : 0

                delegate: RowLayout {
                    required property int index
                    required property var model

                    Layout.fillWidth: true
                    spacing: 4

                    Glass.GlassMenuItem {
                        Layout.fillWidth: true
                        text: String(model.display || menuDlg.appName)
                        iconName: model.IsActive === true
                            ? "media-playback-start-symbolic"
                            : "window-symbolic"
                        intensity: menuDlg.glassIntensity
                        onTriggered: {
                            menuDlg.activateChildRequested(menuDlg.taskRow, index);
                            menuDlg.closeMenu();
                        }
                    }

                    Glass.GlassTile {
                        visible: model.IsClosable === true
                        shape: "circle"
                        implicitWidth: 24
                        implicitHeight: 24
                        intensity: menuDlg.glassIntensity
                        onClicked: menuDlg.closeChildRequested(menuDlg.taskRow, index)

                        Kirigami.Icon {
                            anchors.centerIn: parent
                            width: 12
                            height: 12
                            source: "window-close-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.textPrimary
                        }
                    }
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && menuDlg.isGroupParent && menuDlg.childCount > 1
                text: i18n("Show All Windows (App Exposé)")
                iconName: "virtual-desktops-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.closeMenu();
                    menuDlg.exposeAppRequested();
                }
            }

            Glass.GlassDivider {
                visible: menuDlg.menuKind === "task"
                intensity: menuDlg.glassIntensity
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && (menuDlg.canLaunchNew || menuDlg.isLauncher)
                text: menuDlg.isLauncher ? i18n("Open %1", menuDlg.appName) : i18n("New Window")
                iconName: "window-new-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.launchNewRequested(menuDlg.taskRow);
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && String(menuDlg.launcherUrl || "").length > 0
                text: menuDlg.hasLauncher ? i18n("Remove from Dock") : i18n("Keep in Dock")
                iconName: menuDlg.hasLauncher ? "window-unpin-symbolic" : "window-pin-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.togglePinRequested(menuDlg.launcherUrl, menuDlg.hasLauncher);
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && menuDlg.totalTaskRows > 1
                enabled: menuDlg.taskRow > 0
                text: i18n("Move Left")
                iconName: "go-previous-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.moveTaskRequested(menuDlg.taskRow, menuDlg.taskRow - 1);
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && menuDlg.totalTaskRows > 1
                enabled: menuDlg.taskRow >= 0 && menuDlg.taskRow < (menuDlg.totalTaskRows - 1)
                text: i18n("Move Right")
                iconName: "go-next-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.moveTaskRequested(menuDlg.taskRow, menuDlg.taskRow + 1);
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && menuDlg.isWindow && !menuDlg.isGroupParent && menuDlg.isMinimizable
                text: menuDlg.isMinimized ? i18n("Restore Window") : i18n("Minimize")
                iconName: menuDlg.isMinimized ? "window-restore-symbolic" : "window-minimize-symbolic"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.toggleMinimizeRequested(menuDlg.taskRow);
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassDivider {
                visible: menuDlg.menuKind === "task" && menuDlg.isWindow && menuDlg.isClosable
                intensity: menuDlg.glassIntensity
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "task" && menuDlg.isWindow && menuDlg.isClosable
                text: (menuDlg.isGroupParent && menuDlg.childCount > 1)
                    ? i18n("Close All (%1)", menuDlg.childCount)
                    : i18n("Quit")
                iconName: "application-exit-symbolic"
                destructive: true
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.closeTaskRequested(menuDlg.taskRow);
                    menuDlg.closeMenu();
                }
            }

            // === TRASH MENU ===
            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "trash"
                text: menuDlg.trashEmpty
                    ? i18n("Open Trash (Empty)")
                    : i18n("Open Trash (%1 items)", menuDlg.trashCount)
                iconName: menuDlg.trashEmpty ? "user-trash" : "user-trash-full"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.openTrashRequested();
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "trash"
                enabled: !menuDlg.trashEmpty
                text: i18n("Empty Trash")
                iconName: "trash-empty-symbolic"
                destructive: true
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    if (menuDlg.sandboxMode) {
                        menuDlg.noticeText = i18n("Sandbox guard: Empty Trash disabled");
                    } else {
                        menuDlg.emptyTrashRequested();
                        menuDlg.closeMenu();
                    }
                }
            }

            // === DOWNLOADS MENU ===
            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "downloads"
                text: i18n("Open Downloads")
                iconName: "folder-downloads"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.openFolderRequested("downloads");
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "downloads"
                text: i18n("Open Home Folder")
                iconName: "user-home"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.openFolderRequested("home");
                    menuDlg.closeMenu();
                }
            }

            Glass.GlassMenuItem {
                visible: menuDlg.menuKind === "downloads"
                text: i18n("Open Documents")
                iconName: "folder-documents"
                intensity: menuDlg.glassIntensity
                onTriggered: {
                    menuDlg.openFolderRequested("documents");
                    menuDlg.closeMenu();
                }
            }
        }
    }
}
