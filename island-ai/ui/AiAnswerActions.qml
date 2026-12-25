import QtQuick
import QtQuick.Templates as T

Item {
    id: row
    objectName: "answerActions"

    required property AiTheme theme
    property int message: 0
    property double ended: 0
    property double millis: 0
    property string rating: ""
    property bool ratingPending: false
    property bool copied: false
    property string todayKey: ""
    // The answer became too long and was stopped, and it may be asked to go on:
    // at all, and right now.
    property bool cut: false
    property bool continuable: false
    property bool continueReady: false

    signal copyClicked(int message)
    signal rateClicked(int message, string value)
    signal tipChanged(Item button, string text, bool shown, bool byPointer)
    signal focusEntered(Item row)
    signal continueClicked()

    readonly property var focusButtons: continuable ? [copyBtn, usefulBtn, notUsefulBtn, continueBtn]
                                                    : [copyBtn, usefulBtn, notUsefulBtn]

    implicitHeight: cut ? 2 * theme.target + theme.unit : theme.target
    height: implicitHeight
    Accessible.role: Accessible.Grouping
    Accessible.name: "Thao tác với câu trả lời"

    function pad2(n) {
        return n < 10 ? "0" + n : String(n)
    }

    function formatDuration(ms) {
        const secs = Math.max(1, Math.round((Number(ms) || 0) / 1000))
        if (secs < 60)
            return secs + " giây"
        const mins = Math.floor(secs / 60)
        const rem = secs % 60
        return rem === 0 ? mins + " phút" : mins + " phút " + rem + " giây"
    }

    function formatTime(endedMs, durMs, key) {
        const dur = formatDuration(durMs)
        const t = Number(endedMs) || 0
        if (t <= 0)
            return durMs > 0 ? dur : ""
        const d = new Date(t)
        let ty, tm, td
        if (typeof key === "string" && key.length > 0) {
            const parts = key.split("-")
            ty = Number(parts[0])
            tm = Number(parts[1])
            td = Number(parts[2])
        } else {
            const now = new Date()
            ty = now.getFullYear()
            tm = now.getMonth()
            td = now.getDate()
        }
        let stamp = ""
        if (d.getFullYear() === ty && d.getMonth() === tm && d.getDate() === td)
            stamp = pad2(d.getHours()) + ":" + pad2(d.getMinutes())
        else if (d.getFullYear() === ty)
            stamp = pad2(d.getDate()) + "/" + pad2(d.getMonth() + 1)
        else
            stamp = pad2(d.getDate()) + "/" + pad2(d.getMonth() + 1) + "/" + d.getFullYear()
        return stamp + " · " + dur
    }

    function announceCopied() {
        if (typeof copyBtn.Accessible.announce === "function")
            copyBtn.Accessible.announce("Đã sao chép câu trả lời", Accessible.Polite)
    }

    component ActionBtn: T.AbstractButton {
        id: btn
        property string glyphName: ""
        property color glyphColor: row.theme.secondary
        property string tipText: ""
        property bool isRating: false
        property bool isChecked: false

        width: row.theme.target
        height: row.theme.target
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 0
        rightPadding: 0
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: false
        hoverEnabled: true
        // Never toggle locally before the broker confirms the rating.
        checkable: false
        checked: isChecked
        Accessible.role: Accessible.Button
        Accessible.checkable: isRating
        Accessible.checked: isRating && isChecked
        Accessible.description: isRating ? "Chỉ lưu trong Island" : ""

        function syncTip() {
            const show = row.visible && btn.visible && (hovered || visualFocus)
            row.tipChanged(btn, show ? tipText : "", show, !visualFocus)
        }

        onTipTextChanged: syncTip()
        onHoveredChanged: syncTip()
        onVisualFocusChanged: {
            syncTip()
            if (visualFocus)
                row.focusEntered(row)
        }
        onVisibleChanged: if (!visible) row.tipChanged(btn, "", false, false)
        Component.onDestruction: row.tipChanged(btn, "", false, false)

        Keys.onReturnPressed: event => {
            if (!event.isAutoRepeat) {
                event.accepted = true
                btn.clicked()
            }
        }
        Keys.onEnterPressed: event => {
            if (!event.isAutoRepeat) {
                event.accepted = true
                btn.clicked()
            }
        }
        Keys.onSpacePressed: event => {
            event.accepted = event.isAutoRepeat
        }

        background: Rectangle {
            radius: row.theme.button
            color: (btn.hovered || btn.visualFocus || btn.down) ? row.theme.hover : "transparent"
            border.width: btn.visualFocus ? row.theme.focus : 0
            border.color: row.theme.accent
        }
        contentItem: Item {
            AiGlyph {
                anchors.centerIn: parent
                width: row.theme.icon
                name: btn.glyphName
                color: btn.glyphColor
            }
        }
    }

    onVisibleChanged: {
        if (!visible) {
            tipChanged(copyBtn, "", false, false)
            tipChanged(usefulBtn, "", false, false)
            tipChanged(notUsefulBtn, "", false, false)
        }
    }

    ActionBtn {
        id: copyBtn
        objectName: "answerCopy"
        x: 0
        y: 0
        glyphName: row.copied ? "check" : "copy"
        glyphColor: row.copied ? row.theme.success : row.theme.secondary
        tipText: row.copied ? "Đã sao chép" : "Sao chép"
        Accessible.name: row.copied ? "Đã sao chép câu trả lời" : "Sao chép"
        onClicked: if (row.message > 0) row.copyClicked(row.message)
    }

    ActionBtn {
        id: usefulBtn
        objectName: "answerUseful"
        x: row.theme.target + row.theme.unit
        y: 0
        isRating: true
        isChecked: row.rating === "up"
        glyphName: isChecked ? "thumbUpFilled" : "thumbUp"
        glyphColor: isChecked ? row.theme.accent : row.theme.secondary
        tipText: "Hữu ích · chỉ lưu trong Island"
        Accessible.name: "Hữu ích"
        onClicked: if (row.message > 0 && !row.ratingPending) row.rateClicked(row.message, row.rating === "up" ? "" : "up")
    }

    ActionBtn {
        id: notUsefulBtn
        objectName: "answerNotUseful"
        x: 2 * (row.theme.target + row.theme.unit)
        y: 0
        isRating: true
        isChecked: row.rating === "down"
        glyphName: isChecked ? "thumbDownFilled" : "thumbDown"
        glyphColor: isChecked ? row.theme.accent : row.theme.secondary
        tipText: "Chưa hữu ích · chỉ lưu trong Island"
        Accessible.name: "Chưa hữu ích"
        onClicked: if (row.message > 0 && !row.ratingPending) row.rateClicked(row.message, row.rating === "down" ? "" : "down")
    }

    // Under the buttons of the answer, so that the words stay next to the way on.
    Text {
        id: cutNote
        objectName: "answerCut"
        visible: row.cut
        x: row.theme.gap
        y: row.theme.target + row.theme.unit + Math.round((row.theme.target - height) / 2)
        width: Math.max(0, Math.min(Math.ceil(implicitWidth),
                                    row.width - x - (continueBtn.visible ? continueBtn.width + row.theme.gap : 0)))
        text: "Câu trả lời quá dài nên đã dừng."
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        font.family: row.theme.sansFamily
        font.pixelSize: row.theme.metaSize
        lineHeightMode: Text.FixedHeight
        lineHeight: row.theme.metaLine
        color: row.theme.secondary
    }

    AiAction {
        id: continueBtn
        objectName: "answerContinue"
        visible: row.cut && row.continuable
        enabled: row.continueReady
        x: cutNote.x + cutNote.width + row.theme.gap
        y: row.theme.target + row.theme.unit + Math.round((row.theme.target - height) / 2)
        height: row.theme.target
        theme: row.theme
        sidePadding: row.theme.gap
        // The conversation hands the keyboard over, as for the other buttons here.
        activeFocusOnTab: false
        text: "Tiếp tục"
        ink: enabled ? row.theme.accent : row.theme.disabled
        onClicked: row.continueClicked()
        onVisualFocusChanged: if (visualFocus) row.focusEntered(row)
    }

    Text {
        id: timeLabel
        objectName: "answerTime"
        x: 3 * (row.theme.target + row.theme.unit) + row.theme.unit
        y: Math.round((row.theme.target - height) / 2)
        width: Math.min(Math.ceil(implicitWidth), Math.max(0, row.width - x))
        height: row.theme.metaLine
        text: row.formatTime(row.ended, row.millis, row.todayKey)
        textFormat: Text.PlainText
        elide: Text.ElideRight
        font.family: row.theme.sansFamily
        font.pixelSize: row.theme.metaSize
        font.weight: Font.Normal
        font.features: ({ "tnum": 1 })
        lineHeightMode: Text.FixedHeight
        lineHeight: row.theme.metaLine
        color: row.theme.secondary
    }
}
