import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Dialogs
import org.kde.kirigami as Kirigami
import org.kde.draganddrop as DragAndDrop
import "shared" as Glass

ColumnLayout {
    id: shelfView

    required property var shelfCtrl
    property int glassIntensity: 1
    property int tintMode: 0
    readonly property bool fileDialogOpen: filePicker.visible

    spacing: 8

    FileDialog {
        id: filePicker
        title: i18n("Add Files to Dynamic Island Shelf")
        fileMode: FileDialog.OpenFiles
        onAccepted: {
            if (shelfView.shelfCtrl && selectedFiles && selectedFiles.length > 0) {
                shelfView.shelfCtrl.addUrls(selectedFiles);
            }
        }
    }

    function extractDropPayload(event) {
        if (!event || !event.mimeData) {
            return null;
        }
        if (event.mimeData.urls && event.mimeData.urls.length > 0) {
            return event.mimeData.urls;
        }
        if (event.mimeData.url && String(event.mimeData.url).length > 0) {
            return [String(event.mimeData.url)];
        }
        if (event.mimeData.text && String(event.mimeData.text).length > 0) {
            return String(event.mimeData.text);
        }
        return null;
    }

    // Top Drop Zone
    Rectangle {
        id: dropZone
        Layout.fillWidth: true
        implicitHeight: (shelfCtrl && shelfCtrl.count > 0) ? 46 : 74
        radius: 12
        color: zoneDropArea.containsDrag
            ? Qt.rgba(0.06, 0.48, 0.98, 0.24)
            : (Glass.GlassTokens.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.06) : Qt.rgba(0.05, 0.08, 0.14, 0.05))
        border.width: 1
        border.color: zoneDropArea.containsDrag
            ? Glass.GlassTokens.accentColor
            : Glass.GlassTokens.outerBorderColor(shelfView.glassIntensity)

        Behavior on color {
            ColorAnimation { duration: Glass.GlassTokens.animFast }
        }

        RowLayout {
            anchors.centerIn: parent
            width: Math.min(parent.width - 24, implicitWidth)
            spacing: 8

            Kirigami.Icon {
                implicitWidth: 18
                implicitHeight: 18
                source: "document-import-symbolic"
                isMask: true
                color: zoneDropArea.containsDrag ? Glass.GlassTokens.accentColor : Glass.GlassTokens.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }

            Label {
                text: zoneDropArea.containsDrag
                    ? i18n("Release to stage on Shelf")
                    : ((shelfCtrl && shelfCtrl.count > 0)
                        ? i18n("Drop more files here or onto the top pill")
                        : i18n("Drop files here to hold across windows"))
                font.pixelSize: 12
                font.weight: zoneDropArea.containsDrag ? Font.DemiBold : Font.Normal
                color: zoneDropArea.containsDrag ? Glass.GlassTokens.textPrimary : Glass.GlassTokens.textSecondary
                elide: Text.ElideRight
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
            }
        }

        DragAndDrop.DropArea {
            id: zoneDropArea
            anchors.fill: parent

            onDragEnter: function(event) {
                if (event && typeof event.accept === "function") {
                    event.accept(Qt.CopyAction);
                }
            }
            onDrop: function(event) {
                const payload = shelfView.extractDropPayload(event);
                if (payload && shelfView.shelfCtrl) {
                    shelfView.shelfCtrl.addUrls(payload);
                }
                if (event && typeof event.accept === "function") {
                    event.accept(Qt.CopyAction);
                }
            }
        }
    }

    // Staged Files List
    Flickable {
        id: shelfFlickable
        readonly property int listHeight: Math.min(shelfCol.implicitHeight, 210)
        visible: Boolean(shelfCtrl && shelfCtrl.count > 0)
        Layout.fillWidth: true
        Layout.preferredHeight: listHeight
        Layout.minimumHeight: listHeight
        Layout.maximumHeight: listHeight
        implicitHeight: listHeight
        contentWidth: width
        contentHeight: shelfCol.implicitHeight
        clip: shelfCol.implicitHeight > 210
        boundsBehavior: Flickable.StopAtBounds

        ScrollBar.vertical: ScrollBar {
            id: shelfScroll
            policy: ScrollBar.AsNeeded
            implicitWidth: 6
            contentItem: Rectangle {
                implicitWidth: 4
                radius: 2
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, shelfScroll.pressed || shelfScroll.hovered ? 0.50 : 0.28)
                    : Qt.rgba(0.0, 0.0, 0.0, shelfScroll.pressed || shelfScroll.hovered ? 0.44 : 0.24)
            }
            background: Item {}
        }

        Column {
            id: shelfCol
            width: shelfScroll.visible
                ? Math.max(0, shelfFlickable.width - 10)
                : shelfFlickable.width
            spacing: 5

            Repeater {
                model: shelfCtrl ? shelfCtrl.items : []

                Glass.GlassTile {
                    id: fileRowCard
                    required property var modelData
                    required property int index

                    width: shelfCol.width
                    implicitHeight: 46
                    height: 46
                    shape: "pill"
                    clickable: false
                    intensity: shelfView.glassIntensity
                    tintMode: shelfView.tintMode

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 8
                        anchors.rightMargin: 6
                        spacing: 6

                        // Draggable Handle + Preview Area
                        Item {
                            Layout.fillWidth: true
                            Layout.fillHeight: true

                            DragAndDrop.DragArea {
                                id: itemDragArea
                                anchors.fill: parent
                                supportedActions: Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
                                defaultAction: Qt.CopyAction
                                mimeData.urls: [fileRowCard.modelData.uri]
                                mimeData.url: fileRowCard.modelData.uri
                                mimeData.text: fileRowCard.modelData.path
                                onDragActiveChanged: {
                                    if (shelfView.shelfCtrl) {
                                        shelfView.shelfCtrl.draggingOut = dragActive;
                                    }
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    spacing: 8

                                    Rectangle {
                                        implicitWidth: 30
                                        implicitHeight: 30
                                        radius: 8
                                        clip: true
                                        color: Glass.GlassTokens.isDark
                                            ? Qt.rgba(1.0, 1.0, 1.0, 0.09)
                                            : Qt.rgba(0.05, 0.08, 0.14, 0.07)
                                        Layout.alignment: Qt.AlignVCenter

                                        Image {
                                            id: thumbImg
                                            anchors.fill: parent
                                            source: fileRowCard.modelData.isImage ? fileRowCard.modelData.uri : ""
                                            fillMode: Image.PreserveAspectCrop
                                            asynchronous: true
                                            visible: fileRowCard.modelData.isImage && status === Image.Ready
                                        }

                                        Kirigami.Icon {
                                            anchors.centerIn: parent
                                            width: 18
                                            height: 18
                                            visible: !thumbImg.visible
                                            source: fileRowCard.modelData.iconName || "unknown"
                                        }
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.alignment: Qt.AlignVCenter
                                        spacing: 1

                                        Label {
                                            Layout.fillWidth: true
                                            text: String(fileRowCard.modelData.name || "")
                                            font.pixelSize: 12
                                            font.weight: Font.DemiBold
                                            color: Glass.GlassTokens.textPrimary
                                            elide: Text.ElideMiddle
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: {
                                                const sz = String(fileRowCard.modelData.sizeText || "");
                                                const par = String(fileRowCard.modelData.parentName || "");
                                                if (sz.length > 0 && par.length > 0) return sz + " · " + par;
                                                return sz.length > 0 ? sz : par;
                                            }
                                            font.pixelSize: 10
                                            color: Glass.GlassTokens.textMuted
                                            elide: Text.ElideRight
                                        }
                                    }
                                }
                            }
                        }

                        // Action Buttons (sibling to DragArea so clicks do not start drags)
                        Row {
                            spacing: 1
                            Layout.alignment: Qt.AlignVCenter

                            ToolButton {
                                implicitWidth: 24
                                implicitHeight: 24
                                icon.name: "document-open-symbolic"
                                flat: true
                                ToolTip.visible: hovered
                                ToolTip.text: i18n("Open")
                                onClicked: shelfView.shelfCtrl.openItem(fileRowCard.modelData)
                            }

                            ToolButton {
                                implicitWidth: 24
                                implicitHeight: 24
                                icon.name: "folder-open-symbolic"
                                flat: true
                                ToolTip.visible: hovered
                                ToolTip.text: i18n("Reveal in Dolphin")
                                onClicked: shelfView.shelfCtrl.revealItem(fileRowCard.modelData)
                            }

                            ToolButton {
                                implicitWidth: 24
                                implicitHeight: 24
                                icon.name: "edit-copy-symbolic"
                                flat: true
                                ToolTip.visible: hovered
                                ToolTip.text: i18n("Copy path")
                                onClicked: shelfView.shelfCtrl.copyItemPath(fileRowCard.modelData)
                            }

                            ToolButton {
                                implicitWidth: 24
                                implicitHeight: 24
                                icon.name: "window-close-symbolic"
                                flat: true
                                ToolTip.visible: hovered
                                ToolTip.text: i18n("Remove from Shelf")
                                onClicked: shelfView.shelfCtrl.removeAt(fileRowCard.index)
                            }
                        }
                    }
                }
            }
        }
    }

    // Status Toast & Footer Actions
    RowLayout {
        Layout.fillWidth: true
        spacing: 6

        // Drag All pill when multiple files staged
        Glass.GlassTile {
            visible: Boolean(shelfCtrl && shelfCtrl.count > 1)
            implicitWidth: dragAllRow.implicitWidth + 18
            implicitHeight: 28
            shape: "pill"
            active: true
            clickable: false
            intensity: shelfView.glassIntensity
            tintMode: shelfView.tintMode

            DragAndDrop.DragArea {
                anchors.fill: parent
                supportedActions: Qt.CopyAction | Qt.MoveAction | Qt.LinkAction
                defaultAction: Qt.CopyAction
                mimeData.urls: shelfView.shelfCtrl ? shelfView.shelfCtrl.allUris() : []
                onDragActiveChanged: {
                    if (shelfView.shelfCtrl) {
                        shelfView.shelfCtrl.draggingOut = dragActive;
                    }
                }

                RowLayout {
                    id: dragAllRow
                    anchors.centerIn: parent
                    spacing: 4

                    Kirigami.Icon {
                        implicitWidth: 12
                        implicitHeight: 12
                        source: "transform-move-symbolic"
                        isMask: true
                        color: "#FFFFFF"
                    }

                    Label {
                        text: i18n("Drag All (%1)", shelfCtrl ? shelfCtrl.count : 0)
                        font.pixelSize: 11
                        font.weight: Font.DemiBold
                        color: "#FFFFFF"
                    }
                }
            }
        }

        Glass.GlassTile {
            implicitWidth: addRow.implicitWidth + 18
            implicitHeight: 28
            shape: "pill"
            intensity: shelfView.glassIntensity
            tintMode: shelfView.tintMode
            onClicked: filePicker.open()

            RowLayout {
                id: addRow
                anchors.centerIn: parent
                spacing: 4

                Kirigami.Icon {
                    implicitWidth: 12
                    implicitHeight: 12
                    source: "list-add-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                Label {
                    text: i18n("Add Files…")
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    color: Glass.GlassTokens.textPrimary
                }
            }
        }

        Label {
            Layout.fillWidth: true
            visible: Boolean(shelfCtrl && shelfCtrl.statusMessage.length > 0)
            text: shelfCtrl ? shelfCtrl.statusMessage : ""
            font.pixelSize: 10
            color: Glass.GlassTokens.textMuted
            elide: Text.ElideRight
        }

        Item {
            visible: !(shelfCtrl && shelfCtrl.statusMessage.length > 0)
            Layout.fillWidth: true
        }

        Glass.GlassTile {
            visible: Boolean(shelfCtrl && shelfCtrl.count > 0)
            implicitWidth: clearLbl.implicitWidth + 18
            implicitHeight: 28
            shape: "pill"
            intensity: shelfView.glassIntensity
            tintMode: shelfView.tintMode
            onClicked: {
                if (shelfCtrl) {
                    shelfCtrl.clearAll();
                }
            }

            Label {
                id: clearLbl
                anchors.centerIn: parent
                text: i18n("Clear")
                font.pixelSize: 11
                font.weight: Font.Medium
                color: Glass.GlassTokens.destructiveColor
            }
        }
    }
}

