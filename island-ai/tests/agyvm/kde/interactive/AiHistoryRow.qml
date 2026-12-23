import QtQuick
import QtQuick.Templates as T

// One conversation row in the history list.
T.AbstractButton {
    id: row
    objectName: "aiHistoryRow"

    required property AiTheme theme
    property string chatId: ""
    property string title: ""
    property string modelName: ""
    property string timeText: ""
    property string rowState: ""
    property bool pinned: false
    property bool archived: false
    property bool isCurrent: false
    property bool isLive: false
    property bool menuOpen: false
    property bool menuByKey: false
    property bool closingMenu: false

    readonly property alias moreButton: moreBtn
    readonly property string metaText: modelName && timeText ? modelName + " · " + timeText : (modelName || timeText)
    readonly property bool showPin: pinned && !archived
    // Keep moreBtn visible across AiPopup.dismiss() so Esc can restore focus to it.
    readonly property bool showMore: hovered || menuOpen || closingMenu || visualFocus || moreBtn.visualFocus || menuByKey

    signal moreClicked(Item anchor)

    function openMore(byKey) {
        menuByKey = byKey
        if (byKey) {
            moreBtn.forceActiveFocus(Qt.ShortcutFocusReason)
            if ("focusReason" in moreBtn)
                moreBtn.focusReason = Qt.ShortcutFocusReason
        }
        moreClicked(moreBtn)
    }

    Timer {
        id: menuCloseTimer
        interval: 0
        onTriggered: if (!row.menuOpen) row.closingMenu = false
    }

    onMenuOpenChanged: {
        if (menuOpen) {
            menuCloseTimer.stop()
            closingMenu = false
        } else {
            closingMenu = true
            menuByKey = false
            menuCloseTimer.restart()
        }
    }

    implicitHeight: theme.item
    height: theme.item
    padding: 0
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    activeFocusOnTab: true
    Accessible.role: Accessible.ListItem
    Accessible.name: title
        + ((isLive ? modelName : metaText) ? ", " + (isLive ? modelName : metaText) : "")
        + (showPin ? ", Đã ghim" : "")
        + (isCurrent ? ", Cuộc đang mở" : "")
        + (isLive ? ", Đang trả lời…" : "")

    Keys.onReturnPressed: event => {
        if (!event.isAutoRepeat)
            clicked()
    }
    Keys.onEnterPressed: event => {
        if (!event.isAutoRepeat)
            clicked()
    }
    Keys.onMenuPressed: event => {
        openMore(true)
        event.accepted = true
    }

    TapHandler {
        acceptedButtons: Qt.RightButton
        onTapped: row.openMore(false)
    }

    background: Rectangle {
        radius: row.theme.button
        color: row.isCurrent ? row.theme.bubble
            : (row.hovered || row.menuOpen) ? row.theme.hover : "transparent"
        border.width: row.visualFocus ? row.theme.focus : 0
        border.color: row.theme.accent
    }

    contentItem: Item {
        readonly property real rightEdge: rightSide.visible && rightSide.width > 0
            ? rightSide.x - row.theme.gap : width - 8

        Column {
            id: summary
            x: 8
            width: Math.max(0, parent.rightEdge - x)
            anchors.verticalCenter: parent.verticalCenter
            spacing: 0

            Text {
                id: titleLabel
                objectName: "aiHistoryRowTitle"
                width: parent.width
                text: row.title
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.labelSize
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.labelLine
                color: row.theme.text
            }

            Text {
                id: metaLabel
                objectName: "aiHistoryRowMeta"
                visible: !row.isLive
                width: parent.width
                text: row.metaText
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.family: row.theme.sansFamily
                font.pixelSize: row.theme.metaSize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: row.theme.metaLine
                color: row.theme.secondary
            }

            Row {
                id: liveMeta
                visible: row.isLive
                width: parent.width
                clip: true
                spacing: 4

                Text {
                    text: row.modelName ? row.modelName + " ·" : ""
                    visible: row.modelName.length > 0
                    width: Math.min(implicitWidth, Math.max(0,
                        liveMeta.width - Math.min(liveLabel.implicitWidth, liveMeta.width) - liveMeta.spacing))
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.family: row.theme.sansFamily
                    font.pixelSize: row.theme.metaSize
                    font.weight: Font.Normal
                    lineHeightMode: Text.FixedHeight
                    lineHeight: row.theme.metaLine
                    color: row.theme.secondary
                }

                Text {
                    id: liveLabel
                    objectName: "aiHistoryRowLive"
                    width: Math.min(implicitWidth, liveMeta.width)
                    text: "Đang trả lời…"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.family: row.theme.sansFamily
                    font.pixelSize: row.theme.metaSize
                    font.weight: Font.Normal
                    lineHeightMode: Text.FixedHeight
                    lineHeight: row.theme.metaLine
                    color: row.theme.accent
                }
            }
        }

        Item {
            id: rightSide
            readonly property bool hasPin: row.showPin
            readonly property bool hasMark: row.isCurrent
            readonly property bool hasMore: row.showMore
            readonly property real pinW: hasPin ? row.theme.target : 0
            readonly property real markW: hasMark ? row.theme.icon : 0
            readonly property real moreW: hasMore ? row.theme.target : 0
            readonly property int count: (hasPin ? 1 : 0) + (hasMark ? 1 : 0) + (hasMore ? 1 : 0)
            // Compute positions synchronously so toggling the menu button never lags a frame.
            width: pinW + markW + moreW + Math.max(0, count - 1) * row.theme.gap
            height: row.theme.target
            x: parent.width - 8 - width
            anchors.verticalCenter: parent.verticalCenter
            visible: count > 0

            Item {
                objectName: "aiHistoryRowPin"
                visible: rightSide.hasPin
                x: 0
                width: row.theme.target
                height: row.theme.icon
                anchors.verticalCenter: parent.verticalCenter
                Accessible.ignored: true

                AiGlyph {
                    anchors.centerIn: parent
                    width: row.theme.icon
                    name: "pin"
                    color: row.theme.secondary
                }
            }

            AiGlyph {
                objectName: "aiHistoryRowMark"
                visible: rightSide.hasMark
                x: rightSide.hasPin ? rightSide.pinW + row.theme.gap : 0
                width: row.theme.icon
                height: row.theme.icon
                anchors.verticalCenter: parent.verticalCenter
                name: "check"
                color: row.theme.accent
            }

            T.AbstractButton {
                id: moreBtn
                objectName: "aiHistoryRowMore"
                visible: rightSide.hasMore
                x: (rightSide.hasPin ? rightSide.pinW + row.theme.gap : 0)
                    + (rightSide.hasMark ? rightSide.markW + row.theme.gap : 0)
                width: row.theme.target
                height: row.theme.target
                anchors.verticalCenter: parent.verticalCenter
                padding: 0
                focusPolicy: Qt.StrongFocus
                activeFocusOnTab: true
                hoverEnabled: true
                Accessible.role: Accessible.ButtonMenu
                Accessible.name: "Tùy chọn cho " + row.title

                Keys.onReturnPressed: event => {
                    if (!event.isAutoRepeat) {
                        focusReason = Qt.ShortcutFocusReason
                        clicked()
                    }
                }
                Keys.onEnterPressed: event => {
                    if (!event.isAutoRepeat) {
                        focusReason = Qt.ShortcutFocusReason
                        clicked()
                    }
                }
                Keys.onSpacePressed: event => {
                    focusReason = Qt.ShortcutFocusReason
                    event.accepted = false
                }
                onClicked: row.moreClicked(moreBtn)

                background: Rectangle {
                    radius: row.theme.button
                    color: row.menuOpen ? row.theme.raised
                        : (moreBtn.hovered || moreBtn.down) ? row.theme.hover : "transparent"
                    border.width: moreBtn.visualFocus ? row.theme.focus : 0
                    border.color: row.theme.accent
                }

                contentItem: Item {
                    AiGlyph {
                        anchors.centerIn: parent
                        width: row.theme.icon
                        name: "more"
                        color: row.menuOpen ? row.theme.accent : row.theme.text
                    }
                }
            }
        }
    }
}
