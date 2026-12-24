import QtQuick

// The button that destroys. It acts only on a press or key that began on it,
// and not on the second click of the double click that brought up its question.
AiAction {
    id: action

    readonly property bool guarded: guard.running
    property bool startedHere: false

    signal confirmed(bool byKey)

    destructive: true
    onPressed: startedHere = true
    onCanceled: startedHere = false
    onEnabledChanged: if (!enabled) startedHere = false
    onVisibleChanged: {
        startedHere = false
        if (visible)
            guard.restart()
    }
    Component.onCompleted: if (visible) guard.restart()
    pressKey: function (event) {
        if (!event.isAutoRepeat && action.activeFocus) {
            startedHere = true
            clicked()
        }
    }
    onClicked: {
        const began = startedHere
        startedHere = false
        if (began)
            confirmed(visualFocus)
    }

    // It only swallows: keys pass, and nothing looks disabled.
    MouseArea {
        anchors.fill: parent
        enabled: guard.running
        acceptedButtons: Qt.AllButtons

        Timer {
            id: guard
            interval: Qt.styleHints.mouseDoubleClickInterval
        }
    }
}
