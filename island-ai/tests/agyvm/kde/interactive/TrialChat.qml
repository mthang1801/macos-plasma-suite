import QtQuick
import QtQuick.Controls as C
import QtQuick.Dialogs as Dialogs
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami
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
    // The tab was shown and no page has said yet whether to look for a microphone.
    property bool recCheckOwed: false
    property string cursor: "0:0"
    property bool morePending: false
    property bool hasHydrated: false
    readonly property string stopCommand: smoke ? "stop" : "cancel"
    readonly property int maxQueueSize: 8
    property var requestQueue: []
    // Every request in the queue changes state: polls are never queued.
    readonly property int queuedCount: requestQueue.length
    property string inFlightRequest: ""
    property bool draftReady: false
    property bool stopQueued: false
    property int callSerial: 0
    property bool turnQueued: false
    property var inFlightTurn: null
    property var pendingShareTurn: null
    property string shareNoticeMode: ""
    readonly property bool shareNoticeOpen: shareNoticeMode.length > 0
    property var dockNoticeLines: []
    property bool dockNoticeTight: false
    property string dockNoticeGlyph: "warn"
    property var modelList: []
    property var effortList: []
    property string modelNotice: ""
    property string requestedModelName: ""
    property bool modelFailedDismissed: false
    property bool showingModelFailed: false
    // Voice clips. All of it comes from the last view reply.
    property bool canRecord: false
    property bool recording: false
    property real recordSeconds: 0
    property real recordLevel: 0
    property string playingId: ""
    // The drawing hides the button once the microphone is gone, until a new check.
    property bool recStartPending: false
    property bool recEndRequested: false
    readonly property bool recordingActive: recording || recStartPending
    readonly property bool micUsable: canRecord && phase === "ready" && stagedCount < 5
        && !sendBlockedByPending && queuedCount === 0 && !recordingActive && !shareNoticeOpen
    readonly property bool hasModelList: Array.isArray(modelList) && modelList.length > 0
    readonly property bool modelLocked: hasModelList && (phase === "streaming" || phase === "connecting" || phase === "limit")
    readonly property bool modelCanOpen: hasModelList && !recordingActive && (phase === "ready" || phase === "choose")
    readonly property bool modelInteractive: modelCanOpen || modelLocked
    readonly property var currentModelChoice: {
        if (!Array.isArray(modelList))
            return null
        for (let i = 0; i < modelList.length; ++i) {
            if (modelList[i] && modelList[i].Current === true)
                return modelList[i]
        }
        return null
    }
    readonly property var currentEffortChoice: {
        if (!Array.isArray(effortList))
            return null
        for (let i = 0; i < effortList.length; ++i) {
            if (effortList[i] && effortList[i].Current === true)
                return effortList[i]
        }
        return null
    }
    readonly property string chipModelText: {
        if (phase === "choose")
            return "Chọn mô hình"
        if (!hasModelList)
            return modelName
        if (!currentModelChoice)
            return modelName
        const raw = String(currentModelChoice.Name)
        return raw.indexOf("Gemini 4 ") === 0 ? raw.slice(9) : raw
    }
    readonly property string chipEffortText: {
        if (phase === "choose")
            return ""
        if (!hasModelList)
            return "Medium"
        return currentEffortChoice ? String(currentEffortChoice.Name) : ""
    }
    readonly property string modelLockReason: {
        if (phase === "streaming")
            return "Chờ Gemini trả lời xong để đổi mô hình."
        if (phase === "connecting")
            return "Đang kết nối, chờ xong để đổi mô hình."
        if (phase === "limit")
            return "Đã đủ " + trialLimit + " lượt, không thể đổi mô hình."
        return ""
    }
    readonly property string chipAccessibleName: {
        if (phase === "choose")
            return "Chọn mô hình"
        if (modelLocked) {
            if (phase === "streaming")
                return "Khoá mô hình khi đang trả lời"
            if (phase === "connecting")
                return "Khoá mô hình khi đang mở"
            return "Khoá mô hình khi đã đủ lượt"
        }
        return chipModelText + (chipEffortText.length > 0 ? (" · " + chipEffortText) : "")
    }
    property bool dragActive: false
    property bool attachSuppressFocus: false
    property int pendingFocusIndex: -1
    property bool mentionOpen: false
    property int mentionStart: -1
    property int mentionEnd: -1
    property string mentionQuery: ""
    property bool mentionHasReply: false
    property bool mentionPartial: false
    property var mentionMatches: []
    property string mentionMatchesQuery: ""
    // The list still shows the previous query until the next answer.
    readonly property bool mentionStale: mentionMatches.length > 0 && mentionMatchesQuery !== mentionQuery
    property var rawFolders: []
    property var decoratedFolders: []
    property int suppressedMentionPos: -1
    property string lastDraftText: ""
    property bool pickingMention: false
    property bool mentionAwaitsFolder: false
    property bool folderRefused: false
    property string pendingFolderFocus: ""
    property int pendingFolderRemoveIndex: -1
    readonly property int stagedCount: itemsModel.count
    readonly property bool canAttach: !recordingActive && !shareNoticeOpen && (phase === "ready" || phase === "streaming" || phase === "interrupted")
    readonly property bool folderDialogOpen: folderDialogLoader.item !== null && folderDialogLoader.item.visible === true
    readonly property bool fileDialogOpen: (fileDialogLoader.item !== null && fileDialogLoader.item.visible === true)
        || folderDialogOpen
    readonly property bool hideModelSpark: width < 400
    readonly property bool turnInFlight: isTurnRequest(inFlightRequest) || turnQueued
    readonly property bool sendBlockedByPending: (pending && inFlightRequest.indexOf("poll:") !== 0 && inFlightRequest !== "rec-check") || turnInFlight

    signal foldersRequested()
    onFoldersRequested: openFolderPopup()

    readonly property var statusLabels: ({
        offline: "Mở Konsole",
        login: "Đăng nhập",
        interrupted: "Bị ngắt",
        connecting: "Đang mở",
        choose: "Chọn mô hình",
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
        if (p.Models !== undefined)
            chat.modelList = cloneChoices(p.Models)
        if (p.Efforts !== undefined)
            chat.effortList = cloneChoices(p.Efforts)
        chat.modelNotice = p.ModelNotice !== undefined ? String(p.ModelNotice) : ""
        if (p.Items !== undefined && p.Items !== null)
            chat.syncItems(p.Items)
        chat.applyVoice(p)
        if (chat.phase === "choose" && chat.modelNotice === "failed") {
            const wasOpen = modelMenu.opened || modelMenu.visible
            closeModelMenu(wasOpen)
            if (!chat.modelFailedDismissed) {
                const failedName = chat.requestedModelName
                    || (chat.currentModelChoice ? String(chat.currentModelChoice.Name) : "")
                    || "mô hình đã chọn"
                chat.showingModelFailed = true
                chat.showDockNotice(["Không đổi được sang " + chat.shortName(failedName) + ". Hãy chọn lại mô hình."], false, "warn")
            }
        } else if (chat.phase === "ready") {
            chat.requestedModelName = ""
            chat.modelFailedDismissed = false
            if (chat.showingModelFailed)
                chat.clearDockNotice()
        } else if (chat.phase === "closed") {
            chat.clearModelCatalog()
        }
        // Action acknowledgements contain status only. Advance the
        // cursor and change the transcript exclusively on poll replies.
        if (p.Next === undefined)
            return
        chat.morePending = Boolean(p.More)
        panel.acceptPage(p, Boolean(isReplay))
        chat.cursor = panel.committedCount + ":" + panel.previewOffset
    }

    readonly property string noMicNotice: "Không thể ghi âm vì không tìm thấy micro."

    // Absent means false or empty.
    function applyVoice(p) {
        const micHadFocus = micBtn.activeFocus
        const could = chat.canRecord
        chat.canRecord = p.CanRecord === true
        // The microphone is back, so its notice goes. Other notices stay.
        if (!could && chat.canRecord && chat.dockNoticeLines[0] === chat.noMicNotice)
            chat.clearDockNotice()
        chat.playingId = p.Playing !== undefined ? String(p.Playing) : ""
        const rec = p.Recording
        const recorderHadFocus = recorder.holdsFocus
        if (rec) {
            chat.recordSeconds = Number(rec.Seconds)
            chat.recordLevel = Number(rec.Level)
        }
        chat.recording = Boolean(rec)
        if (!chat.recording && recorderHadFocus)
            chat.focusComposer()
        const notice = p.VoiceNotice !== undefined ? String(p.VoiceNotice) : ""
        if (notice !== AiDraft.voiceNotice) {
            AiDraft.voiceNotice = notice
            if (notice === "short") {
                chat.showDockNotice(["Đoạn ghi quá ngắn, chưa được thêm."], false, "warn")
            } else if (notice === "microphone") {
                chat.showDockNotice([chat.noMicNotice], false, "warn")
            }
        }
        // A button that goes away must not take the keys with it.
        if (micHadFocus && !chat.canRecord && !chat.recording)
            chat.focusComposer()
    }

    // Once for each showing, decided by the first page in a phase that allows it.
    function checkMicrophone(p) {
        if (["ready", "choose", "streaming", "interrupted"].indexOf(phase) === -1)
            return
        recCheckOwed = false
        if (p.Audio !== true || recordingActive)
            return
        if (inFlightRequest !== "rec-check" && requestQueue.indexOf("rec-check") === -1)
            enqueue("rec-check")
    }

    function focusComposer() {
        if (!disposed && isShown && !shareNoticeOpen)
            composer.forceActiveFocus()
    }

    function focusRecorder() {
        if (!disposed && isShown && recording && !recEndRequested)
            recorder.focusInitial()
    }

    function startRecording() {
        if (disposed || !transportActive || !micUsable)
            return
        closeRecordingRivals()
        clearDockNotice()
        // The same failure twice must be said twice.
        AiDraft.voiceNotice = ""
        recEndRequested = false
        recStartPending = true
        if (!enqueue("rec-start"))
            recStartPending = false
    }

    // verb is rec-stop or rec-cancel. A second click or key does nothing.
    function endRecording(verb) {
        if (disposed || !transportActive || !recordingActive || recEndRequested)
            return
        // Not sent yet: drop it, so the microphone never opens.
        const queued = requestQueue.indexOf("rec-start")
        if (queued !== -1) {
            setQueue(requestQueue.filter(r => r !== "rec-start"))
            recStartPending = false
            if (!recording) {
                focusComposer()
                return
            }
        }
        recEndRequested = true
        if (!enqueue(verb))
            recEndRequested = false
    }

    // The verb still owed to the broker when the panel is destroyed.
    function owedRecordingEnd() {
        if (!recording && inFlightRequest !== "rec-start")
            return ""
        if (inFlightRequest === "rec-stop" || inFlightRequest === "rec-cancel")
            return ""
        return requestQueue.indexOf("rec-cancel") !== -1 ? "rec-cancel" : "rec-stop"
    }

    function closeRecordingRivals() {
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        if (reviewModeBox.popup.visible || reviewModeBox.popup.opened)
            reviewModeBox.popup.close()
    }

    // One click, one verb, however long the answer takes.
    function enqueueOnce(req) {
        if (inFlightRequest === req || requestQueue.indexOf(req) !== -1)
            return
        clearDockNotice()
        enqueue(req)
    }

    function cloneChoices(list) {
        if (!Array.isArray(list))
            return []
        const out = []
        for (let i = 0; i < list.length; ++i) {
            const c = list[i]
            out.push({ Value: String(c.Value), Name: String(c.Name), Current: Boolean(c.Current) })
        }
        return out
    }

    function clearModelCatalog() {
        modelList = []
        effortList = []
        modelNotice = ""
        requestedModelName = ""
        modelFailedDismissed = false
        showingModelFailed = false
    }

    function defaultModelDisplayName() {
        if (Array.isArray(modelList)) {
            for (let i = 0; i < modelList.length; ++i) {
                if (modelList[i] && modelList[i].Value === "gemini-4-hydrogen")
                    return String(modelList[i].Name)
            }
        }
        return "Gemini 4 Hydrogen"
    }

    function closeModelMenu(restoreFocus) {
        modelMenu.closeSilently()
        if (restoreFocus && !disposed && isShown && modelInteractive)
            modelChip.forceActiveFocus()
    }

    function activateModelChip() {
        if (disposed)
            return
        closeMention(false)
        closeFolderPopup(false)
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        if (modelLocked) {
            closeModelMenu(false)
            showDockNotice([modelLockReason], false, "lock")
            return
        }
        if (!modelCanOpen)
            return
        if (modelMenu.opened)
            modelMenu.close()
        else
            modelMenu.open()
    }

    function chooseModel(value, name, isCurrent) {
        // After a failure the old model is still marked. Choosing it again must leave this state.
        if (!transportActive || !modelCanOpen || (isCurrent && phase !== "choose"))
            return
        requestedModelName = String(name)
        modelFailedDismissed = false
        showingModelFailed = false
        clearDockNotice()
        enqueue("model:" + String(value))
    }

    function chooseEffort(value, name, isCurrent) {
        // After a failure the old model is still marked. Choosing it again must leave this state.
        if (!transportActive || !modelCanOpen || (isCurrent && phase !== "choose"))
            return
        const curName = currentModelChoice ? String(currentModelChoice.Name) : ""
        requestedModelName = curName ? (curName + " · " + String(name)) : String(name)
        modelFailedDismissed = false
        showingModelFailed = false
        clearDockNotice()
        enqueue("effort:" + String(value))
    }

    function chooseDefaultModel() {
        if (!transportActive || !modelCanOpen)
            return
        requestedModelName = defaultModelDisplayName()
        modelFailedDismissed = false
        showingModelFailed = false
        clearDockNotice()
        enqueue("model:default")
    }

    function isTurnRequest(req) {
        return typeof req === "string" && (req.indexOf("send:") === 0 || req.indexOf("turn:") === 0)
    }

    function syncItems(newItems) {
        if (!Array.isArray(newItems))
            return
        const newIds = {}
        for (let i = 0; i < newItems.length; ++i)
            newIds[String(newItems[i].ID)] = true

        let removedAny = false
        let addedAny = false
        for (let i = itemsModel.count - 1; i >= 0; --i) {
            if (!newIds[itemsModel.get(i).itemId]) {
                itemsModel.remove(i)
                removedAny = true
            }
        }
        for (let i = 0; i < newItems.length; ++i) {
            const raw = newItems[i]
            const id = String(raw.ID)
            const kind = String(raw.Kind)
            const name = String(raw.Name)
            const bytes = Number(raw.Bytes) || 0
            const warn = raw.Warn !== undefined && raw.Warn !== null ? String(raw.Warn) : ""
            const thumb = raw.Thumb !== undefined && raw.Thumb !== null ? String(raw.Thumb) : ""
            const seconds = Number(raw.Seconds) || 0
            let found = -1
            for (let j = i; j < itemsModel.count; ++j) {
                if (itemsModel.get(j).itemId === id) {
                    found = j
                    break
                }
            }
            if (found === -1) {
                addedAny = true
                itemsModel.insert(i, {
                    itemId: id,
                    kind: kind,
                    name: name,
                    bytes: bytes,
                    warn: warn,
                    thumb: thumb,
                    seconds: seconds
                })
                // A clip just recorded is added at the end.
                if (kind === "audio" && i === newItems.length - 1)
                    Qt.callLater(attachStrip.showItem, id)
            } else {
                if (found !== i)
                    itemsModel.move(found, i, 1)
                const cur = itemsModel.get(i)
                if (cur.kind !== kind)
                    itemsModel.setProperty(i, "kind", kind)
                if (cur.name !== name)
                    itemsModel.setProperty(i, "name", name)
                if (cur.bytes !== bytes)
                    itemsModel.setProperty(i, "bytes", bytes)
                if (cur.warn !== warn)
                    itemsModel.setProperty(i, "warn", warn)
                if (cur.thumb !== thumb)
                    itemsModel.setProperty(i, "thumb", thumb)
                if (cur.seconds !== seconds)
                    itemsModel.setProperty(i, "seconds", seconds)
            }
        }
        // The notice asks about the items it was opened with.
        if ((removedAny || addedAny) && chat.shareNoticeOpen)
            chat.closeShareNotice(false)
    }

    function stagedIds() {
        const ids = []
        for (let i = 0; i < itemsModel.count; ++i)
            ids.push(itemsModel.get(i).itemId)
        return ids
    }

    // A file name can have 255 bytes. The cards elide it; sentences need this.
    function shortName(name) {
        const chars = Array.from(String(name))
        return chars.length <= 24 ? chars.join("") : chars.slice(0, 14).join("") + "…" + chars.slice(-9).join("")
    }

    function secretItemNames() {
        const names = []
        for (let i = 0; i < itemsModel.count; ++i) {
            const it = itemsModel.get(i)
            if (it.warn === "secret")
                names.push(shortName(it.name))
        }
        if (names.length > 2)
            return names.slice(0, 2).join(", ") + " và " + (names.length - 2) + " tệp khác"
        return names.join(", ")
    }

    function clearDockNotice() {
        if (showingModelFailed) {
            showingModelFailed = false
            modelFailedDismissed = true
        }
        if (dockNoticeLines.length > 0)
            dockNoticeLines = []
        if (dockNoticeTight)
            dockNoticeTight = false
        if (dockNoticeGlyph !== "warn")
            dockNoticeGlyph = "warn"
        if (folderRefused)
            folderRefused = false
    }

    function showDockNotice(lines, tight, glyph) {
        if (chat.note !== chat.protocolErrorNote)
            chat.note = ""
        dockNoticeGlyph = glyph ? String(glyph) : "warn"
        dockNoticeTight = Boolean(tight)
        dockNoticeLines = lines
    }

    function rejectionSentence(name, reason) {
        if (name === "clipboard" && reason === "unreadable")
            return "Không có ảnh trong bộ nhớ tạm."
        name = shortName(name)
        switch (reason) {
        case "type":
            return "Không hỗ trợ " + name + "."
        case "text-size":
            return name + " vượt quá giới hạn 256 KB."
        case "image-size":
            return name + " quá lớn để xử lý."
        case "pdf-size":
            return name + " vượt quá giới hạn 10 MB."
        case "total":
            return "Nếu thêm " + name + ", tổng dung lượng của lượt này sẽ vượt quá 20 MB."
        case "count":
            return "Không thể thêm " + name + " vì mỗi lượt chỉ được đính kèm tối đa 5 mục."
        default:
            return "Không đọc được " + name + "."
        }
    }

    function formatRejectedLines(rejected) {
        if (!Array.isArray(rejected) || rejected.length === 0)
            return []
        const all = rejected.slice(0, 3).map(r => rejectionSentence(String(r.Name), String(r.Reason)))
        // Keep one text line of the composer. Word wrap wastes part of a line.
        const room = mainLayout.height > 0
            ? mainLayout.height - headerRow.implicitHeight - 2 * mainLayout.spacing - dockLayout.spacing
                - (attachStrip.visible ? attachStrip.implicitHeight + dockLayout.spacing : 0)
                - composerScroll.composerChromeHeight - composerScroll.minLineHeight - 18
            : 1000
        const height = lines => lines.reduce((sum, t) =>
            sum + 6 + 18 * Math.min(3, Math.ceil(noticeMetrics.advanceWidth(t) / (0.85 * Math.max(60, dockLayout.width - 52)))), -6)
        for (let shown = all.length; ; --shown) {
            const left = rejected.length - shown
            const lines = all.slice(0, shown)
            if (left > 0)
                lines.push("và " + left + " tệp khác")
            if (shown <= 1 || height(lines) <= room)
                return lines
        }
    }

    function openShareNotice(mode, turnObj) {
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        clearDockNotice()
        pendingShareTurn = turnObj ? {
            Text: String(turnObj.Text),
            Items: Array.isArray(turnObj.Items) ? turnObj.Items.slice() : [],
            Confirm: false
        } : null
        shareNoticeMode = mode
    }

    function closeShareNotice(restoreFocus) {
        const wasOpen = shareNoticeMode.length > 0
        shareNoticeMode = ""
        pendingShareTurn = null
        if (wasOpen && restoreFocus && !disposed && isShown)
            composer.forceActiveFocus()
    }

    function acceptShareNotice() {
        const mode = shareNoticeMode
        const turn = pendingShareTurn
        closeShareNotice(false)
        if (!turn || !transportActive)
            return
        if (mode === "consent") {
            enqueue("share-accept")
            enqueue("turn:" + JSON.stringify({
                Text: turn.Text,
                Items: turn.Items,
                Confirm: false
            }))
        } else if (mode === "secret") {
            enqueue("turn:" + JSON.stringify({
                Text: turn.Text,
                Items: turn.Items,
                Confirm: true
            }))
        }
    }

    function extractFileUrls(ev) {
        if (!ev || !ev.hasUrls || !ev.urls)
            return []
        const out = []
        const n = Math.min(ev.urls.length, 200)
        for (let i = 0; i < n && out.length < 20; ++i) {
            const u = String(ev.urls[i])
            if (u.indexOf("file://") === 0)
                out.push(u)
        }
        return out
    }

    function attachUrls(urls) {
        // The file dialog hands over a list<url>, which is not a JavaScript array.
        if (!transportActive || !canAttach || !urls || typeof urls === "string" || !(urls.length > 0))
            return
        const clean = []
        for (let i = 0; i < urls.length && clean.length < 20; ++i) {
            const u = String(urls[i])
            if (u.indexOf("file://") === 0)
                clean.push(u)
        }
        if (clean.length === 0)
            return
        clearDockNotice()
        enqueue("attach:" + JSON.stringify(clean))
    }

    function detachItem(itemId, index) {
        if (!transportActive || disposed)
            return
        if (shareNoticeOpen)
            closeShareNotice(false)
        clearDockNotice()
        pendingFocusIndex = index
        const req = "detach:" + String(itemId)
        if (inFlightRequest !== req && requestQueue.indexOf(req) === -1)
            enqueue(req)
    }

    function closeFileDialog() {
        if (fileDialogLoader.active)
            Qt.callLater(function() {
                if (chat && !chat.disposed)
                    fileDialogLoader.active = false
            })
    }

    function decorateFolders(raw) {
        if (!Array.isArray(raw))
            return []
        const counts = {}
        for (let i = 0; i < raw.length; ++i) {
            const name = String(raw[i].Name || "")
            const parent = raw[i].Parent ? String(raw[i].Parent) : ""
            const key = name + "\0" + parent
            counts[key] = (counts[key] || 0) + 1
        }
        const seen = {}
        const out = []
        for (let i = 0; i < raw.length; ++i) {
            const id = String(raw[i].ID || "")
            const name = String(raw[i].Name || "")
            const parent = raw[i].Parent ? String(raw[i].Parent) : ""
            const key = name + "\0" + parent
            let seq = 0
            if (counts[key] > 1) {
                seen[key] = (seen[key] || 0) + 1
                seq = seen[key]
            }
            const suffix = seq > 0 ? " (" + seq + ")" : ""
            const location = parent ? ("· " + parent + suffix) : (seq > 0 ? ("· " + seq) : "")
            const mentionLabel = name + (parent ? (" · " + parent) : "") + suffix
            const removeLabel = parent
                ? ("Gỡ " + name + " trong " + parent + suffix)
                : ("Gỡ " + name + suffix)
            out.push({
                folderId: id,
                name: name,
                parent: parent,
                seq: seq,
                location: location,
                mentionLabel: mentionLabel,
                removeLabel: removeLabel
            })
        }
        return out
    }

    function applyFolders(raw) {
        if (!Array.isArray(raw))
            return
        rawFolders = raw
        decoratedFolders = decorateFolders(raw)
    }

    function detectMention(text, cursorPos) {
        const s = String(text || "")
        const pos = Math.max(0, Math.min(s.length, Math.floor(Number(cursorPos) || 0)))
        const minIdx = Math.max(0, pos - 65)
        for (let i = pos - 1; i >= minIdx; --i) {
            const ch = s.charAt(i)
            if (ch === "\n" || ch === "\r" || ch === "\u2028" || ch === "\u2029")
                return null
            if (ch === "@") {
                if (i === 0 || /\s/.test(s.charAt(i - 1))) {
                    const query = s.slice(i + 1, pos)
                    if (query.length <= 64)
                        return { start: i, end: pos, query: query }
                    return null
                }
            }
        }
        return null
    }

    function trackSuppressedMention(prevText, nextText) {
        if (suppressedMentionPos < 0)
            return
        const oldS = String(prevText || "")
        const newS = String(nextText || "")
        if (oldS === newS)
            return
        let p = 0
        const minLen = Math.min(oldS.length, newS.length)
        while (p < minLen && oldS.charAt(p) === newS.charAt(p))
            p++
        let s = 0
        while (s < minLen - p && oldS.charAt(oldS.length - 1 - s) === newS.charAt(newS.length - 1 - s))
            s++
        const oldEnd = oldS.length - s
        if (suppressedMentionPos >= p && suppressedMentionPos < oldEnd)
            suppressedMentionPos = -1
        else if (suppressedMentionPos >= oldEnd)
            suppressedMentionPos += (newS.length - oldS.length)
    }

    function closeMention(suppressCurrent) {
        if (suppressCurrent && mentionStart >= 0)
            suppressedMentionPos = mentionStart
        mentionOpen = false
        mentionStart = -1
        mentionEnd = -1
        mentionQuery = ""
        mentionHasReply = false
        mentionPartial = false
        mentionMatches = []
        mentionPopup.stopFind()
        mentionPopup.closeSilently()
    }

    function dismissMention() {
        closeMention(true)
    }

    function updateMention(composing) {
        if (!draftReady || disposed || pickingMention)
            return
        mentionPopup.composing = Boolean(composing)
        if (!canAttach || !transportActive || !isShown || shareNoticeOpen || folderPopup.opened || attachMenu.opened || modelMenu.opened) {
            if (mentionOpen)
                closeMention(false)
            return
        }
        if (composing) {
            if (mentionOpen)
                mentionPopup.pauseFind()
            return
        }
        const hit = detectMention(composer.text, composer.cursorPosition)
        if (!hit || hit.start === suppressedMentionPos) {
            if (mentionOpen)
                closeMention(false)
            return
        }
        const wasOpen = mentionOpen
        const queryChanged = !wasOpen || hit.query !== mentionQuery
        mentionStart = hit.start
        mentionEnd = hit.end
        mentionQuery = hit.query
        if (!wasOpen) {
            mentionHasReply = false
            mentionPartial = false
            mentionMatches = []
            mentionOpen = true
            mentionPopup.open()
        }
        if (queryChanged)
            mentionPopup.scheduleFind(hit.query)
        else
            mentionPopup.resumeFind()
    }

    // The first folder is chosen from the @ popup. The search goes on after the answer.
    function chooseFirstFolder() {
        closeMention(false)
        openFolderDialog(true)
    }

    // The dialogs leave the composer usable, so either can be asked for while one
    // is open. Only a new dialog is sure to come to the front.
    function openFolderDialog(forMention) {
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = forMention
        folderDialogLoader.active = true
    }

    function openFileDialog() {
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        fileDialogLoader.active = false
        fileDialogLoader.active = true
    }

    function resumeMention() {
        if (!mentionAwaitsFolder)
            return
        mentionAwaitsFolder = false
        composer.forceActiveFocus()
        closeMention(false) // what is shown was searched without the new folder
        updateMention(composer.inputMethodComposing)
    }

    function acceptMentionSelection() {
        if (!mentionOpen)
            return
        if (mentionPopup.noFolder) {
            chooseFirstFolder()
            return
        }
        if (mentionStale)
            return
        const item = mentionPopup.selectedMatch()
        if (!item) {
            dismissMention()
            return
        }
        pickMentionItem(item)
    }

    function pickMentionAt(index) {
        if (!mentionOpen || mentionStale || index < 0 || index >= mentionMatches.length)
            return
        pickMentionItem(mentionMatches[index])
    }

    function pickMentionItem(item) {
        const start = mentionStart
        const end = mentionEnd
        const folder = String(item.Folder)
        const rel = String(item.Rel)
        pickingMention = true
        closeMention(false)
        if (start >= 0 && end >= start && end <= composer.text.length && composer.text.charAt(start) === "@") {
            composer.remove(start, end)
            composer.cursorPosition = start
            AiDraft.text = composer.text
            AiDraft.cursor = composer.cursorPosition
            lastDraftText = composer.text
        }
        pickingMention = false
        enqueue("mention:" + JSON.stringify({ Folder: folder, Rel: rel }))
    }

    function openFolderPopup() {
        if (disposed || !canAttach)
            return
        closeMention(false)
        closeModelMenu(false)
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        folderRefused = false
        pendingFolderFocus = "initial"
        pendingFolderRemoveIndex = -1
        if (!folderPopup.opened)
            folderPopup.open()
        folderPopup.focusInitial()
        if (transportActive)
            enqueue("folders")
    }

    function closeFolderPopup(restoreFocus) {
        if (folderRefused) {
            folderRefused = false
            clearDockNotice()
        }
        pendingFolderFocus = ""
        pendingFolderRemoveIndex = -1
        folderPopup.closeSilently()
        if (restoreFocus && !disposed && isShown)
            attachBtn.forceActiveFocus()
    }

    function closeFolderDialog() {
        if (folderDialogLoader.active)
            Qt.callLater(function() {
                if (chat && !chat.disposed)
                    folderDialogLoader.active = false
            })
    }

    function clearDraft() {
        suppressedMentionPos = -1
        lastDraftText = ""
        closeMention(false)
        composer.clear()
        AiDraft.clear()
    }

    // The only way the queue changes, so nothing read from it can fall behind.
    function setQueue(list) {
        requestQueue = list
        turnQueued = list.some(isTurnRequest)
    }

    // Leaving the tab drops what is queued, but not a sign-out.
    function sendQueuedLogout() {
        if (requestQueue.indexOf("logout") !== -1)
            sessionBus.asyncCall(serviceCall("logout"), AiDraft.release, AiDraft.release)
    }

    function clearQueue() {
        setQueue([])
        stopQueued = false
        // What was only queued will never be answered.
        if (inFlightRequest !== "rec-start")
            recStartPending = false
        if (inFlightRequest !== "rec-stop" && inFlightRequest !== "rec-cancel")
            recEndRequested = false
    }

    function drainQueue() {
        if (disposed || !transportActive || pending || requestQueue.length === 0)
            return false
        if (phase === "offline" || phase === "closed" || phase === "failed") {
            clearQueue()
            return false
        }
        const next = requestQueue[0]
        setQueue(requestQueue.slice(1))
        dispatch(next)
        return true
    }

    // These read files or search, for seconds at worst. Stop and sign-out do not wait for them.
    function isSlow(req) {
        return /^(attach:|mention:|find:|folder-add:|paste$)/.test(req)
    }

    function enqueue(request) {
        if (disposed || !transportActive)
            return false
        const req = request === null || request === undefined ? "" : String(request)
        if (req.length === 0 || req.indexOf("poll:") === 0)
            return false
        if (req === "logout") {
            if (inFlightRequest === "logout" || requestQueue.indexOf("logout") !== -1)
                return false
            clearDraft()
            if (!pending || isSlow(inFlightRequest)) {
                pending = false
                clearQueue()
                dispatch("logout")
                return true
            }
            setQueue(["logout"])
            stopQueued = false
            return true
        }
        if (req === stopCommand && (stopQueued || inFlightRequest === stopCommand || requestQueue.indexOf(stopCommand) !== -1))
            return false
        if (req === stopCommand && isSlow(inFlightRequest)) {
            stopQueued = true
            // The next poll shows the result, and a lost service.
            sessionBus.asyncCall(serviceCall(req), AiDraft.release, AiDraft.release)
            return true
        }
        if (isTurnRequest(req) && (isTurnRequest(inFlightRequest) || turnQueued))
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
                    setQueue(requestQueue.map((old, j) => j === i ? req : old))
                    return true
                }
            }
        }
        // The end of a recording is never dropped.
        if (requestQueue.length >= maxQueueSize && req !== "rec-stop" && req !== "rec-cancel")
            return false
        setQueue(requestQueue.concat([req]))
        if (req === stopCommand)
            stopQueued = true
        return true
    }

    function schedulePoll(afterAction = false) {
        pollTimer.stop()
        if (!transportActive || !isShown || phase === "closed" || phase === "offline" || pending || requestQueue.length > 0)
            return
        // The poll is also the heartbeat of a recording.
        if (morePending || phase === "streaming")
            pollTimer.interval = 40
        else if (recording || playingId.length > 0)
            pollTimer.interval = 250
        else if (afterAction)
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
        dragActive = false
        forgetVoice()
        canRecord = false
        AiDraft.voiceNotice = ""
        clearDockNotice()
        closeShareNotice(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        clearModelCatalog()
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        inFlightTurn = null
        clearQueue()
        if (note === protocolErrorNote)
            note = ""
    }

    // The broker stops a recording by itself when the polls end.
    function forgetVoice() {
        recording = false
        recStartPending = false
        recEndRequested = false
        playingId = ""
    }

    function protocolError() {
        pollTimer.stop()
        morePending = false
        dragActive = false
        closeShareNotice(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        forgetVoice()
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
        if (s.ShareAccepted !== undefined && typeof s.ShareAccepted !== "boolean")
            return null
        const amount = v => typeof v === "number" && isFinite(v)
        if (s.Audio !== undefined && typeof s.Audio !== "boolean")
            return null
        if (s.CanRecord !== undefined && typeof s.CanRecord !== "boolean")
            return null
        if (s.Recording !== undefined) {
            const r = s.Recording
            if (!r || typeof r !== "object" || Array.isArray(r))
                return null
            if (!amount(r.Seconds) || r.Seconds < 0 || !amount(r.Level))
                return null
            r.Level = Math.max(0, Math.min(1, r.Level))
        }
        if (s.Playing !== undefined && typeof s.Playing !== "string")
            return null
        if (s.VoiceNotice !== undefined && s.VoiceNotice !== "" && s.VoiceNotice !== "short" && s.VoiceNotice !== "microphone")
            return null
        if (s.Items !== undefined && s.Items !== null) {
            if (!Array.isArray(s.Items))
                return null
            for (let i = 0; i < s.Items.length; ++i) {
                const it = s.Items[i]
                if (!it || typeof it !== "object" || Array.isArray(it))
                    return null
                if (typeof it.ID !== "string" || typeof it.Kind !== "string" || typeof it.Name !== "string")
                    return null
                if (typeof it.Bytes !== "number" || !isFinite(it.Bytes) || it.Bytes < 0)
                    return null
                if (it.Warn !== undefined && typeof it.Warn !== "string")
                    return null
                if (it.Thumb !== undefined && typeof it.Thumb !== "string")
                    return null
                if (it.Seconds !== undefined && (!amount(it.Seconds) || it.Seconds < 0))
                    return null
            }
        }
        if (s.Rejected !== undefined && s.Rejected !== null) {
            if (!Array.isArray(s.Rejected))
                return null
            for (let i = 0; i < s.Rejected.length; ++i) {
                const r = s.Rejected[i]
                if (!r || typeof r !== "object" || Array.isArray(r))
                    return null
                if (typeof r.Name !== "string" || typeof r.Reason !== "string")
                    return null
            }
        }
        if (s.Folders !== undefined && s.Folders !== null) {
            if (!Array.isArray(s.Folders))
                return null
            for (let i = 0; i < s.Folders.length; ++i) {
                const f = s.Folders[i]
                if (!f || typeof f !== "object" || Array.isArray(f))
                    return null
                if (typeof f.ID !== "string" || typeof f.Name !== "string")
                    return null
                if (f.Parent !== undefined && typeof f.Parent !== "string")
                    return null
            }
        }
        if (s.Matches !== undefined && s.Matches !== null) {
            if (!Array.isArray(s.Matches))
                return null
            for (let i = 0; i < s.Matches.length; ++i) {
                const m = s.Matches[i]
                if (!m || typeof m !== "object" || Array.isArray(m))
                    return null
                if (typeof m.Folder !== "string" || typeof m.Rel !== "string" || typeof m.Name !== "string")
                    return null
            }
        }
        if (s.Partial !== undefined && typeof s.Partial !== "boolean")
            return null
        if (s.ModelNotice !== undefined) {
            if (typeof s.ModelNotice !== "string"
                || (s.ModelNotice !== "" && s.ModelNotice !== "missing" && s.ModelNotice !== "failed"))
                return null
        }
        if (s.Models !== undefined) {
            if (!Array.isArray(s.Models) || s.Models.length > 32)
                return null
            for (let i = 0; i < s.Models.length; ++i) {
                const m = s.Models[i]
                if (!m || typeof m !== "object" || Array.isArray(m))
                    return null
                if (typeof m.Value !== "string" || typeof m.Name !== "string" || typeof m.Current !== "boolean")
                    return null
            }
        }
        if (s.Efforts !== undefined) {
            if (!Array.isArray(s.Efforts) || s.Efforts.length > 8)
                return null
            for (let i = 0; i < s.Efforts.length; ++i) {
                const e = s.Efforts[i]
                if (!e || typeof e !== "object" || Array.isArray(e))
                    return null
                if (typeof e.Value !== "string" || typeof e.Name !== "string" || typeof e.Current !== "boolean")
                    return null
            }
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
        if (req === "logout") {
            setQueue([])
        }
        if (req.indexOf("turn:") === 0) {
            try {
                inFlightTurn = JSON.parse(req.slice(5))
            } catch (e) {
                inFlightTurn = null
            }
        } else {
            inFlightTurn = null
        }
        if (isTurnRequest(req))
            AiDraft.sent = { text: inFlightTurn ? inFlightTurn.Text : req.slice(5), used: used }
        pending = true
        inFlightRequest = req
        const serial = ++callSerial
        function received(call) {
            try {
                // Sign-out does not wait for a slow call, whose answer then means nothing.
                if (!chat || chat.disposed || serial !== chat.callSerial)
                    return
                const sentTurn = chat.inFlightTurn
                chat.inFlightTurn = null
                chat.pending = false
                chat.inFlightRequest = ""
                const endedByUser = req === "rec-stop" || req === "rec-cancel"
                if (endedByUser)
                    chat.recEndRequested = false
                if (!chat.transportActive) {
                    chat.clearQueue()
                    return
                }
                if (call.isError) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    // The broker refused the turn, so its text was not sent.
                    if (chat.isTurnRequest(req) && errName.indexOf("org.example.") === 0)
                        AiDraft.sent = null
                    if (chat.smoke)
                        console.warn("TRIAL_ERROR", errName)
                    if (errName === "org.example.ConsentRequired" || errName === "org.example.SecretWarning") {
                        chat.openShareNotice(errName === "org.example.ConsentRequired" ? "consent" : "secret", sentTurn)
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === "org.example.ItemsChanged") {
                        chat.showDockNotice(["Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi."], true)
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === "org.example.FolderRejected") {
                        chat.showDockNotice(["Không thể thêm thư mục này. Hãy chọn một thư mục nhỏ hơn bên trong."], false)
                        if (folderPopup.opened) {
                            chat.folderRefused = true
                            folderPopup.focusAdd()
                        }
                        chat.resumeMention()
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (req === "rec-start" && (errName === "org.example.NoRoom" || errName === "org.example.InvalidAction")) {
                        chat.recStartPending = false
                        // Its queued end would stop a recording that belongs to another panel.
                        chat.setQueue(chat.requestQueue.filter(r => r !== "rec-stop" && r !== "rec-cancel"))
                        chat.recEndRequested = false
                        chat.showDockNotice([errName === "org.example.NoRoom"
                            ? chat.rejectionSentence("Ghi âm.wav", "total") : "Thao tác không hợp lệ."], false)
                        if (chat.micUsable && chat.isShown)
                            micBtn.forceActiveFocus(Qt.TabFocusReason)
                        else
                            chat.focusComposer()
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    // Nobody asked for rec-check, so a refusal says nothing.
                    if (req === "rec-check" && errName === "org.example.InvalidAction") {
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === "org.example.InvalidAction") {
                        if (req === "share-accept" && chat.requestQueue.length > 0 && chat.requestQueue[0].indexOf("turn:") === 0) {
                            chat.setQueue(chat.requestQueue.slice(1))
                        }
                        if (req.indexOf("model:") === 0 || req.indexOf("effort:") === 0)
                            chat.requestedModelName = ""
                        chat.showDockNotice(["Thao tác không hợp lệ."], false)
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === "org.example.InvalidTurn") {
                        chat.clearDockNotice()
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
                // The tab may have been closed or hidden before the answer came.
                if (AiDraft.sent) {
                    if (s.Used > AiDraft.sent.used && composer.text === AiDraft.sent.text)
                        chat.clearDraft()
                    AiDraft.sent = null
                }
                if (s.Rejected !== undefined && s.Rejected !== null) {
                    if (s.Rejected.length > 0)
                        chat.showDockNotice(chat.formatRejectedLines(s.Rejected), false)
                    else if (req.indexOf("attach:") === 0 || req.indexOf("mention:") === 0 || req === "paste")
                        chat.clearDockNotice()
                }
                if (isPoll)
                    chat.hasHydrated = true
                chat.acceptPage(s, replay)
                if (req === "rec-start") {
                    chat.recStartPending = false
                    // The broker answered but could not open the microphone.
                    if (!chat.recording)
                        chat.focusComposer()
                } else if (endedByUser && !chat.recording) {
                    chat.focusComposer()
                }

                if (req.indexOf("find:") === 0) {
                    const sentQuery = req.slice(5)
                    if (chat.mentionOpen && sentQuery === chat.mentionQuery) {
                        if (s.Folders !== undefined && s.Folders !== null)
                            chat.applyFolders(s.Folders)
                        chat.mentionMatches = (s.Matches !== undefined && s.Matches !== null) ? s.Matches : []
                        chat.mentionMatchesQuery = sentQuery
                        chat.mentionPartial = Boolean(s.Partial)
                        chat.mentionHasReply = true
                    }
                } else if (req === "folders" || req.indexOf("folder-add:") === 0 || req.indexOf("folder-remove:") === 0) {
                    if (req.indexOf("folder-add:") === 0 || req.indexOf("folder-remove:") === 0) {
                        if (chat.folderRefused) {
                            chat.folderRefused = false
                            chat.clearDockNotice()
                        }
                    }
                    if (s.Folders !== undefined && s.Folders !== null)
                        chat.applyFolders(s.Folders)
                    if (req.indexOf("folder-add:") === 0)
                        chat.resumeMention()
                    if (folderPopup.opened) {
                        const mode = chat.pendingFolderFocus
                        const rIdx = chat.pendingFolderRemoveIndex
                        chat.pendingFolderFocus = ""
                        chat.pendingFolderRemoveIndex = -1
                        if (mode === "remove")
                            folderPopup.focusRemoveAt(rIdx)
                        else if (mode === "add")
                            folderPopup.focusAdd()
                        else if (mode === "initial")
                            folderPopup.focusInitial()
                    }
                }

                if (req.indexOf("detach:") === 0 && chat.pendingFocusIndex >= 0) {
                    const targetIdx = chat.pendingFocusIndex
                    chat.pendingFocusIndex = -1
                    if (!chat.disposed && chat.isShown) {
                        if (itemsModel.count > 0)
                            attachStrip.focusRemoveAt(targetIdx)
                        else
                            composer.forceActiveFocus()
                    }
                }

                if (req === chat.stopCommand && chat.phase !== "streaming")
                    chat.stopQueued = false

                if (req === "logout" || chat.phase === "closed") {
                    chat.clearQueue()
                    chat.clearDraft()
                    chat.clearDockNotice()
                    chat.closeShareNotice(false)
                    chat.dragActive = false
                    if (!isPoll && chat.phase === "closed")
                        panel.clearAll()
                    return
                }
                if (chat.phase === "offline" || chat.phase === "failed") {
                    chat.closeShareNotice(false)
                    chat.dragActive = false
                    chat.clearQueue()
                    return
                }
                if (isPoll && chat.recCheckOwed)
                    chat.checkMicrophone(s)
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
        sessionBus.asyncCall(serviceCall(req), received, received)
    }

    function serviceCall(req) {
        return {
            service: "org.example.IslandTrial",
            path: "/Chat",
            iface: "org.example.IslandTrial",
            member: "Dispatch",
            signature: "(s)",
            arguments: [req]
        }
    }

    function submit() {
        if (!transportActive || phase !== "ready" || morePending || sendBlockedByPending || recordingActive)
            return
        if (itemsModel.count > 0) {
            const payload = {
                Text: composer.text,
                Items: stagedIds(),
                Confirm: false
            }
            clearDockNotice()
            enqueue("turn:" + JSON.stringify(payload))
            return
        }
        if (composer.text.trim().length === 0)
            return
        clearDockNotice()
        enqueue("send:" + composer.text)
    }

    Component.onCompleted: {
        const savedText = typeof AiDraft.text === "string" ? AiDraft.text : ""
        const savedCursor = Number(AiDraft.cursor)
        composer.text = savedText
        composer.cursorPosition = (isFinite(savedCursor) && savedCursor >= 0)
            ? Math.min(Math.floor(savedCursor), composer.text.length)
            : composer.text.length
        lastDraftText = composer.text
        draftReady = true
        readyFlag = true
        wasShown = isShown
        recCheckOwed = isShown
        if (transportActive && isShown)
            reconnect()
    }

    Component.onDestruction: {
        const owed = transportActive ? owedRecordingEnd() : ""
        if (owed)
            sessionBus.asyncCall(serviceCall(owed), AiDraft.release, AiDraft.release)
        disposed = true
        readyFlag = false
        inFlightRequest = ""
        inFlightTurn = null
        dragActive = false
        clearQueue()
        clearDockNotice()
        closeShareNotice(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        pollTimer.stop()
        if (settingsMenu.visible || settingsMenu.opened)
            settingsMenu.close()
        if (attachMenu.visible || attachMenu.opened) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (reviewModeBox.popup.visible || reviewModeBox.popup.opened)
            reviewModeBox.popup.close()
    }

    onPhaseChanged: {
        if (phase !== "streaming")
            stopQueued = false
        if (!canAttach) {
            dragActive = false
            closeMention(false)
            closeFolderPopup(false)
            if (attachMenu.visible || attachMenu.opened) {
                attachSuppressFocus = true
                attachMenu.close()
            }
        }
        if (!modelCanOpen)
            closeModelMenu(false)
        if (phase === "offline" || phase === "closed" || phase === "failed" || phase === "limit" || phase === "choose")
            closeShareNotice(false)
    }

    onRecordingChanged: {
        // The rows swap under the pointer.
        if (isShown)
            swapGuardTimer.restart()
        if (recording) {
            closeRecordingRivals()
            closeShareNotice(false)
            dragActive = false
            // After the popups have given the focus back.
            Qt.callLater(focusRecorder)
        } else {
            recEndRequested = false
        }
    }

    onTransportActiveChanged: {
        if (!transportActive) {
            pollTimer.stop()
            sendQueuedLogout()
            clearQueue()
        }
    }

    onNarrowChanged: {
        if (narrow) {
            closeMention(false)
            closeFolderPopup(false)
            closeModelMenu(false)
        }
        if (narrow && (settingsMenu.visible || settingsMenu.opened))
            settingsMenu.close()
        if (narrow && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
        if (narrow && (attachMenu.visible || attachMenu.opened)) {
            attachSuppressFocus = true
            attachMenu.close()
        }
    }

    onIsShownChanged: {
        if (!isShown && (settingsMenu.visible || settingsMenu.opened))
            settingsMenu.close()
        if (!isShown && (attachMenu.visible || attachMenu.opened)) {
            attachSuppressFocus = true
            attachMenu.close()
        }
        if (!isShown && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
        if (!isShown) {
            dragActive = false
            closeShareNotice(false)
            closeMention(false)
            closeFolderPopup(false)
            closeModelMenu(false)
            // Leaving keeps the clip.
            endRecording("rec-stop")
        }
        if (!isShown)
            recCheckOwed = false
        else if (!wasShown)
            recCheckOwed = true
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

    ListModel {
        id: itemsModel
    }

    // Takes Esc before the popup that hosts the panel closes on it.
    Shortcut {
        sequence: "Escape"
        context: Qt.WindowShortcut
        autoRepeat: false
        enabled: chat.recordingActive && chat.isShown
        onActivated: chat.endRecording("rec-cancel")
    }

    FontMetrics {
        id: noticeMetrics
        font.pixelSize: 13
    }

    Loader {
        id: fileDialogLoader
        objectName: "aiFileDialogLoader"
        active: false
        sourceComponent: Component {
            Dialogs.FileDialog {
                modality: Qt.NonModal // see the folder dialog
                fileMode: Dialogs.FileDialog.OpenFiles
                onAccepted: {
                    chat.attachUrls(selectedFiles)
                    chat.closeFileDialog()
                    if (!chat.disposed && chat.isShown)
                        attachBtn.forceActiveFocus()
                }
                onRejected: {
                    chat.closeFileDialog()
                    if (!chat.disposed && chat.isShown)
                        attachBtn.forceActiveFocus()
                }
                Component.onCompleted: open()
                Component.onDestruction: close()
            }
        }
    }

    Loader {
        id: folderDialogLoader
        objectName: "aiFolderDialogLoader"
        active: false
        sourceComponent: Component {
            Dialogs.FolderDialog {
                // A modal KDE dialog takes every key and click from the Island
                // while the caret there goes on blinking.
                modality: Qt.NonModal
                title: "Chọn thư mục để tìm bằng @"
                acceptLabel: "Chọn thư mục này"
                onAccepted: {
                    const u = String(selectedFolder)
                    chat.pendingFolderFocus = "add"
                    if (u.indexOf("file://") === 0 && chat.transportActive && chat.canAttach)
                        chat.enqueue("folder-add:" + u)
                    else
                        chat.mentionAwaitsFolder = false
                    chat.closeFolderDialog()
                    if (!chat.disposed && chat.isShown && folderPopup.opened)
                        folderPopup.focusAdd()
                }
                onRejected: {
                    chat.closeFolderDialog()
                    if (chat.mentionAwaitsFolder) {
                        chat.mentionAwaitsFolder = false
                        if (!chat.disposed && chat.isShown)
                            composer.forceActiveFocus()
                    }
                    if (!chat.disposed && chat.isShown && folderPopup.opened)
                        folderPopup.focusAdd()
                }
                Component.onCompleted: open()
                Component.onDestruction: close()
            }
        }
    }

    DropArea {
        id: aiDropArea
        objectName: "aiDropArea"
        anchors.fill: parent
        z: 10
        function handleDragEnter(drag) {
            if (!chat.canAttach || !drag || !drag.hasUrls) {
                if (drag)
                    drag.accepted = false
                chat.dragActive = false
                return
            }
            if (drag.urls && drag.urls.length > 0 && chat.extractFileUrls(drag).length === 0) {
                drag.accepted = false
                chat.dragActive = false
                return
            }
            drag.accept(Qt.CopyAction)
            chat.dragActive = true
        }
        function handleDrop(drop) {
            chat.dragActive = false
            if (!chat.canAttach) {
                if (drop)
                    drop.accepted = false
                return
            }
            const urls = chat.extractFileUrls(drop)
            if (urls.length === 0) {
                if (drop)
                    drop.accepted = false
                return
            }
            drop.accept(Qt.CopyAction)
            chat.attachUrls(urls)
        }
        onEntered: drag => handleDragEnter(drag)
        onExited: chat.dragActive = false
        onDropped: drop => handleDrop(drop)
    }

    Loader {
        id: dropOverlayLoader
        objectName: "aiDropOverlayLoader"
        active: chat.dragActive
        x: mainLayout.x + panel.x
        y: mainLayout.y + panel.y
        width: panel.width
        height: panel.height
        z: 20
        sourceComponent: Component {
            Rectangle {
                id: dropOverlay
                radius: 14
                color: theme.card

                Shape {
                    id: dropShape
                    anchors.fill: parent
                    ShapePath {
                        id: dropPath
                        readonly property real inset: 1
                        readonly property real r: Math.max(0, Math.min(13, (Math.min(dropShape.width, dropShape.height) - 2 * inset) / 2))
                        readonly property real leftX: inset
                        readonly property real topY: inset
                        readonly property real rightX: Math.max(inset + 2 * r, dropShape.width - inset)
                        readonly property real botY: Math.max(inset + 2 * r, dropShape.height - inset)
                        fillColor: "transparent"
                        strokeColor: theme.accent
                        strokeWidth: 2
                        strokeStyle: ShapePath.DashLine
                        dashPattern: [4, 3]
                        startX: leftX + r
                        startY: topY
                        PathLine { x: dropPath.rightX - dropPath.r; y: dropPath.topY }
                        PathArc { x: dropPath.rightX; y: dropPath.topY + dropPath.r; radiusX: dropPath.r; radiusY: dropPath.r }
                        PathLine { x: dropPath.rightX; y: dropPath.botY - dropPath.r }
                        PathArc { x: dropPath.rightX - dropPath.r; y: dropPath.botY; radiusX: dropPath.r; radiusY: dropPath.r }
                        PathLine { x: dropPath.leftX + dropPath.r; y: dropPath.botY }
                        PathArc { x: dropPath.leftX; y: dropPath.botY - dropPath.r; radiusX: dropPath.r; radiusY: dropPath.r }
                        PathLine { x: dropPath.leftX; y: dropPath.topY + dropPath.r }
                        PathArc { x: dropPath.leftX + dropPath.r; y: dropPath.topY; radiusX: dropPath.r; radiusY: dropPath.r }
                    }
                }

                Column {
                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - 24)
                    spacing: 6

                    AiGlyph {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 32
                        height: 32
                        name: "clip"
                        color: theme.accent
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: "Thả tệp để đính kèm"
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: 14
                        font.bold: true
                        lineHeightMode: Text.FixedHeight
                        lineHeight: 21
                        color: theme.fg
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: "Tệp sẽ được thêm vào bản nháp."
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: 13
                        lineHeightMode: Text.FixedHeight
                        lineHeight: 18
                        color: theme.sub
                    }
                }
            }
        }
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
        objectName: "aiPollTimer"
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
                    // While recording Esc belongs to the recording.
                    closePolicy: chat.recordingActive ? C.Popup.CloseOnPressOutsideParent
                        : (C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent)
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
                            : chat.phase !== "closed"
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
                            if (chat.phase === "offline") {
                                if (!chat.pending)
                                    chat.reconnect()
                            } else if (chat.phase !== "closed")
                                chat.enqueue("logout")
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
            notice: chat.note || (chat.autoDemo ? "Auto chỉ minh họa · Công cụ bị khóa" : "Sandbox · Không MCP")
            placeholderText: chat.phase === "ready"
                ? "Nhập câu hỏi đầu tiên bên dưới."
                : (chat.phase === "offline"
                    ? "Mở Konsole để bắt đầu hoặc nhấn Thử lại."
                    : chat.hasModelList ? "" : "Xác nhận trong Konsole và đăng nhập Google trong Firefox của máy ảo.")
        }

        ColumnLayout {
            id: dockLayout
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.minimumHeight: 0
            spacing: 6

            AiAttachmentStrip {
                id: attachStrip
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                theme: chat.theme
                itemsModel: itemsModel
                compact: chat.compact
                roomTaken: shareNoticeLoader.item !== null && mainLayout.height > 0
                    && headerRow.implicitHeight + 2 * mainLayout.spacing + implicitHeight + dockLayout.spacing
                        + shareNoticeLoader.item.implicitHeight > mainLayout.height
                playingId: chat.playingId
                // The broker refuses playback while it records. canAttach is false then.
                playEnabled: chat.canAttach || chat.phase === "choose"
                onDetachRequested: (itemId, index) => chat.detachItem(itemId, index)
                onPlayRequested: itemId => chat.enqueueOnce("rec-play:" + itemId)
                onStopRequested: chat.enqueueOnce("rec-play-stop")
            }

            Rectangle {
                id: dockNotice
                objectName: "aiDockNotice"
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                visible: chat.dockNoticeLines.length > 0 && !chat.shareNoticeOpen
                readonly property real padY: (chat.dockNoticeTight && dockLayout.width < 346) ? 5 : 8
                readonly property real padX: 12
                implicitHeight: visible ? (dockNoticeCol.implicitHeight + 2 * (border.width + padY)) : 0
                radius: 12
                color: theme.card
                border.width: 1
                border.color: theme.accent

                ColumnLayout {
                    id: dockNoticeCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.leftMargin: dockNotice.border.width + dockNotice.padX
                    anchors.rightMargin: dockNotice.border.width + dockNotice.padX
                    anchors.topMargin: dockNotice.border.width + dockNotice.padY
                    spacing: 6

                    Repeater {
                        model: chat.dockNoticeLines
                        RowLayout {
                            required property string modelData
                            Layout.fillWidth: true
                            spacing: 8

                            AiGlyph {
                                Layout.preferredWidth: 18
                                Layout.preferredHeight: 18
                                Layout.alignment: Qt.AlignVCenter
                                name: chat.dockNoticeGlyph
                                color: theme.accent
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: modelData
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                maximumLineCount: 3
                                elide: Text.ElideRight
                                font.pixelSize: 13
                                lineHeightMode: Text.FixedHeight
                                lineHeight: 18
                                color: theme.fg
                            }
                        }
                    }
                }
            }

            Loader {
                id: shareNoticeLoader
                objectName: "aiShareNoticeLoader"
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                active: chat.shareNoticeOpen
                visible: active
                sourceComponent: Component {
                    AiShareNotice {
                        theme: chat.theme
                        mode: chat.shareNoticeMode
                        secretNames: chat.secretItemNames()
                        compact: chat.compact
                        onAccepted: chat.acceptShareNotice()
                        onCancelled: chat.closeShareNotice(true)
                    }
                }
            }

            Rectangle {
                id: aiComposer
                objectName: "aiComposer"
                visible: !chat.shareNoticeOpen
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.minimumHeight: 0
                Layout.preferredHeight: composerInner.implicitHeight + 2 * border.width + 2 * padY
                readonly property real padX: chat.narrow ? 8 : 12
                readonly property real padY: chat.narrow ? 8 : 10
                readonly property real composerBottomGap: aiFrame.border.width + aiFrame.padding
                readonly property real topEdgeInChat: chat.height - composerBottomGap - height
                readonly property real mentionMaxHeight: Math.max(36, topEdgeInChat - folderBottomOffset - 6 - (aiFrame.border.width + aiFrame.padding))
                readonly property real folderBottomOffset: dockNotice.visible ? (dockNotice.height + dockLayout.spacing) : 0
                readonly property real folderMaxHeight: Math.max(73, topEdgeInChat - folderBottomOffset - 6 - (aiFrame.border.width + aiFrame.padding))
                readonly property real modelBottomOffset: (dockNotice.visible && chat.showingModelFailed) ? (dockNotice.height + dockLayout.spacing) : 0
                readonly property real modelMaxHeight: Math.max(73, topEdgeInChat - modelBottomOffset - 6 - (aiFrame.border.width + aiFrame.padding))
                radius: 14
                color: theme.card
                border.width: 1
                border.color: composer.activeFocus ? theme.accent : theme.line
                clip: true

                Rectangle {
                    objectName: "aiComposerFocus"
                    anchors.fill: parent
                    z: 1
                    visible: composer.activeFocus
                    radius: parent.radius
                    color: "transparent"
                    border.width: 2
                    border.color: theme.accent
                }

                AiMentionPopup {
                    id: mentionPopup
                    parent: aiComposer
                    theme: chat.theme
                    compact: chat.compact
                    maxWidth: aiComposer.width
                    maxHeight: aiComposer.mentionMaxHeight
                    bottomOffset: aiComposer.folderBottomOffset
                    composing: composer.inputMethodComposing
                    matches: chat.mentionMatches
                    decoratedFolders: chat.decoratedFolders
                    hasReply: chat.mentionHasReply
                    partial: chat.mentionPartial
                    onFindRequested: query => {
                        if (chat.mentionOpen && query === chat.mentionQuery)
                            chat.enqueue("find:" + query)
                    }
                    onPickRequested: index => chat.pickMentionAt(index)
                    onChooseFoldersRequested: {
                        chat.chooseFirstFolder()
                    }
                    onClosedExternally: {
                        if (chat.mentionOpen)
                            chat.closeMention(true)
                    }
                }

                AiFolderPopup {
                    id: folderPopup
                    parent: aiComposer
                    theme: chat.theme
                    compact: chat.compact
                    maxWidth: aiComposer.width
                    maxHeight: aiComposer.folderMaxHeight
                    bottomOffset: aiComposer.folderBottomOffset
                    canAttach: chat.canAttach
                    refused: chat.folderRefused
                    dialogOpen: chat.folderDialogOpen
                    decoratedFolders: chat.decoratedFolders
                    onRemoveRequested: (folderId, index) => {
                        if (!chat.transportActive || !chat.canAttach)
                            return
                        chat.pendingFolderFocus = "remove"
                        chat.pendingFolderRemoveIndex = index
                        chat.enqueue("folder-remove:" + folderId)
                    }
                    onAddRequested: {
                        if (chat.canAttach && chat.decoratedFolders.length < 8)
                            chat.openFolderDialog(false)
                    }
                    onClosedByUser: chat.closeFolderPopup(true)
                }

                AiModelMenu {
                    id: modelMenu
                    parent: aiComposer
                    theme: chat.theme
                    compact: chat.compact
                    maxWidth: aiComposer.width
                    maxHeight: aiComposer.modelMaxHeight
                    bottomOffset: aiComposer.modelBottomOffset
                    modelList: chat.modelList
                    effortList: chat.effortList
                    missingNotice: chat.phase === "choose" && chat.modelNotice === "missing"
                    onModelChosen: (value, name, isCurrent) => chat.chooseModel(value, name, isCurrent)
                    onEffortChosen: (value, name, isCurrent) => chat.chooseEffort(value, name, isCurrent)
                    onDefaultChosen: chat.chooseDefaultModel()
                    onClosedByUser: {
                        if (!chat.disposed && chat.isShown && chat.modelInteractive)
                            modelChip.forceActiveFocus()
                    }
                }

                C.Menu {
                    id: attachMenu
                    objectName: "aiAttachMenu"
                    parent: aiComposer
                    focus: true
                    enter: null
                    // Empty, not null: org.kde.desktop reads popup.exit.running.
                    exit: Transition {}
                    x: 0
                    y: -height - 6
                    width: 208
                    implicitHeight: 82
                    // 1 px border and 6 px padding. org.kde.desktop sets each side itself.
                    padding: 7
                    topPadding: 7
                    bottomPadding: 7
                    leftPadding: 7
                    rightPadding: 7
                    topInset: 0
                    bottomInset: 0
                    leftInset: 0
                    rightInset: 0
                    closePolicy: C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent
                    palette.window: theme.card
                    palette.windowText: theme.fg
                    palette.base: theme.bg
                    palette.text: theme.fg
                    palette.button: theme.card
                    palette.buttonText: theme.fg
                    palette.highlight: theme.bg
                    palette.highlightedText: theme.fg
                    palette.mid: theme.line
                    palette.dark: theme.line
                    background: Rectangle {
                        implicitWidth: 208
                        implicitHeight: 82
                        radius: 14
                        color: theme.card
                        border.width: 1
                        border.color: theme.line
                    }
                    onOpened: {
                        attachMenu.currentIndex = 0
                        if (attachMenu.contentItem)
                            attachMenu.contentItem.forceActiveFocus()
                    }
                    onClosed: {
                        const suppress = chat.attachSuppressFocus
                        chat.attachSuppressFocus = false
                        if (!suppress && !chat.disposed && chat.isShown)
                            attachBtn.forceActiveFocus()
                    }

                    C.MenuItem {
                        id: attachFilesItem
                        objectName: "aiAttachFilesItem"
                        text: "Thêm tệp…"
                        height: 34
                        implicitHeight: 34
                        topInset: 0
                        bottomInset: 0
                        leftInset: 0
                        rightInset: 0
                        padding: 0
                        leftPadding: 10
                        rightPadding: 10
                        topPadding: 0
                        bottomPadding: 0
                        background: Rectangle {
                            implicitWidth: 194
                            implicitHeight: 34
                            radius: 10
                            color: (attachFilesItem.highlighted || attachFilesItem.down) ? theme.bg : "transparent"
                            border.width: attachFilesItem.highlighted ? 2 : 0
                            border.color: theme.accent
                        }
                        contentItem: RowLayout {
                            spacing: 8

                            AiGlyph {
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                Layout.alignment: Qt.AlignVCenter
                                name: "clip"
                                color: theme.fg
                            }

                            C.Label {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: attachFilesItem.text
                                textFormat: Text.PlainText
                                font.pixelSize: 13
                                lineHeightMode: Text.FixedHeight
                                lineHeight: 18
                                color: theme.fg
                            }
                        }
                        onTriggered: {
                            chat.attachSuppressFocus = true
                            attachMenu.close()
                            if (chat.canAttach)
                                chat.openFileDialog()
                        }
                    }

                    C.MenuItem {
                        id: attachFoldersItem
                        objectName: "aiAttachFoldersItem"
                        text: "Thư mục cho @…"
                        height: 34
                        implicitHeight: 34
                        topInset: 0
                        bottomInset: 0
                        leftInset: 0
                        rightInset: 0
                        padding: 0
                        leftPadding: 10
                        rightPadding: 10
                        topPadding: 0
                        bottomPadding: 0
                        background: Rectangle {
                            implicitWidth: 194
                            implicitHeight: 34
                            radius: 10
                            color: (attachFoldersItem.highlighted || attachFoldersItem.down) ? theme.bg : "transparent"
                            border.width: attachFoldersItem.highlighted ? 2 : 0
                            border.color: theme.accent
                        }
                        contentItem: RowLayout {
                            spacing: 8

                            AiGlyph {
                                Layout.preferredWidth: 16
                                Layout.preferredHeight: 16
                                Layout.alignment: Qt.AlignVCenter
                                name: "folder"
                                color: theme.fg
                            }

                            C.Label {
                                Layout.fillWidth: true
                                Layout.alignment: Qt.AlignVCenter
                                text: attachFoldersItem.text
                                textFormat: Text.PlainText
                                font.pixelSize: 13
                                lineHeightMode: Text.FixedHeight
                                lineHeight: 18
                                color: theme.fg
                            }
                        }
                        onTriggered: {
                            chat.attachSuppressFocus = true
                            attachMenu.close()
                            chat.foldersRequested()
                        }
                    }
                }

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
                        readonly property real extraDockHeight: (attachStrip.visible ? attachStrip.implicitHeight + dockLayout.spacing : 0)
                            + (dockNotice.visible ? dockNotice.implicitHeight + dockLayout.spacing : 0)
                        readonly property real composerChromeHeight: 2 * aiComposer.border.width + 2 * aiComposer.padY + composerInner.spacing + toolsRow.implicitHeight
                        readonly property real maxTextHeight: mainLayout.height > 0
                            ? Math.min(64, Math.max(0, mainLayout.height - headerRow.implicitHeight - 2 * mainLayout.spacing - extraDockHeight - composerChromeHeight))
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
                            onActiveFocusChanged: if (activeFocus) chat.closeModelMenu(false)
                            function handleMentionKey(event, composing) {
                                if (!chat.mentionOpen || composing) {
                                    event.accepted = false
                                    return false
                                }
                                if (event.key === Qt.Key_Up) {
                                    mentionPopup.moveSelection(-1)
                                    event.accepted = true
                                    return true
                                }
                                if (event.key === Qt.Key_Down) {
                                    mentionPopup.moveSelection(1)
                                    event.accepted = true
                                    return true
                                }
                                if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                                    chat.acceptMentionSelection()
                                    event.accepted = true
                                    return true
                                }
                                if (event.key === Qt.Key_Tab) {
                                    chat.acceptMentionSelection()
                                    event.accepted = true
                                    return true
                                }
                                if (event.key === Qt.Key_Escape) {
                                    chat.dismissMention()
                                    event.accepted = true
                                    return true
                                }
                                event.accepted = false
                                return false
                            }
                            property var handleEnter: function (event, composing) {
                                if (composing) {
                                    event.accepted = false
                                    return
                                }
                                if (chat.mentionOpen) {
                                    chat.acceptMentionSelection()
                                    event.accepted = true
                                    return
                                }
                                if (event.modifiers & Qt.ShiftModifier) {
                                    event.accepted = false
                                    return
                                }
                                // A key held since "Xong" must not send the new clip.
                                if (event.isAutoRepeat) {
                                    event.accepted = true
                                    return
                                }
                                chat.submit()
                            }
                            function handlePasteKey(event, canPasteText) {
                                if (canPasteText) {
                                    event.accepted = false
                                    return
                                }
                                if (chat.canAttach) {
                                    chat.clearDockNotice()
                                    chat.enqueue("paste")
                                    event.accepted = true
                                }
                            }
                            onTextChanged: {
                                if (!chat.draftReady || chat.disposed)
                                    return
                                chat.note = ""
                                chat.clearDockNotice()
                                const prev = chat.lastDraftText
                                chat.lastDraftText = text
                                AiDraft.text = text
                                AiDraft.cursor = cursorPosition
                                chat.trackSuppressedMention(prev, text)
                                chat.updateMention(inputMethodComposing)
                            }
                            onCursorPositionChanged: {
                                if (!chat.draftReady || chat.disposed)
                                    return
                                AiDraft.cursor = cursorPosition
                                chat.updateMention(inputMethodComposing)
                            }
                            onInputMethodComposingChanged: {
                                if (!chat.draftReady || chat.disposed)
                                    return
                                chat.updateMention(inputMethodComposing)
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
                            // org.kde.desktop draws the placeholder with this colour instead.
                            Kirigami.Theme.inherit: false
                            Kirigami.Theme.disabledTextColor: theme.sub
                            selectionColor: theme.accent
                            selectedTextColor: theme.accentText
                            placeholderText: "Nhập câu hỏi tiếp theo…"
                            Keys.onPressed: event => {
                                if (handleMentionKey(event, inputMethodComposing))
                                    return
                                if (event.matches(StandardKey.Paste)
                                    || ((event.modifiers & Qt.ControlModifier)
                                        && !(event.modifiers & Qt.ShiftModifier)
                                        && !(event.modifiers & Qt.AltModifier)
                                        && event.key === Qt.Key_V)) {
                                    handlePasteKey(event, composer.canPaste)
                                    return
                                }
                                if (event.key === Qt.Key_Escape && chat.dragActive) {
                                    chat.dragActive = false
                                    event.accepted = true
                                }
                            }
                            Keys.onReturnPressed: event => handleEnter(event, inputMethodComposing)
                            Keys.onEnterPressed: event => handleEnter(event, inputMethodComposing)
                        }
                    }

                    Item {
                        id: toolsRow
                        visible: !chat.recording
                        // Below 368 the drawing widens this row by 6 on each side.
                        readonly property bool widened: chat.width < 368 && !chat.narrow
                        Layout.leftMargin: widened ? -6 : 0
                        Layout.rightMargin: widened ? -6 : 0
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.minimumHeight: implicitHeight
                        Layout.preferredHeight: implicitHeight
                        readonly property real toolGap: chat.narrow ? 4 : (widened ? 3 : (chat.compact ? 5 : 8))
                        readonly property real micRoom: chat.canRecord ? micBtn.width + toolGap : 0
                        readonly property real maxModelW: Math.max(0, width - attachBtn.width - reviewModeBox.width - sendBtn.width - micRoom - 3 * toolGap)
                        implicitHeight: Math.max(26, attachBtn.implicitHeight, modelChip.implicitHeight, reviewModeBox.implicitHeight)

                        C.ToolButton {
                            id: attachBtn
                            objectName: "aiAttach"
                            x: 0
                            anchors.verticalCenter: parent.verticalCenter
                            focusPolicy: Qt.StrongFocus
                            activeFocusOnTab: enabled
                            enabled: chat.canAttach
                            opacity: 1
                            text: "＋"
                            Accessible.name: enabled ? "Thêm" : "Chưa thể thêm"
                            Accessible.role: Accessible.ButtonMenu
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
                            implicitWidth: Math.max(24, contentItem ? Math.ceil(contentItem.implicitWidth) : 0)
                            implicitHeight: Math.max(26, contentItem ? Math.ceil(contentItem.implicitHeight) : 0)
                            background: Rectangle {
                                radius: attachBtn.enabled ? 10 : Math.min(width, height) / 2
                                color: "transparent"
                                border.width: attachBtn.enabled ? (attachBtn.visualFocus ? 2 : 0) : 1
                                border.color: attachBtn.enabled ? theme.accent : theme.line
                            }
                            contentItem: C.Label {
                                text: attachBtn.text
                                textFormat: Text.PlainText
                                font: attachBtn.font
                                color: !attachBtn.enabled ? theme.sub : (attachMenu.opened ? theme.accent : theme.fg)
                                opacity: 1
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            Keys.onReturnPressed: if (enabled) clicked()
                            Keys.onEnterPressed: if (enabled) clicked()
                            Keys.onDownPressed: if (enabled && !attachMenu.opened) { chat.closeMention(false); chat.closeModelMenu(false); attachMenu.open() }
                            onClicked: { chat.closeMention(false); chat.closeModelMenu(false); attachMenu.opened ? attachMenu.close() : attachMenu.open() }
                        }

                        C.ToolButton {
                            id: modelChip
                            objectName: "aiModelChip"
                            readonly property real chipGap: chat.hideModelSpark ? 2 : 4
                            readonly property color chipColor: chat.modelLocked ? theme.sub : (modelMenu.opened ? theme.accent : theme.fg)
                            readonly property real leadW: chat.modelLocked ? 14 : (!chat.hideModelSpark ? Math.ceil(modelSparkLabel.implicitWidth) : 0)
                            readonly property real leadGap: leadW > 0 ? chipGap : 0
                            readonly property real effortW: chat.chipEffortText.length > 0 ? Math.ceil(modelEffortLabel.implicitWidth) : 0
                            readonly property real caretW: Math.ceil(modelCaretLabel.implicitWidth)
                            // 40 px of the name shows about four letters, enough to tell the model.
                            readonly property real nameMinW: Math.min(Math.ceil(modelNameLabel.implicitWidth), 40)
                            // The effort goes first when the chip cannot keep that much of the name.
                            readonly property bool effortFits: leadW + leadGap + nameMinW + effortW + chipGap + caretW <= toolsRow.maxModelW
                            readonly property real shownEffortW: effortFits ? effortW : 0
                            readonly property real nameMaxW: Math.max(0, width - leadW - leadGap - shownEffortW - chipGap - caretW)
                            x: attachBtn.x + attachBtn.width + toolsRow.toolGap
                            anchors.verticalCenter: parent.verticalCenter
                            height: 26
                            implicitHeight: 26
                            implicitWidth: leadW + leadGap + Math.ceil(modelNameLabel.implicitWidth) + shownEffortW + chipGap + caretW
                            width: Math.min(implicitWidth, toolsRow.maxModelW)
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            topInset: 0
                            bottomInset: 0
                            // The focus ring stays clear of the lock and the arrow.
                            leftInset: -5
                            rightInset: -5
                            opacity: 1
                            enabled: chat.modelInteractive
                            focusPolicy: chat.modelInteractive ? Qt.StrongFocus : Qt.NoFocus
                            activeFocusOnTab: chat.modelInteractive
                            Accessible.name: chat.chipAccessibleName
                            Accessible.role: chat.modelLocked ? Accessible.Button : Accessible.ButtonMenu
                            font.family: "Noto Sans Symbols 2"
                            font.pixelSize: 13
                            baselineOffset: modelChipContent.y + modelNameLabel.y + modelNameLabel.baselineOffset
                            background: Rectangle {
                                radius: 10
                                color: "transparent"
                                border.width: modelChip.activeFocus ? 2 : 0
                                border.color: theme.accent
                            }
                            contentItem: Item {
                                id: modelChipContent
                                readonly property real lineH: Math.ceil(13 * 1.5)
                                readonly property real lineY: Math.floor((height - lineH) / 2)

                                AiGlyph {
                                    objectName: "aiModelLock"
                                    visible: chat.modelLocked
                                    x: 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 14
                                    height: 14
                                    name: "lock"
                                    color: theme.sub
                                }

                                Text {
                                    id: modelSparkLabel
                                    objectName: "aiModelSpark"
                                    visible: !chat.modelLocked && !chat.hideModelSpark
                                    x: 0
                                    y: modelChipContent.lineY
                                    height: modelChipContent.lineH
                                    text: "✦"
                                    textFormat: Text.PlainText
                                    font.family: "Noto Sans Symbols 2"
                                    font.pixelSize: 13
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: 13 * 1.5
                                    verticalAlignment: Text.AlignTop
                                    color: modelChip.chipColor
                                    Accessible.ignored: true
                                }

                                Text {
                                    id: modelNameLabel
                                    objectName: "aiModelName"
                                    x: modelChip.leadW + modelChip.leadGap
                                    y: modelChipContent.lineY
                                    width: Math.min(Math.ceil(implicitWidth), modelChip.nameMaxW)
                                    height: modelChipContent.lineH
                                    text: chat.chipModelText
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                    font.pixelSize: 13
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: 13 * 1.5
                                    verticalAlignment: Text.AlignTop
                                    color: modelChip.chipColor
                                }

                                Text {
                                    id: modelEffortLabel
                                    objectName: "aiModelEffort"
                                    visible: chat.chipEffortText.length > 0 && modelChip.effortFits
                                    x: modelNameLabel.x + Math.min(modelNameLabel.width, Math.ceil(modelNameLabel.contentWidth))
                                    y: modelChipContent.lineY
                                    height: modelChipContent.lineH
                                    text: chat.chipEffortText.length > 0 ? (" · " + chat.chipEffortText) : ""
                                    textFormat: Text.PlainText
                                    maximumLineCount: 1
                                    font.pixelSize: 13
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: 13 * 1.5
                                    verticalAlignment: Text.AlignTop
                                    color: modelChip.chipColor
                                }

                                Text {
                                    id: modelCaretLabel
                                    objectName: "aiModelCaret"
                                    x: modelEffortLabel.x + modelChip.shownEffortW + modelChip.chipGap
                                    y: modelChipContent.lineY
                                    height: modelChipContent.lineH
                                    text: "▾"
                                    textFormat: Text.PlainText
                                    font.family: "Noto Sans Symbols 2"
                                    font.pixelSize: 13
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: 13 * 1.5
                                    verticalAlignment: Text.AlignTop
                                    color: modelChip.chipColor
                                    Accessible.ignored: true
                                }
                            }
                            Keys.onReturnPressed: event => {
                                event.accepted = true
                                chat.activateModelChip()
                            }
                            Keys.onEnterPressed: event => {
                                event.accepted = true
                                chat.activateModelChip()
                            }
                            Keys.onSpacePressed: event => {
                                event.accepted = true
                                chat.activateModelChip()
                            }
                            Keys.onDownPressed: event => {
                                if (event.modifiers & Qt.AltModifier) {
                                    event.accepted = true
                                    chat.activateModelChip()
                                }
                            }
                            onClicked: chat.activateModelChip()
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

                        T.Button {
                            id: micBtn
                            objectName: "aiMic"
                            visible: chat.canRecord
                            x: sendBtn.x - toolsRow.toolGap - width
                            anchors.verticalCenter: parent.verticalCenter
                            width: chat.canRecord ? 24 : 0
                            height: 26
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            enabled: chat.micUsable
                            focusPolicy: Qt.StrongFocus
                            activeFocusOnTab: enabled && visible
                            Accessible.name: {
                                if (enabled)
                                    return "Ghi âm"
                                if (chat.phase === "choose")
                                    return "Cần chọn mô hình trước khi ghi âm"
                                if (chat.phase === "streaming" || chat.turnInFlight)
                                    return "Không thể ghi âm khi đang trả lời"
                                return chat.stagedCount >= 5 ? "Không thể ghi âm khi đã đủ 5 mục" : "Ghi âm"
                            }
                            background: Rectangle {
                                radius: micBtn.enabled ? 10 : Math.min(width, height) / 2
                                color: "transparent"
                                border.width: micBtn.enabled ? (micBtn.visualFocus ? 2 : 0) : 1
                                border.color: micBtn.enabled ? theme.accent : theme.line
                            }
                            contentItem: Item {
                                AiGlyph {
                                    anchors.centerIn: parent
                                    width: 18
                                    height: 18
                                    name: "mic"
                                    color: micBtn.enabled ? theme.fg : theme.sub
                                }
                            }
                            property var pressKey: function (event) {
                                if (!event.isAutoRepeat)
                                    clicked()
                            }
                            Keys.onReturnPressed: event => pressKey(event)
                            Keys.onEnterPressed: event => pressKey(event)
                            onClicked: chat.startRecording()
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
                                || (!chat.sendBlockedByPending && !chat.morePending && !chat.recordingActive && chat.phase === "ready"
                                    && (composer.text.trim().length > 0 || chat.stagedCount > 0))
                            background: Rectangle {
                                radius: 13
                                color: sendBtn.enabled ? theme.accent : theme.card
                                border.width: !sendBtn.enabled ? 1 : (sendBtn.visualFocus ? 2 : 0)
                                border.color: sendBtn.enabled ? theme.fg : theme.line
                            }
                            contentItem: Item {
                                C.Label {
                                    anchors.centerIn: parent
                                    visible: chat.phase !== "streaming"
                                    text: "↑"
                                    textFormat: Text.PlainText
                                    font.pixelSize: 13
                                    font.bold: true
                                    color: sendBtn.enabled ? theme.accentText : theme.sub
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
                                    color: sendBtn.enabled ? theme.accentText : theme.sub
                                }
                            }
                            Keys.onReturnPressed: if (enabled) clicked()
                            Keys.onEnterPressed: if (enabled) clicked()
                            onClicked: chat.phase === "streaming" ? chat.requestStop() : chat.submit()
                        }
                    }

                    AiRecorder {
                        id: recorder
                        visible: chat.recording
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.minimumHeight: toolsRow.implicitHeight
                        Layout.preferredHeight: toolsRow.implicitHeight
                        theme: chat.theme
                        seconds: chat.recordSeconds
                        level: chat.recordLevel
                        gap: chat.compact ? 5 : 8
                        onCancelRequested: chat.endRecording("rec-cancel")
                        onDoneRequested: chat.endRecording("rec-stop")
                    }
                }

                // The second click of a double click must not land on the other row.
                // It only swallows: keys pass, and nothing looks disabled.
                MouseArea {
                    objectName: "aiSwapGuard"
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: composerInner.bottom
                    height: toolsRow.implicitHeight
                    z: 1
                    enabled: swapGuardTimer.running
                    acceptedButtons: Qt.AllButtons

                    Timer {
                        id: swapGuardTimer
                        interval: Qt.styleHints.mouseDoubleClickInterval
                    }
                }
            }
        }
    }
}
