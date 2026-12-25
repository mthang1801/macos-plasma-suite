import QtCore
import QtQuick
import org.kde.kquickcontrolsaddons as KAddons

// The history run, inside the real tab of a trial VM with the scripted agent
// (overlay-history.sh puts it there). It acts through the tab's own buttons and
// says on the journal how far it is; historyrun.go listens, restarts
// plasmashell after "copy" and looks into the zip.
Item {
    id: drive
    visible: false

    property Item tab
    property Item transcript
    property Item input
    property var downloads

    // The same words as in historyrun.go.
    readonly property string q1: "Câu hỏi thử số một"
    readonly property string q2: "Cho mình một câu trả lời dài"
    readonly property string q3: "Bạn còn nhớ gì không"
    readonly property string title: "Sổ tay thử nghiệm"
    readonly property string longEnd: "— Hết câu trả lời dài —"

    // [name, [action...]]. An action returns "" when done, else why it has to
    // be tried again; after "!", why the run has failed.
    property var steps: []
    property int step: 0
    property int action: 0
    property int ticks: 0

    KAddons.Clipboard { id: clipboard }

    function say(words) {
        console.warn("ISLAND_HISTORY " + words)
    }

    // Visible items of the window that pass, popups included.
    function find(passes, from, found) {
        const item = from || drive.tab.Window.window.contentItem
        const list = found || []
        if (item.visible === false)
            return list
        if (passes(item))
            list.push(item)
        for (let i = 0; i < item.children.length; ++i)
            find(passes, item.children[i], list)
        return list
    }

    function named(name, from) {
        return find(item => item.objectName === name, from)
    }

    function press(item, what) {
        if (!item)
            return "no-" + what
        if (!item.enabled)
            return "off-" + what
        item.clicked()
        return ""
    }

    function click(name, from) {
        return press(named(name, from)[0], name.toLowerCase())
    }

    function row(text) {
        return named("aiHistoryRow").find(item => item.title === text)
    }

    // As a right click on the row does. Its "…" is there under a pointer only.
    function more(text) {
        const item = row(text)
        if (!item)
            return "no-row"
        item.openMore(false)
        return ""
    }

    // The entries of the row menu have no names of their own.
    function pick(label) {
        return press(find(item => item.entry !== undefined && item.entry.text === label)[0], "entry")
    }

    function listed(titles) {
        const rows = named("aiHistoryRow")
        if (named("aiHistoryRenameInput").length > 0)
            return "renaming"
        return rows.length === titles.length && titles.every(text => row(text)) ? "" : "rows"
    }

    function ready(used) {
        return tab.phase === "ready" && !tab.morePending && tab.used === used ? "" : "not-ready"
    }

    function send(text) {
        if (tab.phase !== "ready" || tab.historyOpen)
            return "busy"
        input.text = text
        return click("aiSend")
    }

    function said(text) {
        return transcript.countText(text)
    }

    // The agent quotes what it got: exactly the typed text, nothing from before.
    function answered(question, more) {
        if (tab.phase !== "ready")
            return "answering"
        return said("Bạn vừa hỏi: «" + question + "»") === 1 && (!more || said(more) === 1) ? "" : "no-answer"
    }

    function closed() {
        return tab.historyOpen ? "history" : ""
    }

    function beforeRestart() {
        return [
            ["open", [() => ready(0)]],
            ["first", [() => send(q1), () => answered(q1)]],
            ["second", [
                () => click("aiHeaderNew"),
                () => tab.viewedChat === "" && said(q1) === 0 ? "" : "old-chat",
                () => send(q2),
                () => answered(q2, longEnd)]],
            ["history", [() => click("aiHeaderHistory"), () => listed([q1, q2])]],
            ["rename", [
                () => more(q1),
                () => pick("Đổi tên"),
                () => {
                    const field = named("aiHistoryRenameInput")[0]
                    if (!field)
                        return "no-field"
                    field.text = title
                    return ""
                },
                () => click("aiHistoryRenameSave"),
                () => listed([title, q2])]],
            ["archive", [
                () => more(q2),
                () => pick("Lưu trữ"),
                () => listed([title]),
                () => click("aiStripAction", named("aiHistoryUndoStrip")[0]),
                () => listed([title, q2])]],
            ["copy", [
                () => click("aiHeaderBack"),
                () => closed(),
                () => {
                    clipboard.content = "-"
                    return click("answerCopy")
                },
                () => {
                    // The Markdown as it was written, not the words on the screen.
                    const text = String(clipboard.content)
                    return text.indexOf("## Trả lời thử\n") === 0 && text.indexOf("```go\n") >= 0
                        && text.indexOf("Bạn vừa hỏi: «" + q2 + "»") >= 0 && text.indexOf(longEnd) >= 0 ? "" : "clipboard"
                }]]
        ]
    }

    function afterRestart() {
        return [
            ["restart", [() => ready(2)]],
            ["reopen", [
                () => click("aiHeaderHistory"),
                () => press(row(title), "row"),
                () => closed(),
                () => answered(q1)]],
            ["continue", [
                () => send(q3),
                () => {
                    const why = answered(q3)
                    if (why !== "")
                        return why
                    // The second answer of this conversation, from a session opened again.
                    return said("Mình nhớ 1 câu trước") === 1 && said("Mở lại phiên: có.") === 1 ? "" : "!forgot"
                }]],
            ["export", [
                () => click("aiHeaderHistory"),
                () => listed([title, q2]),
                () => click("aiHeaderMore"),
                () => click("aiHistoryMenuDownloadAll"),
                () => downloads.dialogOpen ? "" : "no-dialog",
                () => {
                    // The KDE dialog is another window: the tab gets its answer here.
                    downloads.answer(StandardPaths.writableLocation(StandardPaths.HomeLocation) + "/island-history-check.zip")
                    return ""
                },
                () => {
                    const state = downloads.shown ? downloads.shown.State : ""
                    return state === "done" ? "" : state === "failed" ? "!export-failed" : "exporting"
                }]],
            ["delete", [
                () => more(q2),
                () => pick("Xóa…"),
                () => click("aiHistoryConfirmDelete"),
                () => listed([title])]]
        ]
    }

    function tick() {
        const window = tab ? tab.Window.window : null
        ticks += 1
        // Nothing but this run may close the Island meanwhile.
        if (window && window.keepOpen !== undefined)
            window.keepOpen = true
        if (steps.length === 0) {
            if (window && tab.isShown && tab.hasHydrated && tab.phase === "ready") {
                steps = tab.used === 0 ? beforeRestart() : afterRestart()
            } else if (ticks % 10 === 0) {
                const why = !window || !tab.isShown ? "hidden" : "not-ready"
                say("wait open " + why)
                say("wait restart " + why)
            }
            return
        }
        const name = steps[step][0]
        const why = tab.isShown ? steps[step][1][action]() : "hidden"
        if (why.charAt(0) === "!") {
            say("fail " + name + " " + why.slice(1))
            timer.stop()
        } else if (why !== "") {
            if (ticks % 10 === 0)
                say("wait " + name + " " + why)
        } else if (++action === steps[step][1].length) {
            say("ok " + name)
            action = 0
            if (++step === steps.length)
                timer.stop()
        }
    }

    Timer {
        id: timer
        interval: 200
        repeat: true
        running: true
        onTriggered: drive.tick()
    }
}
