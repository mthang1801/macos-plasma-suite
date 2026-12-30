import QtQuick
import QtQuick.Templates as T

// Desktop reasoning-effort dropdown following the AiMenu/AiPopup pattern,
// using per-row aiEffortIcon glyphs alongside the selection check.
AiPopup {
    id: menu
    objectName: "aiEffortMenu"

    property var effortList: []
    property var effortGlyphFor: null
    property int current: -1
    property real widest: 0
    property bool suppressCloseSignal: false
    readonly property int effortIconSize: 14
    readonly property int effortCount: Array.isArray(effortList) ? effortList.length : 0

    signal effortChosen(string value, string name, bool isCurrent)
    signal pointerChosen()
    signal closedByUser()

    readonly property alias coverGuard: guard
    readonly property bool coversOpener: live && panel !== null && anchorItem !== null
        && y < anchorAt.y + anchorItem.height && y + height > anchorAt.y
        && x < anchorAt.x + anchorItem.width && x + width > anchorAt.x

    function currentEffortIdx() {
        for (let i = 0; i < effortCount; ++i) {
            if (effortList[i] && effortList[i].Current === true)
                return i
        }
        return -1
    }

    function sayMark() {
        if (!opened || !keyboard || current < 0 || current >= effortCount)
            return
        const e = effortList[current]
        if (e)
            say(String(e.Name !== undefined ? e.Name : "") + ", " + (current + 1) + "/" + effortCount)
    }

    function step(delta) {
        if (effortCount === 0)
            return
        const from = current < 0 && delta < 0 ? effortCount : current
        const next = from + delta
        if (next >= 0 && next < effortCount) {
            current = next
            reveal(rows.itemAt(next))
        }
    }

    function activate(index) {
        if (index < 0 || index >= effortCount)
            return
        const e = effortList[index]
        if (!e)
            return
        const value = String(e.Value !== undefined ? e.Value : "")
        const name = String(e.Name !== undefined ? e.Name : "")
        const isCurrent = Boolean(e.Current === true)
        const byKeys = keyboard
        close()
        effortChosen(value, name, isCurrent)
        if (!byKeys)
            pointerChosen()
    }

    function closeSilently() {
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    function measure() {
        let most = 0
        for (let i = 0; i < rows.count; ++i) {
            if (rows.itemAt(i))
                most = Math.max(most, rows.itemAt(i).implicitWidth)
        }
        widest = most
    }

    menuWidth: Math.max(theme ? theme.reviewMenu : 144, Math.ceil(widest + leftPadding + rightPadding))
    bodyHeight: theme ? effortCount * theme.control : 0

    onEffortListChanged: {
        if (effortCount === 0)
            current = -1
        else if (current >= effortCount)
            current = effortCount - 1
    }
    onCurrentChanged: sayMark()
    onAboutToShow: {
        guard.restart()
        measure()
        const idx = currentEffortIdx()
        current = opener && opener.visualFocus === true ? (idx >= 0 ? idx : (effortCount > 0 ? 0 : -1)) : -1
    }
    onOpened: {
        if (current >= 0)
            reveal(rows.itemAt(current))
        sayMark()
    }
    onClosed: {
        if (!suppressCloseSignal)
            closedByUser()
    }

    onKeyPressed: event => {
        if (event.key === Qt.Key_Down || event.key === Qt.Key_Tab) {
            keyboard = true
            step(1)
        } else if (event.key === Qt.Key_Up || event.key === Qt.Key_Backtab) {
            keyboard = true
            step(-1)
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) {
            if (!event.isAutoRepeat) {
                keyboard = true
                activate(current >= 0 ? current : currentEffortIdx())
            }
        } else {
            return
        }
        event.accepted = true
    }

    // Fixed row height avoids hidden Column implicitHeight staying 0 after effortList refreshes.
    Item {
        id: column
        width: menu.innerWidth
        height: menu.bodyHeight

        Repeater {
            id: rows
            model: menu.effortList
            onItemAdded: menu.measure()
            onItemRemoved: menu.measure()

            delegate: T.ItemDelegate {
                id: row
                required property var modelData
                required property int index
                readonly property string value: modelData && modelData.Value !== undefined ? String(modelData.Value) : ""
                readonly property string name: modelData && modelData.Name !== undefined ? String(modelData.Name) : ""
                readonly property bool isCurrent: Boolean(modelData && modelData.Current === true)
                readonly property color ink: isCurrent ? menu.theme.accent : menu.theme.text

                objectName: "aiEffortRow"
                text: name
                highlighted: menu.current === index
                focusPolicy: Qt.NoFocus
                hoverEnabled: true
                y: index * menu.theme.control
                width: column.width
                height: menu.theme.control
                implicitWidth: leftPadding + rightPadding + menu.effortIconSize + 8
                    + Math.ceil(entryText.implicitWidth) + 8 + menu.theme.icon
                onImplicitWidthChanged: menu.measure()
                leftPadding: 8
                rightPadding: 8

                Connections {
                    target: menu
                    function onStirred(where) {
                        if (menu.under(row, where)) {
                            menu.keyboard = false
                            menu.current = row.index
                        }
                    }
                }
                onClicked: {
                    menu.keyboard = false
                    menu.activate(row.index)
                }

                Accessible.role: Accessible.MenuItem
                Accessible.name: row.name
                Accessible.checkable: true
                Accessible.checked: row.isCurrent

                contentItem: Item {
                    Row {
                        height: parent.height
                        spacing: 8

                        AiGlyph {
                            objectName: "aiEffortIcon"
                            anchors.verticalCenter: parent.verticalCenter
                            width: menu.effortIconSize
                            weight: 2.2
                            name: menu.effortGlyphFor ? menu.effortGlyphFor(row.value, row.name) : "effortDefault"
                            color: row.ink
                        }

                        Text {
                            id: entryText
                            anchors.verticalCenter: parent.verticalCenter
                            width: Math.min(implicitWidth, Math.max(0, row.availableWidth
                                - menu.effortIconSize - 8 - menu.theme.icon - 8))
                            text: row.name
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.labelSize
                            font.weight: Font.Medium
                            color: row.ink
                        }
                    }

                    AiGlyph {
                        visible: row.isCurrent
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        width: menu.theme.icon
                        name: "check"
                        color: row.ink
                    }
                }

                background: Rectangle {
                    radius: menu.theme.button
                    color: row.isCurrent ? menu.theme.bubble
                        : row.highlighted ? menu.theme.hover : "transparent"
                    border.width: menu.keyboard && row.highlighted ? menu.theme.focus : 0
                    border.color: menu.theme.accent
                }
            }
        }
    }

    MouseArea {
        anchors.fill: column
        enabled: menu.coversOpener && guard.running
        acceptedButtons: Qt.AllButtons

        Timer {
            id: guard
            interval: Qt.styleHints.mouseDoubleClickInterval
        }
    }
}
