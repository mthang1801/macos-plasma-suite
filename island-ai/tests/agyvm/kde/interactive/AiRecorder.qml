import QtQuick
import QtQuick.Templates as T
import "AiDraft.js" as AiDraft

// Replaces the tools row while the broker records.
Item {
    id: recorder
    objectName: "aiRecorder"

    required property QtObject theme
    property real seconds: 0
    property real level: 0
    property real gap: 5
    readonly property bool holdsFocus: cancelBtn.activeFocus || doneBtn.activeFocus
    // Bar heights of the drawing. One level value lights them from the left.
    readonly property var barHeights: [6, 10, 18, 12, 8, 14, 22, 16, 10, 6, 4, 4]
    readonly property int litBars: Math.round(Math.max(0, Math.min(1, level)) * barHeights.length)

    signal cancelRequested()
    signal doneRequested()

    implicitHeight: 26

    function focusInitial() {
        doneBtn.forceActiveFocus(Qt.TabFocusReason)
    }

    component RecordButton: T.Button {
        id: button
        property bool primary: false
        width: Math.ceil(buttonLabel.implicitWidth) + leftPadding + rightPadding
        height: 26
        anchors.verticalCenter: parent.verticalCenter
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 10
        rightPadding: 10
        focusPolicy: Qt.StrongFocus
        Accessible.name: text
        background: Rectangle {
            radius: 10
            color: button.primary ? recorder.theme.accent
                : ((button.activeFocus || button.hovered || button.down) ? recorder.theme.bg : "transparent")
            border.width: button.activeFocus ? 2 : 0
            border.color: button.primary ? recorder.theme.fg : recorder.theme.accent
        }
        contentItem: Text {
            id: buttonLabel
            text: button.text
            textFormat: Text.PlainText
            font.pixelSize: 13
            font.bold: button.primary
            lineHeightMode: Text.FixedHeight
            lineHeight: 18
            color: button.primary ? recorder.theme.accentText : recorder.theme.fg
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        property var pressKey: function (event) {
            if (!event.isAutoRepeat)
                clicked()
        }
        Keys.onReturnPressed: event => pressKey(event)
        Keys.onEnterPressed: event => pressKey(event)
    }

    Rectangle {
        id: dot
        objectName: "aiRecordDot"
        anchors.verticalCenter: parent.verticalCenter
        width: 10
        height: 10
        radius: 5
        color: recorder.theme.accent
    }

    Text {
        id: stateLabel
        x: dot.width + recorder.gap
        anchors.verticalCenter: parent.verticalCenter
        // Only a panel narrower than the drawing has no room for the words.
        visible: x + implicitWidth + recorder.gap + timeLabel.width + recorder.gap <= cancelBtn.x
        text: "Đang ghi"
        textFormat: Text.PlainText
        font.pixelSize: 13
        font.bold: true
        lineHeightMode: Text.FixedHeight
        lineHeight: 18
        color: recorder.theme.accent
    }

    Text {
        id: timeLabel
        x: stateLabel.visible ? stateLabel.x + Math.ceil(stateLabel.implicitWidth) + recorder.gap : stateLabel.x
        width: Math.ceil(implicitWidth)
        anchors.verticalCenter: parent.verticalCenter
        text: AiDraft.clock(recorder.seconds)
        textFormat: Text.PlainText
        font.pixelSize: 13
        font.features: ({ "tnum": 1 })
        lineHeightMode: Text.FixedHeight
        lineHeight: 18
        color: recorder.theme.fg
    }

    Item {
        id: meter
        objectName: "aiRecordMeter"
        readonly property real barGap: 3
        readonly property real barWidth: (width - (recorder.barHeights.length - 1) * barGap) / recorder.barHeights.length
        x: timeLabel.x + timeLabel.width + recorder.gap + 5
        width: Math.max(0, cancelBtn.x - recorder.gap - 5 - x)
        height: 24
        anchors.verticalCenter: parent.verticalCenter
        visible: barWidth >= 1

        Repeater {
            model: recorder.barHeights.length

            Rectangle {
                required property int index
                objectName: "aiRecordBar"
                x: index * (meter.barWidth + meter.barGap)
                y: (meter.height - height) / 2
                width: meter.barWidth
                height: recorder.barHeights[index]
                radius: 3
                color: index < recorder.litBars ? recorder.theme.accent : recorder.theme.line
            }
        }
    }

    RecordButton {
        id: cancelBtn
        objectName: "aiRecordCancel"
        x: doneBtn.x - recorder.gap - width
        text: "Huỷ"
        onClicked: recorder.cancelRequested()
    }

    RecordButton {
        id: doneBtn
        objectName: "aiRecordDone"
        x: recorder.width - width
        primary: true
        text: "Xong"
        onClicked: recorder.doneRequested()
    }
}
