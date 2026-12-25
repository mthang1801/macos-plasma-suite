import QtQuick
import "AiDraft.js" as AiDraft

// Replaces the tools row while the broker records.
Item {
    id: recorder
    objectName: "aiRecorder"

    required property AiTheme theme
    property real seconds: 0
    property real level: 0
    // The words stay whole down to the narrowest panel.
    readonly property real gap: width < 260 ? 4 : 8
    readonly property bool holdsFocus: cancelBtn.activeFocus || doneBtn.activeFocus
    // Bar heights of the drawing. One level value lights them from the left.
    readonly property var barHeights: [4, 8, 16, 12, 8, 20, 12, 16, 8, 4]
    readonly property int litBars: Math.round(Math.max(0, Math.min(1, level)) * barHeights.length)

    signal cancelRequested()
    signal doneRequested()

    implicitHeight: theme.control

    function focusInitial() {
        doneBtn.forceActiveFocus(Qt.TabFocusReason)
    }

    Row {
        id: stateLabel
        objectName: "aiRecordState"
        anchors.verticalCenter: parent.verticalCenter
        spacing: 4

        AiGlyph {
            anchors.verticalCenter: parent.verticalCenter
            width: recorder.theme.icon
            name: "mic"
            color: recorder.theme.error
        }

        Text {
            id: stateWords
            // Only a panel narrower than the drawing has no room for the words.
            visible: recorder.theme.icon + 4 + implicitWidth + 2 * recorder.gap + timeLabel.width <= cancelBtn.x
            text: "Đang ghi"
            textFormat: Text.PlainText
            font.family: recorder.theme.sansFamily
            font.pixelSize: recorder.theme.labelSize
            font.weight: Font.DemiBold
            lineHeightMode: Text.FixedHeight
            lineHeight: recorder.theme.labelLine
            color: recorder.theme.error
        }
    }

    Text {
        id: timeLabel
        objectName: "aiRecordTime"
        x: Math.ceil(stateLabel.width) + recorder.gap
        width: Math.ceil(implicitWidth)
        anchors.verticalCenter: parent.verticalCenter
        text: AiDraft.clock(recorder.seconds)
        textFormat: Text.PlainText
        font.family: recorder.theme.sansFamily
        font.pixelSize: recorder.theme.labelSize
        font.weight: Font.Medium
        font.features: ({ "tnum": 1 })
        lineHeightMode: Text.FixedHeight
        lineHeight: recorder.theme.labelLine
        color: recorder.theme.text
    }

    Item {
        id: meter
        objectName: "aiRecordMeter"
        readonly property real barGap: 4
        readonly property real barWidth: 4
        readonly property real barsWidth: recorder.barHeights.length * (barWidth + barGap) - barGap
        x: timeLabel.x + timeLabel.width + recorder.gap
        width: Math.max(0, cancelBtn.x - recorder.gap - x)
        height: recorder.theme.labelLine
        anchors.verticalCenter: parent.verticalCenter
        clip: true

        Repeater {
            model: recorder.barHeights.length

            Rectangle {
                required property int index
                objectName: "aiRecordBar"
                x: (meter.width - meter.barsWidth) / 2 + index * (meter.barWidth + meter.barGap)
                y: (meter.height - height) / 2
                width: meter.barWidth
                height: recorder.barHeights[index]
                radius: 4
                color: index < recorder.litBars ? recorder.theme.accent : recorder.theme.hairline
                // A bar that does not fit whole is left out.
                visible: x >= 0 && x + width <= meter.width
            }
        }
    }

    AiAction {
        id: cancelBtn
        objectName: "aiRecordCancel"
        theme: recorder.theme
        sidePadding: 8
        anchors.verticalCenter: parent.verticalCenter
        x: doneBtn.x - recorder.gap - width
        text: "Hủy"
        onClicked: recorder.cancelRequested()
    }

    AiAction {
        id: doneBtn
        objectName: "aiRecordDone"
        theme: recorder.theme
        sidePadding: 8
        primary: true
        anchors.verticalCenter: parent.verticalCenter
        x: recorder.width - width
        text: "Xong"
        onClicked: recorder.doneRequested()
    }
}
