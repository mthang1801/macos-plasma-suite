import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import "AiDraft.js" as AiDraft

// The files of the next turn: cards that wrap, two rows of them in view.
Item {
    id: strip
    objectName: "aiStrip"

    required property AiTheme theme
    // A name's tip does not pass the bottom of this item.
    property Item card: null
    required property ListModel itemsModel
    readonly property int count: itemsModel.count
    property int maxRows: 2
    readonly property real gap: theme.gap
    // One width for all, wide enough for every warning.
    readonly property real widest: {
        let widest = theme.file
        for (let i = 0; i < itemsModel.count; ++i) {
            const words = warningText(itemsModel.get(i).warn)
            if (words.length > 0)
                widest = Math.max(widest, Math.ceil(warnMetrics.advanceWidth(words)) + 88)
        }
        return widest
    }
    function columnsIn(across) {
        return Math.max(1, Math.floor((across + gap) / Math.max(1, Math.min(widest, across) + gap)))
    }
    // The indicator takes room of its own, so that it lies on no card.
    readonly property real room: Math.max(0, Math.ceil(count / columnsIn(width)) > maxRows ? width - 8 : width)
    readonly property int columns: columnsIn(room)
    readonly property real cardWidth: Math.min(widest, room)
    readonly property int rows: Math.ceil(count / columns)
    readonly property bool hasOverflow: rows > maxRows
    // A view that can no longer scroll must not stay scrolled.
    onHasOverflowChanged: if (!hasOverflow) stripList.positionViewAtBeginning()
    // Why the next ✕ gets the focus: the ring is for the keys.
    property int removalReason: Qt.OtherFocusReason

    // The clip the broker is playing, or empty.
    property string playingId: ""
    property bool playEnabled: true

    signal detachRequested(string itemId, int index)
    signal playRequested(string itemId)
    signal stopRequested()

    implicitHeight: count === 0 ? 0 : Math.min(rows, maxRows) * (theme.card + gap) - gap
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
            return "Có thể có mật khẩu"
        if (warn === "silent")
            return "Không nghe thấy tiếng"
        return ""
    }

    // While the question about a secret is open, the first such file is in view:
    // the question tells to remove it. After it the view is where it was.
    property bool showWarned: false
    property int leftAt: 0
    onShowWarnedChanged: {
        if (showWarned) {
            leftAt = Math.max(0, stripList.indexAt(1, stripList.contentY + 1))
            Qt.callLater(strip.revealWarned)
        } else {
            Qt.callLater(strip.restoreView)
        }
    }

    function revealWarned() {
        if (!showWarned)
            return
        for (let i = 0; i < itemsModel.count; ++i) {
            if (itemsModel.get(i).warn === "secret") {
                showItem(itemsModel.get(i).itemId)
                return
            }
        }
    }

    function restoreView() {
        if (showWarned || itemsModel.count === 0)
            return
        stripList.forceLayout()
        stripList.positionViewAtIndex(Math.min(leftAt, itemsModel.count - 1), GridView.Beginning)
    }

    property string wantedId: ""

    // Scrolls only; the focus stays where it is.
    function showItem(itemId) {
        wantedId = itemId
        reveal()
    }

    function reveal() {
        // Before the first layout there is no view to scroll; the width brings us back.
        if (!wantedId || width <= 0)
            return
        for (let i = 0; i < itemsModel.count; ++i) {
            if (itemsModel.get(i).itemId !== wantedId)
                continue
            stripList.forceLayout()
            const card = stripList.itemAtIndex(i)
            // Moving the view would cancel a press on it, so only when needed.
            if (!card || card.y < stripList.contentY || card.y + strip.theme.card > stripList.contentY + strip.height)
                stripList.positionViewAtIndex(i, GridView.Contain)
            break
        }
        wantedId = ""
    }

    function focusRemoveAt(index) {
        if (itemsModel.count === 0)
            return false
        const clamped = Math.max(0, Math.min(itemsModel.count - 1, index))
        stripList.forceLayout()
        stripList.positionViewAtIndex(clamped, GridView.Contain)
        const item = stripList.itemAtIndex(clamped)
        if (item && item.focusRemoveButton)
            return item.focusRemoveButton()
        return false
    }

    FontMetrics {
        id: warnMetrics
        font.family: strip.theme.sansFamily
        font.pixelSize: strip.theme.metaSize
    }

    GridView {
        id: stripList
        onWidthChanged: {
            if (strip.wantedId)
                Qt.callLater(strip.reveal)
        }
        // The question takes a row from the cards after it has opened.
        onHeightChanged: if (strip.showWarned) Qt.callLater(strip.revealWarned)
        objectName: "aiStripList"
        // A cell holds a card and the gap after it.
        width: strip.room + strip.gap
        height: strip.height
        cellWidth: strip.cardWidth + strip.gap
        cellHeight: strip.theme.card + strip.gap
        // The last row has no gap after it.
        bottomMargin: -strip.gap
        clip: true
        activeFocusOnTab: false
        keyNavigationEnabled: false
        boundsBehavior: Flickable.StopAtBounds
        interactive: strip.hasOverflow
        model: strip.itemsModel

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
            width: stripList.cellWidth
            height: stripList.cellHeight

            function focusRemoveButton() {
                removeBtn.forceActiveFocus(strip.removalReason)
                return removeBtn.activeFocus
            }

            Rectangle {
                id: card
                objectName: "aiAttachmentCard"
                readonly property alias tip: nameTip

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
                readonly property bool validThumb: kind === "image" && thumb.indexOf("file://") === 0

                width: strip.cardWidth
                height: strip.theme.card
                radius: strip.theme.radius
                color: flagged ? strip.theme.warnTint : strip.theme.raised

                // Thumbnail or type icon; a clip has its play button here.
                Item {
                    id: leadBox
                    x: 8
                    y: 12
                    width: 28
                    height: 32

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

                    AiGlyph {
                        objectName: "aiItemIcon"
                        anchors.centerIn: parent
                        visible: !card.validThumb && !card.isAudio
                        width: 24
                        color: card.flagged ? strip.theme.warning : strip.theme.accent
                        name: card.flagged ? "warning" : card.kind === "pdf" ? "pdf" : card.kind === "image" ? "image" : "file"
                    }

                    // Declared before the ✕, so Tab goes play or stop → ✕.
                    T.Button {
                        id: playBtn
                        objectName: card.isAudio ? "aiItemPlay" : ""
                        anchors.centerIn: parent
                        width: 28
                        height: 28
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
                            color: (playBtn.hovered || playBtn.down) ? strip.theme.hover : "transparent"
                            border.width: playBtn.visualFocus ? strip.theme.focus : strip.theme.line
                            border.color: playBtn.enabled ? strip.theme.accent : strip.theme.outline
                        }
                        contentItem: Item {
                            AiGlyph {
                                anchors.centerIn: parent
                                width: strip.theme.icon
                                color: playBtn.enabled ? strip.theme.accent : strip.theme.disabled
                                name: card.playing ? "stop" : "play"
                            }
                        }
                        onActiveFocusChanged: {
                            if (activeFocus)
                                stripList.positionViewAtIndex(card.index, GridView.Contain)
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
                    objectName: "aiItemName"
                    readonly property real room: Math.max(0, removeBtn.x - 8 - x)
                    x: 44
                    y: 9
                    width: Math.min(room, Math.max(implicitWidth, metaLabel.implicitWidth))
                    height: strip.theme.labelLine
                    text: card.name
                    textFormat: Text.PlainText
                    elide: Text.ElideMiddle
                    maximumLineCount: 1
                    font.family: strip.theme.sansFamily
                    font.pixelSize: strip.theme.labelSize
                    font.weight: Font.DemiBold
                    lineHeightMode: Text.FixedHeight
                    lineHeight: strip.theme.labelLine
                    color: strip.theme.text

                    HoverHandler { id: nameHover }
                }

                AiHeader.Tip {
                    id: nameTip
                    objectName: "aiItemTip"
                    theme: strip.theme
                    text: card.name
                    room: strip.width
                    within: strip
                    card: strip.card
                    byKey: removeBtn.visualFocus
                    visible: nameLabel.truncated && (nameHover.hovered || removeBtn.visualFocus)
                }

                // Type and size, or what is wrong with the file.
                Text {
                    id: metaLabel
                    objectName: "aiItemMeta"
                    x: nameLabel.x
                    y: nameLabel.y + nameLabel.height
                    width: nameLabel.width
                    height: strip.theme.metaLine
                    text: card.flagged ? strip.warningText(card.warn)
                        : (card.isAudio ? AiDraft.clock(card.seconds) : strip.kindLabel(card.kind, card.name))
                            + " · " + strip.formatBytes(card.bytes)
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    maximumLineCount: 1
                    font.family: strip.theme.sansFamily
                    font.pixelSize: strip.theme.metaSize
                    lineHeightMode: Text.FixedHeight
                    lineHeight: strip.theme.metaLine
                    color: card.flagged ? strip.theme.warning : strip.theme.secondary
                }

                // Remove button (after play or stop, else the only keyboard stop in the card).
                C.ToolButton {
                    id: removeBtn
                    objectName: "aiItemRemove"
                    x: card.width - 8 - width
                    y: 14
                    width: strip.theme.target
                    height: strip.theme.target
                    implicitWidth: width
                    implicitHeight: height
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
                        radius: strip.theme.button
                        color: (removeBtn.hovered || removeBtn.down) ? strip.theme.hover : "transparent"
                        border.width: removeBtn.visualFocus ? strip.theme.focus : 0
                        border.color: strip.theme.accent
                    }
                    contentItem: Item {
                        AiGlyph {
                            anchors.centerIn: parent
                            width: strip.theme.icon
                            name: "close"
                            color: card.flagged ? strip.theme.warning : strip.theme.text
                        }
                    }
                    onActiveFocusChanged: {
                        if (activeFocus)
                            stripList.positionViewAtIndex(card.index, GridView.Contain)
                    }
                    // A held key must not act again.
                    property var pressKey: function (event) {
                        if (!event.isAutoRepeat)
                            clicked()
                    }
                    Keys.onReturnPressed: event => pressKey(event)
                    Keys.onEnterPressed: event => pressKey(event)
                    // A click takes the ring away, also from a button that the keys had reached.
                    PointHandler {
                        onActiveChanged: if (active) removeBtn.focusReason = Qt.MouseFocusReason
                    }
                    onClicked: {
                        strip.removalReason = visualFocus ? Qt.TabFocusReason : Qt.OtherFocusReason
                        strip.detachRequested(card.itemId, card.index)
                    }
                }
            }
        }
    }

    AiScrollThumb {
        theme: strip.theme
        view: stripList
        trailing: strip.gap
        visible: strip.hasOverflow
        x: strip.width - width
    }
}
