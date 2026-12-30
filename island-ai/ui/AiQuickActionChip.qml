import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T

// Selected quick-action chip above the composer with plain-text label,
// resolved-prompt hint tooltip, pin toggle, and remove control.
Item {
    id: chip
    objectName: "aiQuickActionChip"
    clip: true

    required property AiTheme theme
    property var action: null
    readonly property string actionLabel: action && action.label ? String(action.label) : ""
    readonly property string actionPrompt: action && action.prompt ? String(action.prompt) : ""
    readonly property bool actionPinned: Boolean(action && action.pinned === true)
    property bool hadFocus: false

    signal togglePinRequested()
    signal removeRequested()
    signal hiddenWithFocus()

    implicitHeight: action ? pill.implicitHeight : 0
    implicitWidth: action ? pill.implicitWidth : 0

    function containsItem(item) {
        for (let p = item; p; p = p.parent) {
            if (p === chip)
                return true
        }
        return false
    }

    onVisibleChanged: {
        if (!visible && hadFocus) {
            hadFocus = false
            hiddenWithFocus()
        }
    }

    Rectangle {
        id: pill
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
        width: Math.min(parent.width, row.implicitWidth + 12)
        implicitWidth: row.implicitWidth + 12
        implicitHeight: chip.theme.wide ? 22 : 20
        radius: chip.theme.button
        color: chip.actionPinned ? chip.theme.bubble : chip.theme.panel
        border.width: chip.theme.line
        border.color: chip.actionPinned ? chip.theme.accent : chip.theme.outline

        HoverHandler {
            id: pillHover
        }

        Accessible.role: Accessible.Grouping
        Accessible.name: chip.actionPinned
            ? ("Tác vụ đã ghim: " + chip.actionLabel)
            : ("Tác vụ: " + chip.actionLabel)
        Accessible.description: chip.actionPrompt

        T.ToolTip {
            id: hintTip
            objectName: "aiQuickActionTip"
            text: chip.actionPrompt
            delay: 350
            visible: chip.visible && chip.actionPrompt.length > 0
                && (pillHover.hovered || pinBtn.visualFocus || removeBtn.visualFocus)
            x: 0
            y: -height - chip.theme.unit
            width: Math.min(Math.ceil(hintText.implicitWidth) + leftPadding + rightPadding,
                Math.max(120, chip.theme.panelWidth - 2 * chip.theme.pad))
            topPadding: 5
            bottomPadding: 5
            leftPadding: 8
            rightPadding: 8
            background: Rectangle {
                radius: chip.theme.button
                color: chip.theme.text
            }
            contentItem: Text {
                id: hintText
                text: hintTip.text
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.family: chip.theme.sansFamily
                font.pixelSize: chip.theme.metaSize
                font.weight: Font.Normal
                color: chip.theme.panel
            }
        }

        Row {
            id: row
            anchors.left: parent.left
            anchors.leftMargin: 6
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4

            AiGlyph {
                anchors.verticalCenter: parent.verticalCenter
                width: chip.theme.small
                height: chip.theme.small
                name: "bolt"
                color: chip.actionPinned ? chip.theme.accent : chip.theme.secondary
            }

            Text {
                id: labelText
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(Math.ceil(implicitWidth),
                    Math.max(24, chip.width - 12 - chip.theme.small - 4 - 2 * (btnSize + 4)))
                readonly property real btnSize: chip.theme.wide ? 18 : 16
                text: chip.actionLabel
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: chip.theme.sansFamily
                font.pixelSize: chip.theme.metaSize
                font.weight: Font.Medium
                lineHeightMode: Text.FixedHeight
                lineHeight: chip.theme.metaLine
                color: chip.actionPinned ? chip.theme.accent : chip.theme.text
            }

            C.ToolButton {
                id: pinBtn
                objectName: "aiQuickActionPin"
                anchors.verticalCenter: parent.verticalCenter
                width: chip.theme.wide ? 18 : 16
                height: width
                padding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                checkable: true
                checked: chip.actionPinned
                // Keep composer focus and active IME composition on mouse click.
                focusPolicy: Qt.TabFocus
                activeFocusOnTab: chip.visible
                hoverEnabled: true
                Accessible.role: Accessible.CheckBox
                Accessible.name: checked ? "Bỏ ghim tác vụ" : "Ghim tác vụ"
                Accessible.checkable: true
                Accessible.checked: checked
                Accessible.description: chip.actionPrompt

                onActiveFocusChanged: chip.hadFocus = activeFocus || removeBtn.activeFocus
                PointHandler {
                    onActiveChanged: if (active) pinBtn.focusReason = Qt.MouseFocusReason
                }
                Keys.onReturnPressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.togglePinRequested()
                    }
                }
                Keys.onEnterPressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.togglePinRequested()
                    }
                }
                Keys.onSpacePressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.togglePinRequested()
                    }
                }
                onClicked: chip.togglePinRequested()

                background: Rectangle {
                    radius: chip.theme.corner
                    color: pinBtn.hovered || pinBtn.down ? chip.theme.hover : "transparent"
                    border.width: pinBtn.visualFocus ? chip.theme.focus : 0
                    border.color: chip.theme.accent
                }
                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: chip.theme.small
                        name: chip.actionPinned ? "unpin" : "pin"
                        color: chip.actionPinned ? chip.theme.accent : chip.theme.secondary
                    }
                }
            }

            C.ToolButton {
                id: removeBtn
                objectName: "aiQuickActionRemove"
                anchors.verticalCenter: parent.verticalCenter
                width: chip.theme.wide ? 18 : 16
                height: width
                padding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                focusPolicy: Qt.TabFocus
                activeFocusOnTab: chip.visible
                hoverEnabled: true
                Accessible.role: Accessible.Button
                Accessible.name: "Bỏ tác vụ"

                onActiveFocusChanged: chip.hadFocus = activeFocus || pinBtn.activeFocus
                PointHandler {
                    onActiveChanged: if (active) removeBtn.focusReason = Qt.MouseFocusReason
                }
                Keys.onReturnPressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.removeRequested()
                    }
                }
                Keys.onEnterPressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.removeRequested()
                    }
                }
                Keys.onSpacePressed: event => {
                    if (!event.isAutoRepeat) {
                        event.accepted = true
                        chip.removeRequested()
                    }
                }
                onClicked: chip.removeRequested()

                background: Rectangle {
                    radius: chip.theme.corner
                    color: removeBtn.hovered || removeBtn.down ? chip.theme.hover : "transparent"
                    border.width: removeBtn.visualFocus ? chip.theme.focus : 0
                    border.color: chip.theme.accent
                }
                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: chip.theme.small - 1
                        name: "close"
                        color: chip.actionPinned ? chip.theme.accent : chip.theme.secondary
                    }
                }
            }
        }
    }
}
