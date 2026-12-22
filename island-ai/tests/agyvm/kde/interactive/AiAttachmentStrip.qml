import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import "AiDraft.js" as AiDraft

Item {
    id: strip
    objectName: "aiStrip"

    required property QtObject theme
    required property ListModel itemsModel
    property bool compact: width <= 360
    readonly property int count: itemsModel.count
    readonly property bool hasOverflow: stripList.contentWidth > stripList.width + 0.5
    readonly property bool hasAnyWarning: {
        for (let i = 0; i < itemsModel.count; ++i) {
            const w = itemsModel.get(i).warn
            if (w === "secret" || w === "silent")
                return true
        }
        return false
    }
    readonly property bool singleWarning: itemsModel.count === 1 && hasAnyWarning
    readonly property bool narrowMixed: itemsModel.count > 1 && hasAnyWarning && compact
    readonly property real cardRowHeight: !hasAnyWarning ? 50 : (narrowMixed ? 96 : 72)

    // The clip the broker is playing, or empty.
    property string playingId: ""
    property bool playEnabled: true

    signal detachRequested(string itemId, int index)
    signal playRequested(string itemId)
    signal stopRequested()

    implicitHeight: count === 0 ? 0 : (cardRowHeight + (hasOverflow ? 8 : 0))
    height: implicitHeight
    // The owner hides the cards when a question needs the room.
    property bool roomTaken: false
    visible: count > 0 && !roomTaken

    function formatBytes(bytes) {
        const n = Number(bytes)
        if (!isFinite(n) || n <= 0)
            return "0 KB"
        if (n >= 1024 * 1024)
            return (n / (1024 * 1024)).toFixed(1).replace(".", ",") + " MB"
        return Math.max(1, Math.round(n / 1024)) + " KB"
    }

    function kindLabel(kind, name) {
        if (kind === "image") {
            const lower = String(name || "").toLowerCase()
            if (lower.endsWith(".png"))
                return "PNG"
            if (lower.endsWith(".jpg") || lower.endsWith(".jpeg"))
                return "JPEG"
            return "Ảnh"
        }
        if (kind === "pdf")
            return "PDF"
        return "Văn bản"
    }

    function warningText(warn) {
        if (warn === "secret")
            return "Có thể chứa khoá hoặc mật khẩu"
        if (warn === "silent")
            return "Không nghe thấy tiếng"
        return ""
    }

    property string wantedId: ""

    // Scrolls only; the focus stays where it is.
    function showItem(itemId) {
        wantedId = itemId
        reveal()
    }

    function reveal() {
        // Before the first layout there is no view to scroll; the width brings us back.
        if (!wantedId || stripList.width <= 0)
            return
        for (let i = 0; i < itemsModel.count; ++i) {
            if (itemsModel.get(i).itemId !== wantedId)
                continue
            stripList.forceLayout()
            const card = stripList.itemAtIndex(i)
            // Moving the view would cancel a press on it, so only when needed.
            if (!card || card.x < stripList.contentX || card.x + card.width > stripList.contentX + stripList.width)
                stripList.positionViewAtIndex(i, ListView.Contain)
            break
        }
        wantedId = ""
    }

    function focusRemoveAt(index) {
        if (itemsModel.count === 0)
            return false
        const clamped = Math.max(0, Math.min(itemsModel.count - 1, index))
        stripList.positionViewAtIndex(clamped, ListView.Contain)
        const item = stripList.itemAtIndex(clamped)
        if (item && item.focusRemoveButton)
            return item.focusRemoveButton()
        return false
    }

    FontMetrics {
        id: warnMetrics
        font.pixelSize: 13
        font.weight: Font.DemiBold
    }

    ListView {
        id: stripList
        onWidthChanged: {
            if (strip.wantedId)
                Qt.callLater(strip.reveal)
        }
        objectName: "aiStripList"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: strip.cardRowHeight
        orientation: ListView.Horizontal
        spacing: 6
        clip: true
        activeFocusOnTab: false
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentWidth > width + 0.5
        model: strip.itemsModel

        WheelHandler {
            enabled: strip.hasOverflow
            onWheel: event => {
                const delta = event.angleDelta.x !== 0 ? event.angleDelta.x : event.angleDelta.y
                if (delta === 0) {
                    event.accepted = false
                    return
                }
                const maxX = Math.max(0, stripList.contentWidth - stripList.width)
                stripList.contentX = Math.max(0, Math.min(maxX, stripList.contentX - delta / 2))
                event.accepted = true
            }
        }

        // ListView sets y of its delegates, so the card is centred inside a slot.
        delegate: Item {
            id: slot
            required property int index
            required property string itemId
            required property string kind
            required property string name
            required property int bytes
            required property real seconds
            required property string warn
            required property string thumb
            width: card.width
            height: stripList.height

            function focusRemoveButton() {
                removeBtn.forceActiveFocus()
                return removeBtn.activeFocus
            }

            Rectangle {
                id: card
                objectName: "aiAttachmentCard"

                readonly property int index: slot.index
                readonly property string itemId: slot.itemId
                readonly property string kind: slot.kind
                readonly property string name: slot.name
                readonly property int bytes: slot.bytes
                readonly property real seconds: slot.seconds
                readonly property string warn: slot.warn
                readonly property string thumb: slot.thumb
                readonly property bool isAudio: kind === "audio"
                readonly property bool playing: isAudio && strip.playingId === itemId
                readonly property bool flagged: warn === "secret" || warn === "silent"
                readonly property bool isSingleFlag: flagged && strip.singleWarning
                readonly property bool isNarrowFlag: flagged && strip.narrowMixed
                readonly property real padY: 6
                readonly property real padX: 8
                readonly property real iconBox: isNarrowFlag ? 24 : 32
                readonly property real glyphSize: isNarrowFlag ? 16 : (isAudio ? 18 : 20)
                readonly property real gap: isNarrowFlag ? 4 : 8
                readonly property bool validThumb: kind === "image" && thumb.indexOf("file://") === 0

                // A wide warning card grows a little when the font needs it.
                width: isSingleFlag ? stripList.width : (isNarrowFlag ? 160 : (flagged ? Math.max(246, Math.ceil(warnMetrics.advanceWidth(strip.warningText(warn))) + 26 + 2 * (border.width + padX)) : 246))
                height: !flagged ? 50 : (isNarrowFlag ? 96 : 72)
                anchors.verticalCenter: parent.verticalCenter
                radius: 12
                color: strip.theme.card
                border.width: 1
                border.color: flagged ? strip.theme.accent : strip.theme.line

                // Leading thumbnail or symbolic type icon.
                Item {
                    id: leadBox
                    x: card.border.width + card.padX
                    y: card.border.width + card.padY + (card.isNarrowFlag ? 0 : Math.round((36 - height) / 2))
                    width: card.iconBox
                    height: card.iconBox

                    Image {
                        anchors.fill: parent
                        visible: card.validThumb
                        source: card.validThumb ? card.thumb : ""
                        fillMode: Image.PreserveAspectFit
                        asynchronous: false
                        cache: false
                        smooth: true
                        mipmap: false
                    }

                    Rectangle {
                        anchors.fill: parent
                        visible: !card.validThumb && !card.isAudio
                        radius: 6
                        color: strip.theme.bg

                        AiGlyph {
                            anchors.centerIn: parent
                            width: card.glyphSize
                            height: card.glyphSize
                            color: strip.theme.accent
                            name: card.kind === "pdf" ? "pdf" : (card.kind === "image" ? "clip" : "doc")
                        }
                    }

                    // Declared before the ✕, so Tab goes play or stop → ✕.
                    T.Button {
                        id: playBtn
                        objectName: card.isAudio ? "aiItemPlay" : ""
                        anchors.fill: parent
                        visible: card.isAudio
                        enabled: card.playing || strip.playEnabled
                        padding: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 0
                        rightPadding: 0
                        focusPolicy: Qt.StrongFocus
                        Accessible.name: card.playing ? "Dừng nghe" : "Nghe lại"
                        background: Rectangle {
                            radius: width / 2
                            color: (playBtn.hovered || playBtn.down) ? strip.theme.bg : "transparent"
                            border.width: playBtn.visualFocus ? 2 : 1
                            border.color: playBtn.enabled ? strip.theme.accent : strip.theme.line
                        }
                        contentItem: Item {
                            AiGlyph {
                                anchors.centerIn: parent
                                width: card.glyphSize
                                height: card.glyphSize
                                color: playBtn.enabled ? strip.theme.accent : strip.theme.sub
                                name: card.playing ? "stop" : "play"
                            }
                        }
                        onActiveFocusChanged: {
                            if (activeFocus)
                                stripList.positionViewAtIndex(card.index, ListView.Contain)
                        }
                        // A held key must not act again.
                        property var pressKey: function (event) {
                            if (!event.isAutoRepeat)
                                clicked()
                        }
                        Keys.onReturnPressed: event => pressKey(event)
                        Keys.onEnterPressed: event => pressKey(event)
                        onClicked: card.playing ? strip.stopRequested() : strip.playRequested(card.itemId)
                    }
                }

                // Name (always PlainText, elided in the middle).
                Text {
                    id: nameLabel
                    x: leadBox.x + leadBox.width + card.gap
                    y: card.isNarrowFlag
                        ? (leadBox.y + Math.round((leadBox.height - height) / 2))
                        : (card.border.width + card.padY)
                    width: Math.max(0, removeBtn.x - x - card.gap)
                    height: 18
                    text: card.name
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                    maximumLineCount: 1
                    font.pixelSize: 13
                    font.weight: Font.DemiBold
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 18
                    verticalAlignment: Text.AlignVCenter
                    color: strip.theme.fg
                }

                // Meta line: type · size (below name normally, row 2 full width in narrow multi-warning mode).
                Text {
                    id: metaLabel
                    x: card.isNarrowFlag ? (card.border.width + card.padX) : nameLabel.x
                    y: card.isNarrowFlag ? (leadBox.y + leadBox.height) : (nameLabel.y + nameLabel.height)
                    width: card.isNarrowFlag
                        ? Math.max(0, card.width - 2 * (card.border.width + card.padX))
                        : nameLabel.width
                    height: 18
                    text: (card.isAudio ? AiDraft.clock(card.seconds) : strip.kindLabel(card.kind, card.name)) + " · " + strip.formatBytes(card.bytes)
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.pixelSize: 13
                    lineHeightMode: Text.FixedHeight
                    lineHeight: 18
                    verticalAlignment: Text.AlignVCenter
                    color: strip.theme.sub
                }

                // Remove button (after play or stop, else the only keyboard stop in the card).
                C.ToolButton {
                    id: removeBtn
                    objectName: "aiItemRemove"
                    x: card.width - card.border.width - card.padX - width
                    y: card.isNarrowFlag
                        ? (card.border.width + card.padY)
                        : (card.border.width + card.padY + Math.round((36 - height) / 2))
                    width: 24
                    height: 24
                    implicitWidth: 24
                    implicitHeight: 24
                    padding: 0
                    topPadding: 0
                    bottomPadding: 0
                    leftPadding: 0
                    rightPadding: 0
                    focusPolicy: Qt.StrongFocus
                    activeFocusOnTab: true
                    Accessible.name: card.flagged
                        ? ("Gỡ " + card.name + ". " + strip.warningText(card.warn))
                        : ("Gỡ " + card.name)
                    background: Rectangle {
                        radius: 10
                        color: (removeBtn.hovered || removeBtn.down) ? strip.theme.bg : "transparent"
                        border.width: removeBtn.visualFocus ? 2 : 0
                        border.color: strip.theme.accent
                    }
                    contentItem: Item {
                        AiGlyph {
                            anchors.centerIn: parent
                            width: 18
                            height: 18
                            name: "close"
                            color: strip.theme.fg
                        }
                    }
                    onActiveFocusChanged: {
                        if (activeFocus)
                            stripList.positionViewAtIndex(card.index, ListView.Contain)
                    }
                    // A held key must not act again.
                    property var pressKey: function (event) {
                        if (!event.isAutoRepeat)
                            clicked()
                    }
                    Keys.onReturnPressed: event => pressKey(event)
                    Keys.onEnterPressed: event => pressKey(event)
                    onClicked: strip.detachRequested(card.itemId, card.index)
                }

                // Optional warning row (secret or silent).
                Item {
                    visible: card.flagged
                    x: card.border.width + card.padX
                    y: metaLabel.y + metaLabel.height + 4
                    width: Math.max(0, card.width - 2 * (card.border.width + card.padX))
                    height: card.isNarrowFlag ? 36 : 18

                    AiGlyph {
                        id: warnIcon
                        x: 0
                        anchors.verticalCenter: parent.verticalCenter
                        width: 18
                        height: 18
                        name: "warn"
                        color: strip.theme.accent
                    }

                    Text {
                        x: warnIcon.width + 6
                        width: Math.max(0, parent.width - x)
                        anchors.verticalCenter: parent.verticalCenter
                        text: strip.warningText(card.warn)
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        maximumLineCount: card.isNarrowFlag ? 2 : 1
                        elide: Text.ElideRight
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                        lineHeightMode: Text.FixedHeight
                        lineHeight: 18
                        color: strip.theme.fg
                    }
                }
            }
        }
    }

    // Thin horizontal position indicator (4 px, radius 3, 4 px below cards).
    Item {
        id: hBar
        visible: strip.hasOverflow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: stripList.bottom
        anchors.topMargin: 4
        height: 4

        Rectangle {
            anchors.fill: parent
            radius: 3
            color: strip.theme.card
        }

        Rectangle {
            readonly property real ratio: stripList.contentWidth > 0 ? Math.min(1, stripList.width / stripList.contentWidth) : 1
            readonly property real maxTrack: Math.max(0, hBar.width - width)
            readonly property real scrollRange: Math.max(1, stripList.contentWidth - stripList.width)
            width: Math.max(16, Math.round(hBar.width * ratio))
            height: 4
            radius: 3
            color: strip.theme.line
            x: Math.round(maxTrack * Math.max(0, Math.min(1, stripList.contentX / scrollRange)))
        }
    }
}
