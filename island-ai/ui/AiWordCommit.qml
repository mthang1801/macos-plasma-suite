import QtQuick

// fcitx can answer on the next event loop turn. Keep only the latest action.
Timer {
    interval: 150
    onTriggered: completeWord()

    required property Item editor
    // QtTest cannot synthesize a QInputMethodEvent.
    property var input: editor
    property var commitInput: () => Qt.inputMethod.commit()
    // Wayland can keep format attributes after the word has gone.
    property string preedit: input.preeditText
    readonly property bool composing: preedit.length > 0
    property bool ready: true
    property bool allowAction: editor.activeFocus
    property var screenPicture: () => {
        const at = editor.cursorPosition
        return editor.text.slice(0, at) + preedit + editor.text.slice(at)
    }
    signal settled()
    signal fallingBack(string before, int at, string word)
    signal failed()

    property string wantedPicture: ""
    property var wordAction: null
    property bool askingCommit: false
    onPreeditChanged: {
        // Retyping the same word must not revive an earlier press.
        if (wordAction && preedit && preedit !== wordAction.word)
            wantedPicture = ""
    }
    onWantedPictureChanged: {
        if (!wantedPicture) {
            stop()
            wordAction = null
        }
    }
    property bool finishPending: false
    onComposingChanged: {
        if (!ready || composing)
            return
        // The committed text can arrive after preeditTextChanged in the same event.
        finishPending = true
        Qt.callLater(finishComposition)
    }

    function finishComposition() {
        if (askingCommit || !finishPending || !ready || composing)
            return
        finishPending = false
        settled()
        const wanted = wantedPicture
        const action = wordAction
        wantedPicture = ""
        if (action && action.run && allowAction && wanted === screenPicture())
            action.run()
    }

    function commitWord(after, picture = screenPicture()) {
        if (!composing) {
            finishComposition()
            if (after && allowAction && picture === screenPicture())
                after()
            return
        }
        const waiting = running && wantedPicture === picture
        wantedPicture = picture
        wordAction = { run: after, word: preedit, before: editor.text, at: editor.cursorPosition }
        if (!waiting) {
            askingCommit = true
            try {
                commitInput()
            } finally {
                askingCommit = false
            }
        }
        if (!composing)
            finishComposition()
        else if (!after)
            completeWord()
        else if (wordAction && !waiting)
            start()
    }

    function completeWord() {
        const action = wordAction
        if (!action || !composing)
            return
        const { word, before, at } = action
        const committed = before.slice(0, at) + word + before.slice(at)
        if (screenPicture() !== wantedPicture && editor.text !== committed) {
            wantedPicture = ""
            return
        }
        fallingBack(before, at, word)
        // Even an empty document needs a different cursor position to end preedit.
        if (editor.text === before)
            editor.insert(at, word)
        if (composing)
            input.cursorPosition = editor.cursorPosition ? 0 : editor.length
        editor.cursorPosition = at + word.length
        if (composing) {
            wantedPicture = ""
            failed()
            return
        }
        finishComposition()
    }
}
