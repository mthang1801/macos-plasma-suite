import QtCore
import QtQuick
import QtQuick.Dialogs as Dialogs
import "AiBus.js" as Bus
import "AiExport.js" as AiExport

// Downloads of stored conversations: the save dialog, the requests to the broker
// and what it says of the one export.
Item {
    id: exporter
    objectName: "aiExporter"

    // Queues a request; false when it cannot go.
    property var send: req => false
    property var openUrl: url => Qt.openUrlExternally(url)
    // The history page, while there is one.
    property Item page: null

    // What the broker has: null, or { State, Done, Total, Name, Folder, Damaged }.
    property var broker: null
    // A download that was refused, or of which nothing is known: then Lost.
    property var failure: null
    // A request for one is queued or not yet answered.
    property bool starting: false
    readonly property bool running: broker !== null && broker.State === "running"
    readonly property var shown: running ? broker : failure || broker
    readonly property string format: shown && /\.md$/i.test(shown.Name) ? "md" : "zip"
    readonly property bool dialogOpen: dialog.item !== null && dialog.item.visible === true
    // Grows with every reply that tells of the export: a list asked earlier is old.
    property int generation: 0

    // Where the last download went.
    property string folder: ""
    // What the request on its way is of, and the last one the broker may have
    // taken: { what, folder, name }.
    property var sent: null
    property var taken: null

    // What the open dialog is for: { ids (null for all), format, title }.
    property var asked: null
    // The page whose selection is being downloaded, and which selection of it.
    property Item askedFrom: null
    property int askedGen: 0
    property Item focusBefore: null
    // The chosen place with its ending added, while the dialog asks about it.
    property string place: ""

    signal opening()

    function apply(state) {
        if (state && (state.State === "running"
                      || failure && failure.Lost && state.Folder === failure.Folder && state.Name === failure.Name))
            failure = null
        broker = state || null
    }

    function applyAnswer(state) {
        generation += 1
        apply(state)
    }

    function fail(what, path, lost) {
        failure = null // the same words again are a new failure
        failure = { State: "failed", Done: 0, Total: 0, Name: AiExport.nameOf(path), Folder: AiExport.folderOf(path),
                    What: what, Lost: Boolean(lost) }
    }

    // The broker took "export:", or may have.
    function accepted(req) {
        const path = JSON.parse(req.slice(7)).Path
        taken = { what: sent, folder: AiExport.folderOf(path), name: AiExport.nameOf(path) }
    }

    // fromSelection: the chosen rows of the page, whose mode ends with the choice.
    function choose(what, fromSelection) {
        if (starting)
            return
        closeDialog()
        opening()
        asked = what
        place = ""
        askedFrom = fromSelection ? page : null
        askedGen = askedFrom ? askedFrom.selectGen : 0
        dialog.active = true
        // By then the menu that gave the order has put the focus back.
        Qt.callLater(() => {
            if (exporter && exporter.dialogOpen && exporter.Window.window)
                exporter.focusBefore = exporter.Window.window.activeFocusItem
        })
    }

    function closeDialog() {
        asked = null
        askedFrom = null
        focusBefore = null
        dialog.active = false
    }

    function reopen() {
        const what = asked
        if (what === null)
            return
        asked = null // what the old dialog says while it goes means nothing
        dialog.active = false
        asked = what
        dialog.active = true
    }

    function answer(url) {
        const what = asked, from = askedFrom
        const path = what && url !== null ? AiExport.localPath(url) : ""
        // The dialog asked about overwriting the name as typed: ask about the one
        // that would be written.
        if (path !== "" && !path.toLowerCase().endsWith("." + what.format)) {
            place = path + "." + what.format
            Qt.callLater(exporter.reopen)
            return
        }
        // Not from inside the dialog's own signal.
        Qt.callLater(exporter.finishAnswer)
        asked = null
        if (!what || url === null)
            return
        if (from && from === page && from.selectGen === askedGen) {
            // The dialog is not modal: what is ticked now is what the user sees.
            if (from.selectedIds.length > 0)
                what.ids = from.selectedIds
            from.endSelecting()
        }
        if (path === "") {
            fail(what, path)
            return
        }
        folder = AiExport.folderOf(path)
        const req = what.ids ? { IDs: what.ids, Format: what.format, Path: path }
                             : { All: true, Format: what.format, Path: path }
        failure = null
        sent = what
        if (!send("export:" + JSON.stringify(req)))
            fail(what, path)
    }

    function finishAnswer() {
        if (asked !== null)
            return // another dialog was asked for meanwhile
        const before = focusBefore
        focusBefore = null
        dialog.active = false
        if (!page || !page.visible || !exporter.Window.window)
            return
        const cur = exporter.Window.window.activeFocusItem
        if (before && before.visible && before.enabled)
            before.forceActiveFocus(before.focusReason === Qt.MouseFocusReason ? Qt.MouseFocusReason : Qt.TabFocusReason)
        else if (!cur || !cur.visible)
            page.focusSearch()
    }

    function retry() {
        if (!shown)
            return
        const what = shown.What
            || taken && taken.folder === shown.Folder && taken.name === shown.Name && taken.what
        if (what)
            choose(what, false)
        else
            close()
    }

    function cancel() {
        if (!send("export-cancel"))
            cancelFailed()
    }

    function cancelFailed() {
        if (page)
            page.exportCancelFailed()
    }

    // Forgets a finished export; the broker does nothing while one runs.
    function close() {
        failure = null
        if (broker && broker.State !== "running")
            send("export-close")
    }

    function openFolder(folder) {
        openUrl(AiExport.fileUrl(folder))
    }

    // The broker says no with an error of its own; any other error leaves open
    // whether "export:" got there.
    function refused(req, errName) {
        if (req === "export-cancel")
            cancelFailed()
        else if (req.indexOf("export:") === 0) {
            const lost = errName.indexOf(Bus.errorPrefix) !== 0
            if (lost)
                accepted(req)
            fail(sent, JSON.parse(req.slice(7)).Path, lost)
        }
    }

    // Nobody may ask the broker now; what it has comes back with its next reply.
    function clear() {
        generation += 1
        closeDialog()
        broker = null
        failure = null
    }

    // Signed out, or the broker is gone: the next one may serve another account.
    function forget() {
        clear()
        folder = ""
        sent = null
        taken = null
    }

    Loader {
        id: dialog
        objectName: "aiSaveDialogLoader"
        active: false
        sourceComponent: Component {
            Dialogs.FileDialog {
                readonly property string start: exporter.folder !== "" ? AiExport.fileUrl(exporter.folder)
                    : String(StandardPaths.writableLocation(StandardPaths.DownloadLocation))
                modality: Qt.NonModal // see the folder dialog
                fileMode: Dialogs.FileDialog.SaveFile
                onAccepted: exporter.answer(selectedFile)
                onRejected: exporter.answer(null)
                Component.onCompleted: {
                    // Once: a dialog that is open keeps the name the user writes.
                    const ending = exporter.asked.format
                    const name = ending === "md" ? AiExport.fileName(exporter.asked.title) : AiExport.zipName(new Date())
                    const place = exporter.place
                    currentFolder = place ? AiExport.fileUrl(AiExport.folderOf(place)) : start
                    selectedFile = place ? AiExport.fileUrl(place) : start + "/" + encodeURIComponent(name + "." + ending)
                    open()
                }
                Component.onDestruction: close()
            }
        }
    }
}
