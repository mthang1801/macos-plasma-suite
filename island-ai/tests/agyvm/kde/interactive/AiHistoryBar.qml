import QtQuick
import QtQuick.Templates as T

// Bottom action bar and bulk delete confirmation for history selection mode.
Rectangle {
    id: bar
    objectName: "aiHistoryBar"

    required property AiTheme theme
    property int selectedCount: 0
    property int maxCount: 1000
    property bool hasLive: false
    property bool loadingAll: false
    property bool pending: false
    property bool downloadEnabled: true
    property bool deleteAllowed: true
    property bool confirming: false
    // Whether the page has room for the line that says a deletion is final.
    property bool finalFits: true
    readonly property bool finalShown: confirming && finalFits

    readonly property bool countOk: selectedCount > 0 && selectedCount <= maxCount
    readonly property bool canDownload: downloadEnabled && !loadingAll && !pending && countOk
    readonly property bool canMutate: !loadingAll && !pending && countOk && !hasLive
    readonly property bool canDelete: canMutate && deleteAllowed
    readonly property real innerRoom: Math.max(0, width - 4 * theme.unit - 6 * theme.gap)
    readonly property alias deleteButton: deleteBtn

    signal downloadRequested()
    signal archiveRequested(bool byKey)
    signal deleteRequested(bool byKey)
    signal confirmCancelRequested(bool byKey)
    signal confirmDeleteRequested(bool byKey)

    function inConfirm(item) {
        for (let p = item; p; p = p.parent)
            if (p === confirmCancelBtn || p === confirmDeleteBtn)
                return true
        return false
    }

    function focusCancel(byKey) {
        const reason = byKey ? Qt.TabFocusReason : Qt.MouseFocusReason
        confirmCancelBtn.forceActiveFocus(reason)
        if ("focusReason" in confirmCancelBtn)
            confirmCancelBtn.focusReason = reason
    }

    implicitHeight: theme.shelf + (finalShown ? theme.metaLine : 0)
    height: implicitHeight
    radius: theme.radius
    color: confirming ? theme.errTint : theme.raised

    component BarButton: T.AbstractButton {
        id: btn
        required property string glyph
        required property string label
        required property color activeInk
        property bool byKeyFlag: false

        height: bar.theme.control
        y: Math.round((bar.height - height) / 2)
        padding: 0
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: true
        hoverEnabled: true
        Accessible.name: label

        Keys.onReturnPressed: event => {
            if (!event.isAutoRepeat) {
                focusReason = Qt.ShortcutFocusReason
                byKeyFlag = true
                clicked()
                byKeyFlag = false
            }
        }
        Keys.onEnterPressed: event => {
            if (!event.isAutoRepeat) {
                focusReason = Qt.ShortcutFocusReason
                byKeyFlag = true
                clicked()
                byKeyFlag = false
            }
        }
        Keys.onSpacePressed: event => {
            focusReason = Qt.ShortcutFocusReason
            event.accepted = false
        }

        background: Rectangle {
            radius: bar.theme.button
            color: btn.enabled && (btn.hovered || btn.down) ? bar.theme.hover : "transparent"
            border.width: btn.visualFocus ? bar.theme.focus : 0
            border.color: bar.theme.accent
        }

        contentItem: Item {
            Row {
                anchors.centerIn: parent
                spacing: 4

                AiGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: bar.theme.icon
                    name: btn.glyph
                    color: btn.enabled ? btn.activeInk : bar.theme.disabled
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: btn.label
                    textFormat: Text.PlainText
                    font.family: bar.theme.sansFamily
                    font.pixelSize: bar.theme.labelSize
                    font.weight: Font.Medium
                    lineHeightMode: Text.FixedHeight
                    lineHeight: bar.theme.labelLine
                    color: btn.enabled ? btn.activeInk : bar.theme.disabled
                }
            }
        }
    }

    Item {
        anchors.fill: parent
        visible: !bar.confirming

        BarButton {
            id: downloadBtn
            objectName: "aiHistoryBarDownload"
            x: bar.theme.unit
            width: bar.innerRoom * 1.1 / 3.1 + 2 * bar.theme.gap
            enabled: bar.canDownload
            glyph: "download"
            label: "Tải .zip"
            activeInk: bar.theme.accent
            onClicked: bar.downloadRequested()
        }

        BarButton {
            id: archiveBtn
            objectName: "aiHistoryBarArchive"
            x: downloadBtn.x + downloadBtn.width + bar.theme.unit
            width: bar.innerRoom / 3.1 + 2 * bar.theme.gap
            enabled: bar.canMutate
            glyph: "archive"
            label: "Lưu trữ"
            activeInk: bar.theme.text
            onClicked: bar.archiveRequested(byKeyFlag || visualFocus)
        }

        BarButton {
            id: deleteBtn
            objectName: "aiHistoryBarDelete"
            x: archiveBtn.x + archiveBtn.width + bar.theme.unit
            width: Math.max(0, bar.width - bar.theme.unit - x)
            enabled: bar.canDelete
            glyph: "trash"
            label: "Xóa"
            activeInk: bar.theme.error
            onClicked: bar.deleteRequested(byKeyFlag || visualFocus)
        }
    }

    Item {
        anchors.fill: parent
        visible: bar.confirming

        Text {
            id: question
            objectName: "aiHistoryBarConfirmText"
            x: bar.theme.gap
            y: Math.round((bar.height - height - (bar.finalShown ? bar.theme.metaLine : 0)) / 2)
            width: Math.min(Math.ceil(implicitWidth), Math.max(0, confirmActions.x - bar.theme.gap - x))
            height: bar.theme.labelLine
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            text: "Xóa " + bar.selectedCount + " cuộc trò chuyện khỏi Island?"
            textFormat: Text.PlainText
            font.family: bar.theme.sansFamily
            font.pixelSize: bar.theme.labelSize
            font.weight: Font.Medium
            lineHeightMode: Text.FixedHeight
            lineHeight: bar.theme.labelLine
            color: bar.theme.text
        }

        Text {
            objectName: "aiHistoryBarFinal"
            visible: bar.finalShown
            x: question.x
            y: question.y + question.height
            width: Math.min(Math.ceil(implicitWidth), Math.max(0, confirmActions.x - bar.theme.gap - x))
            elide: Text.ElideRight
            text: "Không thể hoàn tác."
            textFormat: Text.PlainText
            font.family: bar.theme.sansFamily
            font.pixelSize: bar.theme.metaSize
            lineHeightMode: Text.FixedHeight
            lineHeight: bar.theme.metaLine
            color: bar.theme.secondary
        }

        Row {
            id: confirmActions
            x: bar.width - bar.theme.gap - width
            y: Math.round((bar.height - height) / 2)
            spacing: bar.theme.unit

            AiAction {
                id: confirmCancelBtn
                objectName: "aiHistoryBarConfirmCancel"
                theme: bar.theme
                text: "Hủy"
                sidePadding: bar.theme.gap
                onClicked: bar.confirmCancelRequested(confirmCancelBtn.visualFocus)
            }

            AiConfirmAction {
                id: confirmDeleteBtn
                objectName: "aiHistoryBarConfirmDelete"
                theme: bar.theme
                text: "Xóa"
                sidePadding: bar.theme.gap
                enabled: bar.confirming && bar.countOk && !bar.hasLive && !bar.loadingAll && bar.deleteAllowed
                onConfirmed: byKey => bar.confirmDeleteRequested(byKey)
            }
        }
    }
}
