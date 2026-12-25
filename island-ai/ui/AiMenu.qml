import QtQuick
import QtQuick.Templates as T

AiPopup {
    id: menu

    property list<QtObject> entries
    property int current: -1
    // False where one more Enter must not act.
    property bool marksFirst: true
    // The widest row, for a menu as wide as its words.
    property real widest: 0

    // Where the menu belongs, while a row of a list has it on loan.
    property Item home: null
    property bool lent: false

    function openAt(item) {
        if (item !== anchorItem) {
            if (!lent)
                home = anchorItem
            lent = true
            anchorItem = item
        }
        open()
    }

    onClosed: {
        // A row is let go: it may scroll away or be deleted.
        if (lent) {
            lent = false
            anchorItem = home
        }
    }

    // Lying over what opened it, it must not take the second click of that double click.
    readonly property alias coverGuard: guard
    readonly property bool coversOpener: live && panel !== null && anchorItem !== null
        && y < anchorAt.y + anchorItem.height && y + height > anchorAt.y
        && x < anchorAt.x + anchorItem.width && x + width > anchorAt.x

    function usable(index) {
        const entry = entries[index]
        return !!entry && entry.enabled && !entry.separator && !entry.note && !entry.status
    }

    // "<row>, <n>/<total>", counting only rows that can be taken.
    function sayMark() {
        if (!opened || !keyboard || !usable(current))
            return
        let at = 0, total = 0
        for (let i = 0; i < entries.length; ++i) {
            if (!usable(i))
                continue
            ++total
            if (i <= current)
                at = total
        }
        say(entries[current].text + ", " + at + "/" + total)
    }
    onCurrentChanged: sayMark()
    onOpened: sayMark()

    function step(delta) {
        // Up from no row starts at the last one.
        const from = current < 0 && delta < 0 ? entries.length : current
        for (let i = from + delta; i >= 0 && i < entries.length; i += delta) {
            if (usable(i)) {
                current = i
                reveal(rows.itemAt(i))
                return
            }
        }
    }

    function activate(index) {
        if (!usable(index))
            return
        const entry = entries[index]
        close()
        entry.triggered()
    }

    function measure() {
        let most = 0
        for (let i = 0; i < rows.count; ++i) {
            if (rows.itemAt(i))
                most = Math.max(most, rows.itemAt(i).implicitWidth)
        }
        widest = most
    }

    bodyHeight: column.implicitHeight

    onAboutToShow: {
        guard.restart()
        // A menu that takes no focus is walked by what owns it.
        if (!focus)
            return
        // A mark says where the keys are: the pointer brings its own.
        let first = marksFirst && opener && opener.visualFocus === true ? 0 : entries.length
        while (first < entries.length && !usable(first))
            ++first
        current = first < entries.length ? first : -1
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
                activate(current)
            }
        } else {
            return
        }
        event.accepted = true
    }

    Column {
        id: column
        width: menu.innerWidth

        Repeater {
            id: rows
            model: menu.entries
            onItemAdded: menu.measure()
            onItemRemoved: menu.measure()

            delegate: Item {
                id: slot
                required property var modelData
                required property int index

                width: column.width
                implicitWidth: row.implicitWidth
                onImplicitWidthChanged: menu.measure()
                // The line under the status entry has 4 px below it.
                height: row.height + (modelData.status ? 4 : 0)

                T.ItemDelegate {
                    id: row
                    signal triggered()

                    readonly property var entry: slot.modelData
                    readonly property bool plain: !entry.separator && !entry.note
                    readonly property color ink: entry.status || entry.note ? menu.theme.secondary
                        : !entry.enabled ? menu.theme.disabled
                        : entry.danger ? menu.theme.error
                        : entry.checked ? menu.theme.accent : menu.theme.text

                    objectName: entry.objectName
                    text: entry.text
                    enabled: entry.enabled && plain && !entry.status
                    highlighted: menu.current === slot.index && menu.usable(slot.index)
                    focusPolicy: Qt.NoFocus
                    hoverEnabled: true
                    width: slot.width
                    // A rule has a margin around it.
                    height: entry.separator ? 9
                        : entry.note ? noteText.implicitHeight + 8 : menu.theme.control
                    // From what the texts need, never from what they were given.
                    implicitWidth: entry.separator ? 0 : leftPadding + rightPadding
                        + (entry.note ? Math.ceil(noteText.implicitWidth) : Math.ceil(entryText.implicitWidth)
                            + (entry.icon.length > 0 ? menu.theme.icon + 8 : 0)
                            + (entry.checked ? menu.theme.icon + 8 : 0))
                    leftPadding: entry.note && !menu.theme.wide ? 0 : 8
                    rightPadding: leftPadding
                    Connections {
                        target: menu
                        function onStirred(where) {
                            if (menu.usable(slot.index) && menu.under(row, where)) {
                                menu.keyboard = false
                                menu.current = slot.index
                            }
                        }
                    }
                    onClicked: triggered()
                    onTriggered: menu.activate(slot.index)
                    Accessible.role: entry.separator ? Accessible.Separator
                        : entry.note || entry.status ? Accessible.StaticText : Accessible.MenuItem
                    Accessible.name: entry.text
                    Accessible.checkable: entry.checked
                    Accessible.checked: entry.checked

                    contentItem: Item {
                        // What the row is written in.
                        readonly property color color: row.ink

                        Row {
                            visible: row.plain
                            height: parent.height
                            spacing: 8

                            AiGlyph {
                                visible: row.entry.icon.length > 0
                                anchors.verticalCenter: parent.verticalCenter
                                width: menu.theme.icon
                                name: row.entry.icon || "info"
                                color: row.ink
                            }

                            Text {
                                id: entryText
                                anchors.verticalCenter: parent.verticalCenter
                                width: Math.min(implicitWidth, Math.max(0, row.availableWidth
                                    - (row.entry.icon.length > 0 ? menu.theme.icon + 8 : 0)
                                    - (row.entry.checked ? menu.theme.icon + 8 : 0)))
                                text: row.entry.text
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                font.family: menu.theme.sansFamily
                                font.pixelSize: menu.theme.labelSize
                                font.weight: Font.Medium
                                color: row.ink
                            }
                        }

                        AiGlyph {
                            visible: row.entry.checked && row.plain
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: menu.theme.icon
                            name: "check"
                            color: row.ink
                        }

                        Text {
                            id: noteText
                            visible: row.entry.note
                            width: parent.width
                            y: 4
                            text: row.entry.note ? row.entry.text : ""
                            textFormat: Text.PlainText
                            wrapMode: Text.WordWrap
                            font.family: menu.theme.sansFamily
                            font.pixelSize: menu.theme.metaSize
                            lineHeight: menu.theme.metaLine
                            lineHeightMode: Text.FixedHeight
                            color: row.ink
                        }
                    }

                    background: Rectangle {
                        radius: row.entry.status ? 0 : menu.theme.button
                        color: !row.plain ? "transparent" : row.entry.checked ? menu.theme.bubble
                            : row.highlighted ? menu.theme.hover : "transparent"
                        border.width: menu.keyboard && row.highlighted ? menu.theme.focus : 0
                        border.color: menu.theme.accent

                        Rectangle {
                            visible: row.entry.status || row.entry.separator
                            x: row.entry.separator ? 8 : 0
                            y: row.entry.separator ? 4 : parent.height
                            width: parent.width - 2 * x
                            height: 1
                            color: menu.theme.hairline
                        }
                    }
                }
            }
        }
    }

    // It only swallows clicks: keys pass, and nothing looks disabled.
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
