import QtQuick
import QtQuick.Controls as C
import QtQuick.Dialogs as Dialogs
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Templates as T

import org.kde.kirigami as Kirigami
import org.kde.kquickcontrolsaddons as KAddons
import org.kde.plasma.workspace.dbus as DBus
import "AiBus.js" as Bus
import "AiDraft.js" as AiDraft
import "AiExport.js" as AiExport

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
    readonly property int maxTurnBytes: 4096
    property bool pending: false
    property string phase: "offline"
    property string note: ""
    property int used: 0
    readonly property int trialLimit: 5
    property string modelName: "Gemini"
    // The broker starts the CLI when it is needed and counts no messages.
    property bool lazy: false
    // Whether anything answers to the broker's name on the bus.
    property bool serviceOwned: serviceWatcher.registered
    property bool unlimited: false
    // A reply has said that messages are counted.
    property bool counted: false
    property bool starting: false
    // The helper of the owner's desktop: it can be disconnected, has words for
    // what keeps it from working, and is told when the tab is seen.
    property bool desktop: false
    // Hide the simulated review selector on desktop and before a non-desktop reply arrives.
    readonly property bool hideReviewMode: desktop || (transportEnabled && phase === "offline")
    property string trouble: ""
    property string troubleSays: ""
    property string troubleVersion: ""
    // The CLI still has something of a deleted conversation, or the helper is
    // removing it just now.
    property bool unclean: false
    property bool cleaning: false
    property int uncleanPollMs: 30000 // a later try may have worked
    readonly property string uncleanText: "Bản sao của agy chưa xóa hết. Ngắt kết nối sẽ xóa toàn bộ."
    // How to finish signing in, as whoever runs the sign-in puts it.
    property string loginHint: ""
    // That broker went while the page was up. Only an action of the user asks for
    // another one: a call would start it.
    property bool helperGone: false
    property real warmedAt: 0
    readonly property string offNotice: "Island AI đang tắt."
    readonly property string noAudioText: "Gemini này không nhận ghi âm."
    // The next reply comes from another broker than the page does. It is taken as
    // a first one, and closes nothing the user has opened meanwhile.
    property bool anew: false
    // Where the reader was when the conversation had to be read again.
    property var keptPlace: null
    property bool autoDemo: false

    property bool readyFlag: false
    property bool disposed: false
    readonly property bool transportActive: readyFlag && transportEnabled
    readonly property bool isShown: visible && Window.window !== null && Window.window.visible
    property bool wasShown: false
    // The tab was shown and no page has said yet whether to look for a microphone.
    property bool recCheckOwed: false
    property string cursor: "0:0"
    property bool brokerConnected: false
    property int viewNo: 0
    property string viewedChat: ""
    property string shownDraftKey: "new"
    property string composerDraftKey: "new"
    property string pendingNewTurnKey: ""
    property bool turnUnsettled: false
    // The helper that had the unsettled turn is gone, and whether the
    // conversation in view is the one whose page will tell what became of it.
    property bool turnLost: false
    property bool lostHere: false
    // The number of the last message in the page when Send was pressed.
    property real askedBefore: 0
    property bool shareAccepted: false
    // Optimistic state of a submitted message before the broker's user block replaces it.
    property var sendingTurn: null
    readonly property bool showingSendingTurn: sendingTurn !== null
        && (sendingTurn.chat.length > 0
            ? sendingTurn.chat === viewedChat
            : viewedChat.length === 0 && (sendingTurn.view === 0 || viewNo === 0 || sendingTurn.view === viewNo))
    // Text held by an unsettled lost or question turn when not back in the composer.
    property string heldTurnBody: ""
    readonly property bool showingHeldTurn: heldTurnBody.length > 0
        && phase !== "offline" && phase !== "disconnected" && phase !== "closed" && phase !== "login"
    // Editing a sent message: helper owns CanEdit/Editing/aside files; AiDraft owns aside text.
    property bool editPollOk: false
    property bool legacyPoll: false
    property bool hydratedByLegacy: false
    property bool serverCanEdit: false
    property bool serverCanQueue: false
    property string turnTokenId: ""
    property bool queueHeld: false
    property var queuedView: []
    property var inFlightQueue: null
    property bool queueSendPending: false
    property var queueDroppingTokens: []
    property int editingMessage: 0
    property bool editingFiles: false
    // Message and chat whose edit text is currently loaded into this tab's composer.
    property int editLoadedMessage: 0
    property string editLoadedChat: ""
    // Refused auto-sync { view, chat, message }: do not repeat until CanEdit turns true again.
    property var editSyncFailed: null
    // Another copy ended the edit while this tab was composing: reload draft once IME ends.
    property bool editEndReloadPending: false
    // Typed into a stale edit while an IME was composing: join once composing ends.
    property bool staleEditPending: false
    property bool editQueued: false
    property bool editFocusPending: false
    property bool editCancelFocus: false
    property bool editSyncPending: false
    readonly property bool editingActive: editingMessage > 0
    readonly property bool editSynced: editingMessage > 0 && editLoadedMessage === editingMessage && editLoadedChat === viewedChat
    readonly property bool editUnsynced: editingMessage > 0 && !editSynced
    readonly property bool editingStripVisible: editingActive && phase !== "offline"
        && !editQueued && !isEditRequest(inFlightRequest) && !editSyncPending
        && !shareNoticeOpen && !showingSendingTurn && !turnInFlight && !openingTurn
    property bool editStripHadFocus: false
    property bool scopeBarHadFocus: false
    // Captured edit-resend intent while cancelling an active stream in this chat.
    // { view, chat, run, message, text, itemIdsKey, turnToken, stopId }
    property var pendingEditResend: null
    readonly property bool editResendEnabled: dockActive && editSynced && !editUnsynced
        && pendingEditResend === null
        && !troubleLocks && !chatReadOnly && !waitingElsewhere && !recordingActive
        && (chatAccess === "" || chatAccess === "open")
        && (!morePending || phase === "streaming") && !shareNoticeOpen && !sendBlockedByPending && !turnHolds
        && !switchQueued && !editQueued && hasComposerContent
        && (phase === "ready" || phase === "streaming")
    readonly property bool showDesktopStopText: desktop && aiComposer.visible && !narrow
        && phase === "streaming" && !waitingElsewhere && !recordingActive
    // Escape held down to cancel an edit must not let key repeats close the Island.
    property bool editEscapeHeld: false
    property var handleEscapeKey: function (event) {
        if (chat.editEscapeHeld && event.isAutoRepeat) {
            event.accepted = true
            return
        }
        chat.editEscapeHeld = false
        event.accepted = false
    }
    property var handleEscapeRelease: function (event) {
        if (event.key === Qt.Key_Escape && !event.isAutoRepeat)
            chat.editEscapeHeld = false
        event.accepted = false
    }
    Keys.onEscapePressed: event => chat.handleEscapeKey(event)
    Keys.onReleased: event => chat.handleEscapeRelease(event)
    property bool switchQueued: false
    property string chatTitle: ""
    property string liveChat: ""
    property string chatAccess: ""
    property int chatRev: 0
    // The broker run of the latest view. A deletion names that of the list it was asked of.
    property string chatRun: ""
    // A refused deletion that the next page has still to show.
    property bool refusalUnsaid: false
    readonly property string actionRefusedText: "Chưa thực hiện được. Hãy thử lại."
    property string turnState: ""
    property string refusedReason: ""
    property bool historyOpen: false
    property int historyCallToken: 0
    property int copyCallToken: 0
    // The answer whose copy the page is still waiting to hear about.
    property int copyMessage: 0
    readonly property string copyFailedText: "Không sao chép được."
    // The longest text the history store reads back.
    readonly property int maxCopyBytes: 512 << 10
    readonly property bool dockActive: isShown && !historyOpen && !shareNoticeOpen
    readonly property alias historyPage: historyLoader.item
    // After a sign-out that did not finish the broker refuses both, in a state "failed".
    readonly property bool chatsAllowed: phase !== "offline" && phase !== "login" && phase !== "closed"
        && phase !== "disconnected" && panel.lastErrorNotice !== signOutUnfinishedText
    readonly property bool historyAllowed: transportActive && brokerConnected && chatsAllowed && note !== protocolErrorNote
        && inFlightRequest !== "logout" && requestQueue.indexOf("logout") === -1
    onHistoryAllowedChanged: {
        if (historyAllowed)
            return
        // A reload of the tab also passes here, with nothing left to clear.
        if (!disposed)
            exporter.clear()
        dropCopy()
        if (historyOpen)
            closeHistory(false)
    }
    readonly property bool showingChatTitle: viewedChat.length > 0 && chatTitle.length > 0
    readonly property bool chatReadOnly: chatAccess === "ended" || chatAccess === "damaged" || chatAccess === "failed"
    // "failed" after an unreadable reply is the page's own: the next good one undoes it.
    property bool invalidReply: false
    readonly property bool sessionFailed: phase === "failed" && !invalidReply
    readonly property bool editEnding: inFlightRequest === "edit-end" || requestQueue.indexOf("edit-end") !== -1
    readonly property bool composerLocked: chatReadOnly || phase === "limit" || phase === "interrupted" || sessionFailed
        || phase === "disconnected"
    // Block typing into an edit that is being discarded without showing "Chỉ đọc".
    readonly property bool composerReadOnly: composerLocked || editEnding
    // Nothing can change the model or the review mode here.
    readonly property bool sessionStopped: phase === "limit" || phase === "failed" || phase === "interrupted"
        || phase === "disconnected"
    onComposerReadOnlyChanged: {
        const keepCursor = composer.cursorPosition
        const prevUpdating = updatingAccess
        updatingAccess = true
        composer.readOnly = composerReadOnly
        // Qt's TextEdit moves the cursor to the end when readOnly toggles.
        composer.cursorPosition = Math.min(keepCursor, composer.text.length)
        updatingAccess = prevUpdating
    }
    readonly property bool liveTurnActive: phase === "connecting" || phase === "streaming"
    readonly property bool openingTurn: phase === "connecting" && turnState === "opening"
    property bool stripHadFocus: false
    property int prevStripActions: 0
    // A new waiting conversation has no ID yet (Live == ""), so its token key identifies it.
    readonly property bool waitingElsewhere: {
        if (!liveTurnActive)
            return false
        if (liveChat.length > 0)
            return liveChat !== viewedChat
        if (phase !== "connecting" || turnState !== "opening")
            return false
        if (viewedChat.length > 0)
            return true
        return pendingNewTurnKey.length > 0 && pendingNewTurnKey !== shownDraftKey
    }
    readonly property var waitingStripSpec: {
        if (!waitingElsewhere)
            return null
        const acts = []
        if (liveChat.length > 0)
            acts.push({ text: "Quay lại", run: () => chat.openChat(chat.liveChat) })
        acts.push({ text: "Dừng", danger: true, run: () => chat.requestStop() })
        return { kind: "info", text: "Gemini đang trả lời ở cuộc khác", actions: acts }
    }
    readonly property string limitText: "Đã dùng hết " + trialLimit + "/" + trialLimit + " lượt. Bạn vẫn đọc được lịch sử."
    readonly property string failedText: "Phiên Gemini đã dừng. Đóng và mở lại bản dùng thử để hỏi tiếp."
    // The broker's notice after a sign-out that did not finish. It asks for another
    // press on "Đăng xuất", which "Đóng và mở lại" under it would contradict.
    readonly property string signOutUnfinishedText: "Chưa khóa được lịch sử nên chưa đăng xuất xong. Hãy bấm Đăng xuất lại."
    readonly property string interruptedText: "Phiên bị ngắt. Bắt đầu cuộc mới để hỏi tiếp."
    // The broker's last notice carries the button it asks for: "Đăng xuất" where the menu has
    // it too, or a new conversation while the session is interrupted.
    readonly property var noticeActions: panel.lastErrorNotice === signOutUnfinishedText
            && phase !== "offline" && phase !== "closed"
        ? [{ text: "Đăng xuất", danger: true, run: () => chat.askSignOutFromNotice() }]
        : phase !== "interrupted" ? []
        : [{ text: "Bắt đầu cuộc mới", primary: true, run: () => { chat.newChat(true); chat.focusComposer() } }]
    // What keeps the desktop's helper from working: the words of a page, those of
    // a strip under a conversation, and the request of the button. null if nothing does.
    readonly property var troubleSpec: {
        const spec = (title, text, extra) => Object.assign(
            { title: title, text: text, kind: "warning", line: troubleSays || title,
              action: "Thử lại", button: "Thử lại", request: "retry" }, extra)
        if (phase === "disconnected")
            return trouble === "unfinished"
                ? spec("Chưa ngắt kết nối xong", "Chưa xóa được dữ liệu của Gemini trên máy.",
                       { action: "Xóa lại", request: "logout" })
                : spec("Đã ngắt kết nối", desktop
                       ? "Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi trong cuộc mới."
                       : "Cuộc trò chuyện vẫn còn trên máy. Kết nối lại để đọc và hỏi tiếp.",
                       { action: "Kết nối lại", request: "connect" })
        if (!desktop || phase !== "ready" && phase !== "stopped" && phase !== "connecting")
            return null
        const broken = { kind: "error" }
        const waits = { kind: "info", action: "", button: "", request: "" }
        switch (trouble) {
        case "sign-in": {
            // The helper says more than "nobody is signed in" when the window did not open.
            // Then "Thử lại": the window would not open a second time either.
            if (troubleSays.indexOf("Không mở được") === 0)
                return spec("Chưa đăng nhập agy", troubleSays)
            // The owner may have signed in by now: "Thử lại" beside it asks again.
            return spec("Chưa đăng nhập agy", "Đăng nhập một lần, dùng chung với terminal và IDE.",
                        { action: "Đăng nhập với Google", button: "Đăng nhập", request: "signin",
                          other: { action: "Thử lại", request: "retry" } })
        }
        case "signing-in":
            // The window may stay open; "Thử lại" asks the CLI meanwhile.
            return spec("Đang đăng nhập agy", "Đăng nhập trong cửa sổ vừa mở, xong thì đóng cửa sổ đó.",
                        { kind: "info", line: "Đang chờ đăng nhập trong cửa sổ vừa mở." })
        case "wallet":
            return phase === "connecting" || starting
                ? spec("Đang chờ mở khóa KWallet", "Nhập mật khẩu KWallet ở cửa sổ vừa hiện.",
                       Object.assign({ line: "Đang chờ mở khóa KWallet." }, waits))
                // The helper says something here only where no store is running. A computer
                // may have none at all, so signing in stays open beside "Thử lại".
                : spec("KWallet đang khóa hoặc chưa chạy",
                       "Gemini lấy phiên đăng nhập từ KWallet. Mở KWallet rồi thử lại.",
                       { line: "KWallet đang khóa hoặc chưa chạy.",
                         other: troubleSays ? { action: "Đăng nhập với Google",
                                                request: "signin" } : null })
        case "check":
            return spec("agy " + (troubleVersion ? troubleVersion + " " : "") + "chưa dùng được với Island",
                        "Chưa hỏi được Gemini. Bạn vẫn đọc được lịch sử.", broken)
        case "agy-missing":
            return spec("Chưa tìm thấy agy", "Cài agy rồi chạy lại scripts/setup-island-ai.sh.", broken)
        case "home":
            // Trying again does not make the folder safe: disconnecting removes it.
            return spec("Thư mục của Gemini không an toàn",
                        "Ngắt kết nối sẽ xóa thư mục này. Cuộc trò chuyện vẫn được giữ.",
                        { kind: "error", action: "Ngắt kết nối", button: "Ngắt kết nối", request: "signout" })
        case "ca":
            return spec("Thiếu chứng chỉ hệ thống",
                        "Không tìm thấy chứng chỉ của hệ thống nên chưa kết nối được với Google.", broken)
        case "timeout":
            return spec("Máy đang bận", "Chưa kiểm tra xong agy. Thử lại sau.")
        case "memory":
            return spec("Thiếu bộ nhớ", "Máy đang thiếu bộ nhớ, chưa mở được Gemini.")
        }
        return null
    }
    // Sending waits until the trouble is gone. A busy or short machine locks
    // nothing: the next message checks again.
    readonly property bool troubleLocks: trouble !== "" && trouble !== "timeout" && trouble !== "memory"
    // An empty conversation says it on the page, one with messages in a strip.
    readonly property bool troubleOnPage: troubleSpec !== null && panel.isEmptyState && panel.greets
    // Under a conversation or an empty page, and it blocks nothing.
    readonly property var uncleanSpec: !desktop || !unclean || phase === "disconnected" ? null
        : { kind: "warning", text: uncleanText, actions: [{ text: "Đóng", run: () => chat.enqueue("clean-close") }] }
    readonly property var stripSpec: {
        const startNew = [{ text: "Bắt đầu cuộc mới", primary: true, run: () => chat.newChat(true) }]
        // Only the interrupted session's button takes the place of one in the dock.
        const inNotice = phase === "interrupted" && panel.errorNoticeRow >= 0
        // The dock shows this one whether or not the conversation holds the broker's notice of it.
        const interrupted = { kind: "error", text: interruptedText, actions: noticeActions, docked: true }
        const held = inNotice && !pageOwed && panel.lastErrorNotice === interruptedText
        if (chatAccess === "damaged")
            return { kind: "warning", text: "Cuộc trò chuyện này bị hỏng một phần. Bạn vẫn đọc được phần còn lại.", actions: [] }
        if (phase === "limit")
            return { kind: "warning", text: limitText, actions: [] }
        const t = troubleSpec
        if (t && !chatReadOnly) {
            const acts = t.request ? [{ text: t.button, primary: true, run: () => chat.troubleAct(t.request) }] : []
            if (t.other)
                acts.push({ text: t.other.action, run: () => chat.troubleAct(t.other.request) })
            return troubleOnPage ? null : { kind: t.kind, text: t.line, actions: acts }
        }
        if (phase === "stopped")
            return { kind: "error", text: "Gemini đã dừng nhiều lần liên tiếp.",
                     actions: [{ text: "Thử lại", primary: true, run: () => chat.enqueue("retry") }] }
        // No new conversation can be sent from here.
        if (sessionFailed)
            return pageOwed || panel.lastErrorNotice === failedText || panel.lastErrorNotice === signOutUnfinishedText ? null
                : { kind: "error", text: failedText, actions: [] }
        if (chatAccess === "ended")
            return held ? interrupted : inNotice ? waitingStripSpec
                : { kind: "warning", text: "Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này.", actions: startNew }
        if (chatAccess === "failed" || refusedReason === "open")
            return { kind: "error", text: "Không tiếp tục được phiên này. Tin nhắn chưa được gửi và vẫn còn ở dưới.",
                     actions: inNotice ? [] : startNew }
        if (refusedReason === "history")
            return { kind: "error", text: "Không lưu được lịch sử. Tin nhắn chưa được gửi.", actions: [] }
        if (refusedReason === "full")
            return { kind: "error", text: "Lịch sử đã đầy 50 MB. Tải xuống hoặc xóa bớt cuộc cũ rồi gửi lại.", actions: [] }
        if (refusedReason === "start")
            return { kind: "warning", text: "Chưa mở được Gemini. Tin nhắn chưa được gửi và vẫn còn ở dưới.", actions: [] }
        if (refusedReason === "audio")
            return { kind: "warning", text: noAudioText + " Tin nhắn chưa được gửi và vẫn còn ở dưới.", actions: [] }
        if (refusedReason === "worker" && !inNotice)
            return { kind: "warning", text: "Phiên cũ đã kết thúc. Bạn vẫn đọc được cuộc trò chuyện này.", actions: startNew }
        if (phase === "interrupted" && !pageOwed && (panel.errorNoticeRow < 0 || held))
            return interrupted
        return waitingStripSpec || uncleanSpec
    }
    property bool morePending: false
    property bool hasHydrated: false
    // The page is not read to its end: a change of View emptied it (opening a
    // conversation brings no page), or the last poll said there is more.
    property bool pageOwed: false
    // A change overtook a poll: what that one was to read is still to be read.
    property bool pollOwed: false
    // The callSerial of the answer that gave the model list, or of when the list
    // was given up: an older answer does not set it.
    property int catalogSerial: 0
    readonly property string stopCommand: smoke ? "stop" : "cancel"
    readonly property int maxQueueSize: 8
    property var requestQueue: []
    // Every request in the queue changes state: polls are never queued.
    readonly property int queuedCount: requestQueue.length
    property string inFlightRequest: ""
    property bool draftReady: false
    property alias composerInput: composerWord.input
    property alias commitInput: composerWord.commitInput
    readonly property alias composing: composerWord.composing
    property alias preedit: composerWord.preedit
    // What Send was pressed on: a picture of the screen, or "stop".
    property string pressedOn: ""
    property alias sendWanted: composerWord.wantedPicture
    property string hiddenEcho: ""
    onChatAccessChanged: {
        sendWanted = ""
        if (chatAccess !== "" && chatAccess !== "open")
            disarmEditResend()
    }
    onViewedChatChanged: disarmEditResend()
    onViewNoChanged: disarmEditResend()
    onEditingMessageChanged: if (pendingEditResend && editingMessage !== pendingEditResend.message) disarmEditResend()
    onEditLoadedMessageChanged: if (pendingEditResend && editLoadedMessage !== pendingEditResend.message) disarmEditResend()
    onEditLoadedChatChanged: if (pendingEditResend && editLoadedChat !== pendingEditResend.chat) disarmEditResend()
    onComposingChanged: if (composing) disarmEditResend()
    onDockActiveChanged: if (!dockActive) disarmEditResend()
    onQueuedViewChanged: if (queuedView.length > 0) disarmEditResend("Có tin đang chờ nên chưa tự gửi bản sửa.")
    onQueueHeldChanged: if (queueHeld) disarmEditResend("Có tin đang chờ nên chưa tự gửi bản sửa.")
    onWaitingElsewhereChanged: if (waitingElsewhere) disarmEditResend()
    onTroubleLocksChanged: if (troubleLocks) disarmEditResend()
    onRecordingActiveChanged: if (recordingActive) disarmEditResend()
    onTurnUnsettledChanged: if (turnUnsettled) disarmEditResend()

    AiWordCommit {
        id: composerWord
        editor: composer
        ready: chat.draftReady && !chat.disposed
        allowAction: chat.dockActive
        screenPicture: chat.screenPicture
        onSettled: chat.finishComposition()
        onFallingBack: (before, at, word) => {
            if (!chat.isShown)
                chat.hiddenEcho = before.slice(0, at) + word + word + before.slice(at)
        }
        onFailed: chat.showDockNotice(["Chưa thể kết thúc nhập chữ. Hãy bấm vào ô nhập rồi thử lại."], false)
    }

    function finishComposition() {
        const wasSent = AiDraft.sent !== null
        if (staleEditPending)
            storeStaleEdit(currentDraftKey(), composer.text, composer.cursorPosition, currentDraftKey() === shownDraftKey)
        const res = AiDraft.applyFinishComposing()
        chat.syncDraftState()
        if (res.loadComposer)
            chat.loadDraft(res.composerKey)
        if (!helperGone && brokerConnected && hasHydrated && !morePending) {
            if (turnLost && lostHere)
                settleLostTurn()
            settleOrphanQueued()
        }
        if (!helperGone && brokerConnected && viewedChat.length > 0) {
            if (editingMessage > 0 && !editSynced) {
                const saved = AiDraft.aside[viewedChat]
                if (saved && saved.message === editingMessage)
                    adoptSyncedEdit(editingMessage)
                else if (canTryEditSync(editingMessage))
                    syncEditAfterReload(editingMessage)
            } else if (wasSent && editingMessage === 0 && !AiDraft.sent && !AiDraft.waiting[viewedChat] && AiDraft.aside[viewedChat]) {
                showDraft(AiDraft.applyEndEdit(viewedChat, true, false))
                editLoadedMessage = 0
                editLoadedChat = ""
                editEndReloadPending = false
            } else if (editingMessage === 0 && editEndReloadPending) {
                editEndReloadPending = false
                loadDraft(currentDraftKey())
            }
        }
    }

    function showDraft(res) {
        chat.syncDraftState()
        if (res.loadComposer)
            chat.loadDraft(res.composerKey)
    }
    property bool updatingAccess: false
    property bool stopQueued: false
    property int stopSeq: 0
    property int activeStopId: 0
    property int callSerial: 0
    property bool turnQueued: false
    property var inFlightTurn: null
    property var pendingShareTurn: null
    // The turn that may no longer ask to send its files: a sign-out was asked after its Send.
    property string revokedToken: ""
    property string shareNoticeMode: ""
    readonly property bool shareNoticeOpen: shareNoticeMode.length > 0
    // Decided as the sign-out question opens: new words would move its buttons.
    property bool signOutOffersDelete: false
    // It was asked by the button under the notice, not by the menu.
    property bool signOutFromNotice: false
    // Or the button of a trouble, on the page or in its strip.
    property bool signOutFromTrouble: false
    // Another draft than the one on screen has files, which a disconnect removes.
    property bool filesElsewhere: false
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
    readonly property bool micUsable: dockActive && !chatReadOnly && canRecord && phase === "ready" && stagedCount < 5
        && !sendBlockedByPending && queuedCount === 0 && !recordingActive
    readonly property bool hasModelList: Array.isArray(modelList) && modelList.length > 0
    readonly property bool modelLocked: hasModelList && !chatReadOnly && (phase === "streaming" || phase === "connecting" || phase === "limit")
    readonly property bool modelCanOpen: !chatReadOnly && hasModelList && !recordingActive && (phase === "ready" || phase === "choose")
    // No CLI has said yet which models there are: pressing the chip asks for one.
    readonly property bool modelCanLoad: lazy && !hasModelList && !chatReadOnly && phase === "ready"
    readonly property bool modelInteractive: modelCanOpen || modelLocked || modelCanLoad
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
    readonly property string chipFullModelText: {
        if (phase === "choose")
            return "Chọn mô hình"
        if (!hasModelList || !currentModelChoice)
            return modelName
        return String(currentModelChoice.Name)
    }
    readonly property string chipModelText: {
        if (phase === "choose" || !hasModelList || !currentModelChoice)
            return chipFullModelText
        return shortModelName(chipFullModelText)
    }
    readonly property string chipEffortText: {
        if (phase === "choose")
            return ""
        if (!hasModelList)
            return "Medium"
        return currentEffortChoice ? String(currentEffortChoice.Name) : ""
    }
    readonly property string chipTooltipText: chipFullModelText + (chipEffortText.length > 0 ? (" · " + chipEffortText) : "")
    readonly property string modelLockReason: {
        if (phase === "streaming")
            return "Chờ Gemini trả lời xong để đổi mô hình."
        if (phase === "connecting")
            return "Đang kết nối, chờ xong để đổi mô hình."
        if (phase === "limit")
            return "Đã đủ " + trialLimit + " lượt, không thể đổi mô hình."
        return ""
    }
    readonly property bool chipLocked: modelLocked || chatReadOnly || phase === "connecting" || sessionStopped
    // The model stays in the name; why it cannot change is the description.
    readonly property string chipAccessibleName: phase === "choose" ? "Chọn mô hình"
        : chipLocked ? chipTooltipText + ", đã khóa" : chipTooltipText
    property bool dragActive: false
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
    readonly property var claimedItemIds: {
        const ids = []
        const seen = ({})
        const add = list => {
            if (!Array.isArray(list))
                return
            for (let i = 0; i < list.length; ++i) {
                const id = String(list[i])
                if (id && !seen[id]) {
                    seen[id] = true
                    ids.push(id)
                }
            }
        }
        if (sendingTurn && !sendingTurn.taken)
            add(sendingTurn.itemIds)
        else if (turnUnsettled && AiDraft.sent && AiDraft.sent.state === "opening")
            add(AiDraft.sent.itemIds)
        if (inFlightQueue)
            add(inFlightQueue.Items)
        for (let i = 0; i < requestQueue.length; ++i) {
            const r = requestQueue[i]
            if (isQueueRequest(r)) {
                const q = readQueueReq(r)
                if (q)
                    add(q.Items)
            } else if (isTurnRequest(r)) {
                const t = readTurn(r)
                if (t)
                    add(t.Items)
            }
        }
        return ids
    }
    readonly property int queueableStagedCount: {
        if (stagedCount === 0)
            return 0
        if (claimedItemIds.length === 0)
            return stagedCount
        let n = 0
        for (let i = 0; i < itemsModel.count; ++i) {
            if (claimedItemIds.indexOf(itemsModel.get(i).itemId) === -1)
                ++n
        }
        return n
    }
    readonly property bool liveHereForQueue: !waitingElsewhere && (
        phase === "streaming"
        || openingTurn
        || (turnInFlight && sendingTurn !== null && !editingActive)
    )
    readonly property string queueAfterToken: {
        if (!liveHereForQueue)
            return ""
        if (turnTokenId.length > 0 && (phase === "streaming" || openingTurn))
            return turnTokenId
        if (sendingTurn && sendingTurn.token)
            return String(sendingTurn.token)
        if (inFlightTurn && inFlightTurn.Token)
            return String(inFlightTurn.Token)
        return turnTokenId
    }
    readonly property bool canQueueMode: serverCanQueue && dockActive && !troubleLocks && !chatReadOnly
        && !waitingElsewhere && (chatAccess === "" || chatAccess === "open") && !recordingActive
        && !editingActive && !editQueued && !editUnsynced && !switchQueued
        && liveHereForQueue && queueAfterToken.length > 0
    readonly property bool queueBlockedByPending: pending && inFlightRequest.indexOf("poll:") !== 0
        && inFlightRequest !== "rec-check" && !isTurnRequest(inFlightRequest) && !isQueueRequest(inFlightRequest)
    readonly property bool hasComposerContent: composer.text.trim().length > 0
        || preedit.trim().length > 0
        || (liveHereForQueue ? queueableStagedCount > 0 : stagedCount > 0)
    readonly property bool canAttach: dockActive && !chatReadOnly && !recordingActive && (phase === "ready" || phase === "streaming")
    readonly property bool folderDialogOpen: folderDialogLoader.item !== null && folderDialogLoader.item.visible === true
    readonly property bool fileDialogOpen: (fileDialogLoader.item !== null && fileDialogLoader.item.visible === true)
        || folderDialogOpen || exporter.dialogOpen
    readonly property bool anyPopupOpen: mentionOpen || folderPopup.opened || modelMenu.opened
        || attachMenu.opened || attachMenu.visible
        || reviewModeBox.popup.opened || reviewModeBox.popup.visible
        || scopeBar.popupOpen
        || headerRow.settingsMenu.opened || headerRow.settingsMenu.visible
        || fileDialogOpen
    readonly property bool turnInFlight: isTurnRequest(inFlightRequest) || turnQueued
    readonly property bool sendBlockedByPending: (pending && inFlightRequest.indexOf("poll:") !== 0 && inFlightRequest !== "rec-check") || turnInFlight
    // One unsettled turn at a time, and none while the conversation is about to change.
    // A lost turn holds Send only while its page is being read.
    readonly property bool turnHolds: turnUnsettled && !(turnLost && (helperGone || !lostHere))
    readonly property bool sendLocked: sendBlockedByPending || turnHolds || switchQueued || editQueued || editUnsynced || pendingEditResend !== null
    // "Tiếp tục" goes like a typed message. It is not offered beside a draft or
    // files that wait to be sent.
    readonly property bool offersContinue: !editingActive && conversationTakes() && stagedCount === 0
        && composer.text.trim().length === 0 && preedit.trim().length === 0

    // Whether this conversation takes a message at all, and whether it takes it
    // now. Functions: a key handler must not read a value that is about to change.
    function conversationTakes() {
        return dockActive && phase === "ready" && !troubleLocks && !chatReadOnly && !waitingElsewhere
            && (chatAccess === "" || chatAccess === "open") && !recordingActive
    }
    function maySend() {
        return transportActive && conversationTakes() && !morePending && !sendLocked && !composing && pendingEditResend === null
    }
    function mayQueue() {
        return transportActive && canQueueMode && !morePending && !shareNoticeOpen
            && !queueBlockedByPending && !composing && requestQueue.length < maxQueueSize
    }

    signal foldersRequested()
    onFoldersRequested: openFolderPopup()

    readonly property var statusLabels: ({
        offline: "Đang tắt",
        disconnected: "Đã ngắt kết nối",
        idle: "Sẵn sàng",
        stopped: "Đã dừng",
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

    readonly property alias theme: aiTheme
    readonly property bool compact: width <= 400
    readonly property bool narrow: width <= 260

    // An unreadable reply stops the polls: asking again is the way out. A bool,
    // so that the menu keeps its rows while the note and the phase change.
    readonly property bool asksAgain: phase === "failed" && (invalidReply || note === protocolErrorNote)
    property AiMenuEntry statusEntry: AiMenuEntry {
        objectName: "aiStatusMenuItem"
        status: true
        enabled: false
        // No count where none is kept, nor before anything was counted or said to be.
        text: (!chat.unlimited && (chat.counted || chat.used > 0) ? chat.used + "/" + chat.trialLimit + "  ·  " : "")
            + (chat.statusLabels[chat.phase] || "")
    }
    property AiMenuEntry askAgainEntry: AiMenuEntry {
        objectName: "aiRetryMenuItem"
        text: "Thử lại"
        enabled: !chat.pending
        onTriggered: chat.pollNow()
    }
    // The menu's way back after a disconnect.
    readonly property bool offersConnect: phase === "disconnected" && trouble !== "unfinished"
    property AiMenuEntry sessionEntry: AiMenuEntry {
        objectName: chat.phase === "offline" ? "aiRetryMenuItem"
            : chat.offersConnect ? "aiConnectMenuItem" : "aiLogoutMenuItem"
        text: chat.phase === "offline" ? "Thử lại" : chat.offersConnect ? "Kết nối lại"
            : chat.desktop ? "Ngắt kết nối" : "Đăng xuất"
        enabled: chat.phase === "offline" ? !chat.pending : chat.phase !== "closed"
        onTriggered: {
            if (chat.phase === "offline") {
                if (!chat.pending)
                    chat.reconnect()
            } else if (chat.offersConnect)
                chat.enqueue("connect")
            else if (chat.phase !== "closed")
                chat.askSignOut(false)
        }
    }

    AiTheme {
        id: aiTheme
        dark: chat.palette.window.hslLightness < 0.5
        panelWidth: chat.width
    }

    function hasFailureBlock(list) {
        if (!Array.isArray(list))
            return false
        for (let i = 0; i < list.length; ++i) {
            const b = list[i]
            if (b && (b.Status === "interrupted" || (b.Role === "notice" && b.Kind === "error")))
                return true
        }
        return false
    }

    function acceptPage(p, isReplay) {
        if (p.State !== undefined) {
            // Raw "idle" means no running worker (e.g. failure), never a finished cancel.
            if (p.State !== "ready" && p.State !== "streaming")
                chat.disarmEditResend()
            chat.lazy = p.Lazy === true
            chat.unlimited = p.Unlimited === true
            chat.counted = p.Unlimited !== true
            chat.desktop = p.Desktop === true
            chat.trouble = p.Trouble || ""
            chat.troubleSays = p.Says || ""
            chat.troubleVersion = p.Version || ""
            chat.unclean = p.Unclean === true
            chat.cleaning = p.Cleaning === true
            chat.loginHint = p.Hint || ""
            chat.starting = p.Starting === true
            // The phase first, so that the composer is not locked in between.
            // With no CLI yet, "idle" takes what "ready" takes.
            chat.phase = p.State === "idle" ? "ready" : String(p.State)
            chat.invalidReply = false
        }
        const replay = Boolean(isReplay) || p.Reset === true
        if (chat.pendingEditResend !== null) {
            const lastBlock = Array.isArray(p.Blocks) && p.Blocks.length > 0 ? p.Blocks[p.Blocks.length - 1] : null
            if ((!replay && chat.hasFailureBlock(p.Blocks))
                    || (replay && lastBlock && (lastBlock.Status === "interrupted" || (lastBlock.Role === "notice" && lastBlock.Kind === "error")))
                    || (p.Tail && chat.hasFailureBlock(p.Tail.Blocks)))
                chat.disarmEditResend()
        }
        if (p.Used !== undefined)
            chat.used = Number(p.Used)
        if (p.Model !== undefined)
            chat.modelName = String(p.Model).replace("gemini-4-hydrogen", "Hydrogen").replace("-medium", "") || "Gemini"
        if (p.Models !== undefined)
            chat.modelList = cloneChoices(p.Models)
        if (p.Efforts !== undefined)
            chat.effortList = cloneChoices(p.Efforts)
        chat.modelNotice = p.ModelNotice !== undefined ? String(p.ModelNotice) : ""
        if (p.ShareAccepted !== undefined)
            chat.shareAccepted = p.ShareAccepted === true
        if (p.Items !== undefined && p.Items !== null)
            chat.syncItems(p.Items)
        chat.applyVoice(p)
        if (chat.phase === "choose" && chat.modelNotice === "failed") {
            const wasOpen = modelMenu.opened || modelMenu.visible
            closeModelMenu(wasOpen)
            if (!chat.modelFailedDismissed) {
                chat.showingModelFailed = true
                chat.showDockNotice([chat.modelFailedText()], false, "warn")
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
        panel.acceptPage(p, replay)
        if (p.Next === undefined)
            return
        chat.morePending = Boolean(p.More)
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
            } else if (notice === "audio") {
                chat.showDockNotice([chat.noAudioText + " Bỏ đoạn ghi rồi gửi."], false, "warn")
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
        if (!disposed && dockActive)
            composer.forceActiveFocus()
    }

    function focusRecorder() {
        if (!disposed && dockActive && recording && !recEndRequested)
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
        closeMenus(null)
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

    // The broker sends a changed model list once, so an overtaken poll still counts for it.
    function takeModelList(call, serial) {
        if (serial <= catalogSerial || call.isError)
            return
        const s = parseReply(call.value, true)
        if (!s || s.Models === undefined || s.Efforts === undefined)
            return
        catalogSerial = serial
        modelList = cloneChoices(s.Models)
        effortList = cloneChoices(s.Efforts)
    }

    function clearModelCatalog() {
        catalogSerial = callSerial
        modelList = []
        effortList = []
        modelNotice = ""
        requestedModelName = ""
        modelFailedDismissed = false
        showingModelFailed = false
    }

    function modelFailedText() {
        const name = requestedModelName
            || (currentModelChoice ? String(currentModelChoice.Name) : "")
            || "mô hình đã chọn"
        return "Không đổi được sang " + shortName(name) + ". Hãy chọn lại mô hình."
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

    // One menu at a time in the tab.
    function closeMenus(except) {
        if (except !== mentionPopup)
            closeMention(false)
        if (except !== folderPopup)
            closeFolderPopup(false)
        if (except !== modelMenu)
            closeModelMenu(false)
        if (except !== scopeBar.popupItem)
            scopeBar.closePopup()
        for (const menu of [headerRow.settingsMenu, attachMenu, reviewModeBox.popup]) {
            if (menu !== except && (menu.visible || menu.opened))
                menu.close()
        }
        if (historyLoader.item && except !== historyLoader.item.historyMenuItem && except !== historyLoader.item.rowMenuItem)
            historyLoader.item.closeMenus()
    }

    function openHistory() {
        if (disposed || !historyAllowed || !dockActive)
            return
        disarmEditResend()
        sendWanted = ""
        dropCopy()
        dragActive = false
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        closeMenus(null)
        historyOpen = true
        endRecording("rec-stop")
        if (historyLoader.item)
            historyLoader.item.focusSearch()
    }

    function closeHistory(restoreFocus) {
        const wasOpen = historyOpen
        historyCallToken += 1
        if (historyLoader.item)
            historyLoader.item.closeMenus()
        historyLoader.focus = false
        historyOpen = false
        if (wasOpen && !disposed)
            Qt.callLater(() => {
                if (!chat || chat.disposed || !chat.dockActive)
                    return
                // Where the history button is off, the settings hold the way on.
                const target = headerRow.historyButton.enabled ? headerRow.historyButton : headerRow.settingsButton
                if (restoreFocus) {
                    target.forceActiveFocus(Qt.ShortcutFocusReason)
                    return
                }
                const win = chat.Window.window
                const cur = win ? win.activeFocusItem : null
                if (chat.isAncestorOrSelf(cur) || cur === mainLayout || cur === historyLoader || !cur.visible)
                    target.forceActiveFocus(Qt.ShortcutFocusReason)
            })
    }

    function focusAfterHistoryClose() {
        if (disposed || !dockActive)
            return
        if (composerLocked)
            panel.focusTranscript()
        else
            composer.forceActiveFocus(Qt.TabFocusReason)
    }

    function answerHistory(serial, data, error) {
        if (serial && historyLoader.item && !disposed)
            historyLoader.item.reply(serial, data, error)
    }

    // List calls stay off the turn queue: read-only, single slot, answered once.
    function requestHistory(serial, verb) {
        const req = String(verb || "")
        if (disposed || !historyAllowed || !isShown || !historyOpen || !isHistoryList(req)) {
            answerHistory(serial, null, "unavailable")
            return false
        }
        const token = ++historyCallToken
        const exportsAsked = exporter.generation
        let settled = false
        function received(call) {
            try {
                if (settled || !chat || chat.disposed || token !== chat.historyCallToken)
                    return
                settled = true
                if (!chat.historyOpen || !chat.isShown)
                    return
                if (!chat.historyAllowed) {
                    chat.answerHistory(serial, null, "unavailable")
                    return
                }
                if (call.isError) {
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    chat.answerHistory(serial, null, errName || "error")
                    return
                }
                const list = chat.parseReply(call.value, false, true)
                if (list && exportsAsked === exporter.generation)
                    exporter.apply(list.Export)
                chat.answerHistory(serial, list, list ? "" : "malformed")
            } finally {
                if (call)
                    call.destroy()
            }
        }
        sessionBus.asyncCall(serviceCall(req), received, received)
        return true
    }

    // Reads the stored answer part by part, beside the queue: nothing waits for it.
    function copyFailed() {
        if (!disposed && isShown)
            showDockNotice([copyFailedText], false)
    }

    function copyAnswer(message) {
        dropCopy()
        if (dockNoticeLines.length === 1 && dockNoticeLines[0] === copyFailedText)
            clearDockNotice()
        if (disposed || !historyAllowed || !isShown || viewedChat.length === 0) {
            panel.copyDone(message, false)
            copyFailed()
            return
        }
        copyMessage = message
        copyPart({ token: copyCallToken, chat: viewedChat, message: message, offset: 0, text: "" })
    }

    function dropCopy() {
        copyCallToken += 1
        const message = copyMessage
        copyMessage = 0
        if (message > 0 && !disposed)
            panel.copyDone(message, false)
    }

    function copyPart(job) {
        let settled = false
        function received(call) {
            try {
                if (settled || !chat || chat.disposed || job.token !== chat.copyCallToken)
                    return
                settled = true
                const part = call.isError ? null : chat.parseAnswerPart(call.value, job.offset)
                if (part) {
                    job.text += part.Text
                    job.offset = part.Offset
                    if (part.More) {
                        chat.copyPart(job)
                        return
                    }
                }
                chat.copyMessage = 0
                // Only answers with text have the button, so an empty one is wrong too.
                const copied = part !== null && job.text.length > 0 && chat.writeClipboard(job.text)
                panel.copyDone(job.message, copied)
                if (!copied)
                    chat.copyFailed()
            } finally {
                if (call)
                    call.destroy()
            }
        }
        const ask = { Chat: job.chat, Message: job.message, Offset: job.offset }
        sessionBus.asyncCall(serviceCall("answer:" + JSON.stringify(ask)), received, received)
    }

    // null unless the part follows on from offset, which counts UTF-8 bytes.
    function parseAnswerPart(raw, offset) {
        let s
        let bytes
        try {
            s = JSON.parse(String(raw))
            if (!s || typeof s.Text !== "string" || typeof s.More !== "boolean")
                return null
            // Throws on half a surrogate pair.
            bytes = encodeURIComponent(s.Text).replace(/%../g, "x").length
        } catch (e) {
            return null
        }
        if (s.Offset !== offset + bytes || s.Offset > maxCopyBytes || (s.More && bytes === 0))
            return null
        return s
    }

    function writeClipboard(text) {
        clipboardLoader.active = true
        const board = clipboardLoader.item
        if (board)
            board.content = text
        clipboardLoader.active = false
        return board !== null
    }

    function rateAnswer(message, value) {
        if (disposed || !historyAllowed || viewedChat.length === 0
                || !enqueue("rate:" + JSON.stringify({ Chat: viewedChat, Message: message, Value: value })))
            panel.rateDone(message, false)
    }

    // Tells the page how a rating ended. Message numbers repeat in every conversation.
    function finishRate(req, ok) {
        if (disposed || !isRate(req))
            return
        const asked = JSON.parse(req.slice(5))
        if (asked.Chat !== viewedChat)
            return
        if (ok)
            panel.rateDone(asked.Message, true, asked.Value)
        else
            panel.rateDone(asked.Message, false)
    }

    function closeModelMenu(restoreFocus) {
        modelMenu.closeSilently()
        if (restoreFocus && !disposed && dockActive && modelInteractive)
            modelChip.forceActiveFocus(modelMenu.keyboard ? Qt.ShortcutFocusReason : Qt.OtherFocusReason)
    }

    function activateModelChip() {
        if (disposed || !dockActive)
            return
        closeMenus(modelMenu)
        if (modelLocked) {
            closeModelMenu(false)
            if (modelLockReason.length > 0)
                showDockNotice([modelLockReason], false, "lock")
            return
        }
        if (modelCanLoad) {
            enqueue("models")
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
        if (enqueue("model:" + String(value))) {
            requestedModelName = String(name)
            modelFailedDismissed = false
            showingModelFailed = false
            chat.refusedReason = ""
            clearDockNotice()
        }
    }

    function chooseEffort(value, name, isCurrent) {
        // After a failure the old model is still marked. Choosing it again must leave this state.
        if (!transportActive || !modelCanOpen || (isCurrent && phase !== "choose"))
            return
        if (enqueue("effort:" + String(value))) {
            const curName = currentModelChoice ? String(currentModelChoice.Name) : ""
            requestedModelName = curName ? (curName + " · " + String(name)) : String(name)
            modelFailedDismissed = false
            showingModelFailed = false
            chat.refusedReason = ""
            clearDockNotice()
        }
    }

    function chooseDefaultModel() {
        if (!transportActive || !modelCanOpen)
            return
        if (enqueue("model:default")) {
            requestedModelName = defaultModelDisplayName()
            modelFailedDismissed = false
            showingModelFailed = false
            chat.refusedReason = ""
            clearDockNotice()
        }
    }

    function readTurn(req) {
        try {
            return req.startsWith("turn:") ? JSON.parse(req.slice(5)) : null
        } catch (e) {
            return null
        }
    }

    function turnToken(req) {
        const turn = readTurn(req)
        return turn ? String(turn.Token || "") : ""
    }

    function isTurnRequest(req) {
        return typeof req === "string" && (req.indexOf("send:") === 0 || req.indexOf("turn:") === 0)
    }

    function isQueueRequest(req) {
        return typeof req === "string" && req.indexOf("queue:") === 0
    }

    function isQueueDrop(req) {
        return typeof req === "string" && req.indexOf("queue-drop:") === 0
    }

    function readQueueReq(req) {
        try {
            return isQueueRequest(req) ? JSON.parse(req.slice(6)) : null
        } catch (e) {
            return null
        }
    }

    function refreshQueueBusy() {
        const drops = []
        const scan = req => {
            if (isQueueDrop(req))
                drops.push(req.slice(11))
        }
        scan(inFlightRequest)
        for (let i = 0; i < requestQueue.length; ++i)
            scan(requestQueue[i])
        queueDroppingTokens = drops
        queueSendPending = inFlightRequest === "queue-send" || requestQueue.indexOf("queue-send") !== -1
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
            chat.dropFileQuestion()
        if ((removedAny || addedAny) && chat.pendingEditResend
                && JSON.stringify(chat.stagedIds()) !== chat.pendingEditResend.itemIdsKey)
            chat.disarmEditResend()
    }

    // Empty, or over the broker's limit of bytes; anything else it refuses is not the words.
    function turnOutOfBounds(turn) {
        if (!turn)
            return false
        const text = String(turn.Text || "")
        let bytes = 0
        for (const c of text) {
            const p = c.codePointAt(0)
            bytes += p < 0x80 ? 1 : p < 0x800 ? 2 : p < 0x10000 ? 3 : 4
        }
        return bytes > maxTurnBytes || (!(turn.Items && turn.Items.length) && text.trim() === "")
    }

    function stagedIds() {
        const ids = []
        for (let i = 0; i < itemsModel.count; ++i)
            ids.push(itemsModel.get(i).itemId)
        return ids
    }

    function stagedNames() {
        const names = []
        for (let i = 0; i < itemsModel.count; ++i)
            names.push(itemsModel.get(i).name)
        return names
    }

    function queueableIds() {
        const ids = []
        for (let i = 0; i < itemsModel.count; ++i) {
            const id = itemsModel.get(i).itemId
            if (claimedItemIds.indexOf(id) === -1)
                ids.push(id)
        }
        return ids
    }

    function queueableNames() {
        const names = []
        for (let i = 0; i < itemsModel.count; ++i) {
            const it = itemsModel.get(i)
            if (claimedItemIds.indexOf(it.itemId) === -1)
                names.push(it.name)
        }
        return names
    }

    function namesForIds(ids) {
        if (!Array.isArray(ids) || ids.length === 0)
            return []
        const byId = {}
        for (let i = 0; i < itemsModel.count; ++i) {
            const it = itemsModel.get(i)
            byId[it.itemId] = it.name
        }
        const out = []
        for (let i = 0; i < ids.length; ++i) {
            const name = byId[String(ids[i])]
            if (name)
                out.push(name)
        }
        return out
    }

    function hasSecretItem() {
        return hasSecretInIds(null)
    }

    function hasSecretInIds(ids) {
        const set = Array.isArray(ids) ? ids : null
        for (let i = 0; i < itemsModel.count; ++i) {
            const it = itemsModel.get(i)
            if (it.warn === "secret" && (!set || set.indexOf(it.itemId) !== -1))
                return true
        }
        return false
    }

    function formatQuestion(text, names) {
        let out = String(text || "")
        for (let i = 0; i < names.length; ++i) {
            if (out.length > 0)
                out += "\n"
            out += "📎 " + names[i]
        }
        return out
    }

    function formatQueuedBody(q) {
        const text = q && q.text ? String(q.text) : ""
        const names = q && Array.isArray(q.names) ? q.names : []
        if (names.length > 0)
            return formatQuestion(text, names)
        const files = q ? (Number(q.files) || 0) : 0
        if (files > 0) {
            const label = files === 1 ? "1 tệp đính kèm" : (files + " tệp đính kèm")
            return text.length > 0 ? (text + "\n📎 " + label) : ("📎 " + label)
        }
        return text || "…"
    }

    function beginOptimisticSend(token, body, itemIds = []) {
        if (!body)
            return
        sendingTurn = {
            token: String(token || ""),
            chat: chat.viewedChat,
            view: chat.viewNo,
            body: body,
            readingPlace: panel.atTail ? null : panel.readingY(),
            taken: false,
            itemIds: Array.isArray(itemIds) ? itemIds.slice() : []
        }
        panel.showSending()
    }

    function clearSendingTurn() {
        if (sendingTurn !== null)
            sendingTurn = null
    }

    // A file name can have 255 bytes. The cards elide it; sentences need this.
    function shortName(name) {
        const chars = Array.from(String(name))
        return chars.length <= 24 ? chars.join("") : chars.slice(0, 14).join("") + "…" + chars.slice(-9).join("")
    }

    function secretItemNames() {
        const only = pendingShareTurn && Array.isArray(pendingShareTurn.Items) ? pendingShareTurn.Items : null
        const names = []
        for (let i = 0; i < itemsModel.count; ++i) {
            const it = itemsModel.get(i)
            if (it.warn === "secret" && (!only || only.indexOf(it.itemId) !== -1))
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
        const free = dockLayout.room - dockLayout.composerMin - dockLayout.spacing - dockLayout.scopeBarTaken
        const cards = itemsModel.count > 0 && free >= aiTheme.card ? aiTheme.card + dockLayout.spacing : 0
        const room = mainLayout.height > 0 ? free - cards - 16 : 1000
        const height = lines => lines.reduce((sum, t) =>
            sum + 6 + aiTheme.labelLine * Math.min(3, Math.ceil(noticeMetrics.advanceWidth(t) / (0.85 * Math.max(60, dockLayout.width - 48)))), -6)
        for (let shown = all.length; ; --shown) {
            const left = rejected.length - shown
            const lines = all.slice(0, shown)
            if (left > 0)
                lines.push("và " + left + " tệp khác")
            if (shown <= 1 || height(lines) <= room)
                return lines
        }
    }

    function openShareNotice(mode, turnObj, fromNotice) {
        // Nothing takes the place of the sign-out question: Send asks again.
        if (shareNoticeMode === "signout" && mode !== "signout")
            return
        if (turnObj && turnObj.Token && turnObj.Token === revokedToken)
            return
        disarmEditResend()
        chat.closeHistory(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        scopeBar.closePopup()
        if (attachMenu.visible || attachMenu.opened) {
            attachMenu.close()
        }
        if (headerRow.settingsMenu.visible || headerRow.settingsMenu.opened)
            headerRow.settingsMenu.close()
        clearDockNotice()
        // The question takes the recorder's place; the clip is kept, as on leaving the tab.
        if (pendingShareTurn)
            closeShareNotice(false)
        if (mode === "signout") {
            if (shareNoticeMode !== "signout")
                signOutOffersDelete = historyAllowed
            signOutFromNotice = fromNotice === true
            signOutFromTrouble = false
            filesElsewhere = AiDraft.hasFilesElsewhere(viewedChat)
            const queued = requestQueue.find(r => isTurnRequest(r) || isQueueRequest(r))
            if (inFlightTurn || inFlightQueue || queued)
                revokedToken = inFlightTurn ? String(inFlightTurn.Token || "")
                    : inFlightQueue ? String(inFlightQueue.Token || "")
                    : (isQueueRequest(queued) ? String((readQueueReq(queued) || {}).Token || "") : turnToken(queued))
            // Nor does a Send that still waits for the input method.
            sendWanted = ""
            endRecording("rec-stop")
        }
        pendingShareTurn = turnObj ? {
            Text: String(turnObj.Text),
            Items: Array.isArray(turnObj.Items) ? turnObj.Items.slice() : [],
            Confirm: false,
            Token: turnObj.Token !== undefined ? String(turnObj.Token) : "",
            Chat: turnObj.Chat !== undefined ? String(turnObj.Chat) : chat.viewedChat,
            Edits: turnObj.Edits > 0 ? Number(turnObj.Edits) : 0,
            Queue: Boolean(turnObj.Queue),
            After: turnObj.After !== undefined ? String(turnObj.After) : "",
            Names: Array.isArray(turnObj.Names) ? turnObj.Names.slice() : []
        } : null
        shareNoticeMode = mode
    }

    function askSignOut(fromNotice) {
        // Asked again: the question is there, and the keys go back to it.
        if (shareNoticeMode === "signout" && shareNoticeLoader.item) {
            // Where the focus goes afterwards follows the menu if it asked last.
            if (!fromNotice)
                signOutFromNotice = signOutFromTrouble = false
            shareNoticeLoader.item.focusInitial()
        } else
            openShareNotice("signout", null, fromNotice)
    }

    function askSignOutFromNotice() { askSignOut(true) }

    // What the button of a trouble does. "signout" is the question of the gear menu.
    function troubleAct(request) {
        if (request !== "signout") {
            enqueue(request)
            return
        }
        askSignOut(false)
        signOutFromTrouble = true
    }

    function focusTroubleAction(reason) {
        const button = troubleOnPage ? panel.emptyActionItem : statusStrip.actionAt(0)
        if (!button || !button.visible)
            return false
        button.forceActiveFocus(reason)
        return true
    }

    function dropFileQuestion() {
        if (shareNoticeMode !== "signout")
            closeShareNotice(false)
    }

    // byKey matters for the question before sign-out only, which the settings menu or the
    // button under the notice asked.
    function closeShareNotice(restoreFocus, byKey) {
        const mode = shareNoticeMode
        if (pendingShareTurn && AiDraft.mayResend(pendingShareTurn.Token))
            showDraft(AiDraft.applyAbortTurn(composing))
        shareNoticeMode = ""
        pendingShareTurn = null
        if (mode.length === 0 || !restoreFocus || disposed || !dockActive)
            return
        if (mode !== "signout") {
            composer.forceActiveFocus()
            return
        }
        const reason = byKey ? Qt.ShortcutFocusReason : Qt.OtherFocusReason
        // The button may have gone while the question was open.
        if (signOutFromTrouble && focusTroubleAction(reason))
            return
        if (!signOutFromNotice || !panel.focusNoticeAction(reason))
            headerRow.settingsButton.forceActiveFocus(reason)
    }

    function acceptShareNotice(byKey) {
        const mode = shareNoticeMode
        const turn = pendingShareTurn
        // The notice goes with the sign-out, and its button with it.
        signOutFromNotice = signOutFromTrouble = false
        pendingShareTurn = null
        closeShareNotice(mode === "signout", byKey)
        if (mode === "signout") {
            if (transportActive && phase !== "closed")
                enqueue("logout")
            return
        }
        if (!turn || !transportActive)
            return
        if (turn.Queue) {
            const out = {
                Text: turn.Text,
                Items: turn.Items,
                Confirm: mode === "secret",
                Token: turn.Token,
                Chat: turn.Chat,
                After: turn.After
            }
            if (mode === "consent")
                enqueue("share-accept")
            const show = mode === "consent" && hasSecretInIds(turn.Items)
            if (!show) {
                const names = turn.Names && turn.Names.length > 0 ? turn.Names : namesForIds(turn.Items)
                showDraft(AiDraft.applyBeginQueue(out.Token, out.Text, out.Chat, chat.chatRun, names,
                    { view: chat.viewNo, after: out.After, afterMsg: panel.lastAsked(), composing: composing }))
                panel.showQueued()
            }
            if (!enqueue("queue:" + JSON.stringify(out)) && !show)
                showDraft(AiDraft.applyAbortQueue(out.Token, composing, true))
            return
        }
        const out = {
            Text: turn.Text,
            Items: turn.Items,
            Confirm: mode === "secret"
        }
        if (turn.Token) {
            out.Token = turn.Token
            out.Chat = turn.Chat
        }
        if (turn.Edits > 0)
            out.Edits = turn.Edits
        if (mode === "consent")
            enqueue("share-accept")
        const show = mode === "consent" && hasSecretItem()
        if (enqueue("turn:" + JSON.stringify(out), { show: show })) {
            if (!show)
                beginOptimisticSend(out.Token, formatQuestion(out.Text, stagedNames()), out.Items)
        } else if (AiDraft.mayResend(out.Token)) {
            showDraft(AiDraft.applyAbortTurn(composing))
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
            dropFileQuestion()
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

    function updateMention() {
        if (!draftReady || disposed || pickingMention)
            return
        if (!canAttach || !transportActive || folderPopup.opened || attachMenu.opened || modelMenu.opened) {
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
        if (disposed || !dockActive)
            return
        exporter.closeDialog()
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = forMention
        folderDialogLoader.active = true
    }

    function openFileDialog() {
        if (disposed || !dockActive)
            return
        exporter.closeDialog()
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        fileDialogLoader.active = false
        fileDialogLoader.active = true
    }

    function resumeMention() {
        if (!mentionAwaitsFolder)
            return
        mentionAwaitsFolder = false
        if (!disposed && dockActive)
            composer.forceActiveFocus()
        closeMention(false) // what is shown was searched without the new folder
        updateMention()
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
            chat.storeComposerDraft(composer.text, composer.cursorPosition)
            lastDraftText = composer.text
        }
        pickingMention = false
        enqueue("mention:" + JSON.stringify({ Folder: folder, Rel: rel }))
    }

    function openFolderPopup() {
        if (disposed || !canAttach)
            return
        closeMenus(folderPopup)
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
        if (restoreFocus && !disposed && dockActive)
            attachBtn.forceActiveFocus()
    }

    function closeFolderDialog() {
        if (folderDialogLoader.active)
            Qt.callLater(function() {
                if (chat && !chat.disposed)
                    folderDialogLoader.active = false
            })
    }

    function currentDraftKey() {
        return chat.composerDraftKey
    }

    function sameQueuedView(a, b) {
        if (!Array.isArray(a) || !Array.isArray(b) || a.length !== b.length)
            return false
        for (let i = 0; i < a.length; ++i) {
            if (a[i].token !== b[i].token || a[i].body !== b[i].body || a[i].files !== b[i].files)
                return false
        }
        return true
    }

    function syncDraftState() {
        chat.viewNo = AiDraft.viewNo
        chat.viewedChat = AiDraft.viewedChat
        chat.shownDraftKey = AiDraft.shownKey
        chat.composerDraftKey = AiDraft.composerKey
        const turn = AiDraft.sent
        chat.turnUnsettled = turn !== null
        const lost = AiDraft.lostTurn()
        chat.turnLost = lost !== null
        chat.lostHere = lost !== null && lost.chat === AiDraft.viewedChat
        chat.pendingNewTurnKey = (turn && turn.chat === "" && turn.state !== "sent" && turn.state !== "refused")
            ? turn.key : ""
        const held = turn && !turn.given && !turn.synthetic && Boolean(turn.text)
            && (turn.state === "lost" || turn.state === "question")
            && (turn.chat.length > 0
                ? turn.chat === AiDraft.viewedChat
                : AiDraft.viewedChat.length === 0
                    && (turn.view === 0 || AiDraft.viewNo === 0 || turn.view === AiDraft.viewNo || turn.state === "lost"))
        chat.heldTurnBody = held ? turn.text : ""
        const visibleQueued = []
        const curChat = AiDraft.viewedChat
        const curView = AiDraft.viewNo
        for (let i = 0; i < AiDraft.queued.length; ++i) {
            const q = AiDraft.queued[i]
            if (q.orphaned)
                continue
            const sameChat = curChat.length > 0
                ? q.chat === curChat
                : (q.chat === "" && (!q.view || !curView || q.view === curView))
            if (!sameChat)
                continue
            visibleQueued.push({
                token: q.token,
                body: formatQueuedBody(q),
                files: q.files || 0
            })
        }
        if (!sameQueuedView(chat.queuedView, visibleQueued))
            chat.queuedView = visibleQueued
    }

    // Drop the shared "Gemini" prefix (with optional version) before eliding the end.
    function shortModelName(name) {
        const raw = String(name || "")
        const stripped = raw.replace(/^Gemini(?:\s+\d+(?:\.\d+)*)?\s+/, "")
        return stripped.length > 0 ? stripped : raw
    }

    function isAncestorOrSelf(item) {
        if (!item)
            return true
        for (let p = chat; p; p = p.parent) {
            if (item === p)
                return true
        }
        return false
    }

    function restoreFocusFromStrip() {
        if (disposed || !dockActive)
            return
        const win = Window.window
        const cur = win ? win.activeFocusItem : null
        if (isAncestorOrSelf(cur))
            chat.focusComposer()
    }

    function setChatAccess(next) {
        chat.chatAccess = String(next || "")
    }

    function setComposerText(text, cursor) {
        const targetCursor = Math.min(cursor, text.length)
        // Setting the same again would drop the selection and the scroll position.
        if (composer.text === text && composer.cursorPosition === targetCursor)
            return
        const wasReady = draftReady
        draftReady = false
        suppressedMentionPos = -1
        closeMention(false)
        composer.text = text
        composer.cursorPosition = targetCursor
        lastDraftText = composer.text
        draftReady = wasReady
    }

    function loadDraft(key) {
        const d = AiDraft.get(key)
        setComposerText(d.text, d.cursor)
    }

    // Reconciles typed text when another copy ended or replaced this tab's loaded edit.
    function storeStaleEdit(key, text, cursor, reloadComposer) {
        const cPos = Math.max(0, Math.min(Math.floor(Number(cursor) || 0), text.length))
        const typed = text.length > 0 ? { text: text, cursor: cPos } : null
        const otherAside = AiDraft.aside[key]
        editEndReloadPending = false
        staleEditPending = false
        editLoadedMessage = 0
        editLoadedChat = ""
        if (otherAside) {
            const saved = otherAside.text ? { text: otherAside.text, cursor: otherAside.cursor } : null
            const merged = AiDraft.mergeDrafts(saved, typed)
            const nextText = merged ? merged.text : ""
            const nextCursor = merged ? merged.cursor : 0
            AiDraft.aside[key] = { message: otherAside.message, text: nextText, cursor: nextCursor }
            if (editingMessage !== otherAside.message) {
                editingMessage = 0
                editingFiles = false
                editSyncFailed = null
                if (panel.holdingEdit)
                    panel.endEditHold(true)
            }
            if (reloadComposer && editingMessage !== otherAside.message)
                setComposerText(nextText, nextCursor)
            return
        }
        const merged = AiDraft.mergeDrafts(AiDraft.drafts[key], typed)
        if (merged)
            AiDraft.set(key, merged.text, merged.cursor)
        else
            AiDraft.drop(key)
        editingMessage = 0
        editingFiles = false
        editSyncFailed = null
        if (panel.holdingEdit)
            panel.endEditHold(true)
        if (reloadComposer)
            loadDraft(key)
    }

    function storeComposerDraft(text, cursor, cursorOnly = false) {
        // Only a hidden editor can distinguish this echo from deliberate repetition.
        if (!isShown && hiddenEcho && text === hiddenEcho)
            return
        const key = currentDraftKey()
        const otherAside = AiDraft.aside[key]
        const loadedHere = editLoadedMessage > 0 && editLoadedChat === key
        const staleEdit = (loadedHere && (!otherAside || otherAside.message !== editLoadedMessage))
            || (editEndReloadPending && key === viewedChat)
            || staleEditPending
        if (staleEdit) {
            if (cursorOnly)
                return
            if (composing || composerWord.finishPending) {
                staleEditPending = true
                return
            }
            storeStaleEdit(key, text, cursor, true)
            return
        }
        if (otherAside && !(loadedHere && editLoadedMessage === otherAside.message)
                && !(AiDraft.endAside && AiDraft.endAside.chat === key)) {
            const keyTurn = (AiDraft.sent && AiDraft.sent.chat === key) ? AiDraft.sent : (AiDraft.waiting[key] || null)
            if (!keyTurn || keyTurn.fromAside) {
                if (cursorOnly && otherAside.text !== text)
                    return
                const cPos = Math.max(0, Math.min(Math.floor(Number(cursor) || 0), text.length))
                AiDraft.aside[key] = { message: otherAside.message, text: text, cursor: cPos }
                return
            }
        }
        AiDraft.set(key, text, cursor, cursorOnly)
    }

    function clearDraft(key) {
        const target = key !== undefined ? AiDraft.draftKey(key) : currentDraftKey()
        AiDraft.drop(target)
        if (target === currentDraftKey()) {
            const wasReady = draftReady
            draftReady = false
            suppressedMentionPos = -1
            lastDraftText = ""
            closeMention(false)
            composer.clear()
            draftReady = wasReady
        }
    }

    function disarmEditResend(notice = "") {
        if (pendingEditResend === null)
            return
        pendingEditResend = null
        if (notice.length > 0)
            showDockNotice([notice], false)
    }

    function clearEditView() {
        disarmEditResend()
        editingMessage = 0
        editingFiles = false
        editLoadedMessage = 0
        editLoadedChat = ""
        editSyncFailed = null
        editEndReloadPending = false
        editFocusPending = false
        editCancelFocus = false
        editSyncPending = false
    }

    function clearAllDrafts() {
        clearSendingTurn()
        clearEditView()
        staleEditPending = false
        serverCanEdit = false
        serverCanQueue = false
        turnTokenId = ""
        queueHeld = false
        inFlightQueue = null
        AiDraft.clearAll()
        syncDraftState()
        refreshQueueBusy()
        chat.chatTitle = ""
        chat.liveChat = ""
        chat.chatAccess = ""
        chat.chatRev = 0
        chat.turnState = ""
        chat.refusedReason = ""
        const wasReady = draftReady
        draftReady = false
        suppressedMentionPos = -1
        lastDraftText = ""
        closeMention(false)
        composer.clear()
        draftReady = wasReady
    }

    function resetReviewMode() {
        reviewModeBox.currentIndex = 0
        chat.autoDemo = false
    }

    function isHistoryNav(req) {
        return typeof req === "string" && (req.indexOf("chat-open:") === 0 || req === "chat-new" || req === "chat-carry")
    }

    function isEditRequest(req) {
        return typeof req === "string" && (req.indexOf("edit:") === 0 || req === "edit-end")
    }

    function finishSkippedEdit(req) {
        if (req.indexOf("edit:") === 0) {
            if (!editSyncPending)
                panel.cancelPendingEditHold()
            editFocusPending = false
            editSyncPending = false
        } else if (req === "edit-end") {
            editCancelFocus = false
        }
    }

    function requestEdit(message) {
        const msg = Number(message) || 0
        if (disposed || !transportActive || !dockActive || !panel.canEdit
                || viewedChat.length === 0 || msg <= 0)
            return
        if (isEditRequest(inFlightRequest) || editQueued)
            return
        if (composing)
            return composerWord.commitWord(() => requestEdit(msg))
        disarmEditResend()
        if (staleEditPending)
            storeStaleEdit(currentDraftKey(), composer.text, composer.cursorPosition, false)
        closeMenus(null)
        panel.prepareEditHold()
        clearDockNotice()
        refusedReason = ""
        editFocusPending = true
        editSyncPending = false
        if (!enqueue("edit:" + JSON.stringify({ Chat: viewedChat, Message: msg }))) {
            editFocusPending = false
            panel.cancelPendingEditHold()
        }
    }

    function editSyncRefusedFor(message) {
        return editSyncFailed !== null
            && editSyncFailed.view === viewNo
            && editSyncFailed.chat === viewedChat
            && editSyncFailed.message === message
    }

    function canTryEditSync(message, opening = openingTurn) {
        return !disposed && transportActive && serverCanEdit && viewedChat.length > 0 && message > 0
            && !editSyncRefusedFor(message)
            && !isEditRequest(inFlightRequest) && !editQueued
            && !turnUnsettled && !turnInFlight && !opening
            && !(composing && composerDraftKey === viewedChat)
    }

    function adoptSyncedEdit(message) {
        if (disposed || composing || viewedChat.length === 0 || message <= 0)
            return
        panel.beginEditHold(message)
        loadDraft(currentDraftKey())
        editLoadedMessage = message
        editLoadedChat = viewedChat
        editEndReloadPending = false
        staleEditPending = false
        editSyncFailed = null
    }

    function syncEditAfterReload(message) {
        if (!canTryEditSync(message)) {
            editSyncPending = false
            return
        }
        editFocusPending = false
        editSyncPending = true
        if (!enqueue("edit:" + JSON.stringify({ Chat: viewedChat, Message: message })))
            editSyncPending = false
    }

    function cancelEdit(restoreFocus = false) {
        if (disposed || !transportActive || !editingActive)
            return
        if (inFlightRequest === "edit-end" || requestQueue.indexOf("edit-end") !== -1)
            return
        if (turnInFlight || turnHolds || openingTurn)
            return
        if (composing)
            return composerWord.commitWord(() => cancelEdit(restoreFocus))
        disarmEditResend()
        if (staleEditPending)
            storeStaleEdit(currentDraftKey(), composer.text, composer.cursorPosition, false)
        closeMenus(null)
        clearDockNotice()
        refusedReason = ""
        editCancelFocus = Boolean(restoreFocus)
        if (!enqueue("edit-end"))
            editCancelFocus = false
    }

    function isHistoryList(req) {
        return typeof req === "string" && req.indexOf("history:") === 0
    }

    function isHistoryAction(req) {
        return typeof req === "string" && /^(chat-rename:|chat-pin:|chat-archive:|chat-delete:|chat-delete-all(:|$))/.test(req)
    }

    function isDeletion(req) {
        return typeof req === "string" && /^(chat-delete:|chat-delete-all(:|$))/.test(req)
    }

    // What the user confirmed is never dropped without a word. A new page clears the
    // notices, so one that is still to come says it again.
    function tellRefusedDeletion() {
        refusalUnsaid = pending || !brokerConnected && phase !== "closed"
        showDockNotice([actionRefusedText], false)
    }

    // A confirmed deletion does not wait, nor go away with the queue: the broker
    // takes it in any order around a sign-out and refuses one meant for another run.
    function sendDeletions() {
        if (!requestQueue.some(isDeletion))
            return
        const waiting = requestQueue.filter(isDeletion)
        setQueue(requestQueue.filter(r => !isDeletion(r)))
        for (const req of waiting) {
            const done = AiDraft.deletionSent(chat, req)
            sessionBus.asyncCall(serviceCall(req), done, done)
        }
    }

    function isExport(req) {
        return typeof req === "string" && /^export(:|-cancel$|-close$)/.test(req)
    }

    // What a failed worker leaves possible.
    function worksWithoutWorker(req) {
        return isHistoryNav(req) || isHistoryChange(req) || isExport(req) || req === "logout"
    }

    // What a worker was to do is dropped with it. Nothing will answer a recording's start
    // or end among that, so neither is waited for: Esc would be held for ever.
    function keepWithoutWorker() {
        const kept = requestQueue.filter(r => worksWithoutWorker(r))
        setQueue(kept)
        recStartPending = false
        recEndRequested = false
        return kept
    }

    function enqueueHistoryAction(verb) {
        if (disposed || !transportActive || !historyAllowed)
            return false
        const ok = enqueue(verb)
        if (!ok && historyOpen && historyLoader.item)
            historyLoader.item.actionFailed(verb, Bus.errorPrefix + "InvalidAction")
        return ok
    }

    function isRate(req) {
        return typeof req === "string" && req.indexOf("rate:") === 0
    }

    // What changes the stored history: queued, kept and dropped alike.
    function isHistoryChange(req) {
        return isHistoryAction(req) || isRate(req)
    }

    function openChat(id) {
        if (disposed || !transportActive || !chatsAllowed)
            return false
        const chatId = String(id || "")
        if (chatId.length === 0)
            return false
        disarmEditResend()
        closeMenus(null)
        closeShareNotice(false)
        clearDockNotice()
        chat.refusedReason = ""
        return enqueue("chat-open:" + chatId)
    }

    function newChat(carry) {
        if (disposed || !transportActive || !chatsAllowed)
            return false
        disarmEditResend()
        closeMenus(null)
        closeShareNotice(false)
        clearDockNotice()
        const verb = carry ? "chat-carry" : "chat-new"
        if (inFlightRequest === verb || requestQueue.indexOf(verb) !== -1)
            return false
        chat.refusedReason = ""
        return enqueue(verb)
    }

    // One place handles non-draft resets when moving to another broker view.
    function handleViewChanged(s, keepHistory) {
        if (!keepHistory)
            closeHistory(false)
        dropCopy()
        panel.clearAll()
        // A history page that stays keeps its menu and the focus in it.
        closeMenus(keepHistory && historyLoader.item ? historyLoader.item.rowMenuItem : null)
        dropFileQuestion()
        clearDockNotice()
        modelFailedDismissed = false
        dragActive = false
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        pendingFolderFocus = ""
        pendingFolderRemoveIndex = -1
        pendingFocusIndex = -1
        if (s.Items === undefined || s.Items === null)
            itemsModel.clear()
        clearEditView()
        stopQueued = false
        activeStopId = 0
        serverCanEdit = false
        queueHeld = false
        hydratedByLegacy = false
        cursor = "0:0"
        hasHydrated = false
        pageOwed = true
        morePending = false
        refusedReason = ""
        resetReviewMode()
    }

    function pollRequest() {
        const c = hasHydrated ? cursor : "0:0"
        const prefix = legacyPoll ? "poll:" : "poll:edit:"
        return chat.viewNo > 0 ? (prefix + chat.viewNo + ":" + c) : (prefix + c)
    }

    function parsePollView(req) {
        if (req.indexOf("poll:") !== 0)
            return -1
        const raw = req.indexOf("poll:edit:") === 0 ? req.slice(10) : req.slice(5)
        const parts = raw.split(":")
        return parts.length === 3 ? Number(parts[0]) : -1
    }

    // The only way the queue changes, so nothing read from it can fall behind.
    function setQueue(list, dispatching = "") {
        // A dropped turn never reached dispatch, so no reply will release it.
        if (turnQueued) {
            const queued = requestQueue.find(isTurnRequest)
            if (queued && queued !== dispatching && !list.includes(queued)) {
                if (AiDraft.sent && AiDraft.sent.token === turnToken(queued)) {
                    const res = AiDraft.applyAbortTurn(disposed ? false : composing)
                    if (!disposed)
                        showDraft(res)
                }
                clearSendingTurn()
            }
        }
        // Also run during destruction: requests dropped from requestQueue were never dispatched.
        if (phase !== "closed" && list.indexOf("logout") === -1 && inFlightRequest !== "logout") {
            const droppedTokens = []
            for (let i = 0; i < requestQueue.length; ++i) {
                const r = requestQueue[i]
                if (isQueueRequest(r) && r !== dispatching && list.indexOf(r) === -1) {
                    const q = readQueueReq(r)
                    if (q && q.Token)
                        droppedTokens.push(String(q.Token))
                }
            }
            // Restore in reverse so prepended texts keep their original send order.
            for (let i = droppedTokens.length - 1; i >= 0; --i) {
                const res = AiDraft.applyAbortQueue(droppedTokens[i], disposed ? false : composing, true)
                if (!disposed)
                    showDraft(res)
            }
        }
        const nextEditQueued = list.some(isEditRequest)
        if (editQueued && !nextEditQueued && !isEditRequest(dispatching) && !isEditRequest(inFlightRequest)) {
            editFocusPending = false
            editCancelFocus = false
            editSyncPending = false
            panel.cancelPendingEditHold()
        }
        requestQueue = list
        turnQueued = list.some(isTurnRequest)
        switchQueued = list.some(isHistoryNav)
        editQueued = nextEditQueued
        refreshQueueBusy()
    }

    // Leaving the tab drops what is queued, but not a sign-out or the stop of an export.
    function sendOwed() {
        for (const req of requestQueue) {
            if (req === "logout" || req === "export-cancel") {
                const done = req === "logout" ? AiDraft.signOutSent(AiDraft.release) : AiDraft.release
                sessionBus.asyncCall(serviceCall(req), done, done)
            }
        }
    }

    function clearQueue() {
        sendDeletions()
        for (const req of requestQueue)
            finishRate(req, false)
        setQueue([])
        stopQueued = false
        activeStopId = 0
        // What was only queued will never be answered.
        if (inFlightRequest !== "rec-start")
            recStartPending = false
        if (inFlightRequest !== "rec-stop" && inFlightRequest !== "rec-cancel")
            recEndRequested = false
        if (!isEditRequest(inFlightRequest)) {
            editFocusPending = false
            editCancelFocus = false
            editSyncPending = false
            panel.cancelPendingEditHold()
        }
    }

    function drainQueue() {
        if (disposed || !transportActive || pending || requestQueue.length === 0)
            return false
        if (phase === "offline" || phase === "closed") {
            clearQueue()
            return false
        }
        if (phase === "failed") {
            if (!requestQueue.some(r => worksWithoutWorker(r))) {
                clearQueue()
                return false
            }
            keepWithoutWorker()
        }
        const next = requestQueue[0]
        // Count only messages newer than the complete page at dispatch.
        if (isTurnRequest(next) && viewedChat && (!hasHydrated || morePending)) {
            dispatch(pollRequest(), !hasHydrated)
            return true
        }
        setQueue(requestQueue.slice(1), next)
        dispatch(next)
        return true
    }

    // These read files, search or change history, for seconds at worst. Stop and sign-out do not wait for them.
    function isSlow(req) {
        return /^(attach:|mention:|find:|folder-add:|paste$|chat-rename:|chat-pin:|chat-archive:|chat-delete:|chat-delete-all(:|$)|rate:|export:)/.test(req)
    }

    // A poll changes nothing, so what was confirmed need not wait for its answer,
    // which a later callSerial makes void.
    function onlyPollOut() {
        return pending && requestQueue.length === 0 && inFlightRequest.indexOf("poll:") === 0
    }

    function beginStopAttempt() {
        stopSeq += 1
        activeStopId = stopSeq
        stopQueued = true
        return { id: activeStopId, view: viewNo, chat: viewedChat, run: chatRun, turnToken: turnTokenId }
    }

    function stopAttemptMatches(stopCtx) {
        return stopCtx !== null
            && activeStopId === stopCtx.id
            && viewNo === stopCtx.view
            && viewedChat === stopCtx.chat
            && chatRun === stopCtx.run
            && turnTokenId === stopCtx.turnToken
    }

    function enqueue(request, options = {}) {
        if (disposed || !transportActive)
            return false
        const req = request === null || request === undefined ? "" : String(request)
        if (req.length === 0 || req.indexOf("poll:") === 0)
            return false
        // The first thing the user asks of a new broker goes after the conversation.
        revive()
        // Asked to leave the conversation, even if that then fails.
        if (isHistoryNav(req))
            sendWanted = ""
        if (req === "logout") {
            if (inFlightRequest === "logout" || requestQueue.indexOf("logout") !== -1)
                return false
            catalogSerial = callSerial
            closeHistory(false)
            // A disconnect is the same owner's: what they typed stays, queued messages drop.
            if (!desktop)
                clearAllDrafts()
            else
                showDraft(AiDraft.applyClearQueued(composing))
            exporter.forget()
            if (!pending || isSlow(inFlightRequest) || onlyPollOut()) {
                pending = false
                clearQueue()
                dispatch("logout")
                return true
            }
            sendDeletions()
            setQueue(["logout"])
            stopQueued = false
            activeStopId = 0
            return true
        }
        if (req === stopCommand && (stopQueued || inFlightRequest === stopCommand || requestQueue.indexOf(stopCommand) !== -1))
            return false
        // Nor behind one that waits its turn.
        if (req === stopCommand && (isSlow(inFlightRequest) || requestQueue.some(isSlow))) {
            const stopCtx = beginStopAttempt()
            const finishStop = call => {
                try {
                    if (!chat || chat.disposed || !chat.transportActive)
                        return
                    const matchesStop = chat.stopAttemptMatches(stopCtx)
                    const matchesIntent = chat.pendingEditResend !== null
                        && chat.pendingEditResend.stopId === stopCtx.id
                        && chat.pendingEditResend.view === stopCtx.view
                        && chat.pendingEditResend.chat === stopCtx.chat
                        && chat.pendingEditResend.run === stopCtx.run
                        && chat.pendingEditResend.turnToken === stopCtx.turnToken
                    if (!call || call.isError) {
                        if (matchesStop) {
                            chat.stopQueued = false
                            chat.activeStopId = 0
                        }
                        if (matchesIntent)
                            chat.disarmEditResend()
                        if (matchesStop || matchesIntent) {
                            chat.showDockNotice([chat.actionRefusedText], false)
                            if (!chat.pending)
                                chat.schedulePoll(true)
                        }
                        return
                    }
                    const s = chat.parseReply(call.value, false)
                    const badState = !s || (s.State !== undefined && s.State !== "ready" && s.State !== "streaming")
                    const viewMoved = s && ((s.View !== undefined && stopCtx.view > 0 && s.View !== stopCtx.view)
                        || (s.Run !== undefined && s.Run !== "" && stopCtx.run !== "" && s.Run !== stopCtx.run))
                    if (badState || viewMoved) {
                        if (matchesStop) {
                            chat.stopQueued = false
                            chat.activeStopId = 0
                        }
                        if (matchesIntent)
                            chat.disarmEditResend()
                        if ((matchesStop || matchesIntent) && !chat.pending)
                            chat.schedulePoll(true)
                    }
                } finally {
                    if (call)
                        call.destroy()
                }
            }
            // The next poll shows the result, and a lost service.
            sessionBus.asyncCall(serviceCall(req), finishStop, finishStop)
            return true
        }
        if (isTurnRequest(req) && (isTurnRequest(inFlightRequest) || turnQueued
                || (turnHolds && !AiDraft.mayResend(turnToken(req)))))
            return false
        // Not during a recording: the poll may be the one that shows it ended by
        // itself, and the broker then forgets the clip that "rec-cancel" takes back.
        if (isHistoryChange(req) && !recording && onlyPollOut()) {
            pending = false
            pollOwed = true
            dispatch(req)
            return true
        }
        const turn = readTurn(req)
        if (turn && turn.Token) {
            if (requestQueue.length >= maxQueueSize)
                return false
            // Reserve the text before the queue can be interrupted by a disconnect.
            showDraft(AiDraft.applyBeginTurn(turn.Token, turn.Text, turn.Chat, 0,
                { queued: true, show: options.show, synthetic: options.synthetic, composing: composing,
                  edits: turn.Edits || 0, itemIds: turn.Items || [] }))
        }
        const waitPage = Boolean(turn && turn.Token && viewedChat && (!hasHydrated || morePending))
        if (!pending && requestQueue.length === 0 && !waitPage) {
            if (req === stopCommand)
                beginStopAttempt()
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
        const exportEnd = req === "export-cancel" || req === "export-close"
        if (exportEnd && requestQueue.indexOf(req) !== -1)
            return true
        // The end of a recording is never dropped, nor that of an export.
        if (requestQueue.length >= maxQueueSize && req !== "rec-stop" && req !== "rec-cancel" && !exportEnd)
            return false
        setQueue(requestQueue.concat([req]))
        if (req === stopCommand)
            beginStopAttempt()
        if (waitPage && !pending)
            drainQueue()
        return true
    }

    function schedulePoll(afterAction = false) {
        pollTimer.stop()
        if (!transportActive || !isShown || helperGone || phase === "closed" || phase === "offline" || pending
                || requestQueue.length > 0)
            return
        // The poll is also the heartbeat of a recording.
        if (morePending || phase === "streaming")
            pollTimer.interval = 40
        else if (recording || playingId.length > 0)
            pollTimer.interval = 250
        else if (afterAction)
            pollTimer.interval = 40
        else if (exporter.running)
            pollTimer.interval = 250
        else if (openingTurn)
            pollTimer.interval = 150
        else if (phase === "login" || phase === "connecting" || starting || trouble === "signing-in" || cleaning)
            pollTimer.interval = 900
        else if (unclean)
            pollTimer.interval = uncleanPollMs
        else
            return
        pollTimer.start()
    }

    function pollNow() {
        if (!transportActive || !isShown || helperGone || phase === "closed" || pending)
            return
        if (requestQueue.length > 0) {
            drainQueue()
            return
        }
        dispatch(pollRequest(), !hasHydrated)
    }

    // What a broker that is gone, or about to be asked anew, still answers means nothing.
    function abandonCall() {
        callSerial += 1
        catalogSerial = callSerial
        pending = false
        inFlightRequest = ""
        inFlightTurn = null
        inFlightQueue = null
        refreshQueueBusy()
    }

    function disconnected() {
        pollTimer.stop()
        shareAccepted = false
        // Recover queued messages before losing any opening turn so their texts never collide.
        showDraft(AiDraft.applyRecoverQueued(composing))
        // A helper with the conversations on disk may have stored the message.
        if (turnUnsettled)
            showDraft(AiDraft.applyLoseTurn(composing, lazy))
        clearSendingTurn()
        clearEditView()
        stopQueued = false
        activeStopId = 0
        serverCanEdit = false
        serverCanQueue = false
        turnTokenId = ""
        queueHeld = false
        editPollOk = false
        legacyPoll = false
        hydratedByLegacy = false
        showDraft(AiDraft.applyEndOrphanEdits(true, composing))
        panel.clearAll()
        panel.awaitedNotice = ""
        AiDraft.unsaidView = 0
        phase = "offline"
        unclean = false
        cleaning = false
        brokerConnected = false
        viewNo = 0
        chatTitle = ""
        liveChat = ""
        setChatAccess("")
        chatRev = 0
        turnState = ""
        refusedReason = ""
        morePending = false
        hasHydrated = false
        dragActive = false
        exporter.forget()
        forgetVoice()
        canRecord = false
        AiDraft.voiceNotice = ""
        clearDockNotice()
        closeShareNotice(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        scopeBar.closePopup()
        clearModelCatalog()
        if (attachMenu.visible || attachMenu.opened) {
            attachMenu.close()
        }
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        abandonCall()
        clearQueue()
        if (note === protocolErrorNote)
            note = ""
    }

    // The service that answers on the bus came or went. A broker that starts the
    // CLI on need has the conversations on disk: the page stays.
    function serviceChanged(registered) {
        if (!registered) {
            if (lazy && phase !== "closed" && phase !== "offline")
                helperLost()
            else
                disconnected()
        } else if (helperGone) {
            revive()
        } else if (!lazy || !brokerConnected && !pending) {
            reconnect()
        }
    }

    // Page, draft and place stay. What only that broker held is gone.
    function helperLost() {
        pollTimer.stop()
        helperGone = true
        const hadQueuedFiles = AiDraft.queued.some(q => q.files > 0 && (q.chat === viewedChat || (!q.chat && !viewedChat)))
        abandonCall()
        clearQueue()
        // Recover queued messages before losing any opening turn so their texts never collide.
        showDraft(AiDraft.applyRecoverQueued(composing))
        // No reply is coming for a message that was on its way, and the helper
        // may have stored it: the page of the next one tells.
        if (turnUnsettled)
            showDraft(AiDraft.applyLoseTurn(composing, lazy))
        clearSendingTurn()
        clearEditView()
        panel.endEditHold(false)
        serverCanQueue = false
        turnTokenId = ""
        queueHeld = false
        editPollOk = false
        legacyPoll = false
        hydratedByLegacy = false
        showDraft(AiDraft.applyEndOrphanEdits(true, composing))
        phase = "ready"
        starting = false
        unclean = false // "Đóng" would start the helper for nothing
        cleaning = false
        morePending = false
        pageOwed = false
        pollOwed = false
        liveChat = ""
        turnState = ""
        refusedReason = ""
        exporter.forget()
        forgetVoice()
        canRecord = false
        AiDraft.voiceNotice = ""
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        scopeBar.closePopup()
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        AiDraft.forgetFiles()
        if (itemsModel.count > 0 || hadQueuedFiles) {
            itemsModel.clear()
            showDockNotice(["Dịch vụ đã tắt nên tệp đính kèm đã mất. Hãy đính kèm lại."], false, "warn")
        }
    }

    function settleLostTurn() {
        const turn = AiDraft.lostTurn()
        if (turn && turn.chat === viewedChat) {
            showDraft(AiDraft.applySettleLost(panel.holdsAsked(turn.after, turn.text), composing))
            if (!AiDraft.sent && editingMessage === 0 && viewedChat && AiDraft.aside[viewedChat])
                showDraft(AiDraft.applyEndEdit(viewedChat, true, composing))
        }
    }

    // Settles queue: calls whose tab closed before the broker answered: if the message
    // was stored on the broker, drop it without duplicating; otherwise restore its text.
    function settleOrphanQueued() {
        const curChat = viewedChat
        const curView = viewNo
        const orphaned = []
        for (let i = 0; i < AiDraft.queued.length; ++i) {
            const q = AiDraft.queued[i]
            if (!q.orphaned)
                continue
            const sameChat = curChat.length > 0
                ? q.chat === curChat
                : (q.chat === "" && (!q.view || !curView || q.view === curView))
            if (sameChat)
                orphaned.push(q)
        }
        for (let i = orphaned.length - 1; i >= 0; --i) {
            const q = orphaned[i]
            const stored = panel.holdsAsked(q.afterMsg || 0, q.text)
            showDraft(AiDraft.applyAbortQueue(q.token, composing, !stored))
        }
    }

    // Asked for, the service could not be started.
    function serviceOff() {
        const files = itemsModel.count > 0
        // No helper got the message of this press. One lost earlier still waits.
        const unsent = turnUnsettled && !turnLost
        helperLost()
        if (unsent)
            showDraft(AiDraft.applyAbortTurn(composing))
        showDockNotice(files ? [offNotice, "Tệp đính kèm đã mất. Hãy đính kèm lại."] : [offNotice], false, "warn")
    }

    // The conversation in view is opened again in the broker that is asked anew.
    function revive() {
        if (!helperGone || disposed || !transportActive)
            return
        helperGone = false
        if (dockNoticeLines[0] === offNotice)
            clearDockNotice()
        keptPlace = panel.readingAt()
        clearModelCatalog()
        anew = true
        viewNo = 0
        hasHydrated = false
        cursor = "0:0"
        if (viewedChat.length > 0)
            enqueue("chat-open:" + viewedChat)
        else
            pollNow()
    }

    // Typing in a tab whose broker starts the CLI on need asks for it, beside the
    // queue, so that nothing waits for the answer.
    function warm() {
        if (disposed || !transportActive || !isShown || phase !== "ready" || Date.now() - warmedAt < 5000)
            return
        warmedAt = Date.now()
        if (helperGone) {
            revive()
            return
        }
        sessionBus.asyncCall(serviceCall("warm"), function(call) {
            const s = chat && !chat.disposed && !call.isError ? chat.parseReply(call.value, false) : null
            if (s && s.Starting === true) {
                chat.starting = true
                chat.schedulePoll()
            }
            AiDraft.release(call)
        }, AiDraft.release)
    }

    // The broker stops a recording by itself when the polls end.
    function forgetVoice() {
        recording = false
        recStartPending = false
        recEndRequested = false
        playingId = ""
    }

    function protocolError() {
        disarmEditResend()
        pollTimer.stop()
        if (turnUnsettled)
            showDraft(AiDraft.applyLoseTurn(composing, lazy))
        clearSendingTurn()
        morePending = false
        dragActive = false
        dropFileQuestion()
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        scopeBar.closePopup()
        folderDialogLoader.active = false
        mentionAwaitsFolder = false
        forgetVoice()
        clearQueue()
        // The next good reply settles the turn, whatever its View. A reply with a
        // View then clears the page, so it has to be read from the start.
        brokerConnected = false
        // A page already partly read is left as it is, under the error.
        if (hasHydrated)
            pageOwed = false
        pollOwed = false
        if (viewNo > 0)
            hasHydrated = false
        if (phase !== "closed") {
            // Before the phase, so that the composer is not locked in between.
            if (phase !== "failed")
                invalidReply = true
            phase = "failed"
        }
        note = protocolErrorNote
    }

    // A broker run is named by 32 hex digits.
    function runOk(run) {
        return run === undefined || typeof run === "string" && /^[0-9a-f]{32}$/.test(run)
    }

    function parseHistoryReply(s) {
        if (!runOk(s.Run))
            return null
        const nonNegInt = v => typeof v === "number" && isFinite(v) && Math.floor(v) === v && v >= 0
        if (!Array.isArray(s.Rows) || s.Rows.length > 50)
            return null
        if (typeof s.Next !== "string" || s.Next.length > 128 || s.Next.indexOf("\0") !== -1)
            return null
        if (!nonNegInt(s.Archived) || !nonNegInt(s.Total) || !nonNegInt(s.Rev))
            return null
        const groupOk = g => ["pinned", "today", "yesterday", "week", "month"].indexOf(g) !== -1
            || /^\d{4}-(0[1-9]|1[0-2])$/.test(g)
        const timeOk = t => /^(?:[01]\d|2[0-3]):[0-5]\d$/.test(t)
        for (let i = 0; i < s.Rows.length; ++i) {
            const r = s.Rows[i]
            if (!r || typeof r !== "object" || Array.isArray(r))
                return null
            if (typeof r.ID !== "string" || !/^[0-9a-f]{32}$/.test(r.ID))
                return null
            if (typeof r.Title !== "string" || typeof r.Model !== "string")
                return null
            if (typeof r.Time !== "string" || !timeOk(r.Time))
                return null
            if (typeof r.Group !== "string" || !groupOk(r.Group))
                return null
            if (typeof r.Pinned !== "boolean")
                return null
            if (typeof r.State !== "string" || ["", "current", "live"].indexOf(r.State) === -1)
                return null
        }
        return s
    }

    function parseReply(raw, requirePage, isHistory) {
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
        if (!AiExport.valid(s.Export))
            return null
        if (isHistory)
            return parseHistoryReply(s)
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
            if (s.Tail !== undefined && s.Tail !== null) {
                const tl = s.Tail
                if (typeof tl !== "object" || Array.isArray(tl))
                    return null
                if (tl.Keep !== undefined && (typeof tl.Keep !== "number" || !isFinite(tl.Keep)
                        || Math.floor(tl.Keep) !== tl.Keep || tl.Keep < 0))
                    return null
                if (tl.Append !== undefined && typeof tl.Append !== "string")
                    return null
                if (tl.Blocks !== undefined && tl.Blocks !== null) {
                    if (!Array.isArray(tl.Blocks))
                        return null
                    for (let i = 0; i < tl.Blocks.length; ++i) {
                        const tb = tl.Blocks[i]
                        if (!tb || typeof tb !== "object" || Array.isArray(tb))
                            return null
                    }
                }
            }
        }
        if (s.ShareAccepted !== undefined && typeof s.ShareAccepted !== "boolean")
            return null
        if (s.CanEdit !== undefined && typeof s.CanEdit !== "boolean")
            return null
        if (s.CanQueue !== undefined && typeof s.CanQueue !== "boolean")
            return null
        if (s.QueueHeld !== undefined && typeof s.QueueHeld !== "boolean")
            return null
        const amount = v => typeof v === "number" && isFinite(v)
        const nonNegInt = v => amount(v) && Math.floor(v) === v && v >= 0
        if (s.Queue !== undefined && s.Queue !== null) {
            if (!Array.isArray(s.Queue))
                return null
            for (let i = 0; i < s.Queue.length; ++i) {
                const qr = s.Queue[i]
                if (!qr || typeof qr !== "object" || Array.isArray(qr))
                    return null
                if (typeof qr.Token !== "string" || qr.Token.length === 0)
                    return null
                if (qr.Text !== undefined && typeof qr.Text !== "string")
                    return null
                if (qr.Files !== undefined && !nonNegInt(qr.Files))
                    return null
                if (qr.Names !== undefined && qr.Names !== null) {
                    if (!Array.isArray(qr.Names))
                        return null
                    for (let j = 0; j < qr.Names.length; ++j) {
                        if (typeof qr.Names[j] !== "string")
                            return null
                    }
                }
            }
        }
        if (s.Dropped !== undefined && s.Dropped !== null) {
            const dr = s.Dropped
            if (typeof dr !== "object" || Array.isArray(dr))
                return null
            if (typeof dr.Token !== "string" || dr.Token.length === 0)
                return null
            if (dr.Text !== undefined && typeof dr.Text !== "string")
                return null
        }
        if (s.Editing !== undefined && s.Editing !== null) {
            const ed = s.Editing
            if (typeof ed !== "object" || Array.isArray(ed))
                return null
            if (!nonNegInt(ed.Message) || ed.Message <= 0)
                return null
            if (ed.Text !== undefined && typeof ed.Text !== "string")
                return null
            if (ed.Files !== undefined && typeof ed.Files !== "boolean")
                return null
        }
        if (s.View !== undefined && !nonNegInt(s.View))
            return null
        if (s.Chat !== undefined && typeof s.Chat !== "string")
            return null
        if (s.Title !== undefined && typeof s.Title !== "string")
            return null
        if (s.Live !== undefined && typeof s.Live !== "string")
            return null
        if (s.Access !== undefined && ["open", "ended", "failed", "damaged"].indexOf(s.Access) === -1)
            return null
        if (s.Rev !== undefined && !nonNegInt(s.Rev))
            return null
        if (!runOk(s.Run))
            return null
        if (s.Carried !== undefined && typeof s.Carried !== "boolean")
            return null
        if (s.Turn !== undefined) {
            const tr = s.Turn
            if (!tr || typeof tr !== "object" || Array.isArray(tr))
                return null
            if (tr.Token !== undefined && typeof tr.Token !== "string")
                return null
            if (typeof tr.State !== "string" || ["opening", "sent", "refused"].indexOf(tr.State) === -1)
                return null
            if (tr.Reason !== undefined && ["", "history", "full", "open", "worker", "cancelled", "start", "audio"].indexOf(tr.Reason) === -1)
                return null
        }
        for (const flag of [s.Lazy, s.Unlimited, s.Starting, s.Desktop]) {
            if (flag !== undefined && typeof flag !== "boolean")
                return null
        }
        for (const words of [s.Trouble, s.Says, s.Version, s.Hint]) {
            if (words !== undefined && typeof words !== "string")
                return null
        }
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
        if (s.VoiceNotice !== undefined && s.VoiceNotice !== "" && s.VoiceNotice !== "short" && s.VoiceNotice !== "microphone"
                && s.VoiceNotice !== "audio")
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
        disarmEditResend()
        pollTimer.stop()
        brokerConnected = false
        hasHydrated = false
        morePending = false
        editPollOk = false
        legacyPoll = false
        hydratedByLegacy = false
        serverCanEdit = false
        serverCanQueue = false
        turnTokenId = ""
        queueHeld = false
        abandonCall()
        clearQueue()
        cursor = "0:0"
        if (phase === "closed")
            phase = "offline"
        pollNow()
    }

    // "Thử lại" on the page, pressed while it had the focus: { button, reason }. The try
    // turns the button off, and the focus falls out of it.
    property var retryFocus: null
    // After the reply is read through: it is the phase then that tells how the try went.
    onPendingChanged: if (retryFocus) Qt.callLater(restoreRetryFocus)

    function retryFrom(button) {
        retryFocus = button.activeFocus ? { button: button, reason: button.focusReason } : null
        reconnect()
    }

    function restoreRetryFocus() {
        const held = retryFocus
        if (!held || disposed || pending && phase === "offline")
            return
        retryFocus = null
        const cur = Window.window ? Window.window.activeFocusItem : null
        // Never from another place the user has gone to meanwhile.
        if (!dockActive || cur !== held.button && !isAncestorOrSelf(cur))
            return
        if (phase !== "offline") {
            focusComposer()
            return
        }
        held.button.forceActiveFocus(held.reason)
        // It may be back already, with no reason: then only this gives the ring.
        held.button.focusReason = held.reason
    }

    function requestStop() {
        disarmEditResend()
        sendWanted = ""
        if (!transportActive || disposed || stopQueued)
            return
        enqueue(stopCommand)
    }

    function checkPendingEditResend(s) {
        const intent = pendingEditResend
        if (intent === null)
            return
        if (disposed || !transportActive || !dockActive || !brokerConnected || helperGone
                || viewNo !== intent.view || viewedChat !== intent.chat || chatRun !== intent.run
                || editingMessage !== intent.message || !editSynced
                || editLoadedMessage !== intent.message || editLoadedChat !== intent.chat
                || composer.text !== intent.text
                || JSON.stringify(stagedIds()) !== intent.itemIdsKey
                || composing || troubleLocks || chatReadOnly || waitingElsewhere || recordingActive
                || (chatAccess !== "" && chatAccess !== "open")
                || turnUnsettled || turnInFlight || switchQueued || editQueued || editSyncPending
                || shareNoticeOpen) {
            disarmEditResend()
            return
        }
        if (queuedView.length > 0 || queueHeld) {
            disarmEditResend("Có tin đang chờ nên chưa tự gửi bản sửa.")
            return
        }
        if (phase === "streaming") {
            if (turnTokenId !== intent.turnToken)
                disarmEditResend()
            return
        }
        if (phase !== "ready"
                || (turnTokenId !== "" && turnTokenId !== intent.turnToken)
                || (s && s.State !== undefined && s.State !== "ready" && s.State !== "streaming")
                || (s && s.Turn && s.Turn.State === "refused" && s.Turn.Reason !== "cancelled")) {
            disarmEditResend()
            return
        }
        // Wait for remaining pages of a multi-page stopped reply before sending once.
        if (!hasHydrated || morePending || pageOwed || pollOwed)
            return
        // Check send readiness without tripping the pendingEditResend guard in sendLocked/maySend().
        const readyToSend = transportActive && conversationTakes() && !morePending && !composing
            && !sendBlockedByPending && !turnHolds && !switchQueued && !editQueued && !editUnsynced
        if (requestQueue.length > 0 || pending || stopQueued || !readyToSend
                || (itemsModel.count === 0 && composer.text.trim().length === 0)) {
            disarmEditResend()
            return
        }
        // Consume before sendTurn so no follow-up poll or signal can fire twice.
        pendingEditResend = null
        sendTurn(composer.text, stagedIds())
    }

    function dispatch(request, replay = false) {
        if (disposed || !transportActive || pending)
            return
        const req = String(request)
        const isPoll = req.indexOf("poll:") === 0
        if (req === "logout") {
            setQueue([])
        }
        if (isPoll)
            pollOwed = false
        inFlightTurn = readTurn(req)
        inFlightQueue = readQueueReq(req)
        if (inFlightTurn && inFlightTurn.Token) {
            if (chat.sendingTurn && chat.sendingTurn.token === String(inFlightTurn.Token)
                    && chat.sendingTurn.view === 0 && chat.viewNo > 0) {
                chat.sendingTurn = Object.assign({}, chat.sendingTurn, { view: chat.viewNo })
            }
            askedBefore = panel.lastAsked()
            AiDraft.dispatched(askedBefore)
        }
        // Named first: a nameless pending call would switch Send off and drop a press on it.
        inFlightRequest = req
        refreshQueueBusy()
        pending = true
        const serial = ++callSerial
        function received(call) {
            let needEditSync = 0
            try {
                // What was overtaken means nothing any more, but for the model list.
                if (!chat || chat.disposed || serial !== chat.callSerial) {
                    if (isPoll && chat && !chat.disposed)
                        chat.takeModelList(call, serial)
                    // Done or not, the view is left to the newer call; a refusal is still told.
                    if (chat && !chat.disposed && call.isError && chat.isDeletion(req))
                        chat.tellRefusedDeletion()
                    return
                }
                const sentTurn = chat.inFlightTurn
                const sentQueue = chat.inFlightQueue
                chat.inFlightTurn = null
                chat.inFlightQueue = null
                chat.pending = false
                chat.inFlightRequest = ""
                chat.refreshQueueBusy()
                const endedByUser = req === "rec-stop" || req === "rec-cancel"
                if (endedByUser)
                    chat.recEndRequested = false
                if (!chat.transportActive) {
                    chat.finishRate(req, false)
                    chat.clearQueue()
                    return
                }
                // Once sign-out is queued, older replies must not repopulate the cleared view.
                if (req !== "logout" && chat.requestQueue.indexOf("logout") !== -1) {
                    chat.finishSkippedEdit(req)
                    chat.drainQueue()
                    return
                }
                if (call.isError) {
                    if (req === chat.stopCommand) {
                        chat.stopQueued = false
                        chat.activeStopId = 0
                        chat.disarmEditResend()
                    }
                    if (req.indexOf("attach:") === 0 || req.indexOf("detach:") === 0)
                        chat.disarmEditResend()
                    const errName = call.error && call.error.name !== undefined ? String(call.error.name) : ""
                    const beforeSend = chat.showingSendingTurn && panel.followTail ? chat.sendingTurn.readingPlace : null
                    const question = errName === Bus.errorPrefix + "ConsentRequired" || errName === Bus.errorPrefix + "SecretWarning"
                    if (chat.isTurnRequest(req) && errName.indexOf(Bus.errorPrefix) === 0) {
                        chat.showDraft(AiDraft.applyAbortTurn(chat.composing, question))
                        chat.clearSendingTurn()
                    }
                    if (chat.isQueueRequest(req) && errName.indexOf(Bus.errorPrefix) === 0) {
                        if (sentQueue && sentQueue.Token)
                            chat.showDraft(AiDraft.applyAbortQueue(sentQueue.Token, chat.composing, true))
                        if (question) {
                            chat.openShareNotice(errName === Bus.errorPrefix + "ConsentRequired" ? "consent" : "secret",
                                Object.assign({ Queue: true, Names: chat.namesForIds(sentQueue ? sentQueue.Items : []) }, sentQueue))
                            if (chat.drainQueue())
                                return
                            chat.schedulePoll()
                            return
                        }
                        if (errName === Bus.errorPrefix + "QueueFull") {
                            chat.showDockNotice(["Hàng đợi đã đủ 5 tin."], false)
                            if (chat.drainQueue())
                                return
                            chat.schedulePoll(true)
                            return
                        }
                        if (errName === Bus.errorPrefix + "ItemsChanged") {
                            chat.showDockNotice(["Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi."], true)
                            if (chat.drainQueue())
                                return
                            chat.schedulePoll(true)
                            return
                        }
                        if (errName === Bus.errorPrefix + "InvalidTurn") {
                            chat.clearDockNotice()
                            chat.note = chat.turnOutOfBounds(sentQueue)
                                ? "Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại."
                                : "Chưa thực hiện được. Hãy thử lại."
                            if (chat.drainQueue())
                                return
                            chat.schedulePoll(true)
                            return
                        }
                    }
                    if (chat.isQueueDrop(req) && errName.indexOf(Bus.errorPrefix) === 0) {
                        if (errName === Bus.errorPrefix + "QueueNoRoom") {
                            chat.showDockNotice(["Không đủ chỗ cho tệp của tin chờ gửi. Hãy gỡ bớt tệp đang đính kèm rồi thử lại."], false)
                        } else if (errName !== Bus.errorPrefix + "QueueGone") {
                            chat.showDockNotice([chat.actionRefusedText], false)
                        }
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll(true)
                        return
                    }
                    if (req === "queue-send" && errName === Bus.errorPrefix + "InvalidTurn") {
                        chat.showDockNotice([chat.actionRefusedText], false)
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll(true)
                        return
                    }
                    if (chat.smoke)
                        console.warn("TRIAL_ERROR", errName)
                    if (question) {
                        panel.cancelSending(beforeSend)
                        chat.openShareNotice(errName === Bus.errorPrefix + "ConsentRequired" ? "consent" : "secret", sentTurn)
                        if (!chat.pendingShareTurn && sentTurn && AiDraft.mayResend(sentTurn.Token))
                            chat.showDraft(AiDraft.applyAbortTurn(chat.composing))
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === Bus.errorPrefix + "ItemsChanged") {
                        chat.showDockNotice(["Danh sách tệp vừa thay đổi. Kiểm tra lại rồi gửi."], true)
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll(true)
                        return
                    }
                    if (errName === Bus.errorPrefix + "FolderRejected") {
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
                    if (req === "rec-start" && (errName === Bus.errorPrefix + "NoRoom" || errName === Bus.errorPrefix + "InvalidAction")) {
                        chat.recStartPending = false
                        // Its queued end would stop a recording that belongs to another panel.
                        chat.setQueue(chat.requestQueue.filter(r => r !== "rec-stop" && r !== "rec-cancel"))
                        chat.recEndRequested = false
                        chat.showDockNotice([errName === Bus.errorPrefix + "NoRoom"
                            ? chat.rejectionSentence("Ghi âm.wav", "total") : "Chưa thực hiện được. Hãy thử lại."], false)
                        if (chat.micUsable)
                            micBtn.forceActiveFocus(Qt.TabFocusReason)
                        else
                            chat.focusComposer()
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    // Nobody asked for rec-check, so a refusal says nothing.
                    if (req === "rec-check" && errName === Bus.errorPrefix + "InvalidAction") {
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (chat.isRate(req)) {
                        chat.finishRate(req, false)
                        if (chat.drainQueue())
                            return
                        // The broker reads the store again after a failure, and may show something else.
                        chat.schedulePoll(true)
                        return
                    }
                    if (chat.isExport(req)) {
                        exporter.refused(req, errName)
                        if (chat.drainQueue())
                            return
                        // The next reply says what the broker has.
                        chat.schedulePoll(true)
                        return
                    }
                    if (chat.isHistoryAction(req)) {
                        // Never repeat a mutating request; ChatBusy leaves the row as it was, and lost replies reload.
                        if (chat.historyOpen && historyLoader.item)
                            historyLoader.item.actionFailed(req, errName)
                        if (chat.drainQueue())
                            return
                        // The broker may have left the conversation the page shows.
                        chat.schedulePoll(true)
                        return
                    }
                    if (errName === Bus.errorPrefix + "InvalidEdit") {
                        const autoSync = chat.editSyncPending
                        chat.editFocusPending = false
                        chat.editSyncPending = false
                        if (autoSync) {
                            let msg = chat.editingMessage
                            try {
                                const parsed = JSON.parse(req.slice(5))
                                if (parsed && parsed.Message > 0)
                                    msg = Number(parsed.Message)
                            } catch (e) {}
                            if (msg > 0)
                                chat.editSyncFailed = { view: chat.viewNo, chat: chat.viewedChat, message: msg }
                        } else {
                            panel.cancelPendingEditHold()
                            chat.showDockNotice([chat.actionRefusedText], false)
                        }
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll(true)
                        return
                    }
                    // Older helper without poll:edit: rejects it with InvalidAction on the first poll.
                    if (errName === Bus.errorPrefix + "InvalidAction" && req.indexOf("poll:edit:") === 0 && !chat.editPollOk) {
                        chat.legacyPoll = true
                        chat.dispatch(chat.pollRequest(), replay)
                        return
                    }
                    if (req === "edit-end") {
                        chat.editCancelFocus = false
                        chat.disarmEditResend()
                    }
                    else if (req.indexOf("edit:") === 0) {
                        chat.disarmEditResend()
                        const autoSync = chat.editSyncPending
                        chat.editFocusPending = false
                        chat.editSyncPending = false
                        if (autoSync && chat.editingMessage > 0)
                            chat.editSyncFailed = { view: chat.viewNo, chat: chat.viewedChat, message: chat.editingMessage }
                        else
                            panel.cancelPendingEditHold()
                    }
                    // Older helpers can reject a stale cursor. Retry once from zero.
                    if (errName === Bus.errorPrefix + "InvalidAction" && isPoll
                            && (exporter.running || chat.phase === "streaming"
                                || (chat.morePending && (chat.requestQueue.length === 0 || chat.isTurnRequest(chat.requestQueue[0]))))) {
                        if (!chat.hasHydrated) {
                            chat.protocolError()
                            return
                        }
                        chat.hasHydrated = false
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll()
                        return
                    }
                    if (errName === Bus.errorPrefix + "InvalidAction") {
                        if (req === "share-accept" && chat.requestQueue.length > 0
                                && (chat.requestQueue[0].indexOf("turn:") === 0 || chat.isQueueRequest(chat.requestQueue[0]))) {
                            chat.setQueue(chat.requestQueue.slice(1))
                        }
                        // Stop waiting for a page that the broker refused to serve.
                        if (isPoll && chat.turnQueued && chat.viewedChat && (!chat.hasHydrated || chat.morePending))
                            chat.setQueue(chat.requestQueue.filter(r => !chat.isTurnRequest(r)))
                        if (req.indexOf("model:") === 0 || req.indexOf("effort:") === 0)
                            chat.requestedModelName = ""
                        if (req.indexOf("chat-open:") === 0 && chat.historyOpen && historyLoader.item) {
                            historyLoader.item.refresh()
                        } else {
                            if (req === "chat-new" && chat.historyOpen)
                                chat.closeHistory(true)
                            chat.showDockNotice(["Chưa thực hiện được. Hãy thử lại."], false)
                        }
                        if (chat.drainQueue())
                            return
                        // A refused poll asked again at once would be refused again, for ever.
                        chat.schedulePoll(!isPoll)
                        return
                    }
                    if (errName === Bus.errorPrefix + "InvalidTurn") {
                        chat.clearDockNotice()
                        chat.note = chat.turnOutOfBounds(sentTurn)
                            ? "Chưa gửi được. Tin nhắn trống hoặc quá dài, hãy sửa rồi gửi lại."
                            : "Chưa thực hiện được. Hãy thử lại."
                        if (chat.drainQueue())
                            return
                        chat.schedulePoll(true)
                        return
                    }
                    // A broker that starts the CLI on need keeps the conversations.
                    // With an owner on the bus it is slow or broken, not switched off.
                    // NoReply can follow a successful write just before the helper died.
                    if (chat.lazy && !chat.serviceOwned && errName.startsWith("org.freedesktop.")
                            && errName !== "org.freedesktop.DBus.Error.NoReply")
                        chat.serviceOff()
                    else
                        chat.disconnected()
                    return
                }
                const s = chat.parseReply(call.value, isPoll)
                if (!s) {
                    chat.finishRate(req, false)
                    chat.protocolError()
                    return
                }
                if (s.Run !== undefined && s.Run !== "" && chat.chatRun !== "" && s.Run !== chat.chatRun) {
                    chat.editPollOk = false
                    chat.legacyPoll = false
                    chat.serverCanQueue = false
                }
                const hadLegacyPage = req.indexOf("poll:edit:") === 0 && !chat.editPollOk && chat.hydratedByLegacy
                if (req.indexOf("poll:edit:") === 0) {
                    chat.editPollOk = true
                    chat.hydratedByLegacy = false
                }
                // The export is not of one view, so a reply for an older one counts too. A page
                // that is cut may leave it out; every other reply that can have it is whole.
                if (req !== "logout" && s.State !== "closed") {
                    if (req.indexOf("export:") === 0)
                        exporter.accepted(req)
                    if (isPoll ? s.Export || !s.More : chat.isExport(req))
                        exporter.applyAnswer(s.Export)
                }
                const hasView = s.View !== undefined
                const isFirstReply = !chat.brokerConnected || chat.anew
                const hadBubble = chat.showingSendingTurn
                const hadSent = AiDraft.sent !== null
                const draftRes = AiDraft.applyReply(s, req, isFirstReply, chat.composing)
                if (draftRes.ignored) {
                    chat.finishSkippedEdit(req)
                    chat.finishRate(req, false)
                    if (chat.drainQueue())
                        return
                    if (!isPoll || req !== "verified")
                        chat.schedulePoll(!chat.hasHydrated)
                    return
                }
                if (chat.note === chat.protocolErrorNote)
                    chat.note = ""
                AiDraft.noteFiles(s)
                const isDeleteChat = req.indexOf("chat-delete:") === 0 || req.indexOf("chat-delete-all") === 0
                if (isDeleteChat)
                    AiDraft.dropDeleted(req)
                const prevRev = chat.chatRev
                const prevPhase = chat.phase
                let pageReplay = replay
                let closedHistory = false
                const isLogoutOrClosed = req === "logout" || s.State === "closed"
                if (isLogoutOrClosed) {
                    chat.clearSendingTurn()
                    chat.clearEditView()
                    chat.serverCanEdit = false
                    chat.serverCanQueue = false
                    chat.turnTokenId = ""
                    chat.queueHeld = false
                    AiDraft.voiceNotice = ""
                    chat.syncDraftState()
                    if (draftRes.loadComposer)
                        chat.loadDraft(draftRes.composerKey)
                } else {
                    const keepHistory = (isDeleteChat || chat.anew) && chat.historyOpen && hasView
                    if (draftRes.viewChanged) {
                        closedHistory = !keepHistory && chat.historyOpen
                        chat.handleViewChanged(s, keepHistory)
                        if (isPoll)
                            pageReplay = true
                    } else if (hasView) {
                        const reqView = chat.parsePollView(req)
                        if (isPoll && reqView >= 0 && reqView !== s.View)
                            pageReplay = true
                    }
                    if (!chat.editPollOk && chat.legacyPoll
                            && (req.indexOf("chat-open:") === 0 || (draftRes.viewChanged && !isFirstReply && s.Chat))) {
                        chat.legacyPoll = false
                    }
                    const nextTurnState = hasView && s.Turn && s.Turn.State ? String(s.Turn.State) : ""
                    const nextTurnTokenId = hasView && s.Turn && s.Turn.Token ? String(s.Turn.Token) : ""
                    const nextQueueHeld = hasView && s.QueueHeld === true
                    if (s.CanQueue === true)
                        chat.serverCanQueue = true
                    else if (isPoll)
                        chat.serverCanQueue = false
                    if (hasView) {
                        chat.anew = false
                        chat.brokerConnected = true
                        chat.chatTitle = s.Title !== undefined ? String(s.Title) : ""
                        chat.liveChat = s.Live !== undefined ? String(s.Live) : ""
                        chat.chatRun = s.Run !== undefined ? s.Run : ""
                        // Clear held before syncDraftState so removing the head cannot flash Gửi on the next row.
                        if (!nextQueueHeld)
                            chat.queueHeld = false
                    }
                    chat.syncDraftState()
                    if (hasView)
                        chat.setChatAccess(s.Access !== undefined ? String(s.Access) : "")
                    if (draftRes.refusal !== null)
                        chat.refusedReason = draftRes.refusal
                    const st = chat.sendingTurn
                    if (st && !chat.requestQueue.some(r => chat.isTurnRequest(r) && chat.turnToken(r) === st.token)) {
                        const mine = Boolean(s.Turn) && String(s.Turn.Token) === st.token
                        const nonHistTaken = !hasView && req.indexOf("turn:") === 0 && s.State === "streaming"
                        const tState = mine ? String(s.Turn.State) : (nonHistTaken ? "sent" : "")
                        const abandoned = !st.taken && hadSent && tState !== "sent"
                            && (AiDraft.sent === null || AiDraft.sent.state === "refused")
                        if (tState === "refused" || abandoned) {
                            chat.clearSendingTurn()
                        } else if (tState === "opening") {
                            if (st.chat === "" && st.view === 0 && hasView)
                                chat.sendingTurn = Object.assign({}, st, { view: s.View })
                        } else if (tState === "sent" || st.taken) {
                            const nextChat = st.chat
                                || (hasView && (st.view === 0 || s.View === st.view) && s.Chat ? String(s.Chat)
                                    : (s.Live ? String(s.Live) : ""))
                            const hasPage = typeof s.Next === "string" && /^\d+:\d+$/.test(s.Next)
                            let hasNewUser = false
                            if (hasPage && Array.isArray(s.Blocks)) {
                                for (let i = 0; i < s.Blocks.length; ++i) {
                                    const b = s.Blocks[i]
                                    if (b && b.Role === "user" && Number(b.ID) > chat.askedBefore) {
                                        hasNewUser = true
                                        break
                                    }
                                }
                            }
                            const leftChat = st.taken && hasView && nextChat.length > 0 && chat.viewedChat !== nextChat
                            const delivered = leftChat || (hasPage
                                && (hasNewUser || (!s.More && (nextChat.length === 0 || chat.viewedChat === nextChat || !hasView))))
                            if (delivered)
                                chat.clearSendingTurn()
                            else
                                chat.sendingTurn = Object.assign({}, st, { taken: true, chat: nextChat })
                        }
                    }
                    if (draftRes.startedQueued) {
                        const q = draftRes.startedQueued
                        const hasPage = typeof s.Next === "string" && /^\d+:\d+$/.test(s.Next)
                        const liveTurn = s.State === "streaming" || s.State === "connecting"
                        if ((!hasPage || s.More === true) && liveTurn) {
                            chat.askedBefore = panel.lastAsked()
                            chat.sendingTurn = {
                                token: q.token,
                                chat: q.chat || chat.viewedChat,
                                view: chat.viewNo,
                                body: chat.formatQueuedBody(q),
                                readingPlace: null,
                                taken: true,
                                itemIds: []
                            }
                        } else if (chat.sendingTurn && chat.sendingTurn.token === q.token) {
                            chat.clearSendingTurn()
                        }
                    }
                    if (draftRes.loadComposer)
                        chat.loadDraft(draftRes.composerKey)
                    if (chat.isQueueDrop(req) && s.Dropped)
                        chat.focusComposer()
                    if (req === "queue-send")
                        Qt.callLater(chat.restoreFocusFromStrip)
                    if (isPoll) {
                        const nextCanEdit = req.indexOf("poll:edit:") === 0 && s.CanEdit === true
                        if (nextCanEdit && !chat.serverCanEdit)
                            chat.editSyncFailed = null
                        chat.serverCanEdit = nextCanEdit
                    }
                    if (req === "edit-end") {
                        const focusAfter = chat.editCancelFocus
                        chat.editCancelFocus = false
                        chat.editingMessage = 0
                        chat.editingFiles = false
                        chat.editLoadedMessage = 0
                        chat.editLoadedChat = ""
                        chat.editSyncFailed = null
                        chat.editEndReloadPending = false
                        chat.staleEditPending = false
                        chat.showDraft(AiDraft.applyEndEdit(chat.viewedChat, false, chat.composing))
                        panel.endEditHold(true)
                        if (focusAfter)
                            chat.focusComposer()
                    } else if (req.indexOf("edit:") === 0) {
                        const focusAfter = chat.editFocusPending
                        const autoSync = chat.editSyncPending
                        chat.editFocusPending = false
                        if (s.Editing && typeof s.Editing.Text === "string") {
                            const nextMsg = Number(s.Editing.Message)
                            panel.beginEditHold(nextMsg)
                            chat.editingMessage = nextMsg
                            chat.editingFiles = s.Editing.Files === true
                            chat.editSyncFailed = null
                            chat.editEndReloadPending = false
                            chat.staleEditPending = false
                            const edit = AiDraft.applyBeginEdit(chat.viewedChat, chat.editingMessage, s.Editing.Text)
                            if (chat.composing) {
                                // A new word started during the request. Keep typing into the aside.
                                chat.syncDraftState()
                            } else {
                                chat.showDraft(edit)
                                chat.editLoadedMessage = chat.editingMessage
                                chat.editLoadedChat = chat.viewedChat
                                composer.deselect()
                                composer.cursorPosition = composer.text.length
                            }
                            chat.editSyncPending = false
                            if (focusAfter)
                                chat.focusComposer()
                        } else {
                            chat.editSyncPending = false
                            if (autoSync && chat.editingMessage > 0)
                                chat.editSyncFailed = { view: chat.viewNo, chat: chat.viewedChat, message: chat.editingMessage }
                            else
                                panel.cancelPendingEditHold()
                        }
                    } else if (hasView) {
                        if (s.Editing) {
                            const nextMsg = Number(s.Editing.Message)
                            if (chat.editSyncFailed && (chat.editSyncFailed.view !== chat.viewNo
                                    || chat.editSyncFailed.chat !== chat.viewedChat
                                    || chat.editSyncFailed.message !== nextMsg))
                                chat.editSyncFailed = null
                            const nextPhase = s.State !== undefined ? (s.State === "idle" ? "ready" : String(s.State)) : chat.phase
                            const nextOpening = nextPhase === "connecting" && nextTurnState === "opening"
                            const saved = AiDraft.aside[chat.viewedChat]
                            const willSync = !(saved && saved.message === nextMsg)
                                && chat.canTryEditSync(nextMsg, nextOpening)
                            if (willSync) {
                                // Hold strip hidden until sync edit: is dispatched so succeeding syncs never flash.
                                chat.editSyncPending = true
                                needEditSync = nextMsg
                            }
                            chat.editingMessage = nextMsg
                            chat.editingFiles = s.Editing.Files === true
                            chat.editEndReloadPending = false
                            if (saved && saved.message === nextMsg) {
                                if (!chat.editSynced && !chat.composing)
                                    chat.adoptSyncedEdit(nextMsg)
                            } else if (chat.editLoadedMessage > 0 && chat.editLoadedChat === chat.viewedChat) {
                                chat.editLoadedMessage = 0
                                chat.editLoadedChat = ""
                            }
                        } else {
                            const endedBySend = chat.isTurnRequest(req) || hadBubble || draftRes.shouldScroll
                                || (st !== null && st.taken)
                            const wasLoaded = chat.editLoadedMessage > 0 && chat.editLoadedChat === chat.viewedChat
                            chat.editingMessage = 0
                            chat.editingFiles = false
                            chat.editLoadedMessage = 0
                            chat.editLoadedChat = ""
                            chat.editSyncFailed = null
                            if (chat.viewedChat && AiDraft.aside[chat.viewedChat]
                                    && !(AiDraft.sent && AiDraft.sent.chat === chat.viewedChat)
                                    && !AiDraft.waiting[chat.viewedChat]
                                    && !chat.editQueued) {
                                chat.showDraft(AiDraft.applyEndEdit(chat.viewedChat, true, chat.composing))
                            } else if (wasLoaded && !endedBySend) {
                                if (chat.composing)
                                    chat.editEndReloadPending = true
                                else
                                    chat.loadDraft(chat.currentDraftKey())
                            }
                            if (panel.holdingEdit)
                                panel.endEditHold(!endedBySend)
                        }
                    }
                    if (hasView) {
                        // Keep turnState after edit sync so editSyncPending arms before openingTurn ends;
                        // order with turnTokenId so openingQueueToken never briefly matches the wrong row.
                        if (nextTurnState === "opening") {
                            chat.turnTokenId = nextTurnTokenId
                            chat.turnState = nextTurnState
                        } else {
                            chat.turnState = nextTurnState
                            chat.turnTokenId = nextTurnTokenId
                        }
                        chat.queueHeld = nextQueueHeld
                    }
                }
                const shouldScroll = draftRes.shouldScroll && !hadBubble
                if (s.Rejected !== undefined && s.Rejected !== null) {
                    // The notice is measured beside the cards of this same reply.
                    if (s.Items !== undefined && s.Items !== null)
                        chat.syncItems(s.Items)
                    if (s.Rejected.length > 0) {
                        if (chat.pendingEditResend && (req.indexOf("attach:") === 0 || req.indexOf("mention:") === 0 || req === "paste"))
                            chat.disarmEditResend()
                        chat.showDockNotice(chat.formatRejectedLines(s.Rejected), false)
                    }
                    else if (req.indexOf("attach:") === 0 || req.indexOf("mention:") === 0 || req === "paste")
                        chat.clearDockNotice()
                }
                const wasHydrated = chat.hasHydrated
                const prevCursor = chat.cursor
                if (isPoll) {
                    chat.hasHydrated = true
                    chat.pageOwed = Boolean(s.More)
                    if (req.indexOf("poll:edit:") !== 0)
                        chat.hydratedByLegacy = true
                }
                // A status without rows may end the session: its notice is on the page.
                if (s.Next === undefined && s.State === "interrupted" && chat.phase !== "interrupted")
                    chat.pageOwed = true
                // Also for the chat that takes over from one that was unloaded.
                if (hasView && AiDraft.unsaidView > 0) {
                    if (s.View === AiDraft.unsaidView) {
                        panel.awaitedNotice = chat.signOutUnfinishedText
                    } else {
                        AiDraft.unsaidView = 0
                        panel.awaitedNotice = ""
                    }
                }
                chat.acceptPage(s, pageReplay)
                if (isPoll && hadLegacyPage && !draftRes.viewChanged && s.Reset !== true && !chat.morePending && panel.blockCount > 0) {
                    // Blocks fetched via legacy poll: lack Editable; reload once now that poll:edit: works.
                    chat.keptPlace = panel.readingAt()
                    chat.hasHydrated = false
                    chat.cursor = "0:0"
                    chat.pollOwed = true
                }
                if (isPoll && chat.morePending && wasHydrated && !draftRes.viewChanged
                        && chat.cursor === prevCursor && chat.turnQueued) {
                    chat.protocolError()
                    return
                }
                if (isPoll && chat.hasHydrated && !chat.morePending) {
                    chat.settleLostTurn()
                    chat.settleOrphanQueued()
                }
                if (isPoll && chat.keptPlace && chat.hasHydrated && !chat.morePending) {
                    const place = chat.keptPlace
                    chat.keptPlace = null
                    Qt.callLater(() => panel.readFrom(place))
                }
                if (s.Models !== undefined)
                    chat.catalogSerial = serial
                // An export reply leaves no page to read: the end of a live turn is owed one.
                if (chat.isExport(req) && (prevPhase === "streaming" || prevPhase === "connecting")
                        && chat.phase !== "streaming" && chat.phase !== "connecting")
                    chat.pageOwed = true
                chat.finishRate(req, true)
                const nextRev = (!isLogoutOrClosed && hasView)
                    ? (s.Rev !== undefined ? Number(s.Rev) : 0) : chat.chatRev
                if (chat.isHistoryAction(req) && chat.historyOpen && historyLoader.item)
                    historyLoader.item.actionSucceeded(req, prevRev, nextRev)
                if (!isLogoutOrClosed && hasView)
                    chat.chatRev = nextRev
                if (shouldScroll)
                    panel.scrollToLatest()
                if (closedHistory)
                    chat.focusAfterHistoryClose()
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
                    if (!chat.disposed && chat.dockActive) {
                        if (itemsModel.count > 0)
                            attachStrip.focusRemoveAt(targetIdx)
                        else
                            composer.forceActiveFocus()
                    }
                }

                if (req === chat.stopCommand && chat.phase !== "streaming" && !chat.openingTurn) {
                    chat.stopQueued = false
                    chat.activeStopId = 0
                }

                if (req === "logout" || chat.phase === "closed") {
                    // The desktop's helper stays after a disconnect.
                    const off = chat.phase === "disconnected"
                    const retryFailed = req === "logout" && chat.phase !== "closed" && !off
                    chat.brokerConnected = (retryFailed || off) && hasView
                    chat.clearQueue()
                    chat.chatTitle = ""
                    chat.liveChat = ""
                    chat.setChatAccess("")
                    chat.chatRev = 0
                    chat.turnState = ""
                    chat.turnTokenId = ""
                    chat.queueHeld = false
                    chat.refusedReason = ""
                    chat.clearDockNotice()
                    chat.closeShareNotice(false)
                    chat.dragActive = false
                    if (retryFailed) {
                        // The broker's page is a new one: the old cursor is past its end.
                        chat.handleViewChanged(s, false)
                        // It comes with that page, and it is news.
                        panel.awaitedNotice = chat.signOutUnfinishedText
                        chat.schedulePoll(true)
                    } else if (off) {
                        chat.handleViewChanged(s, false)
                        chat.schedulePoll(true)
                    } else if (!isPoll && chat.phase === "closed") {
                        panel.clearAll()
                    }
                    return
                }
                // After the page of the draft is in place, which clears the notices.
                if (chat.isShown && hasView && chat.phase !== "disconnected" && AiDraft.takeRemovedFiles(chat.viewedChat))
                    chat.showDockNotice(["Tệp đính kèm chưa gửi đã bị gỡ khi ngắt kết nối. Hãy đính kèm lại."], false, "warn")
                if (chat.phase === "offline") {
                    chat.brokerConnected = false
                    chat.closeShareNotice(false)
                    chat.dragActive = false
                    chat.clearQueue()
                    return
                }
                if (chat.phase === "failed") {
                    chat.dropFileQuestion()
                    chat.dragActive = false
                    const kept = chat.keepWithoutWorker()
                    chat.stopQueued = false
                    chat.activeStopId = 0
                    if (kept.length > 0) {
                        chat.drainQueue()
                        return
                    }
                    if ((isPoll && chat.morePending || exporter.running) && chat.note !== chat.protocolErrorNote)
                        chat.schedulePoll()
                    return
                }
                if (isPoll && chat.recCheckOwed)
                    chat.checkMicrophone(s)
                if (needEditSync > 0) {
                    chat.syncEditAfterReload(needEditSync)
                    needEditSync = 0
                }
                if (chat.drainQueue())
                    return

                if (isPoll && chat.pendingEditResend !== null) {
                    chat.checkPendingEditResend(s)
                    if (chat.pending || chat.requestQueue.length > 0)
                        return
                }

                if (!isPoll) {
                    // An export reply leaves no page to read; the finally below sees to an owed one.
                    if (req !== "verified")
                        chat.schedulePoll(!chat.isExport(req))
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
                chat.schedulePoll(chat.pollOwed)
            } finally {
                if (needEditSync > 0 && chat && !chat.disposed && !chat.editQueued && !chat.isEditRequest(chat.inFlightRequest))
                    chat.editSyncPending = false
                // An owed page is read however this request ends. Not after a poll, which would
                // repeat itself, nor after a call that another has overtaken.
                if (!isPoll && chat && !chat.disposed && serial === chat.callSerial && (chat.pageOwed || chat.pollOwed))
                    chat.schedulePoll(true)
                if (chat && !chat.disposed && serial === chat.callSerial && chat.refusalUnsaid && call && !call.isError
                        && (chat.brokerConnected || chat.phase === "closed")) {
                    chat.refusalUnsaid = false
                    chat.showDockNotice([chat.actionRefusedText], false)
                }
                if (call)
                    call.destroy()
            }
        }
        const done = req === "logout" ? AiDraft.signOutSent(received)
            : isQueueRequest(req) ? AiDraft.queueSent(chat, req, Bus.errorPrefix, received)
            : received
        sessionBus.asyncCall(serviceCall(req), done, done)
    }

    function serviceCall(req) {
        return {
            service: Bus.name,
            path: "/Chat",
            iface: Bus.name,
            member: "Dispatch",
            signature: "(s)",
            // No is the history page's own number; the broker does not get it.
            arguments: [isHistoryAction(req) ? req.replace(/,"No":\d+\}$/, "}") : req]
        }
    }

    // The view, the conversation whose text the composer holds, the files, and
    // the text with the composed word in its place.
    function screenPicture() {
        const at = composer.cursorPosition
        const ids = liveHereForQueue ? queueableIds() : stagedIds()
        return JSON.stringify([viewNo, composerDraftKey, editingMessage, ids,
                               composer.text.slice(0, at) + preedit + composer.text.slice(at)])
    }

    function pressSend(on) {
        if (dockActive && on === screenPicture())
            composerWord.commitWord(submit, on)
    }

    function pressEditResend() {
        if (!dockActive || !editResendEnabled)
            return
        pressSend(screenPicture())
    }

    function submit() {
        if (pendingEditResend !== null)
            return
        if (editingActive && (phase === "streaming" || openingTurn) && !waitingElsewhere) {
            if (!editSynced)
                return
            if (queuedView.length > 0 || queueHeld) {
                showDockNotice(["Có tin đang chờ. Gửi hoặc hủy tin chờ trước khi gửi bản sửa."], false)
                return
            }
            if (phase !== "streaming" || !transportActive || !dockActive || troubleLocks || chatReadOnly
                    || recordingActive || (chatAccess !== "" && chatAccess !== "open")
                    || shareNoticeOpen || composing || turnInFlight || turnHolds
                    || switchQueued || editQueued || sendBlockedByPending || !hasComposerContent) {
                showDockNotice(["Chờ Gemini trả lời xong để gửi bản sửa."], false)
                return
            }
            if (itemsModel.count === 0 && composer.text.trim().length === 0)
                return
            const reuseStop = stopQueued
            const intent = {
                view: viewNo,
                chat: viewedChat,
                run: chatRun,
                message: editingMessage,
                text: composer.text,
                itemIdsKey: JSON.stringify(stagedIds()),
                turnToken: turnTokenId,
                stopId: reuseStop ? activeStopId : (stopSeq + 1)
            }
            // Arm before enqueue so a synchronous cancel failure disarms cleanly.
            pendingEditResend = intent
            if (reuseStop) {
                clearDockNotice()
                return
            }
            if (!enqueue(stopCommand)) {
                if (pendingEditResend === intent)
                    pendingEditResend = null
                return
            }
            if (pendingEditResend === intent)
                clearDockNotice()
            return
        }
        if (mayQueue()) {
            const items = queueableIds()
            if (items.length === 0 && composer.text.trim().length === 0)
                return
            queueMessage(composer.text, items, queueableNames())
            return
        }
        if (!maySend() || requestQueue.length >= maxQueueSize)
            return
        if (itemsModel.count === 0 && composer.text.trim().length === 0)
            return
        sendTurn(composer.text, stagedIds())
    }

    function queueMessage(text, items, names) {
        const rawCursor = composer.cursorPosition
        const clean = trimBlankLines(text)
        if (items.length === 0 && clean.trim().length === 0)
            return
        if (queuedView.length >= 5) {
            showDockNotice(["Hàng đợi đã đủ 5 tin."], false)
            return
        }
        if (clean !== text && composer.text === text) {
            const pos = Math.min(rawCursor, clean.length)
            const wasReady = draftReady
            draftReady = false
            composer.text = clean
            composer.cursorPosition = pos
            lastDraftText = clean
            draftReady = wasReady
            storeComposerDraft(clean, pos)
        }
        const needsConfirm = items.length > 0 && (!shareAccepted || hasSecretInIds(items))
        const payload = {
            Text: clean,
            Items: items,
            Confirm: false,
            Token: AiDraft.nextToken(),
            Chat: chat.viewedChat,
            After: chat.queueAfterToken
        }
        chat.refusedReason = ""
        clearDockNotice()
        if (!needsConfirm) {
            showDraft(AiDraft.applyBeginQueue(payload.Token, clean, chat.viewedChat, chat.chatRun, names,
                { view: chat.viewNo, after: payload.After, afterMsg: panel.lastAsked(), composing: composing }))
            panel.showQueued()
        }
        const ok = enqueue("queue:" + JSON.stringify(payload))
        if (!ok && !needsConfirm)
            showDraft(AiDraft.applyAbortQueue(payload.Token, composing, true))
    }

    function sendQueued() {
        if (disposed || !transportActive || !queueHeld || queuedView.length === 0 || queueSendPending)
            return
        if (phase !== "ready" || troubleLocks || chatReadOnly || waitingElsewhere || recordingActive
                || editingActive || morePending || sendLocked)
            return
        clearDockNotice()
        refusedReason = ""
        enqueue("queue-send")
    }

    function cancelQueued(token) {
        const tok = String(token || "")
        if (disposed || !transportActive || tok.length === 0)
            return
        const req = "queue-drop:" + tok
        if (inFlightRequest === req || requestQueue.indexOf(req) !== -1)
            return
        clearDockNotice()
        enqueue(req)
    }

    // Asks for the rest of an answer that was cut, as if those words were typed.
    function continueAnswer() {
        if (!offersContinue || !maySend() || requestQueue.length >= maxQueueSize)
            return
        sendTurn("Tiếp tục", [], true)
        focusComposer()
    }

    function trimBlankLines(text) {
        const lines = String(text || "").split("\n")
        let first = 0, end = lines.length
        while (first < end && !lines[first].trim())
            ++first
        while (end > first && !lines[end - 1].trim())
            --end
        if (end > first && end < lines.length && lines[end - 1].endsWith("\r"))
            lines[end - 1] = lines[end - 1].slice(0, -1)
        return lines.slice(first, end).join("\n")
    }

    function sendTurn(text, items, synthetic = false) {
        // The page read decides whether the lost message was stored, so that it
        // does not go twice.
        if (helperGone && turnLost && lostHere) {
            revive()
            return
        }
        const rawCursor = composer.cursorPosition
        const clean = trimBlankLines(text)
        if (clean !== text && composer.text === text) {
            const pos = Math.min(rawCursor, clean.length)
            const wasReady = draftReady
            draftReady = false
            composer.text = clean
            composer.cursorPosition = pos
            lastDraftText = clean
            draftReady = wasReady
            storeComposerDraft(clean, pos)
        }
        const names = stagedNames()
        // Files that still need a share or secret confirmation stay in the composer until confirmed.
        const needsConfirm = items.length > 0 && (!shareAccepted || hasSecretItem())
        const edits = !synthetic && chat.editSynced ? chat.editingMessage : 0
        const payload = {
            Text: clean,
            Items: items,
            Confirm: false,
            Token: AiDraft.nextToken(),
            Chat: chat.viewedChat
        }
        if (edits > 0)
            payload.Edits = edits
        chat.refusedReason = ""
        clearDockNotice()
        const ok = enqueue("turn:" + JSON.stringify(payload), { show: needsConfirm, synthetic: synthetic })
        if (ok && !needsConfirm)
            beginOptimisticSend(payload.Token, formatQuestion(clean, names), items)
    }

    Component.onCompleted: {
        AiDraft.applyFinishComposing()
        // No reply to a call of the tab before this one will come: unless one
        // names its turn, the page tells what became of it.
        AiDraft.applyLoseTurn(false)
        AiDraft.applyOrphanQueued("")
        chat.syncDraftState()
        const initKey = chat.currentDraftKey()
        chat.loadDraft(initKey)
        if (chat.viewedChat.length > 0 && AiDraft.aside[chat.viewedChat] && initKey === chat.viewedChat) {
            chat.editLoadedMessage = AiDraft.aside[chat.viewedChat].message
            chat.editLoadedChat = chat.viewedChat
        }
        draftReady = true
        readyFlag = true
        wasShown = isShown
        recCheckOwed = isShown
        if (transportActive && isShown)
            reconnect()
    }

    Component.onDestruction: {
        disarmEditResend()
        if (composing)
            composerWord.commitWord(null)
        if (staleEditPending)
            storeStaleEdit(currentDraftKey(), composer.text, composer.cursorPosition, false)
        tellSeen(false)
        const owed = transportActive ? owedRecordingEnd() : ""
        if (owed)
            sessionBus.asyncCall(serviceCall(owed), AiDraft.release, AiDraft.release)
        if (inFlightQueue && inFlightQueue.Token)
            AiDraft.applyOrphanQueued(String(inFlightQueue.Token))
        disposed = true
        readyFlag = false
        inFlightRequest = ""
        inFlightTurn = null
        inFlightQueue = null
        dragActive = false
        clearQueue()
        clearDockNotice()
        closeHistory(false)
        closeShareNotice(false)
        closeMention(false)
        closeFolderPopup(false)
        closeModelMenu(false)
        scopeBar.closePopup()
        fileDialogLoader.active = false
        folderDialogLoader.active = false
        pollTimer.stop()
        if (headerRow.settingsMenu.visible || headerRow.settingsMenu.opened)
            headerRow.settingsMenu.close()
        if (attachMenu.visible || attachMenu.opened) {
            attachMenu.close()
        }
        if (reviewModeBox.popup.visible || reviewModeBox.popup.opened)
            reviewModeBox.popup.close()
    }

    onChatReadOnlyChanged: {
        if (chatReadOnly) {
            disarmEditResend()
            dragActive = false
            closeMenus(headerRow.settingsMenu)
            fileDialogLoader.active = false
            folderDialogLoader.active = false
            mentionAwaitsFolder = false
        }
    }

    onPhaseChanged: {
        sendWanted = ""
        if (phase !== "streaming" && phase !== "ready")
            disarmEditResend()
        // Signed out elsewhere, or the broker ended: the next account asks its own.
        if (phase === "login" || phase === "closed" || phase === "disconnected")
            exporter.forget()
        if (phase !== "streaming" && !openingTurn) {
            stopQueued = false
            activeStopId = 0
        }
        // canAttach may not have followed the phase yet, so the phase is asked too.
        if (!canAttach || (phase !== "ready" && phase !== "streaming")) {
            dragActive = false
            closeMention(false)
            closeFolderPopup(false)
            if (attachMenu.visible || attachMenu.opened) {
                attachMenu.close()
            }
        }
        // Nothing picked once the session has ended is taken: the dialogs go.
        if (phase === "interrupted" || phase === "limit" || phase === "failed" && !invalidReply) {
            fileDialogLoader.active = false
            folderDialogLoader.active = false
            mentionAwaitsFolder = false
        }
        if (!modelCanOpen)
            closeModelMenu(false)
        // Signing out can still be asked for while the session has stopped.
        if (phase === "offline" || phase === "login" || phase === "closed" || phase === "disconnected") {
            closeShareNotice(false)
            scopeBar.closePopup()
        }
        else if (phase === "failed" || phase === "limit" || phase === "choose" || phase === "interrupted")
            dropFileQuestion()
    }

    onRecordingChanged: {
        // The rows swap under the pointer.
        if (isShown)
            swapGuardTimer.restart()
        if (recording) {
            closeRecordingRivals()
            dropFileQuestion()
            dragActive = false
            // After the popups have given the focus back.
            Qt.callLater(focusRecorder)
        } else {
            recEndRequested = false
        }
    }

    onTransportActiveChanged: {
        if (!transportActive) {
            disarmEditResend()
            pollTimer.stop()
            sendOwed()
            clearQueue()
            if (!disposed) {
                if (turnUnsettled)
                    showDraft(AiDraft.applyLoseTurn(composing, lazy))
                clearSendingTurn()
            }
        }
    }

    onNarrowChanged: {
        if (narrow) {
            closeMention(false)
            closeFolderPopup(false)
            closeModelMenu(false)
            scopeBar.closePopup()
        }
        if (narrow && (headerRow.settingsMenu.visible || headerRow.settingsMenu.opened))
            headerRow.settingsMenu.close()
        if (narrow && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
        if (narrow && (attachMenu.visible || attachMenu.opened))
            attachMenu.close()
        if (narrow && historyLoader.item)
            historyLoader.item.closeMenus()
    }

    // The desktop's helper notifies of an answer only while no copy of the tab
    // is seen. It is not told through a call that would start one.
    readonly property bool hearsSeen: desktop && brokerConnected && serviceOwned && !helperGone && phase !== "offline"
        && phase !== "closed"
    onHearsSeenChanged: tellSeen(isShown)
    onChatRunChanged: {
        if (pendingEditResend && chatRun !== pendingEditResend.run)
            disarmEditResend()
        tellSeen(isShown)
    }

    function tellSeen(shown) {
        if (!transportActive)
            return
        const word = AiDraft.seenWord(chat, shown, hearsSeen ? chatRun : null)
        // Any call would start a helper that has gone.
        if (word && serviceOwned && !helperGone)
            sessionBus.asyncCall(serviceCall(word), AiDraft.release, AiDraft.release)
    }

    onHideReviewModeChanged: {
        if (hideReviewMode) {
            resetReviewMode()
            if (reviewModeBox.popup.visible || reviewModeBox.popup.opened)
                reviewModeBox.popup.close()
        }
    }

    onDesktopChanged: {
        // Desktop shows fixed scope explanations instead of the simulated review selector.
        if (!desktop)
            scopeBar.closePopup()
    }

    onIsShownChanged: {
        tellSeen(isShown)
        if (!isShown) {
            disarmEditResend()
            scopeBar.closePopup()
        }
        if (!isShown && (headerRow.settingsMenu.visible || headerRow.settingsMenu.opened))
            headerRow.settingsMenu.close()
        if (!isShown && (attachMenu.visible || attachMenu.opened))
            attachMenu.close()
        if (!isShown && (reviewModeBox.popup.visible || reviewModeBox.popup.opened))
            reviewModeBox.popup.close()
        if (!isShown) {
            if (composing)
                composerWord.commitWord(null)
            sendWanted = ""
            if (staleEditPending)
                storeStaleEdit(currentDraftKey(), composer.text, composer.cursorPosition, false)
            editEscapeHeld = false
            dropCopy()
            historyCallToken += 1
            if (historyLoader.item)
                historyLoader.item.closeMenus()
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
            hiddenEcho = ""
            // Another view may have moved on. The poll still names the View this one
            // drew, which is what gets it the whole page.
            const drawn = viewNo
            syncDraftState()
            viewNo = drawn
            const shownDraft = currentDraftKey()
            loadDraft(shownDraft)
            if (viewedChat.length > 0 && AiDraft.aside[viewedChat] && shownDraft === viewedChat) {
                editLoadedMessage = AiDraft.aside[viewedChat].message
                editLoadedChat = viewedChat
            } else {
                editLoadedMessage = 0
                editLoadedChat = ""
            }
            if (legacyPoll && !editPollOk)
                legacyPoll = false
            if (helperGone)
                revive()
            else
                pollNow()
        } else if (!isShown) {
            pollTimer.stop()
        }
        wasShown = isShown
    }

    // There for one write only: a Clipboard that stays follows every change of the system's.
    Loader {
        id: clipboardLoader
        objectName: "aiClipboard"
        active: false
        sourceComponent: Component {
            KAddons.Clipboard {}
        }
    }

    ListModel {
        id: itemsModel
    }

    // Takes Esc before the popup that hosts the panel closes on it, until the end is answered.
    Shortcut {
        sequence: "Escape"
        context: Qt.WindowShortcut
        autoRepeat: false
        enabled: (chat.recordingActive || chat.recEndRequested) && chat.dockActive
        // It keeps the clip, like "Xong". A microphone that is not open yet has none: the
        // start is dropped.
        onActivated: chat.endRecording(chat.recording ? "rec-stop" : "rec-cancel")
    }

    // Escape cancels editing after open menus, @ list and IME composition.
    Shortcut {
        sequence: "Escape"
        context: Qt.WindowShortcut
        autoRepeat: false
        enabled: chat.editingStripVisible && chat.dockActive
            && !chat.recordingActive && !chat.recEndRequested
            && !chat.composing
            && !chat.dragActive && !chat.anyPopupOpen
        onActivated: {
            chat.editEscapeHeld = true
            chat.cancelEdit(true)
        }
    }

    FontMetrics {
        id: noticeMetrics
        font.family: aiTheme.sansFamily
        font.pixelSize: aiTheme.labelSize
        font.weight: Font.Medium
    }

    AiExporter {
        id: exporter
        send: req => chat.historyAllowed && chat.enqueue(req)
        page: historyLoader.item
        starting: chat.inFlightRequest.indexOf("export:") === 0
            || chat.requestQueue.some(r => r.indexOf("export:") === 0)
        // One dialog of any kind at a time.
        onOpening: {
            fileDialogLoader.active = false
            folderDialogLoader.active = false
            chat.mentionAwaitsFolder = false
        }
        // A list reply can be the first to speak of a running export.
        onRunningChanged: {
            if (chat.disposed || chat.pending)
                return
            // Only to start the polling, or to end the one that was for the export: an
            // earlier poll that is due stays.
            if (running ? !pollTimer.running || pollTimer.interval > 250
                        : pollTimer.running && pollTimer.interval === 250)
                chat.schedulePoll()
        }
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
                    if (!chat.disposed && chat.dockActive)
                        attachBtn.forceActiveFocus()
                }
                onRejected: {
                    chat.closeFileDialog()
                    if (!chat.disposed && chat.dockActive)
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
                    if (!chat.disposed && chat.dockActive && folderPopup.opened)
                        folderPopup.focusAdd()
                }
                onRejected: {
                    chat.closeFolderDialog()
                    if (chat.mentionAwaitsFolder) {
                        chat.mentionAwaitsFolder = false
                        if (!chat.disposed && chat.dockActive)
                            composer.forceActiveFocus()
                    }
                    if (!chat.disposed && chat.dockActive && folderPopup.opened)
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
        enabled: chat.dockActive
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
        active: chat.dragActive && chat.dockActive
        x: mainLayout.x + panel.x
        y: mainLayout.y + panel.y
        width: panel.width
        height: panel.height
        z: 20
        sourceComponent: Component {
            Rectangle {
                id: dropOverlay
                radius: aiTheme.round
                color: aiTheme.hover

                Shape {
                    id: dropShape
                    anchors.fill: parent
                    ShapePath {
                        id: dropPath
                        readonly property real inset: 1
                        readonly property real r: Math.max(0, Math.min(aiTheme.round - 1, (Math.min(dropShape.width, dropShape.height) - 2 * inset) / 2))
                        readonly property real leftX: inset
                        readonly property real topY: inset
                        readonly property real rightX: Math.max(inset + 2 * r, dropShape.width - inset)
                        readonly property real botY: Math.max(inset + 2 * r, dropShape.height - inset)
                        fillColor: "transparent"
                        strokeColor: aiTheme.accent
                        strokeWidth: aiTheme.focus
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
                        color: aiTheme.accent
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: "Thả tệp để đính kèm"
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.family: aiTheme.sansFamily
                        font.pixelSize: aiTheme.bodySize
                        font.weight: Font.DemiBold
                        lineHeightMode: Text.FixedHeight
                        lineHeight: aiTheme.bodyLine
                        color: aiTheme.text
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: "Tệp sẽ được thêm vào bản nháp."
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.family: aiTheme.sansFamily
                        font.pixelSize: aiTheme.labelSize
                        lineHeightMode: Text.FixedHeight
                        lineHeight: aiTheme.labelLine
                        color: aiTheme.secondary
                    }
                }
            }
        }
    }

    DBus.DBusServiceWatcher {
        id: serviceWatcher
        watchedService: chat.transportActive ? Bus.name : ""
    }

    Connections {
        target: serviceWatcher
        enabled: chat.transportActive
        function onRegisteredChanged() {
            if (!chat.transportActive)
                return
            chat.serviceChanged(serviceWatcher.registered)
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
        readonly property real padding: aiTheme.pad
        radius: aiTheme.round
        color: aiTheme.panel
        border.width: 0
    }

    // One memory of the pointer for all the menus.
    AiPointer { id: pointerPlace }
    readonly property alias pointerWatch: pointerPlace

    ColumnLayout {
        id: mainLayout
        anchors.fill: parent
        anchors.margins: aiFrame.padding
        spacing: aiTheme.gap
        palette.window: aiTheme.panel
        palette.windowText: aiTheme.text
        palette.base: aiTheme.panel
        palette.text: aiTheme.text
        palette.placeholderText: aiTheme.secondary
        palette.button: aiTheme.hover
        palette.buttonText: aiTheme.text
        palette.highlight: aiTheme.accent
        palette.highlightedText: aiTheme.accentText
        palette.accent: aiTheme.accent
        palette.mid: aiTheme.outline
        palette.dark: aiTheme.outline
        palette.disabled.button: aiTheme.panel
        palette.disabled.buttonText: aiTheme.disabled
        palette.disabled.windowText: aiTheme.disabled
        palette.disabled.text: aiTheme.disabled

        AiHeader {
            id: headerRow
            card: chat
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignTop
            theme: aiTheme
            title: chat.historyOpen
                ? (historyLoader.item ? historyLoader.item.pageTitle : "Lịch sử")
                : (chat.showingChatTitle ? chat.chatTitle : "Island AI")
            showsChat: chat.showingChatTitle
            historyOpen: chat.historyOpen
            historyArchived: historyLoader.item !== null && historyLoader.item.archived
            historySelecting: historyLoader.item !== null && historyLoader.item.selecting
            historySelectAllEnabled: historyLoader.item !== null && historyLoader.item.selectAllEnabled
            historyMenuOpen: historyLoader.item !== null && historyLoader.item.historyMenuOpen
            settingsVisible: !chat.narrow
            scrolled: !chat.historyOpen && panel.scrolledAbove
            newEnabled: chat.chatsAllowed
            onHistoryClicked: chat.openHistory()
            onNewClicked: chat.newChat(false)
            onBackClicked: {
                if (historyLoader.item && historyLoader.item.archived)
                    historyLoader.item.setArchived(false)
                else
                    chat.closeHistory(true)
            }
            onSelectCloseClicked: {
                if (historyLoader.item)
                    historyLoader.item.endSelecting()
            }
            onSelectAllClicked: {
                if (historyLoader.item)
                    historyLoader.item.toggleAll()
            }
            onHistoryMoreClicked: anchor => {
                if (historyLoader.item && !historyLoader.item.archived)
                    historyLoader.item.openHistoryMenu(anchor)
            }
            Keys.onEscapePressed: event => {
                if (chat.historyOpen && historyLoader.item && !historyLoader.item.historyMenuOpen
                        && !historyLoader.item.rowMenuOpen)
                    event.accepted = historyLoader.item.handleEscape()
            }

            historyEnabled: chat.historyAllowed && chat.dockActive
            settingsMenu.objectName: "aiSettingsMenu"
            settingsMenu.panel: chat
            // While recording Esc belongs to the recording.
            settingsMenu.closePolicy: chat.recordingActive ? C.Popup.CloseOnPressOutsideParent
                : (C.Popup.CloseOnEscape | C.Popup.CloseOnPressOutsideParent)
            settingsMenu.onAboutToShow: chat.closeMenus(headerRow.settingsMenu)
            settingsMenu.entries: chat.asksAgain
                ? [statusEntry, askAgainEntry, sessionEntry] : [statusEntry, sessionEntry]
        }

        Item {
            visible: chat.historyOpen
            Layout.fillWidth: true
            Layout.fillHeight: true
        }

        AgentPanel {
            id: panel
            desktop: chat.desktop
            onAwaitedNoticeChanged: if (!awaitedNotice)
                AiDraft.unsaidView = 0
            visible: !chat.historyOpen
            enabled: !chat.historyOpen
            Layout.fillWidth: true
            Layout.fillHeight: true
            Layout.minimumHeight: 0
            Layout.preferredHeight: 0
            theme: aiTheme
            canEdit: chat.serverCanEdit && chat.dockActive && !chat.chatReadOnly
                && !chat.recordingActive && !chat.turnInFlight && !chat.turnUnsettled
                && !chat.openingTurn && !chat.switchQueued
            onEditRequested: message => chat.requestEdit(message)
            pendingBody: chat.showingSendingTurn ? chat.sendingTurn.body : (chat.showingHeldTurn ? chat.heldTurnBody : "")
            stopping: chat.stopQueued || chat.phase !== "streaming"
            pendingTaken: chat.showingSendingTurn && chat.sendingTurn.taken === true
            pendingUnconfirmed: !chat.showingSendingTurn && chat.showingHeldTurn
            queuedItems: chat.queuedView
            queueHeld: chat.queueHeld
            canSendQueue: chat.transportActive && chat.dockActive && chat.queueHeld && chat.queuedView.length > 0
                && chat.phase === "ready" && !chat.troubleLocks && !chat.chatReadOnly && !chat.waitingElsewhere
                && (chat.chatAccess === "" || chat.chatAccess === "open") && !chat.recordingActive
                && !chat.editingActive && !chat.morePending && !chat.sendLocked && !chat.queueSendPending
            queueSendPending: chat.queueSendPending
            openingQueueToken: chat.openingTurn ? chat.turnTokenId : ""
            queueBusyTokens: chat.queueDroppingTokens
            onQueueCancelRequested: token => chat.cancelQueued(token)
            onQueueSendRequested: chat.sendQueued()
            notice: chat.autoDemo ? "Auto chỉ minh họa · Công cụ bị khóa" : "Chạy trong môi trường cách ly, không dùng công cụ."
            errorNotice: chat.note
            noticeActions: chat.noticeActions
            // The row the dock is showing in its place.
            dockedNoticeRow: chat.stripSpec && chat.stripSpec.docked && !dockNotice.visible && !chat.shareNoticeOpen
                ? errorNoticeRow : -1
            // The dock comes after the panel, and a tip goes over it, short of the composer.
            z: tipShown ? 1 : 0
            tipOverhang: Math.max(0, (scopeBar.visible ? dockLayout.y + composerGroup.y + scopeBar.y
                : aiComposer.visible ? dockLayout.y + composerGroup.y + aiComposer.y : mainLayout.height) - y - height)
            onCopyRequested: message => chat.copyAnswer(message)
            onRateRequested: (message, value) => chat.rateAnswer(message, value)
            canContinue: chat.offersContinue
            continueReady: chat.maySend()
            onContinueRequested: chat.continueAnswer()
            // Staged files, queued messages, and the question before sending take the greeting's place.
            readonly property bool greets: chat.stagedCount === 0 && !chat.shareNoticeOpen && chat.queuedView.length === 0
            placeholderTitle: chat.troubleSpec && greets ? chat.troubleSpec.title
                : chat.phase === "ready" && greets ? "Bạn muốn hỏi gì?" : ""
            placeholderText: chat.troubleSpec && greets ? chat.troubleSpec.text
                : chat.phase === "limit" || chat.phase === "stopped" || chat.sessionFailed ? ""
                : chat.phase === "ready"
                ? (greets ? "Nhập câu hỏi hoặc thêm tệp bên dưới." : "")
                : (chat.phase === "offline"
                    ? "Island AI đang tắt. Nhấn Thử lại."
                    : chat.hasModelList ? "" : chat.loginHint)
            // The button the text names, as in the menu.
            placeholderAction: chat.phase === "offline"
                ? { text: "Thử lại", enabled: !chat.pending, run: button => chat.retryFrom(button) }
                : chat.troubleSpec && greets && chat.troubleSpec.request
                ? { text: chat.troubleSpec.action, enabled: !chat.pending,
                    run: () => chat.troubleAct(chat.troubleSpec.request),
                    other: chat.troubleSpec.other ? { text: chat.troubleSpec.other.action,
                        run: () => chat.troubleAct(chat.troubleSpec.other.request) } : null } : null
        }

        ColumnLayout {
            id: dockLayout
            visible: !chat.historyOpen
            enabled: !chat.historyOpen
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            Layout.minimumHeight: 0
            spacing: aiTheme.gap
            // What is left under the header once the answer is squeezed out.
            readonly property real room: mainLayout.height > 0
                ? mainLayout.height - aiTheme.header - 2 * mainLayout.spacing : Infinity
            // The composer with one line of text.
            readonly property real composerMin: composerScroll.composerChromeHeight + composerScroll.minLineHeight
            // Reserve full multiline composer growth before allowing a second attachment row.
            readonly property real composerMax: composerScroll.composerChromeHeight + 64
            readonly property real editStripTaken: editStrip.visible ? editStrip.implicitHeight + dockLayout.spacing : 0
            readonly property real scopeBarTaken: scopeBar.visible ? scopeBar.implicitHeight + composerGroup.spacing : 0
            readonly property real statusStripTaken: (statusStrip.visible ? statusStrip.implicitHeight + dockLayout.spacing : 0)
                + editStripTaken + scopeBarTaken

            AiAttachmentStrip {
                id: attachStrip
                card: chat
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                theme: aiTheme
                itemsModel: itemsModel
                // A second row only where the answer above keeps some room, and never beside a notice.
                maxRows: mainLayout.height > 0 && !dockNotice.visible && !chat.shareNoticeOpen
                    && dockLayout.room - dockLayout.spacing - dockLayout.composerMax - dockLayout.statusStripTaken
                    >= 2 * aiTheme.card + aiTheme.gap + 32 ? 2 : 1
                // Files must not be sent unseen: the question and a notice scroll. The cards give way
                // only where not even their smallest form fits beside them.
                roomTaken: implicitHeight + dockLayout.spacing + dockLayout.statusStripTaken
                    + (chat.shareNoticeOpen
                        ? (shareNoticeLoader.item ? shareNoticeLoader.item.minimumHeight : 0)
                        : dockLayout.composerMin
                            + (dockNotice.visible ? dockNotice.minimumHeight + dockLayout.spacing : 0))
                    > dockLayout.room
                showWarned: chat.shareNoticeMode === "secret"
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
                readonly property real naturalHeight: dockNoticeCol.implicitHeight + 2 * padY
                // One line of it, the rest scrolls.
                readonly property real minimumHeight: aiTheme.labelLine + 2 * padY
                // What is left once the composer has its line.
                implicitHeight: visible ? Math.min(naturalHeight, Math.max(0, dockLayout.room - dockLayout.composerMin
                    - dockLayout.spacing - dockLayout.statusStripTaken - (attachStrip.visible ? attachStrip.implicitHeight + dockLayout.spacing : 0))) : 0
                radius: aiTheme.radius
                color: aiTheme.warnTint
                // Around the whole notice: on the words it would cover the icon.
                border.width: noticeBody.activeFocus ? aiTheme.focus : 0
                border.color: aiTheme.accent

                // What was refused is news for a screen reader too.
                property string said: ""
                function report() {
                    if (!visible || chat.dockNoticeLines.length === 0)
                        return
                    said = chat.dockNoticeLines.join(" ")
                    if (typeof dockNotice.Accessible.announce === "function")
                        dockNotice.Accessible.announce(said, Accessible.Polite)
                }
                Accessible.role: Accessible.AlertMessage
                Accessible.name: chat.dockNoticeLines.join(" ")
                onVisibleChanged: Qt.callLater(dockNotice.report)
                Connections {
                    target: chat
                    function onDockNoticeLinesChanged() { Qt.callLater(dockNotice.report) }
                }

                AiScrollBody {
                    id: noticeBody
                    objectName: "aiDockNoticeBody"
                    theme: aiTheme
                    anchors.fill: parent
                    anchors.leftMargin: dockNotice.padX
                    anchors.rightMargin: 4
                    anchors.topMargin: dockNotice.padY
                    anchors.bottomMargin: dockNotice.padY
                    contentWidth: width
                    contentHeight: dockNoticeCol.implicitHeight

                    ColumnLayout {
                        id: dockNoticeCol
                        width: noticeBody.width - (dockNotice.padX - noticeBody.anchors.rightMargin)
                        spacing: 6

                        Repeater {
                            model: chat.dockNoticeLines
                            RowLayout {
                                required property string modelData
                                Layout.fillWidth: true
                                spacing: 8

                                AiGlyph {
                                    Layout.preferredWidth: aiTheme.icon
                                    Layout.preferredHeight: aiTheme.icon
                                    Layout.alignment: Qt.AlignVCenter
                                    name: chat.dockNoticeGlyph
                                    color: aiTheme.warning
                                }

                                Text {
                                    Layout.fillWidth: true
                                    Layout.alignment: Qt.AlignVCenter
                                    text: modelData
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    maximumLineCount: 3
                                    elide: Text.ElideRight
                                    font.family: aiTheme.sansFamily
                                    font.pixelSize: aiTheme.labelSize
                                    font.weight: Font.Medium
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: aiTheme.labelLine
                                    color: aiTheme.warning
                                }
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
                        theme: aiTheme
                        maxHeight: Math.max(0, dockLayout.room
                            - (attachStrip.visible ? attachStrip.implicitHeight + dockLayout.spacing : 0))
                        mode: chat.shareNoticeMode
                        secretNames: chat.secretItemNames()
                        canDeleteHistory: chat.signOutOffersDelete
                        desktop: chat.desktop
                        dropsFiles: chat.desktop && (chat.stagedCount > 0 || chat.filesElsewhere)
                        // A press meant for one question never answers another.
                        onAccepted: asked => {
                            if (asked === chat.shareNoticeMode)
                                chat.acceptShareNotice(answeredByKey)
                        }
                        onCancelled: chat.closeShareNotice(true, answeredByKey)
                    }
                }
            }

            AiStrip {
                id: statusStrip
                objectName: "aiStatusStrip"
                // It comes back after the history page and the other tabs.
                repeats: false
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredHeight: implicitHeight
                theme: aiTheme
                visible: !chat.shareNoticeOpen && !dockNotice.visible && chat.stripSpec !== null
                kind: chat.stripSpec ? chat.stripSpec.kind : "info"
                text: chat.stripSpec ? chat.stripSpec.text : ""
                actions: chat.stripSpec ? chat.stripSpec.actions : []
                // The transcript has already said a notice it holds.
                announces: !(chat.stripSpec && chat.stripSpec.docked && panel.errorNoticeRow >= 0)
                onVisibleChanged: {
                    if (!visible && chat.stripHadFocus) {
                        chat.stripHadFocus = false
                        Qt.callLater(chat.restoreFocusFromStrip)
                    }
                }
                onActionCountChanged: {
                    if (actionCount < chat.prevStripActions && chat.stripHadFocus) {
                        Qt.callLater(() => {
                            if (chat.disposed || !chat.dockActive)
                                return
                            const win = chat.Window.window
                            const cur = win ? win.activeFocusItem : null
                            if (!statusStrip.containsItem(cur)) {
                                chat.stripHadFocus = false
                                chat.restoreFocusFromStrip()
                            }
                        })
                    }
                    chat.prevStripActions = actionCount
                }
            }

            AiStrip {
                id: editStrip
                objectName: "aiEditStrip"
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.preferredHeight: implicitHeight
                theme: aiTheme
                visible: chat.editingStripVisible
                kind: "info"
                wrapText: true
                text: chat.editingFiles
                    ? "Đang sửa tin đã gửi · tệp cũ không gửi kèm"
                    : "Đang sửa tin đã gửi"
                actions: chat.editSynced
                    ? [
                        { text: "Hủy sửa", run: () => chat.cancelEdit(true) },
                        { text: "Gửi lại", enabled: chat.editResendEnabled, tabOnly: true, run: () => chat.pressEditResend() }
                    ]
                    : [{ text: "Hủy sửa", run: () => chat.cancelEdit(true) }]
                onVisibleChanged: {
                    if (!visible && chat.editStripHadFocus) {
                        chat.editStripHadFocus = false
                        Qt.callLater(chat.restoreFocusFromStrip)
                    }
                }
                onActionLostFocus: {
                    Qt.callLater(() => {
                        if (chat.disposed || !chat.dockActive)
                            return
                        const win = chat.Window.window
                        const cur = win ? win.activeFocusItem : null
                        if (chat.isAncestorOrSelf(cur) || (cur && !cur.enabled && editStrip.containsItem(cur)))
                            chat.focusComposer()
                    })
                }
            }

            Connections {
                target: chat.Window.window
                function onActiveFocusItemChanged() {
                    const win = chat.Window.window
                    const cur = win ? win.activeFocusItem : null
                    if (cur && statusStrip.containsItem(cur))
                        chat.stripHadFocus = true
                    else if (!chat.isAncestorOrSelf(cur))
                        chat.stripHadFocus = false
                    if (cur && editStrip.containsItem(cur))
                        chat.editStripHadFocus = true
                    else if (!chat.isAncestorOrSelf(cur))
                        chat.editStripHadFocus = false
                    if (cur && scopeBar.containsItem(cur))
                        chat.scopeBarHadFocus = true
                    else if (!chat.isAncestorOrSelf(cur))
                        chat.scopeBarHadFocus = false
                }
            }

            ColumnLayout {
                id: composerGroup
                visible: !chat.shareNoticeOpen
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                Layout.minimumHeight: 0
                // Keep the scope bar tightly paired with the composer to preserve short-height room.
                spacing: aiTheme.wide ? 4 : 2

                AiScopeBar {
                    id: scopeBar
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    Layout.preferredHeight: implicitHeight
                    theme: aiTheme
                    panel: chat
                    canOpen: chat.dockActive
                    allowEscapeClose: !(chat.recordingActive || chat.recEndRequested)
                    showStopAction: chat.showDesktopStopText
                    stopEnabled: !chat.stopQueued
                    visible: chat.desktop && aiComposer.visible && !chat.narrow
                        && !(chat.troubleOnPage && chat.troubleLocks)
                        && (!(editStrip.visible && dockLayout.room < 320) || chat.showDesktopStopText)
                    onMenuRequested: menu => chat.closeMenus(menu)
                    onStopRequested: chat.requestStop()
                    onStopHiddenWithFocus: Qt.callLater(chat.restoreFocusFromStrip)
                    onVisibleChanged: {
                        if (!visible && chat.scopeBarHadFocus) {
                            chat.scopeBarHadFocus = false
                            Qt.callLater(chat.restoreFocusFromStrip)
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
                Layout.preferredHeight: composerInner.implicitHeight + 2 * padY
                readonly property real padY: 8
                readonly property real folderBottomOffset: (dockNotice.visible ? (dockNotice.height + dockLayout.spacing) : 0)
                    + dockLayout.statusStripTaken
                radius: aiTheme.round
                color: aiTheme.raised
                border.width: composer.activeFocus ? aiTheme.focus : aiTheme.line
                border.color: composer.activeFocus ? aiTheme.accent : aiTheme.outline
                clip: true

                AiMentionPopup {
                    id: mentionPopup
                    onAboutToShow: chat.closeMenus(mentionPopup)
                    theme: aiTheme
                    panel: chat
                    anchorItem: aiComposer
                    bottomOffset: aiComposer.folderBottomOffset
                    composing: chat.composing
                    onComposingChanged: chat.updateMention()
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
                    onAboutToShow: chat.closeMenus(folderPopup)
                    theme: aiTheme
                    panel: chat
                    anchorItem: aiComposer
                    opener: attachBtn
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
                    onClosedByUser: chat.closeFolderPopup(false)
                }

                AiModelMenu {
                    id: modelMenu
                    onAboutToShow: chat.closeMenus(modelMenu)
                    theme: aiTheme
                    panel: chat
                    anchorItem: modelChip
                    modelList: chat.modelList
                    effortList: chat.effortList
                    missingNotice: chat.phase === "choose" && chat.modelNotice === "missing"
                    failedNotice: chat.phase === "choose" && chat.modelNotice === "failed" ? chat.modelFailedText() : ""
                    onModelChosen: (value, name, isCurrent) => chat.chooseModel(value, name, isCurrent)
                    onEffortChosen: (value, name, isCurrent) => chat.chooseEffort(value, name, isCurrent)
                    onDefaultChosen: chat.chooseDefaultModel()
                    onPointerChosen: chat.focusComposer()
                }

                AiMenu {
                    id: attachMenu
                    objectName: "aiAttachMenu"
                    theme: aiTheme
                    panel: chat
                    anchorItem: attachBtn
                    menuWidth: aiTheme.attachMenu
                    onAboutToShow: chat.closeMenus(attachMenu)
                    entries: [
                        AiMenuEntry {
                            objectName: "aiAttachFilesItem"
                            text: "Thêm tệp…"
                            icon: "file"
                            onTriggered: {
                                if (chat.canAttach)
                                    chat.openFileDialog()
                            }
                        },
                        AiMenuEntry {
                            objectName: "aiAttachFoldersItem"
                            text: "Thư mục cho @…"
                            icon: "folder"
                            onTriggered: chat.foldersRequested()
                        }
                    ]
                }

                ColumnLayout {
                    id: composerInner
                    anchors.fill: parent
                    anchors.leftMargin: aiTheme.inset
                    anchors.rightMargin: aiTheme.inset
                    anchors.topMargin: aiComposer.padY
                    anchors.bottomMargin: aiComposer.padY
                    spacing: 8

                    C.ScrollView {
                        id: composerScroll
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.minimumHeight: 0
                        readonly property real minLineHeight: 24
                        readonly property real extraDockHeight: (attachStrip.visible ? attachStrip.implicitHeight + dockLayout.spacing : 0)
                            + (dockNotice.visible ? dockNotice.implicitHeight + dockLayout.spacing : 0)
                            + dockLayout.statusStripTaken
                        readonly property real composerChromeHeight: 2 * aiComposer.padY + composerInner.spacing + toolsRow.implicitHeight
                        readonly property real maxTextHeight: mainLayout.height > 0
                            ? Math.min(64, Math.max(minLineHeight, dockLayout.room - extraDockHeight - composerChromeHeight))
                            : 64
                        Layout.preferredHeight: Math.min(maxTextHeight,
                            Math.max(minLineHeight, Math.ceil(composer.contentHeight + composer.topPadding + composer.bottomPadding)))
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
                            onActiveFocusChanged: {
                                if (activeFocus) {
                                    chat.closeModelMenu(false)
                                    scopeBar.closePopup()
                                }
                            }
                            function handleMentionKey(event) {
                                if (!chat.mentionOpen || chat.composing) {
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
                            property var handleEnter: function (event) {
                                if (!chat.dockActive) {
                                    event.accepted = true
                                    return
                                }
                                if (chat.mentionOpen) {
                                    if (chat.composing) {
                                        event.accepted = false
                                        return
                                    }
                                    chat.acceptMentionSelection()
                                    event.accepted = true
                                    return
                                }
                                if (event.modifiers & Qt.ShiftModifier) {
                                    event.accepted = false
                                    if (chat.composing) {
                                        // TextEdit handles a synchronous newline itself.
                                        let deferred = false
                                        composerWord.commitWord(() => {
                                            if (deferred)
                                                composer.insert(composer.cursorPosition, "\n")
                                        })
                                        deferred = chat.composing
                                        event.accepted = deferred
                                    }
                                    return
                                }
                                // A key held since "Xong" must not send the new clip.
                                if (event.isAutoRepeat) {
                                    event.accepted = true
                                    return
                                }
                                event.accepted = true
                                // An IME that uses Enter itself consumes the key before it reaches here.
                                chat.pressSend(chat.screenPicture())
                            }
                            function handlePasteKey(event, canPasteText) {
                                if (chat.editEnding) {
                                    event.accepted = true
                                    return
                                }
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
                                if (chat.pendingEditResend && text !== chat.pendingEditResend.text)
                                    chat.disarmEditResend()
                                chat.note = ""
                                chat.clearDockNotice()
                                const prev = chat.lastDraftText
                                chat.lastDraftText = text
                                chat.storeComposerDraft(text, cursorPosition)
                                if (chat.lazy && text.trim().length > 0)
                                    chat.warm()
                                chat.trackSuppressedMention(prev, text)
                                chat.updateMention()
                            }
                            onCursorPositionChanged: {
                                if (!chat.draftReady || chat.disposed || chat.updatingAccess)
                                    return
                                chat.storeComposerDraft(composer.text, cursorPosition, true)
                                chat.updateMention()
                            }
                            textFormat: TextEdit.PlainText
                            wrapMode: TextEdit.Wrap
                            padding: 0
                            // One line sits in the middle of 24 px.
                            topPadding: Math.max(0, Math.floor((24 - composerMetrics.height) / 2))
                            bottomPadding: topPadding
                            leftPadding: 12 - aiTheme.inset
                            rightPadding: leftPadding
                            font.family: aiTheme.sansFamily
                            font.pixelSize: aiTheme.bodySize
                            background: null
                            color: aiTheme.text
                            placeholderTextColor: chat.composerLocked ? aiTheme.disabled : aiTheme.secondary
                            // org.kde.desktop draws the placeholder with this colour instead.
                            Kirigami.Theme.inherit: false
                            Kirigami.Theme.disabledTextColor: chat.composerLocked ? aiTheme.disabled : aiTheme.secondary
                            selectionColor: aiTheme.selection
                            selectedTextColor: aiTheme.text
                            placeholderText: chat.composerLocked
                                ? "Chỉ đọc"
                                : (panel.blockCount === 0 && chat.phase !== "streaming"
                                    ? "Nhập câu hỏi…" : "Nhập câu hỏi tiếp theo…")

                            FontMetrics {
                                id: composerMetrics
                                font: composer.font
                            }
                            Keys.onPressed: event => {
                                if (handleMentionKey(event))
                                    return
                                if (event.matches(StandardKey.Paste)
                                    || ((event.modifiers & Qt.ControlModifier)
                                        && !(event.modifiers & Qt.ShiftModifier)
                                        && !(event.modifiers & Qt.AltModifier)
                                        && event.key === Qt.Key_V)) {
                                    handlePasteKey(event, composer.canPaste)
                                    return
                                }
                                if (event.key === Qt.Key_Escape && chat.composing) {
                                    event.accepted = true
                                    composerWord.commitWord(() => {})
                                    return
                                }
                                if (event.key === Qt.Key_Escape && chat.dragActive) {
                                    chat.dragActive = false
                                    event.accepted = true
                                }
                            }
                            Keys.onReturnPressed: event => handleEnter(event)
                            Keys.onEnterPressed: event => handleEnter(event)
                        }
                    }

                    Item {
                        id: toolsRow
                        visible: !chat.recording
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.minimumHeight: implicitHeight
                        Layout.preferredHeight: implicitHeight
                        implicitHeight: aiTheme.control
                        readonly property real toolGap: aiTheme.step
                        readonly property bool showStopBeside: chat.phase === "streaming" && !chat.waitingElsewhere
                            && chat.canQueueMode && chat.hasComposerContent
                        readonly property bool hasBesideBtn: chat.canRecord || showStopBeside
                        readonly property real micRoom: hasBesideBtn ? aiTheme.control + toolGap : 0
                        readonly property real availModelAndReview: Math.max(0, width - attachBtn.width
                            - sendBtn.width - micRoom - 3 * toolGap)
                        readonly property real reviewTakenW: desktopReviewLock.visible ? desktopReviewLock.width : reviewModeBox.width
                        readonly property real maxModelW: Math.max(0, availModelAndReview - reviewTakenW)
                        onShowStopBesideChanged: {
                            if (!showStopBeside && chat.isShown
                                    && (chat.phase !== "streaming" || stopBesideBtn.hovered || sendBtn.hovered))
                                swapGuardTimer.restart()
                            if (!showStopBeside && stopBesideBtn.activeFocus)
                                chat.focusComposer()
                        }

                        // A round or square button with one icon.
                        component ToolFace: Rectangle {
                            property Item button
                            property bool active: false
                            property bool filled: false
                            property bool round: false
                            radius: round ? height / 2 : aiTheme.button
                            color: filled
                                ? (button.down ? Qt.darker(aiTheme.accent, aiTheme.dark ? 1.2 : 1.24)
                                    : button.hovered ? (aiTheme.dark ? Qt.lighter(aiTheme.accent, 1.1) : Qt.darker(aiTheme.accent, 1.12))
                                    : aiTheme.accent)
                                // Only the round button is filled when it cannot be used.
                                : !button.enabled ? (round ? aiTheme.panel : "transparent")
                                : active ? aiTheme.bubble
                                : button.hovered || button.down ? aiTheme.hover : "transparent"
                            border.width: button.visualFocus ? aiTheme.focus : 0
                            border.color: filled ? aiTheme.text : aiTheme.accent
                        }

                        C.ToolButton {
                            id: attachBtn
                            objectName: "aiAttach"
                            x: 0
                            width: aiTheme.control
                            height: aiTheme.control
                            implicitWidth: width
                            implicitHeight: height
                            focusPolicy: Qt.StrongFocus
                            activeFocusOnTab: enabled
                            enabled: chat.canAttach
                            opacity: 1
                            Accessible.name: "Thêm tệp"
                            Accessible.role: Accessible.ButtonMenu
                            padding: 0
                            horizontalPadding: 0
                            verticalPadding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            background: ToolFace {
                                button: attachBtn
                                active: attachMenu.opened
                            }
                            contentItem: Item {
                                AiGlyph {
                                    anchors.centerIn: parent
                                    width: 20
                                    name: "plus"
                                    color: !attachBtn.enabled ? aiTheme.disabled
                                        : attachMenu.opened ? aiTheme.accent : aiTheme.text
                                }
                            }
                            function byKey() {
                                focusReason = Qt.ShortcutFocusReason
                            }
                            Keys.onReturnPressed: if (enabled) { byKey(); clicked() }
                            Keys.onEnterPressed: if (enabled) { byKey(); clicked() }
                            Keys.onSpacePressed: event => { byKey(); event.accepted = false }
                            Keys.onDownPressed: if (enabled && !attachMenu.opened) { byKey(); attachMenu.open() }
                            // A press on a button that has the focus leaves its ring, and what the keys mark.
                            PointHandler {
                                onActiveChanged: if (active) attachBtn.focusReason = Qt.MouseFocusReason
                            }
                            // The folder list hangs from this button too.
                            onClicked: {
                                if (folderPopup.opened)
                                    chat.closeFolderPopup(false)
                                else if (attachMenu.opened)
                                    attachMenu.close()
                                else
                                    attachMenu.open()
                            }
                        }

                        C.ToolButton {
                            id: modelChip
                            objectName: "aiModelChip"
                            readonly property alias tip: modelTip
                            // A press sends the tip away until the pointer has left the chip,
                            // which may be gone for a while meanwhile, or Tab comes back to it.
                            property bool tipAway: false
                            onActiveFocusChanged: {
                                if (activeFocus && (focusReason === Qt.TabFocusReason || focusReason === Qt.BacktabFocusReason))
                                    tipAway = false
                            }
                            Connections {
                                target: chat.pointerWatch
                                function onHoveredChanged() {
                                    if (!chat.pointerWatch.hovered)
                                        modelChip.tipAway = false
                                }
                                function onMovedTo(where) {
                                    if (!modelChip.contains(modelChip.mapFromItem(null, where.x, where.y)))
                                        modelChip.tipAway = false
                                }
                            }
                            readonly property bool showModelLock: chat.chipLocked
                            readonly property color chipColor: showModelLock ? aiTheme.disabled
                                : modelMenu.opened ? aiTheme.accent : aiTheme.text
                            // Keep the full name while it fits; drop the shared Gemini prefix first, then elide.
                            readonly property real fullNameW: Math.ceil(fullModelMetrics.advanceWidth(chat.chipFullModelText))
                            readonly property bool fitsFull: chrome + fullNameW + effortW <= width
                            readonly property string shownName: (chat.phase === "choose" || !chat.hasModelList || !chat.currentModelChoice)
                                ? chat.chipFullModelText
                                : (fitsFull ? chat.chipFullModelText : chat.shortModelName(chat.chipFullModelText))
                            FontMetrics {
                                id: fullModelMetrics
                                font: modelChip.font
                            }
                            C.ToolTip {
                                id: modelTip
                                objectName: "aiModelTip"
                                text: chat.chipTooltipText
                                delay: 400
                                visible: modelChip.hovered && !modelChip.tipAway && !modelMenu.opened && text.length > 0
                                topPadding: 5
                                bottomPadding: 5
                                leftPadding: 8
                                rightPadding: 8
                                implicitHeight: Math.max(aiTheme.tip, implicitContentHeight + topPadding + bottomPadding)
                                background: Rectangle {
                                    radius: aiTheme.button
                                    color: aiTheme.text
                                }
                                contentItem: Text {
                                    text: modelTip.text
                                    textFormat: Text.PlainText
                                    font.family: aiTheme.sansFamily
                                    font.pixelSize: aiTheme.metaSize
                                    font.weight: Font.Normal
                                    color: aiTheme.panel
                                    verticalAlignment: Text.AlignVCenter
                                }
                            }
                            readonly property real effortW: chat.chipEffortText.length > 0 ? Math.ceil(modelEffortLabel.implicitWidth) : 0
                            // The icon after the name, and at each side 3 px that the ring leaves free.
                            readonly property real chrome: 2 * 3 + 4 + aiTheme.small
                            // 40 px of the name shows about four letters, enough to tell the model.
                            readonly property real nameMinW: Math.min(Math.ceil(modelNameLabel.implicitWidth), 40)
                            // The effort goes first when the chip cannot keep that much of the name.
                            readonly property bool effortFits: chrome + nameMinW + effortW <= width
                            readonly property real shownEffortW: effortFits ? effortW : 0
                            readonly property real nameMaxW: Math.max(0, width - chrome - shownEffortW)
                            x: attachBtn.x + attachBtn.width + toolsRow.toolGap
                            // Without a button beside Send its place goes to the name.
                            width: Math.min(aiTheme.modelWidth + (toolsRow.hasBesideBtn ? 0 : aiTheme.control + toolsRow.toolGap),
                                toolsRow.maxModelW)
                            height: aiTheme.control
                            implicitWidth: width
                            implicitHeight: height
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            topInset: 0
                            bottomInset: 0
                            leftInset: 0
                            rightInset: 0
                            opacity: 1
                            enabled: chat.modelInteractive
                            focusPolicy: chat.modelInteractive ? Qt.StrongFocus : Qt.NoFocus
                            activeFocusOnTab: chat.modelInteractive
                            PointHandler {
                                onActiveChanged: {
                                    if (active) {
                                        modelChip.tipAway = true
                                        modelChip.focusReason = Qt.MouseFocusReason
                                    }
                                }
                            }
                            Accessible.name: chat.chipAccessibleName
                            Accessible.description: chat.chipLocked ? chat.modelLockReason : ""
                            Accessible.role: (chat.modelLocked || chat.chatReadOnly) ? Accessible.Button : Accessible.ButtonMenu
                            font.family: aiTheme.sansFamily
                            font.pixelSize: aiTheme.metaSize
                            font.weight: Font.Medium
                            baselineOffset: modelNameLabel.y + modelNameLabel.baselineOffset
                            background: Rectangle {
                                radius: aiTheme.button
                                color: modelMenu.opened ? aiTheme.bubble
                                    : modelChip.hovered && !chat.modelLocked && !chat.chatReadOnly ? aiTheme.hover : aiTheme.panel
                                border.width: modelChip.visualFocus ? aiTheme.focus : 0
                                border.color: aiTheme.accent
                            }
                            contentItem: Item {
                                id: modelChipContent
                                readonly property real wordsW: modelNameLabel.width
                                    + (modelChip.shownEffortW > 0 ? modelChip.shownEffortW : 0)
                                readonly property real start: Math.max(3, (width - wordsW - 4 - aiTheme.small) / 2)

                                Text {
                                    id: modelNameLabel
                                    objectName: "aiModelName"
                                    x: modelChipContent.start
                                    width: Math.min(Math.ceil(implicitWidth), modelChip.nameMaxW)
                                    // Centred as the review mode is, so both round to the same pixel.
                                    height: parent.height
                                    verticalAlignment: Text.AlignVCenter
                                    text: modelChip.shownName
                                    textFormat: Text.PlainText
                                    elide: Text.ElideRight
                                    maximumLineCount: 1
                                    font: modelChip.font
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: aiTheme.metaLine
                                    color: modelChip.chipColor
                                }

                                Text {
                                    id: modelEffortLabel
                                    objectName: "aiModelEffort"
                                    visible: chat.chipEffortText.length > 0 && modelChip.effortFits
                                    x: modelNameLabel.x + Math.min(modelNameLabel.width, Math.ceil(modelNameLabel.contentWidth))
                                    height: parent.height
                                    verticalAlignment: Text.AlignVCenter
                                    text: chat.chipEffortText.length > 0 ? (" · " + chat.chipEffortText) : ""
                                    textFormat: Text.PlainText
                                    maximumLineCount: 1
                                    font: modelChip.font
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: aiTheme.metaLine
                                    color: modelChip.chipColor
                                }

                                AiGlyph {
                                    id: modelCaret
                                    objectName: "aiModelCaret"
                                    visible: !modelChip.showModelLock
                                    x: (modelEffortLabel.visible ? modelEffortLabel.x + modelEffortLabel.width
                                        : modelNameLabel.x + modelNameLabel.width) + 4
                                    y: Math.round((parent.height - height) / 2)
                                    width: aiTheme.small
                                    weight: 2.2
                                    name: "caret"
                                    color: modelChip.chipColor
                                }

                                AiGlyph {
                                    objectName: "aiModelLock"
                                    visible: modelChip.showModelLock
                                    x: modelCaret.x
                                    y: modelCaret.y
                                    width: aiTheme.small
                                    weight: 2.2
                                    name: "lock"
                                    color: modelChip.chipColor
                                }
                            }
                            function openByKey(event) {
                                event.accepted = true
                                // The keys may press it while the pointer rests somewhere else.
                                if (hovered)
                                    tipAway = true
                                focusReason = Qt.ShortcutFocusReason
                                chat.activateModelChip()
                            }
                            Keys.onReturnPressed: event => openByKey(event)
                            Keys.onEnterPressed: event => openByKey(event)
                            Keys.onSpacePressed: event => openByKey(event)
                            Keys.onDownPressed: event => {
                                if (event.modifiers & Qt.AltModifier)
                                    openByKey(event)
                            }
                            onClicked: chat.activateModelChip()
                        }

                        C.ComboBox {
                            id: reviewModeBox
                            objectName: "aiReviewMode"
                            Accessible.name: chat.hideReviewMode ? "" : "Chế độ duyệt"
                            Accessible.role: chat.hideReviewMode ? Accessible.NoRole : Accessible.ComboBox
                            Accessible.ignored: chat.hideReviewMode
                            // The mode cannot change while the model cannot, and is hidden on desktop or before a non-desktop reply.
                            readonly property bool locked: chat.chatReadOnly || chat.phase === "streaming"
                                || chat.phase === "connecting" || chat.sessionStopped || chat.modelLocked
                            readonly property color ink: locked ? aiTheme.disabled
                                : reviewMenu.opened ? aiTheme.accent : aiTheme.text
                            visible: !chat.hideReviewMode
                            enabled: !chat.hideReviewMode && !locked
                            focusPolicy: chat.hideReviewMode ? Qt.NoFocus : Qt.StrongFocus
                            activeFocusOnTab: !chat.hideReviewMode && !locked
                            onLockedChanged: if (locked) popup.close()
                            x: modelChip.x + modelChip.width + toolsRow.toolGap
                            width: chat.hideReviewMode ? 0 : aiTheme.reviewWidth
                            height: aiTheme.control
                            implicitWidth: width
                            implicitHeight: height
                            model: ["Ask Review", "Auto"]
                            font.family: aiTheme.sansFamily
                            font.pixelSize: aiTheme.metaSize
                            font.weight: Font.Medium
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            // Room for the icon, so that text and icon are centred together.
                            rightPadding: 4 + aiTheme.small
                            spacing: 0
                            palette.window: aiTheme.panel
                            palette.windowText: aiTheme.text
                            palette.base: aiTheme.panel
                            palette.text: aiTheme.text
                            palette.button: aiTheme.hover
                            palette.buttonText: aiTheme.text
                            palette.highlight: aiTheme.accent
                            palette.highlightedText: aiTheme.accentText
                            palette.mid: aiTheme.outline
                            palette.dark: aiTheme.outline
                            background: Rectangle {
                                radius: aiTheme.button
                                color: reviewMenu.opened ? aiTheme.bubble
                                    : reviewModeBox.hovered && !reviewModeBox.locked ? aiTheme.hover : aiTheme.panel
                                border.width: reviewModeBox.visualFocus ? aiTheme.focus : 0
                                border.color: aiTheme.accent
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
                                lineHeight: aiTheme.metaLine
                                color: reviewModeBox.ink
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                            }
                            indicator: AiGlyph {
                                objectName: reviewModeBox.locked ? "aiReviewLock" : "aiReviewCaret"
                                x: reviewModeBox.contentItem.x
                                    + (reviewModeBox.contentItem.width + reviewModeBox.contentItem.contentWidth) / 2 + 4
                                y: Math.round((reviewModeBox.height - height) / 2)
                                width: aiTheme.small
                                weight: 2.2
                                name: reviewModeBox.locked ? "lock" : "caret"
                                color: reviewModeBox.ink
                            }
                            Keys.onSpacePressed: event => {
                                focusReason = Qt.ShortcutFocusReason
                                event.accepted = false
                            }
                            // The pointer highlights rows that the ComboBox does not know about.
                            // It takes a key from its own row, so that row is moved along.
                            function follow(index) {
                                if (chat.hideReviewMode || !popup.visible)
                                    return
                                while (highlightedIndex >= 0 && highlightedIndex < index)
                                    incrementCurrentIndex()
                                while (highlightedIndex > index)
                                    decrementCurrentIndex()
                            }
                            function pick(index) {
                                if (chat.hideReviewMode) {
                                    chat.resetReviewMode()
                                    return
                                }
                                currentIndex = index
                                activated(index)
                                // Keyboard choices go through ComboBox directly.
                                chat.focusComposer()
                            }
                            popup: AiMenu {
                                id: reviewMenu
                                theme: aiTheme
                                panel: chat
                                anchorItem: reviewModeBox
                                menuWidth: aiTheme.reviewMenu
                                onCurrentChanged: reviewModeBox.follow(current)
                                // The ComboBox keeps the focus and the keys.
                                focus: false
                                onAboutToShow: {
                                    if (chat.hideReviewMode) {
                                        Qt.callLater(reviewMenu.close)
                                        return
                                    }
                                    chat.closeMenus(reviewMenu)
                                    current = reviewModeBox.currentIndex
                                }
                                onOpened: {
                                    if (chat.hideReviewMode)
                                        reviewMenu.close()
                                }
                                entries: [
                                    AiMenuEntry {
                                        objectName: "aiReviewAsk"
                                        text: "Ask Review"
                                        checked: reviewModeBox.currentIndex === 0
                                        onTriggered: reviewModeBox.pick(0)
                                    },
                                    AiMenuEntry {
                                        objectName: "aiReviewAuto"
                                        text: "Auto"
                                        checked: reviewModeBox.currentIndex === 1
                                        onTriggered: reviewModeBox.pick(1)
                                    }
                                ]
                            }
                            Binding {
                                target: reviewMenu
                                property: "current"
                                value: reviewModeBox.highlightedIndex
                                restoreMode: Binding.RestoreNone
                            }
                            onActivated: index => {
                                if (chat.hideReviewMode) {
                                    chat.resetReviewMode()
                                    return
                                }
                                chat.autoDemo = index === 1
                            }
                        }

                        T.Control {
                            id: desktopReviewLock
                            objectName: "aiDesktopReviewLock"
                            readonly property string fullLabel: "Auto / Ask Review"
                            readonly property string compactLabel: "Auto / Ask"
                            readonly property int padX: 6
                            readonly property int innerGap: 4
                            readonly property real chromeW: 2 * padX + aiTheme.small + innerGap + 2
                            readonly property real fullW: chromeW + Math.ceil(desktopReviewMetrics.advanceWidth(fullLabel))
                            readonly property real compactW: chromeW + Math.ceil(desktopReviewMetrics.advanceWidth(compactLabel))
                            // Keep the full dual-choice label whenever the model chip still gets comfortable width.
                            readonly property bool useFull: toolsRow.availModelAndReview >= fullW + 110
                            readonly property string labelText: useFull ? fullLabel : compactLabel
                            visible: chat.desktop && !(chat.transportEnabled && chat.phase === "offline")
                                && !chat.narrow && toolsRow.availModelAndReview >= compactW
                            enabled: false
                            hoverEnabled: false
                            focus: false
                            focusPolicy: Qt.NoFocus
                            activeFocusOnTab: false
                            opacity: 1
                            Accessible.ignored: !visible
                            Accessible.role: Accessible.StaticText
                            Accessible.name: "Auto / Ask Review, đã khóa"
                            Accessible.description: "Auto và Ask Review chưa khả dụng trên desktop. Chat đang cách ly và Agent đang tắt nên không thể chọn hoặc bật chế độ duyệt."
                            font.family: aiTheme.sansFamily
                            font.pixelSize: aiTheme.metaSize
                            font.weight: Font.Medium
                            x: modelChip.x + modelChip.width + toolsRow.toolGap
                            width: visible ? (useFull ? fullW : compactW) : 0
                            height: aiTheme.control
                            implicitWidth: width
                            implicitHeight: height
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            topInset: 0
                            bottomInset: 0
                            leftInset: 0
                            rightInset: 0

                            FontMetrics {
                                id: desktopReviewMetrics
                                font: desktopReviewLock.font
                            }

                            background: Rectangle {
                                radius: aiTheme.button
                                color: aiTheme.panel
                                border.width: aiTheme.line
                                border.color: aiTheme.hairline
                            }

                            contentItem: Item {
                                Row {
                                    anchors.centerIn: parent
                                    spacing: desktopReviewLock.innerGap

                                    AiGlyph {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: aiTheme.small
                                        height: aiTheme.small
                                        weight: 2.2
                                        name: "lock"
                                        color: aiTheme.disabled
                                    }

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: desktopReviewLock.labelText
                                        textFormat: Text.PlainText
                                        maximumLineCount: 1
                                        font: desktopReviewLock.font
                                        lineHeightMode: Text.FixedHeight
                                        lineHeight: aiTheme.metaLine
                                        color: aiTheme.disabled
                                    }
                                }
                            }
                        }

                        T.Button {
                            id: micBtn
                            objectName: "aiMic"
                            visible: chat.canRecord && !toolsRow.showStopBeside
                            x: sendBtn.x - toolsRow.toolGap - width
                            width: visible ? aiTheme.control : 0
                            height: aiTheme.control
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            enabled: chat.micUsable && visible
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
                            background: ToolFace { button: micBtn }
                            contentItem: Item {
                                AiGlyph {
                                    anchors.centerIn: parent
                                    width: 20
                                    name: "mic"
                                    color: micBtn.enabled ? aiTheme.text : aiTheme.disabled
                                }
                            }
                            property var pressKey: function (event) {
                                if (!event.isAutoRepeat) {
                                    chat.pressedOn = ""
                                    clicked()
                                }
                            }
                            Keys.onReturnPressed: event => pressKey(event)
                            Keys.onEnterPressed: event => pressKey(event)
                            onPressed: chat.pressedOn = "mic"
                            onCanceled: chat.pressedOn = ""
                            onClicked: {
                                const on = chat.pressedOn || (chat.micUsable ? "mic" : "")
                                chat.pressedOn = ""
                                if (on === "mic")
                                    chat.startRecording()
                            }
                        }

                        T.Button {
                            id: stopBesideBtn
                            objectName: "aiStopBeside"
                            visible: toolsRow.showStopBeside
                            x: sendBtn.x - toolsRow.toolGap - width
                            width: visible ? aiTheme.control : 0
                            height: aiTheme.control
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            enabled: visible && !chat.stopQueued
                            hoverEnabled: true
                            focusPolicy: Qt.StrongFocus
                            activeFocusOnTab: enabled && visible
                            Accessible.name: "Dừng trả lời"
                            background: ToolFace {
                                button: stopBesideBtn
                                round: true
                            }
                            contentItem: Item {
                                AiGlyph {
                                    anchors.centerIn: parent
                                    width: 20
                                    name: "stop"
                                    color: stopBesideBtn.enabled ? aiTheme.text : aiTheme.disabled
                                }
                            }
                            property var pressKey: function (event) {
                                if (!event.isAutoRepeat) {
                                    chat.pressedOn = ""
                                    clicked()
                                }
                            }
                            Keys.onReturnPressed: event => pressKey(event)
                            Keys.onEnterPressed: event => pressKey(event)
                            onPressed: chat.pressedOn = "stop"
                            onCanceled: chat.pressedOn = ""
                            onClicked: {
                                const on = chat.pressedOn || (toolsRow.showStopBeside ? "stop" : "")
                                chat.pressedOn = ""
                                if (on === "stop" && toolsRow.showStopBeside)
                                    chat.requestStop()
                            }
                        }

                        C.Button {
                            id: sendBtn
                            objectName: "aiSend"
                            // A click must not take the focus: that would end a composition.
                            focusPolicy: Qt.TabFocus
                            hoverEnabled: true
                            readonly property bool showStopButton: chat.phase === "streaming" && !chat.waitingElsewhere
                                && !(chat.canQueueMode && chat.hasComposerContent)
                            onShowStopButtonChanged: if (!showStopButton && chat.isShown && hovered && chat.hasComposerContent) swapGuardTimer.restart()
                            x: toolsRow.width - width
                            width: aiTheme.control
                            height: aiTheme.control
                            implicitWidth: width
                            implicitHeight: height
                            padding: 0
                            topPadding: 0
                            bottomPadding: 0
                            leftPadding: 0
                            rightPadding: 0
                            opacity: 1
                            Accessible.name: showStopButton ? "Dừng trả lời" : enabled ? "Gửi" : "Chưa thể gửi"
                            enabled: (showStopButton && !chat.stopQueued)
                                || (chat.canQueueMode && chat.hasComposerContent && !chat.morePending && !chat.shareNoticeOpen
                                    && chat.requestQueue.length < chat.maxQueueSize && !chat.queueBlockedByPending)
                                || (!chat.chatReadOnly && !chat.waitingElsewhere
                                    && (chat.chatAccess === "" || chat.chatAccess === "open")
                                    && !chat.sendLocked && !chat.morePending && !chat.recordingActive && chat.phase === "ready"
                                    && !chat.troubleLocks
                                    && chat.hasComposerContent)
                            background: ToolFace {
                                button: sendBtn
                                round: true
                                filled: sendBtn.enabled
                            }
                            contentItem: Item {
                                readonly property color ink: sendBtn.enabled ? aiTheme.accentText : aiTheme.disabled
                                AiGlyph {
                                    anchors.centerIn: parent
                                    visible: !sendBtn.showStopButton
                                    width: 20
                                    name: "arrow"
                                    color: parent.ink
                                }
                                Item {
                                    objectName: "aiStopGlyph"
                                    anchors.centerIn: parent
                                    visible: sendBtn.showStopButton
                                    width: 20
                                    height: 20
                                    AiGlyph {
                                        width: 20
                                        name: "stop"
                                        color: parent.parent.ink
                                    }
                                }
                            }
                            Keys.onReturnPressed: if (enabled) { chat.pressedOn = ""; clicked() }
                            Keys.onEnterPressed: if (enabled) { chat.pressedOn = ""; clicked() }
                            onPressed: chat.pressedOn = showStopButton ? "stop" : chat.screenPicture()
                            onCanceled: chat.pressedOn = ""
                            onClicked: {
                                // A click with no press before it is taken as the screen is.
                                const on = chat.pressedOn || (showStopButton ? "stop" : chat.screenPicture())
                                const wasSend = !showStopButton
                                chat.pressedOn = ""
                                if (on !== "stop") {
                                    chat.pressSend(on)
                                    // Queueing clears the composer and turns Send back into Stop:
                                    // guard a second click even when the pointer did not hover first.
                                    if (wasSend && showStopButton && chat.isShown)
                                        swapGuardTimer.restart()
                                } else if (showStopButton) {
                                    chat.requestStop()
                                }
                            }
                        }
                    }

                    AiRecorder {
                        id: recorder
                        visible: chat.recording
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.minimumHeight: toolsRow.implicitHeight
                        Layout.preferredHeight: toolsRow.implicitHeight
                        theme: aiTheme
                        seconds: chat.recordSeconds
                        level: chat.recordLevel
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

    Loader {
        id: historyLoader
        objectName: "aiHistoryLoader"
        active: chat.historyOpen
        visible: chat.historyOpen && chat.isShown
        x: aiTheme.pad
        y: aiTheme.pad + aiTheme.header + aiTheme.gap
        width: Math.max(0, chat.width - 2 * aiTheme.pad)
        height: Math.max(0, chat.height - (aiTheme.pad + aiTheme.header + aiTheme.gap) - (aiTheme.wide ? aiTheme.pad : 0))
        z: 5
        sourceComponent: Component {
            AiHistory {
                commitInput: chat.commitInput
                desktop: chat.desktop
                theme: aiTheme
                wide: aiTheme.wide
                rev: chat.chatRev
                run: chat.chatRun
                access: chat.chatAccess
                phase: chat.phase
                liveChat: chat.liveChat
                viewedChat: chat.viewedChat
                panel: chat
                historyMenuAnchor: headerRow.historyMoreButton
                waitingStripSpec: chat.waitingStripSpec
                downloadEnabled: !exporter.starting
                saveAsking: exporter.dialogOpen
                exportState: exporter.shown
                exportFormat: exporter.format
                onRequest: (serial, verb) => chat.requestHistory(serial, verb)
                onRenameRequested: (id, title, no) => chat.enqueueHistoryAction("chat-rename:" + JSON.stringify({ ID: id, Title: title, No: no }))
                onPinRequested: (id, on, no) => chat.enqueueHistoryAction("chat-pin:" + JSON.stringify({ ID: id, On: Boolean(on), No: no }))
                onArchiveRequested: (id, on, no) => chat.enqueueHistoryAction("chat-archive:" + JSON.stringify({ IDs: [id], On: Boolean(on), No: no }))
                onDeleteRequested: (id, no, run) => chat.enqueueHistoryAction("chat-delete:" + JSON.stringify({ IDs: [id], Run: run, No: no }))
                onArchiveManyRequested: (ids, no) => chat.enqueueHistoryAction("chat-archive:" + JSON.stringify({ IDs: ids, On: true, No: no }))
                onDeleteManyRequested: (ids, no, run) => chat.enqueueHistoryAction("chat-delete:" + JSON.stringify({ IDs: ids, Run: run, No: no }))
                onDeleteAllRequested: (no, run) => chat.enqueueHistoryAction("chat-delete-all:" + JSON.stringify({ Run: run, No: no }))
                onDownloadRequested: id => {
                    const row = shown.rows.find(r => r.id === id)
                    exporter.choose({ ids: [id], format: "md", title: row ? row.title : "" }, false)
                }
                onDownloadManyRequested: ids => exporter.choose({ ids: ids, format: "zip", title: "" }, true)
                onDownloadAllRequested: exporter.choose({ ids: null, format: "zip", title: "" }, false)
                onExportCancelRequested: exporter.cancel()
                onExportCloseRequested: exporter.close()
                onExportFolderRequested: folder => exporter.openFolder(folder)
                onExportRetryRequested: exporter.retry()
                onOpen: id => {
                    if (chat.switchQueued || chat.isHistoryNav(chat.inFlightRequest))
                        return
                    if (id.length > 0 && id === chat.viewedChat) {
                        chat.closeHistory(false)
                        chat.focusAfterHistoryClose()
                        if (chat.legacyPoll && !chat.editPollOk) {
                            chat.legacyPoll = false
                            chat.pollNow()
                        }
                        return
                    }
                    chat.openChat(id)
                }
                onClose: chat.closeHistory(true)
                onMenuRequested: menu => chat.closeMenus(menu)
                onNewChatRequested: {
                    if (chat.switchQueued || chat.isHistoryNav(chat.inFlightRequest))
                        return
                    chat.newChat(false)
                }
                onArchivedChanged: {
                    if (chat.historyOpen && chat.isShown)
                        Qt.callLater(() => {
                            if (chat && !chat.disposed && chat.historyOpen && chat.isShown && chat.historyPage)
                                chat.historyPage.focusSearch()
                        })
                }
            }
        }
    }
}
