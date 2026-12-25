import QtQuick

// How a download goes, below the list: running, done or failed.
Rectangle {
    id: strip
    objectName: "aiExportStrip"

    required property AiTheme theme
    // null, or { State, Done, Total, Name, Folder, Damaged, Left, LeftName } as the
    // broker sends it.
    property var exportState: null
    property string format: "zip"

    readonly property string stage: exportState ? String(exportState.State) : ""
    readonly property bool running: stage === "running"
    readonly property bool done: stage === "done"
    readonly property bool failed: stage === "failed"
    property bool cancelAsked: false
    property bool closeAsked: false
    // Conversations in the written file from which messages may be missing.
    readonly property int damagedCount: damagedIn(exportState)
    // Conversations too large for the file, which are not in it.
    readonly property int leftCount: leftIn(exportState)
    // A saved file is told for this long, unless something of it is missing.
    property int savedDurationMs: 6000
    property int savedLeftMs: 0
    property double savedSince: 0
    // The page holds the time too, while going away would move what is in use.
    property bool held: false
    // The time stands still while nobody can see the strip, under the pointer, and
    // under a focus that came by key.
    readonly property bool savedRuns: done && damagedCount === 0 && leftCount === 0 && !closeAsked
        && visible && Window.window !== null && Window.window.visible
        && !held && !pointer.hovered && !button.visualFocus
    // A single .md is written in a moment and there are no words for its progress.
    readonly property bool shows: !closeAsked && (done || failed || running && format !== "md")
    // One result, however often it is sent again.
    readonly property string resultKey: exportState
        ? [exportState.State, exportState.Folder, exportState.Name].join("\n") : ""

    // What a screen reader needs of a progress bar.
    property real value: exportState ? exportState.Done : 0
    property real minimumValue: 0
    property real maximumValue: exportState ? exportState.Total : 0

    signal cancelRequested()
    signal closeRequested()
    signal folderRequested(string folder)
    signal retryRequested()

    // A property, so that a test can listen in place of a screen reader.
    property var announce: function (text) {
        if (typeof strip.Accessible.announce === "function")
            strip.Accessible.announce(text, Accessible.Polite)
    }

    readonly property string failedText: "Không lưu được tệp. Kiểm tra dung lượng hoặc chọn thư mục khác."

    function savedText() {
        return "Đã lưu " + String(exportState.Name).replace(/[\u0000-\u001f\u2028\u2029]/g, " ")
    }

    function damagedIn(state) {
        return state && state.State === "done" ? Number(state.Damaged) || 0 : 0
    }

    // Of exportState itself: when a result is announced, what is bound to it may
    // still be of the export before. So the kind is told by the name, not by format.
    function damagedText() {
        const count = damagedIn(exportState)
        if (count === 0)
            return ""
        return (/\.md$/i.test(exportState.Name) ? "Cuộc này" : count + " cuộc")
            + " bị hỏng một phần, có thể thiếu tin nhắn."
    }

    function leftIn(state) {
        return state && state.State === "done" ? Number(state.Left) || 0 : 0
    }

    function leftText() {
        const count = leftIn(exportState)
        if (count === 0)
            return ""
        const name = String(exportState.LeftName).replace(/[\u0000-\u001f\u2028\u2029]/g, " ")
        return "Chưa tải được “" + name + "”" + (count > 1 ? " và " + (count - 1) + " cuộc khác" : "")
            + " vì quá lớn."
    }

    // What is missing of a saved file, if anything.
    function missingText() {
        return [damagedText(), leftText()].filter(line => line !== "").join(" ")
    }

    // Goes on with the time that is left, or keeps what is left of it.
    function countDown() {
        if (savedRuns && !savedTimer.running) {
            savedSince = Date.now()
            savedTimer.interval = Math.max(1, savedLeftMs)
            savedTimer.start()
        } else if (!savedRuns && savedTimer.running) {
            savedTimer.stop()
            // The wall clock may be set while it counts.
            savedLeftMs = Math.max(1, savedLeftMs - Math.max(0, Date.now() - savedSince))
        }
    }

    // A finished export stays until the page asks the broker to forget it.
    function close() {
        if (closeAsked || !done && !failed)
            return
        closeAsked = true
        closeRequested()
    }

    onStageChanged: cancelAsked = false
    onSavedRunsChanged: countDown()
    onResultKeyChanged: {
        closeAsked = false
        savedTimer.stop()
        savedLeftMs = savedDurationMs
        countDown()
        const state = exportState ? exportState.State : ""
        if (state !== "done" && state !== "failed")
            return
        const harm = missingText()
        announce(state !== "done" ? failedText
            : savedText() + ". Không gồm tệp đính kèm." + (harm ? " " + harm : ""))
    }

    implicitHeight: running ? theme.shelf : Math.max(theme.feedback, lines.height + 8)
    height: implicitHeight
    radius: theme.radius
    color: failed ? theme.errTint : theme.raised

    Accessible.role: running ? Accessible.ProgressBar : Accessible.Grouping
    Accessible.name: words.text

    Timer {
        id: savedTimer
        onTriggered: strip.close()
    }

    HoverHandler {
        id: pointer
    }

    AiGlyph {
        objectName: "aiExportStripIcon"
        x: strip.theme.gap
        y: Math.round((strip.height - height) / 2)
        width: strip.theme.icon
        name: strip.done ? "check" : strip.failed ? "error" : "download"
        color: strip.done ? strip.theme.success : strip.failed ? strip.theme.error : strip.theme.accent
    }

    // Not a Column: each line sets its own width from its words.
    Item {
        id: lines
        readonly property real room: Math.max(0, button.x - strip.theme.gap - x)
        x: 2 * strip.theme.gap + strip.theme.icon
        y: Math.round((strip.height - height) / 2)
        height: words.height + (strip.done ? meta.height : 0) + (harm.visible ? harm.height : 0)

        Text {
            id: words
            objectName: "aiExportStripText"
            width: Math.min(Math.ceil(implicitWidth), lines.room)
            text: !strip.exportState ? ""
                : strip.done ? strip.savedText()
                : strip.failed ? strip.failedText
                : "Đang tạo tệp zip… " + strip.exportState.Done + "/" + strip.exportState.Total
            textFormat: Text.PlainText
            // The ending of a file name says what it is.
            wrapMode: strip.failed ? Text.Wrap : Text.NoWrap
            elide: strip.failed ? Text.ElideNone : Text.ElideMiddle
            font.family: strip.theme.sansFamily
            font.pixelSize: strip.theme.labelSize
            font.weight: Font.Medium
            lineHeightMode: Text.FixedHeight
            lineHeight: strip.theme.labelLine
            color: strip.failed ? strip.theme.error : strip.theme.text
            Accessible.ignored: strip.running
        }

        Text {
            id: meta
            objectName: "aiExportStripMeta"
            visible: strip.done
            y: words.height
            // As wide as the two lines together.
            width: Math.min(lines.room, Math.max(Math.ceil(implicitWidth), words.width))
            text: "Không gồm tệp đính kèm."
            textFormat: Text.PlainText
            elide: Text.ElideRight
            font.family: strip.theme.sansFamily
            font.pixelSize: strip.theme.metaSize
            lineHeightMode: Text.FixedHeight
            lineHeight: strip.theme.metaLine
            color: strip.theme.secondary
        }

        Text {
            id: harm
            objectName: "aiExportStripDamaged"
            visible: strip.damagedCount > 0 || strip.leftCount > 0
            y: words.height + meta.height
            width: lines.room
            text: strip.missingText()
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: strip.theme.sansFamily
            font.pixelSize: strip.theme.metaSize
            lineHeightMode: Text.FixedHeight
            lineHeight: strip.theme.metaLine
            color: strip.theme.warning
        }
    }

    AiAction {
        id: button
        objectName: "aiExportStripAction"
        x: strip.width - width - 4
        y: Math.round((strip.height - height) / 2)
        theme: strip.theme
        sidePadding: strip.theme.gap
        text: strip.done ? "Mở thư mục" : strip.failed ? "Thử lại" : "Hủy"
        ink: !enabled ? strip.theme.disabled : strip.failed ? strip.theme.error : strip.theme.accent
        enabled: !strip.running || !strip.cancelAsked
        onClicked: {
            if (strip.done) {
                strip.folderRequested(String(strip.exportState.Folder))
                strip.close()
            } else if (strip.failed) {
                strip.retryRequested()
            } else {
                strip.cancelAsked = true
                strip.cancelRequested()
            }
        }
    }

    // The part done, along the lower edge and inside the round corners.
    component Edge: Item {
        property color ink
        height: strip.theme.focus
        y: strip.height - height
        clip: true

        Rectangle {
            y: parent.height - height
            width: strip.width
            height: strip.height
            radius: strip.radius
            color: parent.ink
        }
    }

    Edge {
        visible: strip.running
        width: strip.width
        ink: strip.theme.hairline
    }

    Edge {
        objectName: "aiExportProgressDone"
        visible: strip.running
        width: strip.maximumValue > 0 ? strip.width * Math.min(1, strip.value / strip.maximumValue) : 0
        ink: strip.theme.accent
    }
}
