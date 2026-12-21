import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

import org.kde.plasma.workspace.dbus as DBus

Item {
    id: chat
    // Reserve space for tabs, panel padding and shadow in the trial popup.
    property real availableHeight: Screen.desktopAvailableHeight > 0 ? Math.max(0, Screen.desktopAvailableHeight - 150) : 350
    implicitHeight: Math.min(350, Math.max(0, availableHeight))
    clip: true
    readonly property bool smoke: false
    property bool transportEnabled: true
    property var sessionBus: DBus.SessionBus
    readonly property string protocolErrorNote: "Phản hồi từ dịch vụ không hợp lệ."
    property bool pending: false
    property string phase: "offline"
    property string note: ""
    property int used: 0
    property string modelName: "Gemini"
    property bool autoDemo: false

    property bool readyFlag: false
    property bool disposed: false
    readonly property bool transportActive: readyFlag && transportEnabled
    readonly property bool isShown: visible && Window.window !== null && Window.window.visible
    property bool wasShown: false
    property string cursor: "0:0"
    property bool morePending: false
    property bool hasHydrated: false
    property bool stopQueued: false

    readonly property var statusLabels: ({
        offline: "Mở Konsole",
        login: "Đăng nhập",
        interrupted: "Bị ngắt",
        connecting: "Đang mở",
        failed: "Đã dừng",
        ready: "Sẵn sàng",
        streaming: "Đang trả lời",
        limit: "Đủ lượt",
        closed: "Đã kết thúc"
    })

    QtObject {
        id: theme
        readonly property bool dark: chat.palette.window.hslLightness < 0.5
        readonly property color surface: dark ? "#1b1f24" : "#f2f4f7"
        readonly property color field: dark ? "#121519" : "#ffffff"
        readonly property color button: dark ? "#282e36" : "#e6e9ef"
        readonly property color border: dark ? "#808996" : "#68707a"
        readonly property color text: dark ? "#f3f5f7" : "#111418"
        readonly property color muted: dark ? "#adb6c2" : "#4b5563"
        readonly property color accent: dark ? "#66b8ff" : "#0b57d0"
        readonly property color accentText: dark ? "#0b1219" : "#ffffff"
        readonly property color sparkle: dark ? "#2dd4bf" : "#0f766e"
        readonly property color chipBg: dark ? "#222831" : "#e8ecf2"
        readonly property color chipBorder: dark ? "#4b5563" : "#b8c0cc"
        readonly property color userBubble: dark ? "#1c2c3f" : "#e8f0fe"
        readonly property color userBorder: dark ? "#3b587a" : "#b8d0fa"
        readonly property color codeSurface: dark ? "#191f27" : "#f4f6f9"
        readonly property color codeHeader: dark ? "#222933" : "#e8ecf2"
        readonly property color codeBorder: dark ? "#4b5563" : "#b8c0cc"
        readonly property color diffSurface: dark ? "#182120" : "#f3f7f5"
        readonly property color noticeSurface: dark ? "#20252d" : "#eef1f5"
        readonly property color errorSurface: dark ? "#321c1f" : "#fef2f2"
        readonly property color errorBorder: dark ? "#f87171" : "#b91c1c"
        readonly property color errorText: dark ? "#fca5a5" : "#991b1b"
    }

    function acceptPage(p, isReplay) {
        if (p.State !== undefined)
            chat.phase = String(p.State)
        if (p.Used !== undefined)
            chat.used = Number(p.Used)
        if (p.Model !== undefined)
            chat.modelName = String(p.Model).replace("gemini-4-hydrogen", "Hydrogen").replace("-medium", "") || "Gemini"
        // Action acknowledgements contain status only. Advance the
        // cursor and change the transcript exclusively on poll replies.
        if (p.Next === undefined)
            return
        chat.morePending = Boolean(p.More)
        panel.acceptPage(p, Boolean(isReplay))
        chat.cursor = panel.committedCount + ":" + panel.previewOffset
    }

    function schedulePoll(afterAction = false) {
        pollTimer.stop()
        if (!transportActive || !isShown || phase === "closed" || phase === "offline" || pending)
            return
        if (afterAction || morePending || phase === "streaming")
            pollTimer.interval = 40
        else if (phase === "login" || phase === "connecting")
            pollTimer.interval = 900
        else
            return
        pollTimer.start()
    }

    function pollNow() {
        if (transportActive && isShown && phase !== "closed")
            dispatch("poll:" + (hasHydrated ? cursor : "0:0"), !hasHydrated)
    }

    function disconnected() {
        pollTimer.stop()
        panel.clearAll()
        phase = "offline"
        morePending = false
        hasHydrated = false
        stopQueued = false
        if (note === protocolErrorNote)
            note = ""
    }

    function protocolError() {
        pollTimer.stop()
        morePending = false
        stopQueued = false
        if (phase !== "closed")
            phase = "failed"
        note = protocolErrorNote
    }

    function parseReply(raw, requirePage) {
        if (raw === null || raw === undefined)
            return null
        let s
        try {
            s = JSON.parse(String(raw))
        } catch (e) {
            return null
        }
        if (!s || typeof s !== "object" || Array.isArray(s))
            return null
        if (typeof s.State !== "string" || !Object.prototype.hasOwnProperty.call(statusLabels, s.State))
            return null
        if (typeof s.Used !== "number" || !isFinite(s.Used) || Math.floor(s.Used) !== s.Used || s.Used < 0)
            return null
        if (s.Model !== undefined && typeof s.Model !== "string")
            return null
        if (requirePage || s.Next !== undefined) {
            if (typeof s.Next !== "string" || !/^\d+:\d+$/.test(s.Next))
                return null
            if (typeof s.More !== "boolean")
                return null
            if (s.Blocks !== undefined && s.Blocks !== null) {
                if (!Array.isArray(s.Blocks))
                    return null
                for (let i = 0; i < s.Blocks.length; ++i) {
                    const b = s.Blocks[i]
                    if (!b || typeof b !== "object" || Array.isArray(b))
                        return null
                }
            }
            if (s.Delta !== undefined && typeof s.Delta !== "string")
                return null
        }
        return s
    }

    function reconnect() {
        if (!transportActive)
            return
        pollTimer.stop()
        hasHydrated = false
        morePending = false
        stopQueued = false
        cursor = "0:0"
        if (phase === "closed")
            phase = "offline"
        pollNow()
    }

    function requestStop() {
        if (!transportActive)
            return
        if (pending) {
            stopQueued = true
            return
        }
        dispatch("stop")
    }

    function dispatch(request, replay = false) {
        if (!transportActive || pending)
            return
        const isPoll = request.indexOf("poll:") === 0
        pending = true
        function received(call) {
            try {
                if (!chat || chat.disposed)
                    return
                chat.pending = false
                if (!chat.transportActive)
                    return
                if (call.isError) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    if (chat.smoke)
                        console.warn("TRIAL_ERROR", errName)
                    if (errName === "org.example.InvalidTurn") {
                        chat.note = "Kiểm tra nội dung và giới hạn 4 KiB."
                        if (chat.stopQueued && chat.phase === "streaming") {
                            chat.stopQueued = false
                            chat.dispatch("stop")
                            return
                        }
                        chat.schedulePoll()
                        return
                    }
                    chat.disconnected()
                    return
                }
                const s = chat.parseReply(call.value, isPoll)
                if (!s) {
                    chat.protocolError()
                    return
                }
                if (chat.note === chat.protocolErrorNote)
                    chat.note = ""
                if (request.indexOf("send:") === 0 && s.Used > chat.used && composer.text === request.slice(5))
                    composer.clear()
                if (isPoll)
                    chat.hasHydrated = true
                chat.acceptPage(s, replay)

                if (chat.stopQueued) {
                    chat.stopQueued = false
                    if (chat.phase !== "offline" && chat.phase !== "closed") {
                        chat.dispatch("stop")
                        return
                    }
                }

                if (!isPoll) {
                    if (chat.phase === "closed") {
                        panel.clearAll()
                        composer.clear()
                    } else if (request !== "verified" && chat.phase !== "offline")
                        chat.schedulePoll(true)
                    return
                }

                if (chat.smoke && chat.isShown && s.Model === "fixture") {
                    if (s.State === "interrupted" && s.Used === 1 && panel.countText("Một phần") === 1) {
                        chat.dispatch("reset")
                        return
                    } else if (s.State === "ready" && s.Used < 3 && !chat.morePending) {
                        composer.text = "Kiểm tra 43"
                        chat.submit()
                        return
                    } else if (s.State === "ready" && s.Used === 3 && panel.countText("Một phần") === 1
                               && panel.countText("Đã nhận 43") === 2 && chat.width > 0) {
                        chat.dispatch("verified")
                        return
                    }
                }
                chat.schedulePoll()
            } finally {
                if (call)
                    call.destroy()
            }
        }
        sessionBus.asyncCall({
            service: "org.example.IslandTrial",
            path: "/Chat",
            iface: "org.example.IslandTrial",
            member: "Dispatch",
            signature: "(s)",
            arguments: [String(request)]
        }, received, received)
    }

    function submit() {
        if (!transportActive)
            return
        if (phase !== "ready" || composer.text.trim().length === 0)
            return
        if (!pending && !morePending)
            dispatch("send:" + composer.text)
    }

    Component.onCompleted: {
        readyFlag = true
        wasShown = isShown
        if (transportActive && isShown)
            reconnect()
    }

    Component.onDestruction: {
        disposed = true
        readyFlag = false
        pollTimer.stop()
    }

    onTransportActiveChanged: {
        if (!transportActive)
            pollTimer.stop()
    }

    onIsShownChanged: {
        if (!transportActive) {
            wasShown = isShown
            return
        }
        if (isShown && !wasShown) {
            pollNow()
        } else if (!isShown) {
            pollTimer.stop()
        }
        wasShown = isShown
    }

    DBus.DBusServiceWatcher {
        id: serviceWatcher
        watchedService: chat.transportActive ? "org.example.IslandTrial" : ""
    }

    Connections {
        target: serviceWatcher
        enabled: chat.transportActive
        function onRegisteredChanged() {
            if (!chat.transportActive)
                return
            if (serviceWatcher.registered) {
                chat.reconnect()
            } else {
                chat.disconnected()
            }
        }
    }

    Timer {
        id: pollTimer
        interval: 40
        repeat: false
        running: false
        onTriggered: {
            if (!chat.transportActive || !chat.isShown || chat.phase === "closed" || chat.pending)
                return
            chat.pollNow()
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: 10
        color: theme.surface
        border.width: 1
        border.color: theme.border
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 8
        spacing: 6
        palette.window: theme.surface
        palette.windowText: theme.text
        palette.base: theme.field
        palette.text: theme.text
        palette.placeholderText: theme.muted
        palette.button: theme.button
        palette.buttonText: theme.text
        palette.highlight: theme.accent
        palette.highlightedText: theme.accentText
        palette.accent: theme.accent
        palette.mid: theme.border
        palette.dark: theme.border
        palette.disabled.button: theme.surface
        palette.disabled.buttonText: theme.muted
        palette.disabled.windowText: theme.muted
        palette.disabled.text: theme.muted

        RowLayout {
            Layout.fillWidth: true
            spacing: 4
            Item {
                implicitWidth: 9
                implicitHeight: 9
                Layout.alignment: Qt.AlignVCenter
                Accessible.ignored: true
                Rectangle {
                    anchors.centerIn: parent
                    width: 6
                    height: 6
                    radius: 1
                    rotation: 45
                    color: theme.sparkle
                }
            }
            C.Label {
                text: "Island AI"
                textFormat: Text.PlainText
                font.bold: true
                color: theme.text
            }
            C.Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignRight
                text: chat.used + "/5  ·  " + (chat.statusLabels[chat.phase] || "")
                textFormat: Text.PlainText
                elide: Text.ElideRight
                font.pixelSize: 11
                color: theme.muted
            }
            C.ToolButton {
                visible: chat.phase === "offline"
                text: "Thử lại"
                enabled: !chat.pending
                onClicked: chat.reconnect()
            }
            C.ToolButton {
                visible: chat.phase !== "offline"
                text: "Thoát"
                enabled: chat.phase !== "offline" && chat.phase !== "closed" && !chat.pending
                onClicked: {
                    chat.dispatch("logout")
                }
            }
        }

        C.Button {
            Layout.fillWidth: true
            visible: chat.phase === "interrupted"
            enabled: !chat.pending
            text: "Mở phiên mới · không gửi lại câu cũ"
            onClicked: {
                chat.dispatch("reset")
            }
        }

        AgentPanel {
            id: panel
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 0
            Layout.preferredHeight: 0
            colors: theme
            placeholderText: chat.phase === "ready"
                ? "Nhập câu hỏi đầu tiên bên dưới."
                : (chat.phase === "offline"
                    ? "Mở Konsole để bắt đầu hoặc nhấn Thử lại."
                    : "Xác nhận trong Konsole và đăng nhập Google trong Firefox của máy ảo.")
        }

        C.ScrollView {
            Layout.fillWidth: true
            Layout.preferredHeight: 64
            Layout.minimumHeight: 0
            clip: true
            contentWidth: availableWidth
            C.ScrollBar.horizontal.policy: C.ScrollBar.AlwaysOff
            background: Rectangle {
                radius: 6
                color: theme.field
                border.width: composer.activeFocus ? 2 : 1
                border.color: composer.activeFocus ? theme.accent : theme.border
            }
            C.TextArea {
                id: composer
                onTextChanged: chat.note = ""
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                background: null
                color: theme.text
                placeholderTextColor: theme.muted
                selectionColor: theme.accent
                selectedTextColor: theme.accentText
                placeholderText: "Hỏi Gemini…  ·  Shift+Enter xuống dòng"
                Keys.onReturnPressed: event => {
                    if (event.modifiers & Qt.ShiftModifier || inputMethodComposing)
                        event.accepted = false
                    else
                        chat.submit()
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 6
            C.ToolButton {
                text: "+"
                enabled: false
                Accessible.name: "Chỉ văn bản"
            }
            Rectangle {
                Layout.fillWidth: true
                Layout.minimumWidth: 40
                Layout.preferredHeight: 22
                radius: 11
                color: theme.chipBg
                border.width: 1
                border.color: theme.chipBorder
                C.Label {
                    anchors.fill: parent
                    anchors.leftMargin: 7
                    anchors.rightMargin: 7
                    verticalAlignment: Text.AlignVCenter
                    text: chat.modelName + " · Medium"
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    font.pixelSize: 10
                    color: theme.text
                }
            }
            C.ComboBox {
                Layout.preferredWidth: 106
                model: ["Ask Review", "Auto"]
                font.pixelSize: 11
                onActivated: index => chat.autoDemo = index === 1
            }
            C.Button {
                Layout.preferredWidth: 52
                text: chat.phase === "streaming" ? "Dừng" : "Gửi"
                highlighted: true
                enabled: (chat.phase === "streaming" && !chat.stopQueued)
                    || (!chat.pending && !chat.morePending && chat.phase === "ready" && composer.text.trim().length > 0)
                onClicked: chat.phase === "streaming" ? chat.requestStop() : chat.submit()
            }
        }

        C.Label {
            Layout.fillWidth: true
            font.pixelSize: 10
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            color: theme.muted
            text: chat.note || (chat.phase === "streaming"
                ? "Dừng sẽ kết thúc phiên thử."
                : (chat.autoDemo ? "Auto chỉ minh họa · Công cụ bị khóa" : "Sandbox · Chỉ văn bản · Không MCP"))
        }
    }
}
