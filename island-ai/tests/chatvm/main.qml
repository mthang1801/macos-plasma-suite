import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.workspace.dbus as DBus
import Island.Chat 1.0

PlasmoidItem {
    preferredRepresentation: fullRepresentation
    fullRepresentation: Rectangle {
        id: view
        Layout.preferredWidth: 640
        Layout.preferredHeight: 720
        color: "#20242a"

        ChatProbe { id: probe }
        ListModel { id: rows }
        property bool pending: false
        property int batches: 0
        property int keys: 0
        property int composing: 0
        readonly property string phrase: "tieengs Vieetj "
        function fail(reason) {
            console.warn("CHAT_FAIL", reason)
            view.Window.window.close()
        }
        function pull(initial) {
            if (pending) return
            pending = true
            const call = DBus.SessionBus.asyncCall({
                service: "org.example.IslandChat", path: "/Feed", iface: "org.example.IslandChat",
                member: "Next", signature: "", arguments: []
            })
            function received() {
                if (call.isError) return view.fail("dbus")
                const batch = JSON.parse(String(call.value))
                if (initial ? ![96, 192].includes(batch.length) : batch.length > 1)
                    return view.fail("batch")
                for (const item of batch) rows.append(item)
                view.pending = false
                if (initial) warmup.start()
                else if (++view.batches === 128) stream.stop()
            }
            if (call.isFinished) received()
            else call.finished.connect(received)
        }
        Timer {
            interval: 600
            running: view.visible && view.Window.window !== null && view.Window.window.visible
            onTriggered: {
                view.Window.window.width = 640
                view.Window.window.height = 720
                view.pull(true)
            }
        }
        Timer {
            id: warmup
            interval: 800
            property int retries: 0
            onTriggered: {
                // KWin can still be applying the initial size after first show.
                if (view.width !== 640 || view.height !== 720) {
                    if (++retries > 3) return view.fail("geometry")
                    view.Window.window.width = 640
                    view.Window.window.height = 720
                    restart()
                    return
                }
                editor.forceActiveFocus()
                if (!probe.begin(view.Window.window)) return view.fail("init")
                if (rows.count === 96) stream.start()
                typing.start()
                scroll.running = true
            }
        }
        Timer { id: stream; interval: 40; repeat: true; onTriggered: view.pull(false) }
        Timer {
            id: typing
            interval: 100
            repeat: true
            onTriggered: {
                if (!probe.typeKey(editor, view.phrase[view.keys % view.phrase.length]))
                    return view.fail("focus")
                if (editor.inputMethodComposing) view.composing++
                if (++view.keys === 60) stop()
            }
        }
        Text {
            id: title
            x: 20; y: 14
            text: "✦   Island AI     /     Xem trước thay đổi"
            color: "white"
            font.bold: true
        }
        ListView {
            id: chat
            anchors { top: title.bottom; bottom: editor.top; left: parent.left; right: parent.right; margins: 16 }
            clip: true
            model: rows
            reuseItems: true
            delegate: Rectangle {
                required property string kind
                required property string body
                width: chat.width
                height: 32
                readonly property bool mono: ["add", "remove", "code", "hunk"].includes(kind)
                color: kind === "add" ? "#163b33" : kind === "remove" ? "#47262e"
                     : kind === "code" || kind === "hunk" ? "#14181d" : "transparent"
                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    x: parent.kind === "list" ? 28 : 10
                    textFormat: Text.PlainText
                    text: parent.body
                    color: parent.kind === "add" ? "#8df0b7" : parent.kind === "remove" ? "#ffa8a8" : "#e2e8f0"
                    font.family: parent.mono ? "monospace" : "sans-serif"
                    font.bold: parent.kind === "heading"
                    font.pixelSize: parent.kind === "heading" ? 17 : 14
                }
            }
        }
        Controls.TextArea {
            id: editor
            anchors { bottom: parent.bottom; left: parent.left; right: parent.right; margins: 16 }
            height: 78
            padding: 12
            color: "white"
            textFormat: TextEdit.PlainText
            background: Rectangle { color: "#2d333d"; radius: 12 }
        }
        FrameAnimation {
            id: scroll
            onTriggered: {
                if (view.width !== 640 || view.height !== 720)
                    return view.fail("resized")
                const elapsed = probe.elapsedMs()
                chat.contentY = Math.min(8000, elapsed) * 5120 / 8000
                if (elapsed < 8000) return
                running = false
                probe.finish()
                if (view.pending || rows.count !== 192 || editor.text !== "tiếng Việt ".repeat(4)
                    || editor.inputMethodComposing || chat.contentY !== 5120)
                    return view.fail("incomplete")
                const all = []
                for (let i = 0; i < rows.count; i++) {
                    const row = rows.get(i)
                    all.push(row.kind + " " + row.body)
                }
                console.warn("CHAT_RESULT", rows.count, view.batches, view.keys, view.composing,
                             Qt.md5(all.join("\n")), view.width, view.height)
                view.Window.window.close()
            }
        }
    }
}
