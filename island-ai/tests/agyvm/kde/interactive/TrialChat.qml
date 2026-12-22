import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

import org.kde.plasma.workspace.dbus as DBus
import "AiDraft.js" as AiDraft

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
    readonly property int trialLimit: 5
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
    readonly property string stopCommand: smoke ? "stop" : "cancel"
    readonly property int maxQueueSize: 8
    property var requestQueue: []
    property string inFlightRequest: ""
    property bool draftReady: false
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

    readonly property alias theme: paletteTokens
    readonly property bool compact: width <= 400
    readonly property bool narrow: width <= 260

    QtObject {
        id: paletteTokens
        readonly property bool dark: chat.palette.window.hslLightness < 0.5
        readonly property color bg: dark ? "#191e27" : "#f8fafc"
        readonly property color fg: dark ? "#f5f7fc" : "#182230"
        readonly property color sub: dark ? "#c4cedf" : "#425267"
        readonly property color card: dark ? "#272f3c" : "#e6ecf4"
        readonly property color accent: dark ? "#96e8da" : "#006351"
        readonly property color line: dark ? "#8492a6" : "#68768a"
        readonly property color accentText: bg

        // Mapped onto the mockup palette for AgentPanel.qml until Task 3 and TrialChat composer until Task 2.
        readonly property color field: bg
        readonly property color button: card
        readonly property color border: line
        readonly property color text: fg
        readonly property color muted: sub
        readonly property color sparkle: accent
        readonly property color chipBg: card
        readonly property color chipBorder: line
        readonly property color userBubble: card
        readonly property color userBorder: line
        readonly property color codeSurface: card
        readonly property color codeHeader: card
        readonly property color codeBorder: line
        readonly property color diffSurface: card
        readonly property color noticeSurface: card
        readonly property color errorSurface: card
        readonly property color errorBorder: line
        readonly property color errorText: fg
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

    function clearDraft() {
        composer.clear()
        AiDraft.clear()
    }

    function clearQueue() {
        requestQueue = []
        stopQueued = false
    }

    function drainQueue() {
        if (disposed || !transportActive || pending || requestQueue.length === 0)
            return false
        if (phase === "offline" || phase === "closed" || phase === "failed") {
            clearQueue()
            return false
        }
        const next = requestQueue.shift()
        dispatch(next)
        return true
    }

    function enqueue(request) {
        if (disposed || !transportActive)
            return false
        const req = request === null || request === undefined ? "" : String(request)
        if (req.length === 0 || req.indexOf("poll:") === 0)
            return false
        if (req === stopCommand && (stopQueued || inFlightRequest === stopCommand || requestQueue.indexOf(stopCommand) !== -1))
            return false
        if (!pending && requestQueue.length === 0) {
            if (req === stopCommand)
                stopQueued = true
            dispatch(req)
            return true
        }
        if (req.indexOf("find:") === 0) {
            for (let i = 0; i < requestQueue.length; ++i) {
                if (requestQueue[i].indexOf("find:") === 0) {
                    requestQueue[i] = req
                    return true
                }
            }
        }
        if (requestQueue.length >= maxQueueSize)
            return false
        requestQueue.push(req)
        if (req === stopCommand)
            stopQueued = true
        return true
    }

    function schedulePoll(afterAction = false) {
        pollTimer.stop()
        if (!transportActive || !isShown || phase === "closed" || phase === "offline" || pending || requestQueue.length > 0)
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
        if (!transportActive || !isShown || phase === "closed" || pending)
            return
        if (requestQueue.length > 0) {
            drainQueue()
            return
        }
        dispatch("poll:" + (hasHydrated ? cursor : "0:0"), !hasHydrated)
    }

    function disconnected() {
        pollTimer.stop()
        panel.clearAll()
        phase = "offline"
        morePending = false
        hasHydrated = false
        clearQueue()
        if (note === protocolErrorNote)
            note = ""
    }

    function protocolError() {
        pollTimer.stop()
        morePending = false
        clearQueue()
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
        clearQueue()
        cursor = "0:0"
        if (phase === "closed")
            phase = "offline"
        pollNow()
    }

    function requestStop() {
        if (!transportActive || disposed || stopQueued)
            return
        enqueue(stopCommand)
    }

    function dispatch(request, replay = false) {
        if (disposed || !transportActive || pending)
            return
        const req = String(request)
        const isPoll = req.indexOf("poll:") === 0
        if (req === "logout")
            requestQueue = []
        pending = true
        inFlightRequest = req
        function received(call) {
            try {
                if (!chat || chat.disposed)
                    return
                chat.pending = false
                chat.inFlightRequest = ""
                if (!chat.transportActive) {
                    chat.clearQueue()
                    return
                }
                if (call.isError) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    if (chat.smoke)
                        console.warn("TRIAL_ERROR", errName)
                    if (errName === "org.example.InvalidTurn") {
                        chat.note = "Kiểm tra nội dung và giới hạn 4 KiB."
                        if (chat.drainQueue())
                            return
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
                if (req.indexOf("send:") === 0 && s.Used > chat.used && composer.text === req.slice(5))
                    chat.clearDraft()
                if (isPoll)
                    chat.hasHydrated = true
                chat.acceptPage(s, replay)

                if (req === chat.stopCommand && chat.phase !== "streaming")
                    chat.stopQueued = false

                if (req === "logout" || chat.phase === "closed") {
                    chat.clearQueue()
                    chat.clearDraft()
                    if (!isPoll && chat.phase === "closed")
                        panel.clearAll()
                    return
                }
                if (chat.phase === "offline" || chat.phase === "failed") {
                    chat.clearQueue()
                    return
                }
                if (chat.drainQueue())
                    return

                if (!isPoll) {
                    if (req !== "verified")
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
            arguments: [req]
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
        const savedText = typeof AiDraft.text === "string" ? AiDraft.text : ""
        const savedCursor = Number(AiDraft.cursor)
        composer.text = savedText
        composer.cursorPosition = (isFinite(savedCursor) && savedCursor >= 0)
            ? Math.min(Math.floor(savedCursor), composer.text.length)
            : composer.text.length
        draftReady = true
        readyFlag = true
        wasShown = isShown
        if (transportActive && isShown)
            reconnect()
    }

    Component.onDestruction: {
        disposed = true
        readyFlag = false
        inFlightRequest = ""
        clearQueue()
        pollTimer.stop()
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        if (reviewModeBox.popup.visible || reviewModeBox.popup.opened)
            reviewModeBox.popup.close()
    }

    onPhaseChanged: {
        if (phase !== "streaming")
            stopQueued = false
    }

    onTransportActiveChanged: {
        if (!transportActive) {
            pollTimer.stop()
            clearQueue()
        }
    }

    onNarrowChanged: {
        if (narrow && (settingsMenu.visible || settingsMenu.opened))
            settingsMenu.close()
        if (narrow && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
    }

    onIsShownChanged: {
        if (!isShown && (settingsMenu.visible || settingsMenu.opened))
            settingsMenu.close()
        if (!isShown && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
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
        id: aiFrame
        objectName: "aiFrame"
        anchors.fill: parent
        readonly property real padding: chat.compact ? 10 : 14
        radius: 18
        color: theme.bg
        border.width: 1
        border.color: theme.line
    }

    ColumnLayout {
        id: mainLayout
        anchors.fill: parent
        anchors.margins: aiFrame.border.width + aiFrame.padding
        spacing: 10
        palette.window: theme.bg
        palette.windowText: theme.fg
        palette.base: theme.bg
        palette.text: theme.fg
        palette.placeholderText: theme.sub
        palette.button: theme.card
        palette.buttonText: theme.fg
        palette.highlight: theme.accent
        palette.highlightedText: theme.accentText
        palette.accent: theme.accent
        palette.mid: theme.line
        palette.dark: theme.line
        palette.disabled.button: theme.bg
        palette.disabled.buttonText: theme.sub
        palette.disabled.windowText: theme.sub
        palette.disabled.text: theme.sub

        RowLayout {
            id: headerRow
            Layout.fillWidth: true
            spacing: chat.compact ? 6 : 12

            Item {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                implicitWidth: Math.ceil(headerTitle.implicitWidth)
                implicitHeight: headerTitle.height

                C.Label {
                    id: headerTitle
                    objectName: "aiHeaderTitle"
                    x: 0
                    y: 0
                    height: Math.round(font.pixelSize * 1.5)
                    text: "✦ Island AI"
                    textFormat: Text.PlainText
                    font.family: "Noto Sans Symbols 2"
                    font.bold: true
                    font.pixelSize: chat.compact ? 14 : 16
                    lineHeightMode: Text.FixedHeight
                    lineHeight: font.pixelSize * 1.5
                    verticalAlignment: Text.AlignTop
                    color: theme.fg
                }
            }

            C.ToolButton {
                id: historyBtn
                objectName: "aiHeaderHistory"
                Layout.alignment: Qt.AlignVCenter
                enabled: false
                text: "Lịch sử"
                Accessible.name: "Lịch sử"
                Accessible.description: "Chưa có trong bản thử"
                padding: 0
                horizontalPadding: 0
                verticalPadding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                implicitWidth: contentItem.implicitWidth
                implicitHeight: contentItem.implicitHeight
                font.pixelSize: 14
                background: null
                contentItem: C.Label {
                    text: historyBtn.text
                    textFormat: Text.PlainText
                    font: historyBtn.font
                    color: theme.sub
                    verticalAlignment: Text.AlignVCenter
                }
            }

            C.ToolButton {
                id: newChatBtn
                objectName: "aiHeaderNew"
                Layout.alignment: Qt.AlignVCenter
                focusPolicy: Qt.StrongFocus
                enabled: chat.phase === "interrupted" && chat.used < chat.trialLimit && !chat.pending
                text: "＋ Cuộc mới"
                Accessible.name: "Cuộc mới"
                Accessible.description: "Mở phiên mới · không gửi lại câu cũ"
                padding: 0
                horizontalPadding: 0
                verticalPadding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                implicitWidth: contentItem.implicitWidth
                implicitHeight: contentItem.implicitHeight
                font.pixelSize: 14
                background: Rectangle {
                    radius: 4
                    color: newChatBtn.enabled && (newChatBtn.hovered || newChatBtn.down) ? theme.card : "transparent"
                    border.width: newChatBtn.visualFocus ? 1 : 0
                    border.color: theme.accent
                }
                contentItem: Row {
                    readonly property color color: theme.sub
                    spacing: 0

                    C.Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: "＋"
                        textFormat: Text.PlainText
                        font.family: "Noto Sans CJK JP"
                        font.pixelSize: newChatBtn.font.pixelSize
                        color: theme.sub
                        verticalAlignment: Text.AlignVCenter
                    }

                    C.Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: " Cuộc mới"
                        textFormat: Text.PlainText
                        font: newChatBtn.font
                        color: theme.sub
                        verticalAlignment: Text.AlignVCenter
                    }
                }
                Keys.onReturnPressed: if (enabled) clicked()
                Keys.onEnterPressed: if (enabled) clicked()
                onClicked: {
                    if (chat.phase === "interrupted" && chat.used < chat.trialLimit && !chat.pending)
                        chat.dispatch("reset")
                }
            }

            C.ToolButton {
                id: settingsBtn
                objectName: "aiHeaderSettings"
                Layout.alignment: Qt.AlignVCenter
                visible: !chat.narrow
                focusPolicy: Qt.StrongFocus
                text: "⚙"
                Accessible.name: "Cài đặt"
                Accessible.role: Accessible.ButtonMenu
                padding: 0
                horizontalPadding: 0
                verticalPadding: 0
                topPadding: 0
                bottomPadding: 0
                leftPadding: 0
                rightPadding: 0
                implicitWidth: contentItem.implicitWidth
                implicitHeight: Math.round(font.pixelSize * 1.5)
                font.family: "Noto Sans Symbols"
                font.pixelSize: 14
                background: Rectangle {
                    radius: 4
                    color: settingsBtn.hovered || settingsBtn.down ? theme.card : "transparent"
                    border.width: settingsBtn.visualFocus ? 1 : 0
                    border.color: theme.accent
                }
                contentItem: C.Label {
                    text: settingsBtn.text
                    textFormat: Text.PlainText
                    font: settingsBtn.font
                    color: theme.sub
                    verticalAlignment: Text.AlignVCenter
                }
                Keys.onReturnPressed: clicked()
                Keys.onEnterPressed: clicked()
                Keys.onDownPressed: if (!settingsMenu.opened) settingsMenu.open()
                onClicked: settingsMenu.opened ? settingsMenu.close() : settingsMenu.open()

                C.Menu {
                    id: settingsMenu
                    objectName: "aiSettingsMenu"
                    // org.kde.desktop fades out, and open() is ignored until the fade ends.
                    enter: null
                    exit: null
                    x: settingsBtn.width - width
                    y: settingsBtn.height
                    padding: 4
                    closePolicy: C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent
                    palette.window: theme.bg
                    palette.windowText: theme.fg
                    palette.base: theme.bg
                    palette.text: theme.fg
                    palette.button: theme.card
                    palette.buttonText: theme.fg
                    palette.highlight: theme.accent
                    palette.highlightedText: theme.accentText
                    palette.mid: theme.line
                    palette.dark: theme.line
                    palette.disabled.windowText: theme.sub
                    palette.disabled.text: theme.sub
                    palette.disabled.buttonText: theme.sub
                    background: Rectangle {
                        implicitWidth: 176
                        implicitHeight: 40
                        radius: 8
                        color: theme.bg
                        border.width: 1
                        border.color: theme.line
                    }
                    onClosed: {
                        if (!chat.disposed && chat.isShown)
                            composer.forceActiveFocus()
                    }

                    C.MenuItem {
                        id: statusMenuItem
                        objectName: "aiStatusMenuItem"
                        enabled: false
                        text: chat.used + "/" + chat.trialLimit + "  ·  " + (chat.statusLabels[chat.phase] || "")
                        leftPadding: 10
                        rightPadding: 10
                        topPadding: 6
                        bottomPadding: 6
                        background: Item {
                            implicitWidth: 168
                            implicitHeight: 28
                        }
                        contentItem: C.Label {
                            text: statusMenuItem.text
                            textFormat: Text.PlainText
                            font: statusMenuItem.font
                            color: theme.sub
                            verticalAlignment: Text.AlignVCenter
                        }
                    }
                    C.MenuSeparator {
                        padding: 0
                        topPadding: 2
                        bottomPadding: 2
                        contentItem: Rectangle {
                            implicitWidth: 168
                            implicitHeight: 1
                            color: theme.line
                        }
                    }
                    C.MenuItem {
                        id: actionMenuItem
                        objectName: chat.phase === "offline" ? "aiRetryMenuItem" : "aiLogoutMenuItem"
                        text: chat.phase === "offline" ? "Thử lại" : "Đăng xuất"
                        enabled: chat.phase === "offline"
                            ? !chat.pending
                            : (chat.phase !== "closed" && !chat.pending)
                        leftPadding: 10
                        rightPadding: 10
                        topPadding: 6
                        bottomPadding: 6
                        background: Rectangle {
                            implicitWidth: 168
                            implicitHeight: 28
                            radius: 4
                            color: actionMenuItem.enabled && (actionMenuItem.highlighted || actionMenuItem.down)
                                ? theme.accent
                                : "transparent"
                        }
                        contentItem: C.Label {
                            text: actionMenuItem.text
                            textFormat: Text.PlainText
                            font: actionMenuItem.font
                            color: actionMenuItem.enabled && (actionMenuItem.highlighted || actionMenuItem.down)
                                ? theme.accentText
                                : (actionMenuItem.enabled ? theme.fg : theme.sub)
                            verticalAlignment: Text.AlignVCenter
                        }
                        onTriggered: {
                            if (chat.pending)
                                return
                            if (chat.phase === "offline")
                                chat.reconnect()
                            else if (chat.phase !== "closed")
                                chat.dispatch("logout")
                        }
                    }
                }
            }
        }

        AgentPanel {
            id: panel
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 0
            Layout.preferredHeight: 0
            colors: theme
            notice: chat.note || (chat.autoDemo ? "Auto chỉ minh họa · Công cụ bị khóa" : "Sandbox · Chỉ văn bản · Không MCP")
            placeholderText: chat.phase === "ready"
                ? "Nhập câu hỏi đầu tiên bên dưới."
                : (chat.phase === "offline"
                    ? "Mở Konsole để bắt đầu hoặc nhấn Thử lại."
                    : "Xác nhận trong Konsole và đăng nhập Google trong Firefox của máy ảo.")
        }

        Rectangle {
            id: aiComposer
            objectName: "aiComposer"
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.minimumHeight: 0
            Layout.preferredHeight: composerInner.implicitHeight + 2 * border.width + 2 * padY
            readonly property real padX: chat.narrow ? 8 : 12
            readonly property real padY: chat.narrow ? 8 : 10
            radius: 14
            color: theme.card
            border.width: 1
            border.color: composer.activeFocus ? theme.accent : theme.line
            clip: true

            ColumnLayout {
                id: composerInner
                anchors.fill: parent
                anchors.leftMargin: aiComposer.border.width + aiComposer.padX
                anchors.rightMargin: aiComposer.border.width + aiComposer.padX
                anchors.topMargin: aiComposer.border.width + aiComposer.padY
                anchors.bottomMargin: aiComposer.border.width + aiComposer.padY
                spacing: 16

                C.ScrollView {
                    id: composerScroll
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: 0
                    readonly property real minLineHeight: Math.ceil(composer.font.pixelSize * 1.5)
                    readonly property real composerChromeHeight: 2 * aiComposer.border.width + 2 * aiComposer.padY + composerInner.spacing + toolsRow.implicitHeight
                    readonly property real maxTextHeight: mainLayout.height > 0
                        ? Math.min(64, Math.max(0, mainLayout.height - headerRow.implicitHeight - 2 * mainLayout.spacing - composerChromeHeight))
                        : 64
                    Layout.preferredHeight: Math.min(maxTextHeight, Math.max(minLineHeight, Math.ceil(composer.contentHeight)))
                    clip: true
                    padding: 0
                    topPadding: 0
                    bottomPadding: 0
                    leftPadding: 0
                    rightPadding: 0
                    contentWidth: availableWidth
                    C.ScrollBar.horizontal.policy: C.ScrollBar.AlwaysOff
                    background: null

                    C.TextArea {
                        id: composer
                        function handleEnter(event, composing) {
                            if ((event.modifiers & Qt.ShiftModifier) || composing) {
                                event.accepted = false
                                return
                            }
                            chat.submit()
                        }
                        onTextChanged: {
                            if (!chat.draftReady || chat.disposed)
                                return
                            chat.note = ""
                            AiDraft.text = text
                            AiDraft.cursor = cursorPosition
                        }
                        onCursorPositionChanged: {
                            if (!chat.draftReady || chat.disposed)
                                return
                            AiDraft.cursor = cursorPosition
                        }
                        textFormat: TextEdit.PlainText
                        wrapMode: TextEdit.Wrap
                        padding: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 0
                        rightPadding: 0
                        font.pixelSize: 14
                        background: null
                        color: theme.fg
                        placeholderTextColor: theme.sub
                        selectionColor: theme.accent
                        selectedTextColor: theme.accentText
                        placeholderText: "Nhập câu hỏi tiếp theo…"
                        Keys.onReturnPressed: event => handleEnter(event, inputMethodComposing)
                        Keys.onEnterPressed: event => handleEnter(event, inputMethodComposing)
                    }
                }

                Item {
                    id: toolsRow
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.minimumHeight: implicitHeight
                    Layout.preferredHeight: implicitHeight
                    readonly property real toolGap: chat.narrow ? 4 : (chat.compact ? 5 : 8)
                    readonly property real maxModelW: Math.max(0, width - attachBtn.width - reviewModeBox.width - sendBtn.width - 3 * toolGap)
                    implicitHeight: Math.max(26, attachBtn.implicitHeight, modelChip.implicitHeight, reviewModeBox.implicitHeight)

                    C.ToolButton {
                        id: attachBtn
                        objectName: "aiAttach"
                        x: 0
                        anchors.verticalCenter: parent.verticalCenter
                        enabled: false
                        opacity: 1
                        text: "＋"
                        Accessible.name: "Chỉ văn bản"
                        font.family: "Noto Sans CJK JP"
                        font.pixelSize: 18
                        padding: 0
                        horizontalPadding: 0
                        verticalPadding: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 0
                        rightPadding: 0
                        width: implicitWidth
                        height: implicitHeight
                        implicitWidth: contentItem ? Math.ceil(contentItem.implicitWidth) : 0
                        implicitHeight: contentItem ? Math.ceil(contentItem.implicitHeight) : 0
                        background: null
                        contentItem: C.Label {
                            text: attachBtn.text
                            textFormat: Text.PlainText
                            font: attachBtn.font
                            color: theme.fg
                            opacity: 1
                            verticalAlignment: Text.AlignVCenter
                        }
                    }

                    C.Label {
                        id: modelChip
                        objectName: "aiModelChip"
                        x: attachBtn.x + attachBtn.width + toolsRow.toolGap
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(Math.ceil(implicitWidth), toolsRow.maxModelW)
                        height: Math.ceil(font.pixelSize * 1.5)
                        text: "✦ " + chat.modelName + " · Medium ▾"
                        textFormat: Text.PlainText
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        verticalAlignment: Text.AlignTop
                        font.family: "Noto Sans Symbols 2"
                        font.pixelSize: 13
                        lineHeightMode: Text.FixedHeight
                        lineHeight: font.pixelSize * 1.5
                        color: theme.fg
                    }

                    C.ComboBox {
                        id: reviewModeBox
                        objectName: "aiReviewMode"
                        Accessible.name: "Chế độ duyệt"
                        x: modelChip.x + modelChip.width + toolsRow.toolGap
                        anchors.verticalCenter: parent.verticalCenter
                        model: ["Ask Review", "Auto"]
                        font.pixelSize: 13
                        padding: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 0
                        rightPadding: 0
                        spacing: 4
                        width: implicitWidth
                        height: implicitHeight
                        implicitWidth: Math.ceil((contentItem ? contentItem.implicitWidth : 0) + spacing + (indicator ? indicator.implicitWidth : 0))
                        implicitHeight: Math.ceil(font.pixelSize * 1.5)
                        palette.window: theme.bg
                        palette.windowText: theme.fg
                        palette.base: theme.bg
                        palette.text: theme.fg
                        palette.button: theme.card
                        palette.buttonText: theme.fg
                        palette.highlight: theme.accent
                        palette.highlightedText: theme.accentText
                        palette.mid: theme.line
                        palette.dark: theme.line
                        background: Rectangle {
                            radius: 4
                            color: "transparent"
                            border.width: reviewModeBox.visualFocus ? 1 : 0
                            border.color: theme.accent
                        }
                        contentItem: C.Label {
                            // org.kde.desktop reads these TextInput members from the contentItem.
                            readonly property int selectionStart: 0
                            readonly property string selectedText: ""
                            function positionToRectangle(position) { return Qt.rect(0, 0, 0, 0) }
                            text: reviewModeBox.displayText
                            textFormat: Text.PlainText
                            font: reviewModeBox.font
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: theme.fg
                            verticalAlignment: Text.AlignTop
                        }
                        indicator: C.Label {
                            x: reviewModeBox.width - width
                            y: 0
                            height: reviewModeBox.height
                            text: "▾"
                            textFormat: Text.PlainText
                            font.family: "Noto Sans Symbols 2"
                            font.pixelSize: reviewModeBox.font.pixelSize
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: theme.fg
                            verticalAlignment: Text.AlignTop
                            Accessible.ignored: true
                        }
                        delegate: C.ItemDelegate {
                            id: modeItem
                            required property string modelData
                            required property int index
                            width: ListView.view ? ListView.view.width : reviewModeBox.popup.availableWidth
                            highlighted: reviewModeBox.highlightedIndex === index
                            // org.kde.desktop insets the background, so the highlight misses the row edges.
                            topInset: 0
                            bottomInset: 0
                            leftInset: 0
                            rightInset: 0
                            padding: 0
                            leftPadding: 10
                            rightPadding: 10
                            topPadding: 6
                            bottomPadding: 6
                            contentItem: C.Label {
                                text: modeItem.modelData
                                textFormat: Text.PlainText
                                font: reviewModeBox.font
                                color: (modeItem.highlighted || modeItem.down) ? theme.accentText : theme.fg
                                verticalAlignment: Text.AlignVCenter
                            }
                            background: Rectangle {
                                radius: 4
                                color: (modeItem.highlighted || modeItem.down) ? theme.accent : "transparent"
                            }
                        }
                        popup: C.Popup {
                            enter: null
                            // Empty, not null: org.kde.desktop reads popup.exit.running.
                            exit: Transition {}
                            x: Math.max(-reviewModeBox.x, Math.min(0, toolsRow.width - reviewModeBox.x - width))
                            y: -height - 2
                            width: Math.max(120, reviewModeBox.implicitWidth + 24)
                            implicitHeight: contentItem.implicitHeight + 8
                            padding: 4
                            closePolicy: C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent
                            palette.window: theme.bg
                            palette.windowText: theme.fg
                            palette.base: theme.bg
                            palette.text: theme.fg
                            palette.button: theme.card
                            palette.buttonText: theme.fg
                            palette.highlight: theme.accent
                            palette.highlightedText: theme.accentText
                            palette.mid: theme.line
                            palette.dark: theme.line
                            contentItem: ListView {
                                clip: true
                                implicitHeight: contentHeight
                                model: reviewModeBox.popup.visible ? reviewModeBox.delegateModel : null
                                currentIndex: reviewModeBox.highlightedIndex
                                C.ScrollIndicator.vertical: C.ScrollIndicator {}
                            }
                            background: Rectangle {
                                radius: 8
                                color: theme.bg
                                border.width: 1
                                border.color: theme.line
                            }
                        }
                        onActivated: index => chat.autoDemo = index === 1
                    }

                    C.Button {
                        id: sendBtn
                        objectName: "aiSend"
                        x: toolsRow.width - width
                        anchors.verticalCenter: parent.verticalCenter
                        width: 26
                        height: 26
                        implicitWidth: 26
                        implicitHeight: 26
                        padding: 0
                        topPadding: 0
                        bottomPadding: 0
                        leftPadding: 0
                        rightPadding: 0
                        font.pixelSize: 13
                        opacity: 1
                        text: chat.phase === "streaming" ? "" : "↑"
                        Accessible.name: chat.phase === "streaming" ? "Dừng" : "Gửi"
                        enabled: (chat.phase === "streaming" && !chat.stopQueued)
                            || (!chat.pending && !chat.morePending && chat.phase === "ready" && composer.text.trim().length > 0)
                        background: Rectangle {
                            radius: 13
                            color: theme.accent
                            border.width: sendBtn.visualFocus ? 2 : 0
                            border.color: theme.fg
                        }
                        contentItem: Item {
                            C.Label {
                                anchors.centerIn: parent
                                visible: chat.phase !== "streaming"
                                text: "↑"
                                textFormat: Text.PlainText
                                font.pixelSize: 13
                                font.bold: true
                                color: theme.accentText
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            Rectangle {
                                objectName: "aiStopGlyph"
                                anchors.centerIn: parent
                                visible: chat.phase === "streaming"
                                width: 9
                                height: 9
                                radius: 1
                                color: theme.accentText
                            }
                        }
                        Keys.onReturnPressed: if (enabled) clicked()
                        Keys.onEnterPressed: if (enabled) clicked()
                        onClicked: chat.phase === "streaming" ? chat.requestStop() : chat.submit()
                    }
                }
            }
        }
    }
}
