import QtQuick
import QtQuick.Controls as C

// What every menu of the tab shares: the frame, the place 4 px from what opened
// it, inside the panel, and a body that scrolls when the panel is too small.
C.Popup {
    id: popup

    property AiTheme theme
    property Item anchorItem: null
    // What opened it: a press on it is left to it, and Esc goes back to it.
    property Item opener: anchorItem
    property Item panel: null
    property bool above: true
    property real menuWidth: theme ? theme.settingsMenu : 176
    property real bodyHeight: 0
    // Room left free between a menu above and its anchor, for a notice there.
    property real bottomOffset: 0
    // Slides over its anchor rather than scroll.
    property bool whole: false
    // Whether the menu was opened or walked through with keys; a ring is drawn then.
    property bool keyboard: false
    default property alias body: holder.data
    signal keyPressed(var event)

    // A highlight follows the pointer only once it has moved since the menu opened.
    property bool pointerMoved: false
    signal stirred(point where)

    // The panel's memory of the pointer, shared by its menus.
    readonly property HoverHandler pointer: panel && panel.pointerWatch ? panel.pointerWatch : frameWatch
    readonly property Connections moves: Connections {
        target: popup.pointer
        function onMovedTo(where) {
            if (popup.live) {
                popup.pointerMoved = true
                popup.stirred(where)
            }
        }
    }

    // Whether the place is on the item and on what clips it.
    function under(item, where) {
        for (let at = item; at; at = at.parent) {
            if ((at === item || at.clip) && !at.contains(at.mapFromItem(null, where.x, where.y)))
                return false
        }
        return true
    }

    // A closed menu reads nothing of the panel, so that scrolling and resizing pass it
    // by. It keeps the place and size it had; its rows stay laid out at that width.
    property bool live: false
    property rect held: Qt.rect(0, 0, 176, 0)
    readonly property real gap: 4
    readonly property real edge: 4
    // One row in its frame.
    readonly property real least: theme ? theme.control + topPadding + bottomPadding : 0
    readonly property real innerWidth: Math.max(0, width - leftPadding - rightPadding)
    readonly property point anchorAt: live ? onPanel(anchorItem) : Qt.point(0, 0)
    readonly property real room: !live ? 0 : !panel || !anchorItem ? 10000 : Math.max(0, above
        ? anchorAt.y - gap - bottomOffset - edge
        : panel.height - anchorAt.y - anchorItem.height - gap - edge)

    // Every x and y on the way is read here, so that the menu follows its anchor.
    function onPanel(from) {
        let x = 0, y = 0
        for (let item = from; item && item !== panel; item = item.parent) {
            x += item.x
            y += item.y
        }
        return Qt.point(x, y)
    }

    function reveal(item) {
        if (!item)
            return
        const top = item.mapToItem(holder, 0, 0).y
        const most = Math.max(0, flick.contentHeight - flick.height)
        if (top < flick.contentY)
            flick.contentY = Math.max(0, top)
        else if (top + item.height > flick.contentY + flick.height)
            flick.contentY = Math.min(most, top + item.height - flick.height)
    }

    // Esc. Any other way of closing leaves the focus where the user put it.
    function dismiss() {
        const back = opener
        close()
        if (back && back.visible) {
            back.forceActiveFocus(Qt.ShortcutFocusReason)
            // Closing may have handed the focus back already, without a ring.
            if ("focusReason" in back)
                back.focusReason = Qt.ShortcutFocusReason
        }
    }

    function pressedInPanel(at) {
        if (!(closePolicy & (C.Popup.CloseOnPressOutside | C.Popup.CloseOnPressOutsideParent)))
            return
        if (opener && opener.visible && opener.contains(opener.mapFromItem(panel, at.x, at.y)))
            return
        close()
    }

    parent: panel
    modal: false
    focus: true
    enter: null
    // Empty, not null: org.kde.desktop reads popup.exit.running.
    exit: Transition {}
    // The parent is the panel: this is a press outside the tab. One inside it is seen below.
    closePolicy: C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent

    // Over the panel while open. It only watches: the press goes on to what is under it.
    readonly property Item watch: Item {
        parent: popup.panel
        anchors.fill: parent
        z: 1000
        visible: popup.live

        PointHandler {
            acceptedButtons: Qt.AllButtons
            onActiveChanged: if (active) popup.pressedInPanel(point.position)
        }
    }

    width: !live ? held.width : panel ? Math.min(menuWidth, panel.width - 2 * theme.pad) : menuWidth
    implicitHeight: bodyHeight + topPadding + bottomPadding
    // Never nothing: with no room on its side it covers its button.
    height: !live ? held.height : !panel ? implicitHeight
        : Math.max(0, Math.min(implicitHeight, whole ? implicitHeight : Math.max(room, least), panel.height - 2 * edge))
    x: {
        if (!live)
            return held.x
        if (!panel || !anchorItem)
            return 0
        const wanted = above ? anchorAt.x : anchorAt.x + anchorItem.width - width
        return Math.round(Math.max(theme.pad, Math.min(wanted, panel.width - theme.pad - width)))
    }
    y: {
        if (!live)
            return held.y
        if (!panel || !anchorItem)
            return 0
        const wanted = anchorAt.y + (above ? -height - gap - bottomOffset : anchorItem.height + gap)
        return Math.max(edge, Math.min(wanted, panel.height - height - edge))
    }

    // org.kde.desktop sets each side itself.
    padding: 8
    topPadding: 8
    bottomPadding: 8
    leftPadding: 8
    rightPadding: 8
    topInset: 0
    bottomInset: 0
    leftInset: 0
    rightInset: 0

    background: Rectangle {
        radius: popup.theme ? popup.theme.radius : 12
        color: popup.theme ? popup.theme.raised : "white"
        border.width: 1
        border.color: popup.theme ? popup.theme.outline : "gray"

        // The software renderer draws no blur: three faint steps stand for the shadow.
        Repeater {
            model: 3
            Rectangle {
                required property int index
                z: -1
                x: -index
                y: 3 - index
                width: parent.width + 2 * index
                height: parent.height + 2 * index
                radius: parent.radius + index
                color: popup.theme ? Qt.alpha(popup.theme.shadow, popup.theme.shadow.a / 3) : "transparent"
            }
        }
    }

    // The focus stays on the popup's body, so what the keys mark is said from there.
    property string said: ""
    function say(message) {
        said = message
        if (typeof contentItem.Accessible.announce === "function")
            contentItem.Accessible.announce(message, Accessible.Polite)
    }

    // The row it hung from is gone.
    onAnchorItemChanged: if (live && !anchorItem) close()
    onAboutToShow: {
        live = true
        said = ""
        pointerMoved = false
        keyboard = !!opener && opener.visualFocus === true
        flick.contentY = 0
    }
    onClosed: {
        held = Qt.rect(x, y, width, height)
        live = false
        // A popup hands the focus back without the ring the keys had.
        if (keyboard && opener && opener.activeFocus)
            opener.focusReason = Qt.ShortcutFocusReason
    }
    onOpened: {
        // Not from a button in the body that has it already.
        if (focus && !popup.activeFocus)
            flick.forceActiveFocus()
    }

    contentItem: Flickable {
        id: flick
        focus: true
        clip: true
        activeFocusOnTab: false
        contentWidth: width
        contentHeight: popup.bodyHeight
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height + 0.5
        implicitHeight: popup.bodyHeight
        Keys.onPressed: event => {
            if (event.key === Qt.Key_Escape && (popup.closePolicy & C.Popup.CloseOnEscape)) {
                popup.dismiss()
                event.accepted = true
            } else {
                popup.keyPressed(event)
            }
        }

        Item {
            id: holder
            width: flick.width
            height: popup.bodyHeight

            // The panel's watcher hears nothing over the menu.
            AiPointer {
                id: frameWatch
                store: popup.pointer
            }
        }
    }
}
