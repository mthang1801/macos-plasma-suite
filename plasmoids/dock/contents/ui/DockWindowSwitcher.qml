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
    id: switcherDlg

    property Item anchorItem: null
    property var tasksModel: null
    property int glassIntensity: 1
    property int tintMode: 0
    property real menuOpacity: 0.34

    property int taskRow: -1
    property string appName: ""
    property var appIcon: ""
    property int childCount: 0
    property bool canLaunchNew: false
    property bool hasPopulatedMulti: false

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null
    readonly property bool containsPointer: contentSurface.pointerInside

    signal activateChildRequested(int row, int childRow)
    signal closeChildRequested(int row, int childRow)
    signal newInstanceRequested(int row)
    signal exposeAppRequested()

    visible: false
    visualParent: (anchorItem && anchorItem.Window.window)
        ? (anchorItem.popupAnchor ? anchorItem.popupAnchor : anchorItem)
        : null
    location: Plasmoid.location !== PlasmaCore.Types.Floating
        ? Plasmoid.location
        : PlasmaCore.Types.BottomEdge
    type: PlasmaCore.Dialog.Tooltip
    flags: Qt.ToolTip | Qt.WindowDoesNotAcceptFocus | Qt.FramelessWindowHint
    hideOnWindowDeactivate: false
    backgroundHints: PlasmaCore.Dialog.StandardBackground

    function openForTask(item, info) {
        if (!item || !item.Window.window || !info) {
            return;
        }
        if (switcherDlg.visible && switcherDlg.anchorItem === item && switcherDlg.taskRow === info.row) {
            appName = String(info.appName || i18n("Application"));
            appIcon = info.appIcon || "application-x-executable";
            childCount = Number(info.childCount || 0);
            canLaunchNew = info.canLaunchNew === true;
            return;
        }
        anchorItem = item;
        hasPopulatedMulti = false;
        taskRow = info.row;
        appName = String(info.appName || i18n("Application"));
        appIcon = info.appIcon || "application-x-executable";
        childCount = Number(info.childCount || 0);
        canLaunchNew = info.canLaunchNew === true;
        Qt.callLater(function() {
            if (switcherDlg.taskRow >= 0) {
                switcherDlg.visible = true;
                Qt.callLater(switcherDlg.tryAttachDialogGlass);
            }
        });
    }

    function closeSwitcher() {
        visible = false;
    }

    function findDialogBackground(item, depth) {
        if (!item || depth > 4) {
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
                        || pathStr.indexOf("dialogs/background") !== -1
                        || pathStr.indexOf("widgets/tooltip") !== -1) {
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
        const rootSearch = switcherDlg.contentItem || (switcherDlg.mainItem ? switcherDlg.mainItem.parent : null);
        const bg = findDialogBackground(rootSearch, 0);
        if (bg && bg.parent) {
            dialogBgItem = bg;
            dialogGlassBackdrop = dialogGlassComponent.createObject(bg.parent);
        }
    }

    onVisibleChanged: function() {
        if (switcherDlg.visible) {
            Qt.callLater(tryAttachDialogGlass);
        } else {
            hasPopulatedMulti = false;
            taskRow = -1;
        }
    }
    Component.onDestruction: detachDialogGlass()

    mainItem: Glass.GlassSurface {
        id: contentSurface

        readonly property bool pointerInside: switcherHover.hovered

        HoverHandler {
            id: switcherHover
            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
        }

        Binding {
            target: switcherDlg.dialogBgItem
            property: "opacity"
            value: 0
            when: switcherDlg.popupHookAttached
            restoreMode: Binding.RestoreBindingOrValue
        }

        Component {
            id: dialogGlassComponent

            Glass.GlassSurface {
                anchors.fill: switcherDlg.dialogBgItem
                z: -100
                radius: 16
                intensity: switcherDlg.glassIntensity
                fillOpacity: switcherDlg.menuOpacity
                tintMode: switcherDlg.tintMode
                enablePointerSheen: false
                visible: switcherDlg.dialogBgItem !== null && switcherDlg.visible
            }
        }

        DelegateModel {
            id: windowsModel
            model: (switcherDlg.taskRow >= 0 && switcherDlg.tasksModel)
                ? switcherDlg.tasksModel
                : null
            rootIndex: (model && switcherDlg.taskRow >= 0)
                ? switcherDlg.tasksModel.makeModelIndex(switcherDlg.taskRow)
                : undefined

            onCountChanged: {
                if (count > 1) {
                    switcherDlg.hasPopulatedMulti = true;
                } else if (switcherDlg.visible && switcherDlg.hasPopulatedMulti && count <= 1) {
                    Qt.callLater(switcherDlg.closeSwitcher);
                }
            }
        }

        intensity: switcherDlg.glassIntensity
        fillOpacity: switcherDlg.menuOpacity
        tintMode: switcherDlg.tintMode
        showChrome: !switcherDlg.popupHookAttached
        radius: 16
        enablePointerSheen: false

        readonly property int desiredWidth: Math.max(296, Math.min(720, mainCol.implicitWidth + 20))
        readonly property int desiredHeight: mainCol.implicitHeight + 20

        implicitWidth: desiredWidth
        implicitHeight: desiredHeight
        Layout.preferredWidth: desiredWidth
        Layout.preferredHeight: desiredHeight
        Layout.minimumWidth: desiredWidth
        Layout.minimumHeight: desiredHeight

        ColumnLayout {
            id: mainCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 8

            // Header bar: app icon, title, App Exposé & New Window actions
            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                Kirigami.Icon {
                    implicitWidth: 18
                    implicitHeight: 18
                    source: switcherDlg.appIcon || "application-x-executable"
                    roundToIconSize: false
                }

                Label {
                    text: switcherDlg.appName
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }

                Label {
                    text: i18n("%1 windows", Math.max(windowsModel.count, switcherDlg.childCount))
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textMuted
                }

                Glass.GlassTile {
                    shape: "pill"
                    intensity: switcherDlg.glassIntensity
                    tintMode: switcherDlg.tintMode
                    implicitWidth: exposeRow.implicitWidth + 14
                    implicitHeight: 24
                    accessibleName: i18n("Show All Windows")
                    onClicked: {
                        switcherDlg.closeSwitcher();
                        switcherDlg.exposeAppRequested();
                    }

                    RowLayout {
                        id: exposeRow
                        anchors.centerIn: parent
                        spacing: 4

                        Kirigami.Icon {
                            implicitWidth: 12
                            implicitHeight: 12
                            source: "virtual-desktops-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.textPrimary
                        }

                        Label {
                            text: i18n("Exposé")
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: Glass.GlassTokens.textPrimary
                        }
                    }
                }

                Glass.GlassTile {
                    visible: switcherDlg.canLaunchNew
                    shape: "circle"
                    intensity: switcherDlg.glassIntensity
                    tintMode: switcherDlg.tintMode
                    implicitWidth: 24
                    implicitHeight: 24
                    accessibleName: i18n("New Window")
                    onClicked: {
                        switcherDlg.newInstanceRequested(switcherDlg.taskRow);
                        switcherDlg.closeSwitcher();
                    }

                    ToolTip.visible: hovered
                    ToolTip.text: i18n("New Window")

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 13
                        height: 13
                        source: "list-add-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }
                }
            }

            // Horizontal window cards strip
            Flickable {
                readonly property int expectedCardsW: {
                    const cnt = Math.min(4, Math.max(2, switcherDlg.childCount));
                    return (cnt * 168) + (Math.max(0, cnt - 1) * 8);
                }
                Layout.fillWidth: true
                Layout.preferredWidth: Math.max(cardsRow.implicitWidth, expectedCardsW)
                Layout.preferredHeight: Math.max(68, cardsRow.implicitHeight)
                implicitWidth: Math.max(cardsRow.implicitWidth, expectedCardsW)
                implicitHeight: Math.max(68, cardsRow.implicitHeight)
                contentWidth: cardsRow.implicitWidth
                contentHeight: cardsRow.implicitHeight
                clip: true
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds

                RowLayout {
                    id: cardsRow
                    spacing: 8

                    Repeater {
                        model: windowsModel

                        delegate: Glass.GlassTile {
                            id: winCard

                            required property int index
                            required property var model

                            readonly property bool isWinActive: model.IsActive === true
                            readonly property bool isWinMinimized: model.IsMinimized === true
                            readonly property bool isWinClosable: model.IsClosable === true
                            readonly property bool isWinUrgent: model.IsDemandingAttention === true

                            shape: "card"
                            active: isWinActive
                            intensity: switcherDlg.glassIntensity
                            tintMode: switcherDlg.tintMode
                            fillOpacity: isWinActive ? -1 : (Glass.GlassTokens.isDark ? 0.34 : 0.56)
                            implicitWidth: 168
                            implicitHeight: 68
                            accessibleName: String(model.display || switcherDlg.appName)

                            onClicked: {
                                switcherDlg.activateChildRequested(switcherDlg.taskRow, index);
                                switcherDlg.closeSwitcher();
                            }

                            ColumnLayout {
                                anchors.fill: parent
                                anchors.margins: 9
                                spacing: 5

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6

                                    Rectangle {
                                        implicitWidth: 7
                                        implicitHeight: 7
                                        radius: 3.5
                                        color: {
                                            if (winCard.isWinUrgent) return "#FF9F0A";
                                            if (winCard.isWinActive) return "#ffffff";
                                            if (winCard.isWinMinimized) return Glass.GlassTokens.textMuted;
                                            return "#30D158";
                                        }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: winCard.isWinActive
                                            ? i18n("Active")
                                            : (winCard.isWinMinimized ? i18n("Minimized") : i18n("Window"))
                                        font.pixelSize: 10
                                        font.weight: Font.DemiBold
                                        color: winCard.isWinActive
                                            ? Qt.rgba(1, 1, 1, 0.90)
                                            : Glass.GlassTokens.textMuted
                                        elide: Text.ElideRight
                                    }

                                    Glass.GlassTile {
                                        visible: winCard.isWinClosable
                                        shape: "circle"
                                        intensity: switcherDlg.glassIntensity
                                        implicitWidth: 20
                                        implicitHeight: 20
                                        accessibleName: i18n("Close Window")
                                        onClicked: switcherDlg.closeChildRequested(switcherDlg.taskRow, index)

                                        Kirigami.Icon {
                                            anchors.centerIn: parent
                                            width: 11
                                            height: 11
                                            source: "window-close-symbolic"
                                            isMask: true
                                            color: winCard.isWinActive ? "#ffffff" : Glass.GlassTokens.textPrimary
                                        }
                                    }
                                }

                                Label {
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    text: String(winCard.model.display || switcherDlg.appName)
                                    font.pixelSize: 11
                                    font.weight: winCard.isWinActive ? Font.DemiBold : Font.Medium
                                    color: winCard.isWinActive ? "#ffffff" : Glass.GlassTokens.textPrimary
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 2
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

