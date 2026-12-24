import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T

Item {
    id: header
    objectName: "aiHeader"

    property AiTheme theme
    property string title: "Island AI"
    property bool showsChat: false
    property bool historyOpen: false
    property bool historyArchived: false
    property bool historySelecting: false
    property bool historySelectAllEnabled: false
    property bool historyMenuOpen: false
    property bool newEnabled: false
    property bool settingsVisible: true
    property bool scrolled: false
    property alias settingsMenu: settings
    readonly property alias historyButton: history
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

    component HeadButton: T.AbstractButton {
        id: button

        property AiTheme theme
        property string glyph
        property string words
        property string wordsName
        property bool iconOnly: false
        property bool active: false
        property bool accentInk: false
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

        contentItem: Item {
            Row {
                anchors.centerIn: parent
                spacing: 4

                AiGlyph {
                    visible: button.glyph.length > 0
                    anchors.verticalCenter: parent.verticalCenter
                    width: button.theme.icon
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
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: header.theme.sansFamily
                font.pixelSize: header.theme.titleSize
                font.weight: Font.DemiBold
                lineHeight: header.theme.titleLine
                lineHeightMode: Text.FixedHeight
                color: header.theme.text
            }
        }
    }

    HeadButton {
        id: history
        objectName: "aiHeaderHistory"
        visible: !header.historyOpen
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

            AiMenu {
                id: settings
                theme: header.theme
                anchorItem: gear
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
