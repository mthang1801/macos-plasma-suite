import QtQuick
import QtQuick.Controls as C

// Desktop-only streaming stop action row above the composer.
Item {
    id: scopeBar
    objectName: "aiScopeBar"
    clip: true

    required property AiTheme theme
    property bool showStopAction: false
    property bool stopEnabled: true
    property bool stopHadFocus: false
    signal stopRequested()
    signal stopHiddenWithFocus()

    implicitHeight: showStopAction ? stopBtn.implicitHeight : 0
    implicitWidth: showStopAction ? stopBtn.implicitWidth : 0

    function containsItem(item) {
        for (let p = item; p; p = p.parent) {
            if (p === scopeBar)
                return true
        }
        return false
    }

    C.ToolButton {
        id: stopBtn
        objectName: "aiScopeStop"
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        visible: scopeBar.showStopAction
        enabled: scopeBar.showStopAction && scopeBar.stopEnabled
        // Keep composer focus and active IME composition on mouse click.
        focusPolicy: Qt.TabFocus
        activeFocusOnTab: enabled && visible
        hoverEnabled: true
        opacity: 1
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 5
        rightPadding: 5
        topInset: 0
        bottomInset: 0
        leftInset: 0
        rightInset: 0
        implicitWidth: stopContentRow.implicitWidth + leftPadding + rightPadding
        implicitHeight: scopeBar.theme.wide ? 22 : 20
        Accessible.role: Accessible.Button
        Accessible.name: "Dừng trả lời"

        readonly property color ink: !enabled ? scopeBar.theme.disabled : scopeBar.theme.error

        onActiveFocusChanged: {
            if (activeFocus)
                scopeBar.stopHadFocus = true
            else if (visible && enabled)
                scopeBar.stopHadFocus = false
        }
        onVisibleChanged: {
            if (!visible && scopeBar.stopHadFocus) {
                scopeBar.stopHadFocus = false
                scopeBar.stopHiddenWithFocus()
            }
        }
        onEnabledChanged: {
            if (!enabled && scopeBar.stopHadFocus) {
                scopeBar.stopHadFocus = false
                scopeBar.stopHiddenWithFocus()
            }
        }

        PointHandler {
            onActiveChanged: if (active) stopBtn.focusReason = Qt.MouseFocusReason
        }

        background: Rectangle {
            radius: scopeBar.theme.button
            color: (stopBtn.hovered || stopBtn.down) && stopBtn.enabled
                ? scopeBar.theme.hover : "transparent"
            border.width: stopBtn.visualFocus ? scopeBar.theme.focus : 0
            border.color: scopeBar.theme.accent
        }

        contentItem: Item {
            implicitWidth: stopContentRow.implicitWidth
            implicitHeight: stopContentRow.implicitHeight

            Row {
                id: stopContentRow
                anchors.centerIn: parent
                spacing: 3

                AiGlyph {
                    anchors.verticalCenter: parent.verticalCenter
                    width: scopeBar.theme.small
                    height: scopeBar.theme.small
                    name: "stop"
                    color: stopBtn.ink
                }

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Dừng"
                    textFormat: Text.PlainText
                    maximumLineCount: 1
                    font.family: scopeBar.theme.sansFamily
                    font.pixelSize: scopeBar.theme.metaSize
                    font.weight: Font.Medium
                    lineHeightMode: Text.FixedHeight
                    lineHeight: scopeBar.theme.metaLine
                    color: stopBtn.ink
                }
            }
        }

        Keys.onReturnPressed: event => {
            if (!event.isAutoRepeat && enabled) {
                event.accepted = true
                focusReason = Qt.ShortcutFocusReason
                clicked()
            }
        }
        Keys.onEnterPressed: event => {
            if (!event.isAutoRepeat && enabled) {
                event.accepted = true
                focusReason = Qt.ShortcutFocusReason
                clicked()
            }
        }
        Keys.onSpacePressed: event => {
            if (!event.isAutoRepeat) {
                focusReason = Qt.ShortcutFocusReason
                event.accepted = false
            }
        }
        onClicked: if (scopeBar.showStopAction && scopeBar.stopEnabled) scopeBar.stopRequested()
    }
}
