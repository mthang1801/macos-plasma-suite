import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

Item {
    id: header
    objectName: "aiHeader"

    property AiTheme theme
    property Item card: null
    property string title: "Island AI"
    property bool showsChat: false
    property bool historyOpen: false
    property bool historyArchived: false
    property bool historySelecting: false
    property bool historySelectAllEnabled: false
    property bool historyMenuOpen: false
    property bool newEnabled: false
    property bool settingsVisible: true
    property bool cliUpdateAvailable: false
    property bool historyEnabled: true
    property bool scrolled: false
    property alias settingsMenu: settings
    readonly property alias historyButton: history
    readonly property alias settingsButton: gear
    readonly property alias historyMoreButton: moreBtn
    signal historyClicked()
    signal newClicked()
    signal backClicked()
    signal selectCloseClicked()
    signal selectAllClicked()
    signal historyMoreClicked(Item anchor)

    // Beside a conversation title the words stay only in a wide panel, and
    // nowhere else when the panel has no room for them.
    readonly property bool iconsOnly: showsChat && !theme.wide || width > 0 && width < (showsChat ? 80 : brand.implicitWidth)
        + history.wordsWidth + fresh.wordsWidth + 2 * bar.spacing + (settingsVisible ? bar.spacing + theme.control : 0)

    // One tip at a time, that of the last input: the button or title under a
    // pointer that moved, or the button the keys brought the focus to.
    property Item hoveredTip: null
    property Item keyTip: null
    property bool tipByPointer: false
    readonly property Item tipOwner: hoveredTip && (tipByPointer || !keyTip) ? hoveredTip : keyTip
    onHoveredTipChanged: if (hoveredTip) tipByPointer = true
    onKeyTipChanged: if (keyTip) tipByPointer = false
    // A press sends a button's tip away until the pointer has left the place
    // that was pressed. The button itself may be gone and back meanwhile.
    property Item pressedTip: null
    property rect pressedPlace
    function press(button) {
        pressedTip = button
        pressedPlace = button.mapToItem(header, 0, 0, button.width, button.height)
    }
    function isPressedPlace(where) {
        return where.x >= pressedPlace.x && where.x < pressedPlace.x + pressedPlace.width
            && where.y >= pressedPlace.y && where.y < pressedPlace.y + pressedPlace.height
    }
    HoverHandler {
        id: pointer
        property point at
        onHoveredChanged: if (!hovered) header.pressedTip = null
        onPointChanged: {
            const now = point.scenePosition
            if (hovered && (now.x !== at.x || now.y !== at.y)) {
                header.tipByPointer = true
                if (!header.isPressedPlace(point.position))
                    header.pressedTip = null
            }
            at = now
        }
    }

    implicitWidth: bar.implicitWidth
    implicitHeight: theme.header
    height: theme.header
    Layout.preferredHeight: theme.header

    RowLayout {
        id: bar
        anchors.fill: parent
        spacing: header.theme.step

        HeadButton {
            id: backBtn
            objectName: "aiHeaderBack"
            visible: header.historyOpen && !header.historySelecting
            theme: header.theme
            glyph: "back"
            Accessible.name: header.historyArchived ? "Quay lại lịch sử" : "Quay lại"
            onClicked: header.backClicked()
        }

        HeadButton {
            id: selectCloseBtn
            objectName: "aiHeaderSelectClose"
            visible: header.historyOpen && header.historySelecting
            theme: header.theme
            glyph: "close"
            Accessible.name: "Thoát chế độ chọn"
            onClicked: header.selectCloseClicked()
        }

    // Below what it names: at once for the keys, after a rest for the pointer.
    component Tip: T.ToolTip {
        id: tip

        required property AiTheme theme
        property bool byKey: false
        property real room: 320
        // The tip does not pass the left and right edges of this item.
        property Item within: null
        // Nor the bottom of this one: it goes above what it names instead.
        property Item card: null

        delay: byKey ? 0 : 400
        x: {
            if (!parent)
                return 0
            const centred = Math.round((parent.width - width) / 2)
            if (!within)
                return centred
            // Read step by step, so that the tip follows.
            let at = 0
            for (let item = parent; item && item !== within; item = item.parent)
                at += item.x
            return Math.max(Math.ceil(-at), Math.min(centred, Math.floor(within.width - width - at)))
        }
        y: {
            // theme goes before the tip when the whole page does.
            if (!parent || !theme)
                return 0
            const below = parent.height + theme.unit
            if (!card)
                return below
            let top = 0
            for (let item = parent; item && item !== card; item = item.parent)
                top += item.y
            if (top + below + height <= card.height - 4)
                return below
            // With no room on either side it stops at the card's top edge. One taller
            // than the card goes above all the same: never past the bottom.
            const above = -height - theme.unit
            return height <= card.height - 8 ? Math.max(above, 4 - top) : above
        }
        width: Math.min(Math.ceil(words.implicitWidth) + leftPadding + rightPadding, room, within ? within.width : room)
        height: Math.max(theme ? theme.tip : 0, words.implicitHeight + topPadding + bottomPadding)
        margins: 4
        topPadding: 5
        bottomPadding: 5
        leftPadding: 8
        rightPadding: 8
        // An Esc meant for the panel must not be spent on a tip.
        closePolicy: T.Popup.NoAutoClose
        background: Rectangle {
            radius: tip.theme ? tip.theme.button : 0
            color: tip.theme ? tip.theme.text : "transparent"
        }
        contentItem: Text {
            id: words
            text: tip.text
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: tip.theme ? tip.theme.sansFamily : ""
            font.pixelSize: tip.theme ? tip.theme.metaSize : 1
            color: tip.theme ? tip.theme.panel : "transparent"
        }
    }

    component HeadButton: T.AbstractButton {
        id: button

        property AiTheme theme
        property string glyph
        property string words
        property string wordsName
        property bool iconOnly: false
        property bool active: false
        property bool accentInk: false
        readonly property alias tip: nameTip
        readonly property bool named: visible && enabled && !active && (iconOnly || words.length === 0)
        readonly property bool underPointer: named && hovered && header.pressedTip !== button
        // Only Tab asks for the name: a focus given back shows the ring alone.
        readonly property bool underKeys: named && visualFocus
            && (focusReason === Qt.TabFocusReason || focusReason === Qt.BacktabFocusReason)
        onUnderPointerChanged: {
            if (underPointer)
                header.hoveredTip = button
            else if (header.hoveredTip === button)
                header.hoveredTip = null
        }
        onUnderKeysChanged: {
            // Before the tip is asked for: only the keys do not wait for it.
            nameTip.byKey = underKeys
            if (underKeys)
                header.keyTip = button
            else if (header.keyTip === button)
                header.keyTip = null
        }
        // Down to whole pixels: a layout would round up and take it from the title.
        readonly property real wordsWidth: Math.max(theme.control, Math.floor((glyph.length > 0 ? theme.icon + 4 : 0) + word.implicitWidth + 16))
        readonly property color ink: !enabled ? theme.disabled : (active || accentInk) ? theme.accent : theme.secondary

        implicitWidth: iconOnly || words.length === 0 ? theme.control : wordsWidth
        implicitHeight: theme.control
        Layout.alignment: Qt.AlignVCenter
        enabled: visible
        focusPolicy: Qt.StrongFocus
        hoverEnabled: true
        padding: 0
        // A key makes the ring show, and what it opens, even after a click.
        function byKey() {
            // The keys may press it while the pointer rests somewhere else.
            if (button.hovered)
                header.press(button)
            focusReason = Qt.ShortcutFocusReason
        }
        function pressKey(event) {
            if (!event.isAutoRepeat) {
                byKey()
                clicked()
            }
        }
        Keys.onReturnPressed: event => pressKey(event)
        Keys.onEnterPressed: event => pressKey(event)
        Keys.onSpacePressed: event => { byKey(); event.accepted = false }
        // A press on a button that has the focus leaves its ring, and what the keys mark.
        PointHandler {
            onActiveChanged: {
                if (active) {
                    header.press(button)
                    button.focusReason = Qt.MouseFocusReason
                }
            }
        }

        Tip {
            id: nameTip
            objectName: "aiHeaderTip"
            theme: button.theme
            text: button.Accessible.name
            within: header
            card: header.card
            visible: button.named && header.tipOwner === button
        }

        contentItem: Item {
            Row {
                anchors.centerIn: parent
                spacing: 4

                AiGlyph {
                    visible: button.glyph.length > 0
                    anchors.verticalCenter: parent.verticalCenter
                    width: button.glyph === "back" ? 20 : button.theme.icon
                    name: button.glyph || "close"
                    color: button.ink
                }

                Text {
                    id: word
                    objectName: button.wordsName
                    visible: !button.iconOnly && button.words.length > 0
                    anchors.verticalCenter: parent.verticalCenter
                    text: button.words
                    textFormat: Text.PlainText
                    font.family: button.theme.sansFamily
                    font.pixelSize: button.theme.labelSize
                    font.weight: Font.Medium
                    color: button.ink
                }
            }
        }

        background: Rectangle {
            radius: button.theme.button
            color: button.active ? button.theme.bubble
                : button.enabled && (button.hovered || button.down) ? button.theme.hover : "transparent"
            border.width: button.visualFocus ? button.theme.focus : 0
            border.color: button.theme.accent
        }
    }

    Item {
        Layout.fillWidth: true
        Layout.preferredWidth: 0
        Layout.minimumWidth: 0
        Layout.alignment: Qt.AlignVCenter
        implicitHeight: header.theme.titleLine

        Item {
            id: brand
            objectName: "aiHeaderBrand"
            readonly property alias tip: titleTip
            implicitWidth: (header.historyOpen ? 0 : 24) + Math.ceil(titleText.implicitWidth)
            width: Math.min(implicitWidth, parent.width)
            height: header.theme.titleLine

            AiGlyph {
                visible: !header.historyOpen
                y: 2
                width: 20
                name: "spark"
                color: header.theme.accent
            }

            Text {
                id: titleText
                objectName: "aiHeaderTitle"
                x: header.historyOpen ? 0 : 24
                width: Math.max(0, brand.width - x)
                text: header.title
                textFormat: Text.PlainText
                // Also for a title written from right to left: it starts where the others do.
                horizontalAlignment: Text.AlignLeft
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: header.theme.sansFamily
                font.pixelSize: header.theme.titleSize
                font.weight: Font.DemiBold
                lineHeight: header.theme.titleLine
                lineHeightMode: Text.FixedHeight
                color: header.theme.text
            }

            HoverHandler { id: titleHover }
            readonly property bool underPointer: titleText.truncated && titleHover.hovered
            onUnderPointerChanged: {
                if (underPointer)
                    header.hoveredTip = brand
                else if (header.hoveredTip === brand)
                    header.hoveredTip = null
            }

            Tip {
                id: titleTip
                objectName: "aiTitleTip"
                theme: header.theme
                text: header.title
                room: header.width
                within: header
                card: header.card
                visible: header.tipOwner === brand
            }
        }
    }

    HeadButton {
        id: history
        objectName: "aiHeaderHistory"
        visible: !header.historyOpen
        enabled: visible && header.historyEnabled
        theme: header.theme
        glyph: "history"
        words: "Lịch sử"
        wordsName: "aiHeaderHistoryText"
        iconOnly: header.iconsOnly
        Accessible.name: words
        onClicked: header.historyClicked()
    }

    HeadButton {
        id: fresh
        objectName: "aiHeaderNew"
        visible: !header.historyOpen
        theme: header.theme
        glyph: "plus"
        words: "Cuộc mới"
        wordsName: "aiHeaderNewText"
        iconOnly: header.iconsOnly
        enabled: visible && header.newEnabled
        Accessible.name: words
        Accessible.description: "Mở phiên mới · không gửi lại câu cũ"
        onClicked: header.newClicked()
    }

    HeadButton {
        id: moreBtn
        objectName: "aiHeaderMore"
        visible: header.historyOpen && !header.historyArchived && !header.historySelecting
        theme: header.theme
        glyph: "more"
        active: header.historyMenuOpen
        Accessible.name: "Tùy chọn lịch sử"
        Accessible.role: Accessible.ButtonMenu
        Keys.onDownPressed: if (!header.historyMenuOpen) { byKey(); header.historyMoreClicked(moreBtn) }
        onClicked: header.historyMoreClicked(moreBtn)
    }

    HeadButton {
        id: selectAllBtn
        objectName: "aiHeaderSelectAll"
        visible: header.historyOpen && header.historySelecting
        enabled: visible && header.historySelectAllEnabled
        theme: header.theme
        glyph: ""
        words: "Chọn tất cả"
        wordsName: "aiHeaderSelectAllText"
        accentInk: true
        Accessible.name: words
        onClicked: header.selectAllClicked()
    }

    HeadButton {
        id: gear
        objectName: "aiHeaderSettings"
        theme: header.theme
        glyph: "gear"
        visible: !header.historyOpen && header.settingsVisible
        active: settings.opened
        Accessible.name: "Cài đặt"
        Accessible.role: Accessible.ButtonMenu
        Keys.onDownPressed: if (!settings.opened) { byKey(); settings.openAt(gear) }
        onClicked: settings.opened ? settings.close() : settings.openAt(gear)

            Rectangle {
                objectName: "aiCliUpdateDot"
                visible: header.cliUpdateAvailable && gear.visible
                width: 7
                height: 7
                radius: width / 2
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 4
                anchors.rightMargin: 4
                color: header.theme.accent
                z: 2
            }

            AiMenu {
                id: settings
                theme: header.theme
                anchorItem: gear
                marksFirst: false
                above: false
                menuWidth: Math.max(header.theme.settingsMenu, widest + leftPadding + rightPadding)
            }
        }
    }

    // Sits inside the gap below the header without shifting the layout.
    Rectangle {
        objectName: "aiHeaderLine"
        anchors.top: parent.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        height: header.theme.line
        color: header.theme.hairline
        visible: header.scrolled
    }
}
