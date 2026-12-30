import QtQuick
import QtQml.Models
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtQuick.Layouts
import QtQuick.Window
import "AiLinks.js" as AiLinks
import "AiTable.js" as AiTable

Item {
    id: panel
    clip: false

    required property AiTheme theme
    signal copyRequested(int message)
    signal rateRequested(int message, string value)
    signal continueRequested()
    signal editRequested(int message)
    signal queueCancelRequested(string token)
    signal queueSendRequested()
    property bool canEdit: false
    property bool desktop: false
    property string placeholderTitle: ""
    property string placeholderText: ""
    // null, or { text, enabled, run(button), other }: the button under the text of the
    // empty page, and beside it a quieter one, { text, run(button) } or null.
    property var placeholderAction: null
    property string notice: ""
    property string errorNotice: ""
    property var errorActions: []
    // Optimistic bubble for a turn waiting to be taken or hydrated from the broker.
    property string pendingBody: ""
    property bool pendingTaken: false
    property bool pendingUnconfirmed: false
    readonly property bool hasPendingSend: pendingBody.length > 0
    // Messages waiting in the broker queue for this conversation.
    property var queuedItems: []
    property bool queueHeld: false
    property bool canSendQueue: false
    property bool queueSendPending: false
    property string openingQueueToken: ""
    property var queueBusyTokens: []
    readonly property bool hasQueued: Array.isArray(queuedItems) && queuedItems.length > 0
    onQueuedItemsChanged: syncQueuedModel()
    function isQueueBusy(token) {
        return Array.isArray(queueBusyTokens) && queueBusyTokens.indexOf(String(token || "")) !== -1
    }
    property bool awaitingWords: false
    property bool incompletePage: false
    property bool stopping: false
    readonly property bool thinking: awaitingWords && !stopping && !hasPreview && liveHeaderRow < 0
        && (!hasPendingSend || pendingTaken)
    readonly property bool showPreviewHeader: thinking || hasPreview
    onThinkingChanged: if (thinking && isShown)
        say("Đang suy luận…", Accessible.Polite)

    function readingY() { return transcript.contentY }

    function cancelSending(y) {
        if (y !== null) {
            atTail = false
            transcript.contentY = y
        }
    }

    // Only a press jumps and speaks. Reopening the page does neither.
    function showSending() {
        pendingEditRestore = null
        if (blockModel.count === 0)
            emptyFooterRetry = true
        if (!followTail) {
            if (transcript.footerItem)
                transcript.footerItem.layoutPending()
            scrollToLatest()
        } else {
            needsLayoutPass = true
            scheduleTailLayout()
        }
        say("Đang gửi…", Accessible.Polite)
    }

    function showQueued() {
        pendingEditRestore = null
        if (blockModel.count === 0)
            emptyFooterRetry = true
        if (!followTail) {
            if (transcript.footerItem)
                transcript.footerItem.layoutQueued()
            scrollToLatest()
        } else {
            needsLayoutPass = true
            scheduleTailLayout()
        }
        say("Đang chờ gửi", Accessible.Polite)
    }

    // What lies under the panel and may be covered by a tip.
    property real tipOverhang: 0
    // For the last error notice of the conversation, with no message after it.
    property var noticeActions: []
    property int errorNoticeRow: -1
    property int dockedNoticeRow: -1
    // Whether an answer that was cut may be asked to go on: at all, and right now.
    property bool canContinue: false
    property bool continueReady: false
    // The row with the buttons of the last answer, if that answer was cut.
    property int continueRow: -1
    property string lastErrorNotice: ""
    readonly property bool isShown: visible && Window.window !== null && Window.window.visible
    readonly property bool transcriptFocusVisible: transcriptHost.visualFocus
    readonly property bool scrolledAbove: transcript.contentY > transcript.originY + 0.5

    Rectangle {
        id: transcriptFocusOutline
        objectName: "transcriptFocusOutline"
        anchors.fill: parent
        anchors.margins: -4
        anchors.leftMargin: -panel.theme.gap
        z: 5
        color: "transparent"
        border.width: panel.theme.focus
        border.color: panel.theme.accent
        visible: panel.transcriptFocusVisible && panel.height > 0
    }

    onNewBelowChanged: {
        if (!newBelow && (newMessagesBtn.activeFocus || newMessagesBtn.visualFocus))
            transcriptHost.forceActiveFocus(newMessagesBtn.visualFocus ? Qt.TabFocusReason : Qt.MouseFocusReason)
    }

    onErrorNoticeChanged: {
        if (errorNotice.length > 0) {
            if (!followTail)
                hasNewMessages = true
            else if (!autoScrolling) {
                if (blockModel.count === 0)
                    emptyFooterRetry = true
                needsLayoutPass = true
            }
            scheduleTailLayout()
        }
    }

    function showNotice(text) {
        errorNotice = text === undefined || text === null ? "" : String(text)
    }

    function focusTranscript() {
        transcriptHost.forceActiveFocus(Qt.TabFocusReason)
    }

    readonly property alias emptyActionItem: emptyAction

    // The button under the last error notice; false where there is none.
    function focusNoticeAction(reason) {
        const row = errorNoticeRow >= 0 ? transcript.itemAtIndex(errorNoticeRow) : null
        const button = row && row.noticeStrip ? row.noticeStrip.actionAt(0) : null
        if (!button)
            return false
        // Its strip brings it into view.
        button.forceActiveFocus(reason)
        return true
    }

    component AssistantHeader: Item {
        id: hdr
        objectName: "assistantLabel"
        property string modelId: ""
        property string statusText: ""
        property bool live: false
        readonly property var modelInfo: panel.formatAnswerModel(modelId)
        readonly property bool hasStatus: hdr.statusText.length > 0
        readonly property real labelX: panel.theme.icon + 4
        readonly property real statusGap: 12
        readonly property real reservedStatusW: hasStatus ? Math.ceil(gStatus.implicitWidth) : 0
        readonly property real maxLabelW: Math.max(0, hdr.width - labelX - (hasStatus ? (statusGap + reservedStatusW) : 0))
        implicitHeight: 20
        height: 20

        AiGlyph {
            objectName: "aiGlyph"
            x: 0
            y: Math.round((hdr.height - height) / 2)
            width: panel.theme.icon
            name: hdr.modelInfo.glyph
            color: panel.theme.accent
        }

        Text {
            id: gName
            objectName: "assistantLabelText"
            x: hdr.labelX
            y: 0
            width: Math.min(Math.ceil(implicitWidth), hdr.maxLabelW)
            height: hdr.height
            text: hdr.modelInfo.label
            textFormat: Text.PlainText
            elide: Text.ElideRight
            font.family: panel.theme.sansFamily
            font.pixelSize: panel.theme.bodySize
            font.weight: Font.DemiBold
            lineHeightMode: Text.FixedHeight
            lineHeight: 20
            color: panel.theme.text
        }

        Text {
            id: gStatus
            objectName: "assistantStatus"
            visible: hdr.hasStatus
            x: gName.x + (gName.width < Math.ceil(gName.implicitWidth) ? gName.width : gName.implicitWidth) + hdr.statusGap
            y: Math.round((hdr.height - height) / 2)
            width: hdr.reservedStatusW
            text: hdr.statusText
            textFormat: Text.PlainText
            font.family: panel.theme.sansFamily
            font.pixelSize: panel.theme.metaSize
            font.weight: Font.Medium
            lineHeightMode: Text.FixedHeight
            lineHeight: panel.theme.metaLine
            color: hdr.live ? panel.theme.accent : panel.theme.secondary
        }
    }

    component NoticeRow: Item {
        id: nRow
        property string noticeText: ""
        property bool newConv: false
        property bool firstInMsg: false
        property bool afterUser: false
        property int rowIndex: 0
        property bool foldHidden: false
        property string textObjectName: "blockText"
        readonly property real topGap: newConv ? 10 : (afterUser ? 12 : (rowIndex === 0 ? 0 : (firstInMsg ? 12 : 8)))
        visible: !foldHidden
        implicitHeight: foldHidden ? 0 : (nCol.implicitHeight + topGap)

        Column {
            id: nCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: panel.theme.gap
            anchors.rightMargin: panel.theme.gutter
            anchors.top: parent.top
            anchors.topMargin: nRow.topGap
            spacing: 4

            Rectangle {
                visible: nRow.newConv
                width: parent.width
                height: panel.theme.line
                color: panel.theme.hairline
            }

            Item {
                width: parent.width
                implicitHeight: Math.max(24, noticeTextItem.implicitHeight + 6)
                height: implicitHeight

                AiGlyph {
                    x: 0
                    y: Math.round((parent.height - height) / 2)
                    width: panel.theme.icon
                    name: "info"
                    color: panel.theme.secondary
                }

                Text {
                    id: noticeTextItem
                    objectName: nRow.textObjectName
                    x: panel.theme.icon + 8
                    y: Math.round((parent.height - height) / 2)
                    width: Math.max(0, parent.width - x)
                    text: nRow.noticeText
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    font.family: panel.theme.sansFamily
                    font.pixelSize: panel.theme.metaSize
                    font.weight: Font.Normal
                    lineHeightMode: Text.FixedHeight
                    lineHeight: panel.theme.metaLine
                    color: panel.theme.secondary
                }
            }
        }
    }

    property int committedCount: 0
    property int tailCount: 0
    property int liveHeaderRow: -1
    property string liveModel: ""
    property string liveHeaderModel: ""
    property string awaitedModel: ""
    property int previewOffset: 0
    property int lastMsgId: -1
    property int lastMsgFirstIndex: -1
    property int lastRowIndex: -1
    property bool lastMsgHasText: false
    // Room after the last row, given up where it would cut off the last answer.
    property real tailRoom: theme.gap
    property int copiedMessage: -1
    // News for a screen reader that nothing on the page takes the focus for.
    property string said: ""
    // An error that is news even when it comes with a page being read anew.
    property string awaitedNotice: ""
    // It has come, while the panel was hidden.
    property bool awaitedHere: false
    // The last question's block while its answer is on the way.
    property int awaitedAfter: -1
    property int lastUserId: 0
    property bool caughtUp: false

    function say(message, politeness) {
        said = message
        if (typeof panel.Accessible.announce === "function")
            panel.Accessible.announce(message, politeness)
    }
    property var pendingCopies: ({})
    property var pendingRatings: ({})
    property var nowFn: function() { return new Date() }
    property var openUrl: url => Qt.openUrlExternally(url)
    property string todayKey: ""
    property bool skipBackRedirect: false
    property Item tipItem: null
    property Item tipBtn: null
    property string tipText: ""
    property bool tipShown: false
    readonly property bool isEmptyState: blockModel.count === 0 && !showPreviewHeader && !hasPendingSend && !hasQueued && errorNotice.length === 0
    // Measure at the available width, before the notice takes any height.
    readonly property real columnWidth: Math.max(0, width - theme.gutter)
    readonly property real emptyHeight: {
        let needed = placeholderTitle.length ? emptyTitle.implicitHeight : 0
        if (placeholderText.length)
            needed += (needed ? theme.gap : 0) + emptyText.implicitHeight
        if (placeholderAction)
            needed += (needed ? theme.gap : 0) + emptyButtons.neededHeight
        return needed
    }
    readonly property bool showTopNotice: notice.length > 0
        && !(isEmptyState && (placeholderTitle.length > 0 || placeholderAction !== null) && height > 0
             && transcript.headerItem && height < transcript.headerItem.naturalHeight + emptyHeight)
    property bool emptyFooterRetry: false
    property var codeHolders: []
    readonly property bool holdingCode: codeHolders.length > 0
    property int lastConv: -1
    property string lastRole: ""
    property string lastKind: ""
    property bool lastShowActions: false
    property int activeFoldAnchor: -1
    property int activeFoldConv: -1
    property bool activeFoldExpanded: false
    property bool hasPreview: false
    // The user is at the end. Only the user moving up, or a long hold, takes them off it.
    property bool atTail: true
    // Keep the message being edited in place while the strip and composer resize the page.
    property int editedMessage: 0
    property bool holdingEdit: false
    property bool editUserScrolled: false
    property var editSaved: null
    property var pendingEditRestore: null
    property var pendingResetPlace: null
    property bool resetEditedPending: false
    readonly property bool followTail: atTail && !holdingCode && !scrollDrag.pressed
        && !(holdingEdit && !hasPendingSend)
    property bool hasNewMessages: false
    readonly property bool newBelow: hasNewMessages && endGap() > 0.5
    property bool autoScrolling: false
    property real lastContentY: 0
    property bool disposed: false
    readonly property int maxChunkChars: 2048
    readonly property int blockCount: blockModel.count
    // The preview so far: chunks that are full, which only grow in number, and
    // the one being filled. Nothing of a running answer is dropped.
    property ListModel settled: ListModel {}
    property string activeChunk: ""
    // Formatted rows of an answer that is over, waiting for its last page.
    property var heldRows: []
    property bool needsLayoutPass: false

    ListModel { id: blockModel }
    // Persistent model keyed by token so polls never destroy active queue buttons.
    ListModel { id: queuedModel }

    function syncQueuedModel() {
        const src = Array.isArray(queuedItems) ? queuedItems : []
        const wanted = Object.create(null)
        for (let i = 0; i < src.length; ++i) {
            const tok = src[i] && src[i].token ? String(src[i].token) : ""
            if (tok)
                wanted[tok] = true
        }
        for (let i = queuedModel.count - 1; i >= 0; --i) {
            if (!wanted[queuedModel.get(i).qToken])
                queuedModel.remove(i)
        }
        for (let i = 0; i < src.length; ++i) {
            const item = src[i] || {}
            const tok = item.token ? String(item.token) : ""
            const body = item.body ? String(item.body) : ""
            const files = Number(item.files) || 0
            let found = -1
            for (let j = i; j < queuedModel.count; ++j) {
                if (queuedModel.get(j).qToken === tok) {
                    found = j
                    break
                }
            }
            if (found === -1) {
                queuedModel.insert(i, { qToken: tok, qBody: body, qFiles: files })
            } else {
                if (found !== i)
                    queuedModel.move(found, i, 1)
                const cur = queuedModel.get(i)
                if (cur.qBody !== body)
                    queuedModel.setProperty(i, "qBody", body)
                if (cur.qFiles !== files)
                    queuedModel.setProperty(i, "qFiles", files)
            }
        }
    }

    function parseNext(str) {
        if (typeof str !== "string" || str.length === 0)
            return { valid: false, n: 0, k: 0 }
        const m = /^(\d+):(\d+)$/.exec(str)
        if (!m)
            return { valid: false, n: 0, k: 0 }
        return { valid: true, n: Number(m[1]), k: Number(m[2]) }
    }

    function isSafeStyledHtml(s) {
        if (typeof s !== "string" || s.indexOf("<") === -1)
            return true
        // Accept exactly the tags emitted by the guest parser.
        return !s.replace(/<\/?(?:b|i)>|<br>|<font face="monospace">|<\/font>/g, "").includes("<")
    }

    function openLinkTarget(link, targets) {
        if (typeof openUrl !== "function")
            return false
        const url = AiLinks.lookupLink(targets, link)
        if (url.length === 0)
            return false
        openUrl(url)
        return true
    }

    function splitPoint(s, limit) {
        if (limit <= 0 || s.length === 0)
            return 0
        if (s.length <= limit)
            return s.length
        const nl = s.lastIndexOf("\n", limit - 1)
        if (nl >= Math.floor(limit / 2))
            return nl + 1
        let cut = limit
        if (cut > 0 && s.charCodeAt(cut - 1) === 0x0D && s.charCodeAt(cut) === 0x0A)
            cut -= 1
        let backed = 0
        while (cut > 0 && backed < 4) {
            const nextCode = s.charCodeAt(cut)
            if (nextCode >= 0x0300 && nextCode <= 0x036F) {
                cut -= 1
                backed += 1
            } else {
                break
            }
        }
        if (cut > 0) {
            const code = s.charCodeAt(cut - 1)
            if (code >= 0xD800 && code <= 0xDBFF)
                cut -= 1
        }
        return cut
    }

    function clearPreview() {
        if (settled.count > 0)
            settled.clear()
        if (activeChunk.length > 0)
            activeChunk = ""
        hasPreview = false
    }

    function isRowInView(row) {
        if (!row || !row.parent || !row.visible || transcript.height <= 0)
            return false
        const top = row.mapToItem(transcript, 0, 0).y
        return top + row.height > 0 && top < transcript.height
    }

    function setCodeHold(item, active) {
        const idx = codeHolders.indexOf(item)
        if (active) {
            if (disposed || !isRowInView(item.rowItem))
                return
            if (idx === -1) {
                const next = codeHolders.slice()
                next.push(item)
                codeHolders = next
            }
        } else if (idx !== -1) {
            const next = codeHolders.slice()
            next.splice(idx, 1)
            codeHolders = next
            holdEnded()
        }
    }

    function pruneCodeHolds() {
        if (transcript.height <= 0 || codeHolders.length === 0)
            return
        const stale = []
        for (let i = 0; i < codeHolders.length; ++i) {
            if (!isRowInView(codeHolders[i].rowItem))
                stale.push(codeHolders[i])
        }
        if (stale.length === 0)
            return
        const kept = codeHolders.filter(it => stale.indexOf(it) === -1)
        codeHolders = kept
        for (let i = 0; i < stale.length; ++i) {
            stale[i].deselect()
            stale[i].focus = false
        }
        holdEnded()
    }

    function clearCodeHolds() {
        if (codeHolders.length === 0)
            return
        const old = codeHolders
        codeHolders = []
        for (let i = 0; i < old.length; ++i) {
            old[i].deselect()
            old[i].focus = false
        }
    }

    function dayKey(d) {
        return d.getFullYear() + "-" + d.getMonth() + "-" + d.getDate()
    }

    function refreshToday() {
        const k = dayKey(nowFn())
        if (k !== todayKey)
            todayKey = k
    }

    function isFinishedStatus(status) {
        return status === "done" || status === "stopped" || status === "interrupted" || status === "limit"
            || status === "refused"
    }

    function isClaudeAnswerModel(rawId) {
        return formatAnswerModel(rawId).glyph === "modelClaude"
    }

    function headerStatusText(status, modelId) {
        if (status === "refused")
            return isClaudeAnswerModel(modelId) ? "Claude từ chối trả lời." : "Gemini từ chối trả lời."
        return status === "stopped" ? "Đã dừng." : (status === "interrupted" ? "Lượt bị ngắt." : "")
    }

    function formatAnswerModel(rawId) {
        const s = typeof rawId === "string" ? rawId : ""
        const safeRe = /^(?:gemini-[a-zA-Z0-9._-]+|claude-(?:sonnet|opus)(?:-[a-zA-Z0-9._-]+)?|orchestrator(?:-[a-zA-Z0-9._-]+)?)$/
        if (s.length === 0 || s.length > 128 || s[s.length - 1] === "-" || !safeRe.test(s))
            return { label: "Gemini", glyph: "spark" }
        const lower = s.toLowerCase()
        let glyph = "spark"
        if (lower.indexOf("orchestrator") !== -1)
            glyph = "modelOrchestrator"
        else if (lower.indexOf("claude") !== -1)
            glyph = "modelClaude"
        // Strip a combined effort suffix only when the prefix remains a valid model ID.
        let base = s
        const dash = s.lastIndexOf("-")
        if (dash > 0) {
            const suffix = s.slice(dash + 1).toLowerCase()
            const prefix = s.slice(0, dash)
            if ((suffix === "minimal" || suffix === "low" || suffix === "medium"
                    || suffix === "high" || suffix === "xhigh" || suffix === "max")
                    && prefix[prefix.length - 1] !== "-" && safeRe.test(prefix)) {
                base = prefix
            }
        }
        let parts = base.split(/[-_]+/).filter(p => p.length > 0)
        if (glyph === "modelOrchestrator") {
            let orchIdx = -1
            for (let i = 0; i < parts.length; ++i) {
                if (parts[i].toLowerCase() === "orchestrator") {
                    orchIdx = i
                    break
                }
            }
            if (orchIdx > 0)
                parts = parts.slice(orchIdx)
        }
        const label = parts.map(p => p.charAt(0).toUpperCase() + p.slice(1)).join(" ")
        return label.length > 0 ? { label: label, glyph: glyph } : { label: "Gemini", glyph: "spark" }
    }

    function findAnswerRow(message) {
        for (let i = blockModel.count - 1; i >= 0; --i) {
            const row = blockModel.get(i)
            if (row.showActions && row.answerMsg === message)
                return i
        }
        return -1
    }

    function isRatingPending(message) {
        return message > 0 && Boolean(pendingRatings[message])
    }

    function requestCopy(message) {
        if (message <= 0)
            return
        const next = Object.assign({}, pendingCopies)
        next[message] = (next[message] || 0) + 1
        pendingCopies = next
        copyRequested(message)
    }

    function requestRate(message, value) {
        if (message <= 0 || isRatingPending(message))
            return
        if (value !== "up" && value !== "down" && value !== "")
            return
        const next = Object.assign({}, pendingRatings)
        next[message] = true
        pendingRatings = next
        rateRequested(message, value)
    }

    function stopCopied() {
        copiedTimer.stop()
        copiedMessage = -1
    }

    function copyDone(message, ok) {
        const msg = Number(message) || 0
        if (msg <= 0 || !pendingCopies[msg])
            return
        const next = Object.assign({}, pendingCopies)
        if (next[msg] > 1)
            next[msg] = next[msg] - 1
        else
            delete next[msg]
        pendingCopies = next
        if (!ok || !isShown || disposed || findAnswerRow(msg) < 0)
            return
        copiedMessage = msg
        copiedTimer.restart()
        let announced = false
        for (let i = 0; transcript.contentItem && i < transcript.contentItem.children.length; ++i) {
            const del = transcript.contentItem.children[i]
            if (del && del.answerActionsItem && del.answerActionsItem.message === msg) {
                del.answerActionsItem.announceCopied()
                announced = true
                break
            }
        }
        if (!announced && typeof panel.Accessible.announce === "function")
            panel.Accessible.announce("Đã sao chép câu trả lời", Accessible.Polite)
    }

    function rateDone(message, ok, value) {
        const msg = Number(message) || 0
        if (msg <= 0 || !pendingRatings[msg])
            return
        const next = Object.assign({}, pendingRatings)
        delete next[msg]
        pendingRatings = next
        if (!ok)
            return
        const idx = findAnswerRow(msg)
        if (idx < 0)
            return
        const clean = value === "up" || value === "down" ? value : ""
        blockModel.setProperty(idx, "rating", clean)
    }

    // A pointer only on its way must not cover the answer with a tip.
    Timer {
        id: tipRest
        interval: 400
        onTriggered: panel.updateTipGeometry()
    }

    function clearTip() {
        tipRest.stop()
        tipItem = null
        tipBtn = null
        tipText = ""
        tipShown = false
    }

    function handleTipChanged(row, btn, text, shown, byPointer) {
        if (shown && isShown && text.length > 0) {
            // New words for the tip that is up are not a new tip.
            const wait = byPointer && !(tipBtn === btn && (tipShown || tipRest.running))
            tipItem = row
            tipBtn = btn
            tipText = text
            if (wait) {
                tipShown = false
                tipRest.restart()
            } else {
                if (!byPointer)
                    tipRest.stop()
                updateTipGeometry()
            }
        } else if (tipBtn === btn) {
            clearTip()
        }
    }

    function updateTipGeometry() {
        if (tipRest.running || !isShown || !tipBtn || !tipItem || tipText.length === 0
                || height <= 0 || transcript.height <= 0) {
            tipShown = false
            return
        }
        const btnInList = tipBtn.mapToItem(transcript, 0, 0, tipBtn.width, tipBtn.height)
        if (btnInList.y + btnInList.height <= 0 || btnInList.y >= transcript.height) {
            tipShown = false
            return
        }
        const r = tipBtn.mapToItem(panel, 0, 0, tipBtn.width, tipBtn.height)
        const tipW = Math.ceil(tipLabel.implicitWidth) + theme.gap * 2
        const tipH = theme.tip
        const belowY = r.y + r.height + theme.unit
        const aboveY = r.y - theme.unit - tipH
        tipRect.width = tipW
        const left = tipRect.forEdit ? r.x + r.width - tipW : r.x
        tipRect.x = Math.max(0, Math.min(left, Math.max(0, panel.width - tipW)))
        tipRect.y = belowY + tipH <= panel.height + tipOverhang ? belowY : Math.max(0, aboveY)
        tipShown = true
    }

    function ensureItemVisible(item) {
        if (!item || !item.parent || transcript.height <= 0)
            return
        autoScrolling = true
        let moved = false
        for (let pass = 0; pass < 3; ++pass) {
            const r = item.mapToItem(transcript, 0, 0, item.width, item.height)
            const minY = transcript.originY - transcript.topMargin
            const maxY = maxContentY()
            let target = transcript.contentY
            if (r.y < 0)
                target = Math.max(minY, transcript.contentY + r.y)
            else if (r.y + r.height > transcript.height)
                target = Math.min(maxY, transcript.contentY + (r.y + r.height - transcript.height))
            if (Math.abs(target - transcript.contentY) <= 0.5)
                break
            transcript.contentY = target
            transcript.forceLayout()
            moved = true
        }
        lastContentY = transcript.contentY
        autoScrolling = false
        if (moved) {
            pruneCodeHolds()
            if (endShown())
                arrive()
            else
                atTail = false
            updateTipGeometry()
        }
    }

    function isButtonPartlyInView(btn, reveal = false) {
        if (!btn || (!btn.visible && !reveal) || !btn.enabled || btn.width <= 0 || btn.height <= 0 || transcript.height <= 0)
            return false
        const r = btn.mapToItem(transcript, 0, 0, btn.width, btn.height)
        return r.y + r.height > 0 && r.y < transcript.height
    }

    function tabButtonsInView() {
        const items = transcript.contentItem ? transcript.contentItem.children : []
        const rows = []
        for (let i = 0; i < items.length; ++i) {
            const del = items[i]
            if (del && del.visible && del.rowModelIndex !== undefined
                    && del.rowModelIndex >= 0 && del.rowModelIndex < blockModel.count)
                rows.push(del)
        }
        rows.sort((a, b) => a.rowModelIndex - b.rowModelIndex)
        const out = []
        for (let i = 0; i < rows.length; ++i) {
            const del = rows[i]
            if (del.editButton && isButtonPartlyInView(del.editButton, true))
                out.push(del.editButton)
            if (del.foldButton && isButtonPartlyInView(del.foldButton))
                out.push(del.foldButton)
            if (del.noticeStrip && isButtonPartlyInView(del.noticeStrip.actionAt(0)))
                out.push(del.noticeStrip.actionAt(0))
            if (del.copyCodeBtn && isButtonPartlyInView(del.copyCodeBtn))
                out.push(del.copyCodeBtn)
            const actions = del.answerActionsItem
            if (actions && actions.focusButtons) {
                for (let j = 0; j < actions.focusButtons.length; ++j) {
                    const btn = actions.focusButtons[j]
                    if (isButtonPartlyInView(btn))
                        out.push(btn)
                }
            }
        }
        return out
    }

    function handleTranscriptTab(event) {
        if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
            return false
        const back = event.key === Qt.Key_Backtab
            || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier))
        if (!back && event.key !== Qt.Key_Tab)
            return false
        const buttons = tabButtonsInView()
        const cur = Window.window ? Window.window.activeFocusItem : null
        if (cur === transcriptHost) {
            if (!back && buttons.length > 0) {
                buttons[0].forceActiveFocus(Qt.TabFocusReason)
                event.accepted = true
                return true
            }
            return false
        }
        const idx = buttons.indexOf(cur)
        let target = null
        if (idx >= 0) {
            if (back)
                target = idx > 0 ? buttons[idx - 1] : null
            else if (idx + 1 < buttons.length)
                target = buttons[idx + 1]
        } else if (cur && cur.mapToItem) {
            // Focus may sit inside codeEdit or on a button scrolled into cacheBuffer.
            const curY = cur.mapToItem(transcript, 0, 0).y
            if (back) {
                for (let i = buttons.length - 1; i >= 0; --i) {
                    if (buttons[i].mapToItem(transcript, 0, 0).y < curY) {
                        target = buttons[i]
                        break
                    }
                }
            } else {
                for (let i = 0; i < buttons.length; ++i) {
                    if (buttons[i].mapToItem(transcript, 0, 0).y > curY) {
                        target = buttons[i]
                        break
                    }
                }
            }
        }
        if (back) {
            if (target) {
                target.forceActiveFocus(Qt.BacktabFocusReason)
            } else {
                skipBackRedirect = true
                transcriptHost.forceActiveFocus(Qt.BacktabFocusReason)
                skipBackRedirect = false
            }
            event.accepted = true
            return true
        }
        if (target) {
            target.forceActiveFocus(Qt.TabFocusReason)
            event.accepted = true
            return true
        }
        return false
    }

    function scrollByKey(dy) {
        if (holdingEdit && !hasPendingSend)
            editUserScrolled = true
        pendingEditRestore = null
        pendingResetPlace = null
        resetEditedPending = false
        autoScrolling = true
        transcript.contentY += dy
        // Where the list starts and ends is an estimate until the rows are there.
        transcript.forceLayout()
        transcript.contentY = Math.max(transcript.originY - transcript.topMargin,
            Math.min(maxContentY(), transcript.contentY))
        lastContentY = transcript.contentY
        autoScrolling = false
        pruneCodeHolds()
        atTail = endShown()
        if (atTail && !holdingCode)
            hasNewMessages = false
        updateTipGeometry()
    }

    function handleScrollKey(event) {
        if (event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))
            return
        const shift = Boolean(event.modifiers & Qt.ShiftModifier)
        if (shift && event.key !== Qt.Key_Space)
            return
        const view = Math.max(48, transcript.height - 48)
        // Read before the jump, which may destroy the row that has the keys.
        const held = Window.window ? Window.window.activeFocusItem : null
        if (event.key === Qt.Key_Home) {
            if (holdingEdit && !hasPendingSend)
                editUserScrolled = true
            pendingEditRestore = null
            pendingResetPlace = null
            resetEditedPending = false
            transcript.positionViewAtBeginning()
            transcript.forceLayout()
            transcript.positionViewAtBeginning()
        } else if (event.key === Qt.Key_End) {
            scrollToLatest()
        } else {
            const step = event.key === Qt.Key_Up ? -48 : event.key === Qt.Key_Down ? 48
                : event.key === Qt.Key_PageUp ? -view : event.key === Qt.Key_PageDown ? view
                : event.key === Qt.Key_Space ? (shift ? -view : view) : 0
            if (step === 0)
                return
            scrollByKey(step)
        }
        event.accepted = true
        // A button that left the view goes with its row, and would take the keys along.
        if (held && held !== transcriptHost
                && (Window.window.activeFocusItem !== held || !isButtonPartlyInView(held)))
            transcriptHost.forceActiveFocus(Qt.TabFocusReason)
    }

    Component.onCompleted: {
        refreshToday()
        syncQueuedModel()
    }

    onIsShownChanged: {
        if (isShown) {
            refreshToday()
            if (awaitedHere) {
                say(awaitedNotice, Accessible.Assertive)
                awaitedNotice = ""
                awaitedHere = false
            }
        } else {
            stopCopied()
            clearTip()
        }
    }
    onWidthChanged: updateTipGeometry()
    onHeightChanged: updateTipGeometry()
    onTipOverhangChanged: updateTipGeometry()

    function clearAll(keepAwaiting = false, keepLiveModel = false) {
        if (!keepAwaiting)
            awaitingWords = false
        if (!keepLiveModel)
            liveModel = ""
        liveHeaderModel = ""
        awaitedModel = ""
        incompletePage = false
        const wasAuto = autoScrolling
        autoScrolling = true
        stopCopied()
        pendingCopies = ({})
        pendingRatings = ({})
        clearTip()
        clearCodeHolds()
        blockModel.clear()
        clearPreview()
        heldRows = []
        committedCount = 0
        tailCount = 0
        liveHeaderRow = -1
        previewOffset = 0
        lastMsgId = -1
        lastMsgFirstIndex = -1
        lastRowIndex = -1
        errorNoticeRow = -1
        continueRow = -1
        lastErrorNotice = ""
        awaitedHere = false
        awaitedAfter = -1
        lastUserId = 0
        caughtUp = false
        lastMsgHasText = false
        lastConv = -1
        lastRole = ""
        lastKind = ""
        lastShowActions = false
        activeFoldAnchor = -1
        activeFoldConv = -1
        activeFoldExpanded = false
        hasNewMessages = false
        holdingEdit = false
        editedMessage = 0
        editUserScrolled = false
        editSaved = null
        pendingEditRestore = null
        pendingResetPlace = null
        resetEditedPending = false
        atTail = true
        lastContentY = transcript.contentY
        emptyFooterRetry = errorNotice.length > 0
        autoScrolling = wasAuto
        if (errorNotice.length > 0) {
            needsLayoutPass = true
            scheduleTailLayout()
        }
    }

    function appendPreview(delta) {
        if (typeof delta !== "string" || delta.length === 0)
            return
        let remaining = delta
        let cur = activeChunk
        while (remaining.length > 0) {
            const room = maxChunkChars - cur.length
            if (room > 0) {
                const take = splitPoint(remaining, room)
                if (take > 0) {
                    cur += remaining.slice(0, take)
                    remaining = remaining.slice(take)
                    continue
                }
            }
            settled.append({ chunk: cur })
            const cut = Math.max(1, splitPoint(remaining, maxChunkChars))
            cur = remaining.slice(0, cut)
            remaining = remaining.slice(cut)
        }
        activeChunk = cur
        hasPreview = settled.count > 0 || activeChunk.length > 0
    }

    // How far into the preview the top of the view is, from 0 to 1, or -1 if it
    // is above the preview.
    function previewRead() {
        const foot = transcript.footerItem
        if (!foot || foot.bodyHeight <= 0)
            return -1
        const y = transcript.contentY - foot.y - foot.bodyTop
        return y < 0 ? -1 : Math.min(1, y / foot.bodyHeight)
    }

    // The formatted rows from "from" on have taken the preview's place: show what
    // was being read, by the share of the answer's text. The lengths come from the
    // page: reading thousands of rows back from the model takes too long.
    function showRead(from, read, blocks) {
        const lengths = blocks.map(b => b && b.Text !== undefined ? String(b.Text).length : 0)
        let left = read * lengths.reduce((sum, n) => sum + n, 0)
        let i = 0
        while (i < lengths.length - 1 && left >= lengths[i])
            left -= lengths[i++]
        const at = from + i
        if (at >= blockModel.count)
            return
        autoScrolling = true
        transcript.forceLayout()
        transcript.positionViewAtIndex(at, ListView.Beginning)
        transcript.forceLayout()
        const row = transcript.itemAtIndex(at)
        if (row)
            transcript.contentY = Math.min(maxContentY(),
                transcript.contentY + row.height * left / Math.max(1, lengths[i]))
        lastContentY = transcript.contentY
        autoScrolling = false
    }

    // Where a reader who is not at the end is: a row and the way into it, or
    // null. readFrom brings them back after the page was read anew.
    function readingAt() {
        if (atTail)
            return null
        const row = transcript.indexAt(1, transcript.contentY + 1)
        const item = row >= 0 ? transcript.itemAtIndex(row) : null
        return item ? { row: row, into: transcript.contentY - item.y } : null
    }

    function readFrom(place) {
        if (!place || place.row >= blockModel.count)
            return
        autoScrolling = true
        atTail = false
        transcript.forceLayout()
        transcript.positionViewAtIndex(place.row, ListView.Beginning)
        transcript.forceLayout()
        const item = transcript.itemAtIndex(place.row)
        if (item)
            transcript.contentY = Math.min(maxContentY(), item.y + place.into)
        lastContentY = transcript.contentY
        autoScrolling = false
        atTail = endShown()
    }

    function maxContentY() {
        const minY = transcript.originY - transcript.topMargin
        return Math.max(minY, transcript.originY + transcript.contentHeight + transcript.bottomMargin - transcript.height)
    }

    // Distance from the bottom of the view to the end, by where the rows really are:
    // contentHeight and originY are estimates that disagree while the list lays out,
    // and the list moves its rows, and may clamp contentY, before it moves the footer.
    function endGap() {
        const foot = transcript.footerItem
        if (!foot)
            return 0
        const last = blockModel.count > 0 ? transcript.itemAtIndex(blockModel.count - 1) : null
        return (last ? last.y + last.height : foot.y) + foot.height - transcript.contentY - transcript.height
    }

    function endShown() {
        return transcript.height > 0 && endGap() <= 0.5
            && (blockModel.count === 0 || transcript.itemAtIndex(blockModel.count - 1) !== null)
    }

    function isNearEnd() {
        return endGap() <= 28
    }

    function arrive() {
        atTail = true
        hasNewMessages = false
    }

    // The end of the list is followed while the user is there and holds nothing.
    // Who moved contentY:
    //   autoScrolling       our own jump: ignored
    //   scrollDrag.pressed  the thumb: moveTo() decides
    //   otherwise           the user, or the ListView keeping the rows where they are;
    //                       the latter does not leave the end further below (except in
    //                       an empty list, see emptyFooterRetry)
    function captureViewportPlace() {
        let row = transcript.indexAt(1, transcript.contentY + 1)
        if (row < 0 && blockModel.count > 0)
            row = 0
        const item = row >= 0 ? transcript.itemAtIndex(row) : null
        return {
            row: item ? row : -1,
            into: item ? transcript.contentY - item.y : 0,
            contentY: transcript.contentY
        }
    }

    function captureEditPlace() {
        if (atTail)
            return { atTail: true, row: -1, into: 0, contentY: transcript.contentY }
        return Object.assign({ atTail: false }, captureViewportPlace())
    }

    function prepareEditHold() {
        if (!holdingEdit && !editSaved)
            editSaved = captureEditPlace()
    }

    function cancelPendingEditHold() {
        if (!holdingEdit)
            editSaved = null
    }

    function beginEditHold(message) {
        const msg = Number(message) || 0
        if (msg <= 0)
            return
        if (!holdingEdit && !editSaved)
            editSaved = captureEditPlace()
        pendingEditRestore = null
        pendingResetPlace = null
        resetEditedPending = false
        editedMessage = msg
        holdingEdit = true
        editUserScrolled = false
        scheduleTailLayout()
    }

    function endEditHold(restore) {
        const saved = editSaved
        holdingEdit = false
        editedMessage = 0
        editUserScrolled = false
        editSaved = null
        pendingResetPlace = null
        resetEditedPending = false
        if (!restore || !saved) {
            pendingEditRestore = null
            return
        }
        if (saved.atTail) {
            pendingEditRestore = null
            arrive()
            needsLayoutPass = true
            scheduleTailLayout()
            return
        }
        pendingEditRestore = saved
        applyEditRestore()
        scheduleTailLayout()
    }

    function restoreViewportPlace(saved, clearAtTail) {
        if (!saved || transcript.height <= 0)
            return
        autoScrolling = true
        if (clearAtTail)
            atTail = false
        transcript.forceLayout()
        let target = saved.contentY
        if (saved.row >= 0 && saved.row < blockModel.count) {
            let item = transcript.itemAtIndex(saved.row)
            if (!item) {
                transcript.positionViewAtIndex(saved.row, ListView.Beginning)
                transcript.forceLayout()
                item = transcript.itemAtIndex(saved.row)
            }
            if (item)
                target = item.y + saved.into
        }
        const minY = transcript.originY - transcript.topMargin
        const maxY = maxContentY()
        transcript.contentY = Math.max(minY, Math.min(maxY, target))
        lastContentY = transcript.contentY
        autoScrolling = false
        updateTipGeometry()
    }

    function applyEditRestore() {
        restoreViewportPlace(pendingEditRestore, true)
    }

    function editedRange() {
        if (editedMessage <= 0 || lastConv < 0)
            return null
        let first = -1
        let last = -1
        for (let i = blockModel.count - 1; i >= 0; --i) {
            const row = blockModel.get(i)
            if (row.conv !== lastConv) {
                if (last >= 0)
                    break
                continue
            }
            if (row.role === "user" && row.answerMsg === editedMessage) {
                if (last < 0)
                    last = i
                first = i
            } else if (last >= 0) {
                break
            }
        }
        return first >= 0 ? { first: first, last: last } : null
    }

    function keepEditedVisible() {
        if (!holdingEdit || editUserScrolled || hasPendingSend || transcript.height <= 0)
            return
        const range = editedRange()
        if (!range)
            return
        autoScrolling = true
        let moved = false
        for (let pass = 0; pass < 3; ++pass) {
            let firstRow = transcript.itemAtIndex(range.first)
            let lastRow = transcript.itemAtIndex(range.last)
            if (!firstRow && (lastRow || resetEditedPending)) {
                // Bring an edited row outside cacheBuffer (multi-block or multi-page Reset) into view.
                const cur = transcript.indexAt(1, transcript.contentY + 1)
                if (!lastRow && cur >= 0 && range.first > cur) {
                    transcript.positionViewAtIndex(range.last, ListView.End)
                    transcript.forceLayout()
                    firstRow = transcript.itemAtIndex(range.first)
                }
                if (!firstRow) {
                    transcript.positionViewAtIndex(range.first, ListView.Beginning)
                    transcript.forceLayout()
                    firstRow = transcript.itemAtIndex(range.first)
                }
                lastRow = transcript.itemAtIndex(range.last)
                moved = true
            }
            if (!firstRow)
                break
            resetEditedPending = false
            const topItem = firstRow.bubbleItem || firstRow
            const botItem = (lastRow && lastRow.bubbleItem) || lastRow || topItem
            const top = topItem.mapToItem(transcript, 0, 0).y
            const bot = lastRow ? botItem.mapToItem(transcript, 0, botItem.height).y : (top + transcript.height + 1)
            const h = bot - top
            let delta = 0
            if (h > transcript.height || top < 0)
                delta = top
            else if (bot > transcript.height)
                delta = bot - transcript.height
            if (Math.abs(delta) <= 0.5)
                break
            const minY = transcript.originY - transcript.topMargin
            const maxY = maxContentY()
            const target = Math.max(minY, Math.min(maxY, transcript.contentY + delta))
            if (Math.abs(target - transcript.contentY) <= 0.5)
                break
            transcript.contentY = target
            transcript.forceLayout()
            moved = true
        }
        lastContentY = transcript.contentY
        autoScrolling = false
        if (moved) {
            pruneCodeHolds()
            updateTipGeometry()
        }
    }

    function contentMoved() {
        const step = transcript.contentY - lastContentY
        lastContentY = transcript.contentY
        if (autoScrolling || transcript.height <= 0)
            return
        pruneCodeHolds()
        if (holdingEdit && !hasPendingSend && (transcript.moving || scrollDrag.pressed))
            editUserScrolled = true
        if (pendingEditRestore && (transcript.moving || scrollDrag.pressed))
            pendingEditRestore = null
        if (pendingResetPlace && (transcript.moving || scrollDrag.pressed)) {
            pendingResetPlace = null
            resetEditedPending = false
        }
        if (scrollDrag.pressed || step === 0)
            return
        if (holdingEdit && !hasPendingSend)
            return
        // Qt puts an empty ListView back at its start when it lays out a new footer.
        // The top notice coming back moves it too, with the end still shown: that keeps the retry.
        // Not endGap(): the footer of the conversation just left may not have moved yet.
        if (emptyFooterRetry && blockModel.count === 0 && !transcript.moving && followTail
                && step < 0 && transcript.contentY <= transcript.originY + 0.5 && !isExactlyAtEnd()) {
            emptyFooterRetry = false
            scheduleTailLayout()
        } else if (step < 0) {
            if (endGap() > 0.5) {
                emptyFooterRetry = false
                atTail = false
            }
        } else if (!holdingCode && endShown()) {
            arrive()
        } else if (!holdingCode && !transcript.moving && transcript.footerItem
                && endGap() <= transcript.footerItem.tailPad + 0.5) {
            // positionViewAtEnd() stops at the last row, short of the padding after it.
            arrive()
            scheduleTailLayout()
        }
    }

    function trimTail() {
        const n = blockModel.count
        let room = theme.gap
        if (n > 0 && !hasPreview && liveHeaderRow < 0 && blockModel.get(n - 1).role === "assistant" && lastMsgFirstIndex >= 0) {
            const first = transcript.itemAtIndex(lastMsgFirstIndex), last = transcript.itemAtIndex(n - 1)
            if (first && last) {
                const row = blockModel.get(lastMsgFirstIndex)
                const above = row.newConv ? 10 : row.afterUser ? 12 : lastMsgFirstIndex === 0 ? 0 : 12
                const free = transcript.height - (last.y + last.height - first.y - above)
                if (free > -0.5)
                    room = Math.max(0, Math.min(room, free))
            }
        }
        tailRoom = room
    }

    // Runs once the list has laid out: the end may have come into view, or moved away.
    function settle() {
        if (disposed)
            return
        pruneCodeHolds()
        if (holdingEdit && !hasPendingSend) {
            if (pendingResetPlace && (caughtUp || pendingResetPlace.row < blockModel.count)) {
                const place = pendingResetPlace
                pendingResetPlace = null
                restoreViewportPlace(place, false)
            }
            keepEditedVisible()
            return
        }
        trimTail()
        // A jump would cut a wheel step or a flick short; onMovementEnded comes back here.
        if (transcript.moving || scrollDrag.pressed)
            return
        if (pendingEditRestore) {
            applyEditRestore()
            pendingEditRestore = null
            return
        }
        if (!holdingCode && endShown())
            arrive()
        if (followTail) {
            hasNewMessages = false
            jumpToEnd()
            // The jump makes the rows at the end; only now can they be measured.
            trimTail()
        }
    }

    // What arrived during a hold moves the list only if it is small.
    function holdEnded() {
        if (disposed || holdingCode || scrollDrag.pressed)
            return
        if (atTail && !isNearEnd())
            atTail = false
        scheduleTailLayout()
    }

    function isExactlyAtEnd() {
        return Math.abs(maxContentY() - transcript.contentY) <= 0.5
    }

    function jumpToEnd() {
        if (transcript.height <= 0 || (blockModel.count === 0 && !showPreviewHeader && !hasPendingSend && !hasQueued && notice.length === 0 && errorNotice.length === 0))
            return
        autoScrolling = true
        if (needsLayoutPass) {
            needsLayoutPass = false
            transcript.forceLayout()
            transcript.positionViewAtEnd()
        }
        if (!isExactlyAtEnd())
            transcript.contentY = maxContentY()
        if (!isExactlyAtEnd()) {
            transcript.forceLayout()
            transcript.positionViewAtEnd()
            if (!isExactlyAtEnd())
                transcript.contentY = maxContentY()
        }
        lastContentY = transcript.contentY
        autoScrolling = false
    }

    // A panel-owned one-shot is destroyed along with the tab Loader.
    Timer {
        id: tailLayout
        objectName: "tailLayout"
        interval: 0
        onTriggered: panel.settle()
    }

    Timer {
        id: copiedTimer
        objectName: "answerCopiedTimer"
        interval: 2000
        repeat: false
        running: false
        onTriggered: panel.copiedMessage = -1
    }

    function scheduleTailLayout() {
        if (!disposed && !autoScrolling)
            tailLayout.start()
    }

    Component.onDestruction: {
        disposed = true
        tailLayout.stop()
        stopCopied()
        clearTip()
    }

    function scrollToLatest() {
        if (holdingEdit && !hasPendingSend)
            editUserScrolled = true
        pendingEditRestore = null
        pendingResetPlace = null
        resetEditedPending = false
        arrive()
        if (transcript.footerItem) {
            if (hasPendingSend)
                transcript.footerItem.layoutPending()
            if (hasQueued)
                transcript.footerItem.layoutQueued()
        }
        needsLayoutPass = true
        jumpToEnd()
        pruneCodeHolds()
        scheduleTailLayout()
    }

    // The number of the last message in the page.
    function lastAsked() {
        let n = 0
        for (let i = 0; i < blockModel.count; ++i)
            n = Math.max(n, blockModel.get(i).answerMsg)
        return n
    }

    // Whether a message of the owner's after number "after" says text, with or
    // without names of files under it.
    function holdsAsked(after, text) {
        const said = new Map()
        for (let i = 0; i < blockModel.count; ++i) {
            const row = blockModel.get(i)
            if (row.role === "user" && row.answerMsg > after)
                said.set(row.answerMsg, (said.get(row.answerMsg) || "") + row.body)
        }
        for (const body of said.values()) {
            if (body === text || body.startsWith(text.length > 0 ? text + "\n📎 " : "📎 "))
                return true
        }
        return false
    }

    // Only the offline smoke fixture checks committed response markers.
    // Lazily collect eligible confirmed user texts newest-to-oldest for arrow recall.
    function recallableUserMessages() {
        const out = []
        const end = Math.max(0, blockModel.count - tailCount)
        let i = end - 1
        while (i >= 0) {
            const last = blockModel.get(i)
            if (lastConv >= 0 && last.conv !== lastConv)
                break
            if (last.role !== "user") {
                --i
                continue
            }
            let head = i
            let edited = last.edited === true
            let unsent = last.unsent === true
            let validKind = last.kind === "text"
            while (head > 0) {
                const prev = blockModel.get(head - 1)
                if (!sameFoldUserMsg(prev, last.conv, last.answerMsg, last.msgId))
                    break
                --head
                if (prev.edited === true)
                    edited = true
                if (prev.unsent === true)
                    unsent = true
                if (prev.kind !== "text")
                    validKind = false
            }
            if (!edited && !unsent && validKind) {
                let full = ""
                for (let k = head; k <= i; ++k)
                    full += blockModel.get(k).body
                const attChars = last.attachmentChars > 0 ? last.attachmentChars : 0
                if (attChars <= full.length) {
                    const own = attChars > 0 ? full.slice(0, full.length - attChars) : full
                    if (own.trim().length > 0)
                        out.push(own)
                }
            }
            i = head - 1
        }
        return out
    }

    function countText(needle) {
        if (!needle)
            return 0
        let total = 0
        for (let i = 0; i < blockModel.count; ++i)
            total += blockModel.get(i).body.split(needle).length - 1
        return total
    }

    function rowViewType(role, kind) {
        return role === "user"
            ? "user"
            : (role === "notice" && kind !== "error"
                ? "notice"
                : (kind === "error"
                    ? "error"
                    : (role === "assistant" && kind === "table"
                        ? "table"
                        : (role === "assistant" && (kind === "code" || kind === "diff")
                            ? "code"
                            : "prose"))))
    }

    // Stitch broker-split (>4096B) continuation chunks of one table for display while
    // keeping blockModel 1-to-1 with broker rows and raw body text untouched.
    function syncTableGroups(fromIdx) {
        const count = blockModel.count
        if (count === 0)
            return
        let start = Math.max(0, Math.min(fromIdx, count - 1))
        while (start > 0) {
            const prev = blockModel.get(start - 1)
            if (prev.role !== "assistant" || prev.kind !== "table")
                break
            start--
        }
        let i = start
        while (i < count) {
            const first = blockModel.get(i)
            if (first.role !== "assistant" || first.kind !== "table") {
                i++
                continue
            }
            let runEnd = i
            while (runEnd + 1 < count) {
                const nxt = blockModel.get(runEnd + 1)
                if (nxt.role !== "assistant" || nxt.kind !== "table"
                        || nxt.conv !== first.conv || nxt.msgId !== first.msgId)
                    break
                runEnd++
            }
            let g = i
            while (g <= runEnd) {
                let gEnd = g
                const headBody = blockModel.get(g).body
                const headStarts = AiTable.startsValidTable(headBody)
                if (headStarts || (g < runEnd && headBody.indexOf("\n") === -1)) {
                    let combined = headBody
                    let totalLen = headBody.length
                    while (gEnd < runEnd) {
                        const nextBody = blockModel.get(gEnd + 1).body
                        if (AiTable.startsValidTable(nextBody))
                            break
                        if (!headStarts && gEnd === g && !AiTable.startsValidTable(combined + nextBody))
                            break
                        totalLen += nextBody.length
                        if (totalLen <= AiTable.MAX_TABLE_CHARS)
                            combined += nextBody
                        gEnd++
                    }
                    if (gEnd > g && totalLen <= AiTable.MAX_TABLE_CHARS) {
                        if (blockModel.get(g).tableText !== combined)
                            blockModel.setProperty(g, "tableText", combined)
                        if (blockModel.get(g).tableMode !== 0)
                            blockModel.setProperty(g, "tableMode", 0)
                        for (let k = g + 1; k <= gEnd; ++k) {
                            if (blockModel.get(k).tableText !== "")
                                blockModel.setProperty(k, "tableText", "")
                            if (blockModel.get(k).tableMode !== 1)
                                blockModel.setProperty(k, "tableMode", 1)
                        }
                        g = gEnd + 1
                        continue
                    }
                    if (gEnd > g) {
                        for (let k = g; k <= gEnd; ++k) {
                            if (blockModel.get(k).tableText !== "")
                                blockModel.setProperty(k, "tableText", "")
                            if (blockModel.get(k).tableMode !== 2)
                                blockModel.setProperty(k, "tableMode", 2)
                        }
                        g = gEnd + 1
                        continue
                    }
                }
                if (blockModel.get(g).tableText !== "")
                    blockModel.setProperty(g, "tableText", "")
                if (blockModel.get(g).tableMode !== 0)
                    blockModel.setProperty(g, "tableMode", 0)
                g++
            }
            i = runEnd + 1
        }
    }

    function putRow(idx, spec) {
        if (idx >= blockModel.count) {
            blockModel.append(spec)
            return
        }
        const cur = blockModel.get(idx)
        for (const k in spec) {
            if (cur[k] !== spec[k])
                blockModel.setProperty(idx, k, spec[k])
        }
    }

    function sameFoldUserMsg(prev, conv, answerMsg, msgId) {
        if (!prev || prev.conv !== conv || prev.role !== "user")
            return false
        return answerMsg > 0
            ? prev.answerMsg === answerMsg
            : (msgId > 0 && prev.msgId === msgId)
    }

    function foldHeadInfo(anchorIdx, conv, answerMsg, msgId) {
        let headIdx = anchorIdx
        for (let j = anchorIdx - 1; j >= 0; --j) {
            const prev = blockModel.get(j)
            if (!sameFoldUserMsg(prev, conv, answerMsg, msgId))
                break
            headIdx = j
        }
        if (headIdx >= anchorIdx)
            return { headIdx: anchorIdx, headNewConv: false, headTopGap: -1 }
        const headRow = blockModel.get(headIdx)
        return {
            headIdx: headIdx,
            headNewConv: headRow.newConv,
            headTopGap: headRow.newConv ? 10 : (headIdx === 0 ? 0 : (headRow.afterActions ? 24 : 12))
        }
    }

    function foldEditedAt(anchorIdx) {
        if (anchorIdx < 0 || anchorIdx >= blockModel.count)
            return
        const anchor = blockModel.get(anchorIdx)
        if (anchor.role !== "user" || anchor.foldAnchor)
            return
        const head = foldHeadInfo(anchorIdx, anchor.conv, anchor.answerMsg, anchor.msgId)
        blockModel.setProperty(anchorIdx, "foldAnchor", true)
        blockModel.setProperty(anchorIdx, "foldGroup", anchorIdx)
        blockModel.setProperty(anchorIdx, "foldHidden", false)
        blockModel.setProperty(anchorIdx, "foldExpanded", false)
        blockModel.setProperty(anchorIdx, "foldHeadNewConv", head.headNewConv)
        blockModel.setProperty(anchorIdx, "foldHeadTopGap", head.headTopGap)
        for (let k = head.headIdx; k < anchorIdx; ++k) {
            blockModel.setProperty(k, "foldGroup", anchorIdx)
            blockModel.setProperty(k, "foldHidden", true)
            blockModel.setProperty(k, "foldExpanded", false)
        }
        // Hide the pair's answer and turn notices up to the next user turn or conversation.
        for (let k = anchorIdx + 1; k < blockModel.count; ++k) {
            const nxt = blockModel.get(k)
            if (nxt.conv !== anchor.conv || (nxt.role !== "assistant" && nxt.role !== "notice"))
                break
            blockModel.setProperty(k, "foldGroup", anchorIdx)
            blockModel.setProperty(k, "foldHidden", true)
            blockModel.setProperty(k, "foldExpanded", false)
        }
    }

    function toggleFold(anchorIdx) {
        if (!desktop || anchorIdx < 0 || anchorIdx >= blockModel.count)
            return
        const anchor = blockModel.get(anchorIdx)
        if (!anchor.foldAnchor)
            return
        const nextExpanded = !anchor.foldExpanded
        if (!nextExpanded)
            clearTip()
        blockModel.setProperty(anchorIdx, "foldExpanded", nextExpanded)
        for (let i = anchorIdx - 1; i >= 0 && blockModel.get(i).foldGroup === anchorIdx; --i)
            blockModel.setProperty(i, "foldExpanded", nextExpanded)
        for (let i = anchorIdx + 1; i < blockModel.count && blockModel.get(i).foldGroup === anchorIdx; ++i)
            blockModel.setProperty(i, "foldExpanded", nextExpanded)
        if (anchorIdx === activeFoldAnchor)
            activeFoldExpanded = nextExpanded
        if (nextExpanded) {
            // Keep the reader at the expanded prompt instead of tail-jumping past it.
            atTail = false
            pendingEditRestore = null
        } else {
            pruneCodeHolds()
        }
    }

    function acceptPage(p, isReplay) {
        const hasPage = p.Next !== undefined
        const more = hasPage ? Boolean(p.More) : incompletePage
        const liveMatch = Boolean(p.State === "streaming" && !more && p.Turn
            && p.Turn.State === "sent" && p.Live && p.Live === p.Chat)
        // Status-only replies must not enter thinking before the page is hydrated,
        // except when this tab's own optimistic send was just taken by the CLI.
        const nextAwait = p.State !== undefined
            ? (hasPage ? liveMatch : (liveMatch && (awaitingWords || (hasPendingSend && pendingTaken))))
            : awaitingWords
        if (hasPage) {
            // Clear stale awaitingWords before rows change so clearing preview/tail
            // or resetting cannot flash thinking and emit a duplicate announcement.
            const keepThinking = thinking && nextAwait
            if (!keepThinking && awaitingWords)
                awaitingWords = false
            applyRows(p, isReplay, keepThinking, liveMatch)
            incompletePage = more
        } else if (p.State === "closed") {
            liveModel = ""
            liveHeaderModel = ""
            awaitedModel = ""
        } else if (p.Model !== undefined) {
            liveModel = p.Model === null ? "" : String(p.Model)
        }
        awaitingWords = nextAwait
    }

    function applyRows(p, isReplay, keepThinking = false, liveMatch = false) {
        const next = parseNext(p.Next)
        if (!next.valid)
            return
        const prevLiveRow = liveHeaderRow
        const prevLiveModel = liveModel
        const prevLiveHeaderModel = liveHeaderModel
        const prevAwaitedModel = awaitedModel
        const replay = Boolean(isReplay) || p.Reset === true
        const resetHold = replay && p.Reset === true && holdingEdit && editedMessage > 0
            ? {
                message: editedMessage,
                saved: editSaved,
                userScrolled: editUserScrolled,
                atTail: atTail,
                place: captureViewportPlace()
            }
            : null
        if (replay)
            clearAll(keepThinking, true)
        if (p.State === "closed") {
            liveModel = ""
            liveHeaderModel = ""
            awaitedModel = ""
        } else if (p.Model !== undefined) {
            liveModel = p.Model === null ? "" : String(p.Model)
        }
        if (resetHold) {
            holdingEdit = true
            editedMessage = resetHold.message
            editSaved = resetHold.saved
            editUserScrolled = resetHold.userScrolled
            atTail = resetHold.atTail
            pendingResetPlace = resetHold.place
            resetEditedPending = true
        }
        let blocks = p.Blocks || []
        let added = next.n - committedCount
        // "connecting" too: a short answer may be done before the next poll.
        const awaits = (p.State === "streaming" || p.State === "connecting") && p.More !== true
        const waiting = heldRows.length > 0 && p.More !== true
        const endLive = p.State !== "streaming" && (liveHeaderRow >= 0 || tailCount > 0)
        if (added < 0 || added > blocks.length || (!added && next.k <= previewOffset && !waiting && !endLive)) {
            if (awaits) {
                awaitedAfter = lastUserId
                if (desktop && liveModel.length > 0)
                    awaitedModel = liveModel
            }
            if (resetHold && p.More !== true && !editedRange()) {
                endEditHold(false)
                atTail = true
                scheduleTailLayout()
            }
            return
        }
        blocks = blocks.slice(blocks.length - added)
        // The rows of a finished answer come in pages. They take the preview's
        // place all at once, so that nothing moves under the reader meanwhile.
        if (added && p.More === true && !p.Delta && !p.Tail
                && (heldRows.length > 0 || (hasPreview && p.State !== "streaming"))) {
            heldRows = heldRows.concat(blocks)
            committedCount = next.n
            previewOffset = 0
            return
        }
        if (heldRows.length > 0) {
            blocks = heldRows.concat(blocks)
            added = blocks.length
            heldRows = []
        }
        let answered = false
        let answeredWith = ""
        let answeredRole = ""
        let answeredFirstRow = -1
        const read = added && hasPreview && !atTail ? previewRead() : -1
        let writeIdx = Math.max(0, blockModel.count - tailCount)
        const firstNew = writeIdx
        let hasTableChange = false
        let tableDirtyFrom = blockModel.count
        if (added) {
            clearPreview()
            previewOffset = 0
            refreshToday()
        }

        for (let i = 0; i < blocks.length; ++i) {
            const b = blocks[i]
            if (!b || typeof b !== "object")
                continue
            const msgId = Number(b.ID) || 0
            const conv = Number(b.Conversation) || 0
            const role = b.Role !== undefined ? String(b.Role) : ""
            const kind = b.Kind !== undefined ? String(b.Kind) : ""
            const body = b.Text !== undefined ? String(b.Text) : ""
            const lang = b.Language !== undefined ? String(b.Language) : ""
            const rawModel = b.Model !== undefined && b.Model !== null ? String(b.Model) : ""
            const status = b.Status !== undefined ? String(b.Status) : ""
            const rawMsg = Number(b.Message)
            const answerMsg = rawMsg > 0 && Number.isFinite(rawMsg) ? Math.floor(rawMsg) : 0
            const rawEnded = Number(b.Ended)
            const ended = rawEnded > 0 && Number.isFinite(rawEnded) ? rawEnded : 0
            const rawMillis = Number(b.Millis)
            const millis = rawMillis > 0 && Number.isFinite(rawMillis) ? rawMillis : 0
            const rawRating = b.Rating !== undefined && b.Rating !== null ? String(b.Rating) : ""
            const rating = rawRating === "up" || rawRating === "down" ? rawRating : ""
            const rawAttChars = Number(b.AttachmentChars)
            const attachmentChars = role === "user" && rawAttChars > 0 && Number.isFinite(rawAttChars)
                ? Math.floor(rawAttChars) : 0
            const styled = role === "assistant"
                && (kind === "text" || kind === "heading" || kind === "list")
                && isSafeStyledHtml(body)
            const rowIndex = writeIdx++
            if (kind === "table" || (rowIndex < blockModel.count && blockModel.get(rowIndex).kind === "table")) {
                hasTableChange = true
                if (rowIndex < tableDirtyFrom)
                    tableDirtyFrom = rowIndex
            }
            const newConv = rowIndex > 0 && conv !== lastConv
            const afterUser = rowIndex > 0 && lastRole === "user"
            const afterActions = rowIndex > 0 && lastShowActions
            const firstInMsg = rowIndex === 0 || newConv || msgId !== lastMsgId || role !== lastRole
            const viewType = rowViewType(role, kind)
            if (firstInMsg) {
                lastMsgFirstIndex = rowIndex
                lastMsgHasText = false
            }
            if (role === "assistant" && (viewType === "prose" || viewType === "code" || viewType === "table") && body.length > 0)
                lastMsgHasText = true
            const showActions = role === "assistant" && (viewType === "prose" || viewType === "code" || viewType === "table")
                && answerMsg > 0 && isFinishedStatus(status) && lastMsgHasText
            const isFoldAnchor = role === "user" && b.Edited === true
            let foldGroup = -1
            let foldHidden = false
            let foldExpanded = false
            let foldHeadNewConv = false
            let foldHeadTopGap = -1
            if (newConv || role === "user") {
                activeFoldAnchor = -1
                activeFoldConv = -1
                activeFoldExpanded = false
            }
            if (isFoldAnchor) {
                const head = foldHeadInfo(rowIndex, conv, answerMsg, msgId)
                foldGroup = rowIndex
                foldHeadNewConv = head.headNewConv
                foldHeadTopGap = head.headTopGap
                for (let k = head.headIdx; k < rowIndex; ++k) {
                    blockModel.setProperty(k, "foldGroup", rowIndex)
                    blockModel.setProperty(k, "foldHidden", true)
                    blockModel.setProperty(k, "foldExpanded", false)
                }
                activeFoldAnchor = rowIndex
                activeFoldConv = conv
                activeFoldExpanded = false
            } else if (activeFoldAnchor >= 0 && conv === activeFoldConv && (role === "assistant" || role === "notice")) {
                foldGroup = activeFoldAnchor
                foldHidden = true
                foldExpanded = activeFoldExpanded
            } else if (activeFoldAnchor >= 0) {
                activeFoldAnchor = -1
                activeFoldConv = -1
                activeFoldExpanded = false
            }
            putRow(rowIndex, {
                msgId: msgId,
                conv: conv,
                role: role,
                kind: kind,
                prevKind: firstInMsg ? "" : lastKind,
                body: body,
                lang: lang,
                answerModel: role === "assistant" && firstInMsg ? rawModel : "",
                status: status,
                styled: styled,
                firstInMsg: firstInMsg,
                newConv: newConv,
                afterUser: afterUser,
                afterActions: afterActions,
                viewType: viewType,
                editable: b.Editable === true && answerMsg > 0,
                edited: b.Edited === true,
                unsent: role === "user" && b.Unsent === true,
                attachmentChars: attachmentChars,
                answerMsg: answerMsg,
                ended: ended,
                millis: millis,
                rating: rating,
                showActions: showActions,
                tableText: "",
                tableMode: 0,
                foldAnchor: isFoldAnchor,
                foldGroup: foldGroup,
                foldHidden: foldHidden,
                foldExpanded: foldExpanded,
                foldHeadNewConv: foldHeadNewConv,
                foldHeadTopGap: foldHeadTopGap
            })
            // Numbering starts over on reset. Only the final block carries the mark.
            if (role === "user" && b.Edits > 0) {
                for (let j = rowIndex - 1; j >= 0; --j) {
                    const old = blockModel.get(j)
                    if (old.conv !== conv)
                        break
                    if (old.role === "user" && old.answerMsg === b.Edits) {
                        if (!old.edited)
                            blockModel.setProperty(j, "edited", true)
                        foldEditedAt(j)
                        break
                    }
                }
            }
            if (role === "user")
                lastUserId = msgId
            // A refusal without words is a notice, not a row of the answer.
            const ends = status === "refused" || role === "assistant" && (status === "done" || status === "limit")
            if (ends && awaitedAfter >= 0 && msgId > awaitedAfter) {
                awaitedAfter = -1
                answered = true
                answeredWith = status
                answeredRole = role
                answeredFirstRow = lastMsgFirstIndex
            }
            // Only the last answer: nothing said after it, in this conversation.
            if (newConv || role === "user" || role === "assistant")
                continueRow = -1
            if (showActions && status === "limit")
                continueRow = rowIndex
            if (role === "notice" && kind === "error") {
                errorNoticeRow = rowIndex
                lastErrorNotice = body
                // Not the ones that were there when the conversation was read.
                const awaited = body === awaitedNotice
                if ((caughtUp || awaited) && isShown) {
                    if (awaited)
                        awaitedNotice = ""
                    say(body, Accessible.Assertive)
                } else if (awaited) {
                    awaitedHere = true
                }
            } else if (role === "user" || role === "assistant") {
                errorNoticeRow = -1
                lastErrorNotice = ""
            }
            // The broker marks Status on the answer's last block, which may arrive in a later poll.
            if (!firstInMsg && lastMsgFirstIndex >= 0 && lastMsgFirstIndex < rowIndex
                    && status.length > 0 && blockModel.get(lastMsgFirstIndex).status !== status) {
                blockModel.setProperty(lastMsgFirstIndex, "status", status)
            }
            // lastShowActions, not the model: a read for every row is too slow.
            if (!firstInMsg && lastRowIndex === rowIndex - 1 && lastRowIndex >= 0 && lastShowActions) {
                blockModel.setProperty(lastRowIndex, "showActions", false)
            }
            lastMsgId = msgId
            lastConv = conv
            lastRole = role
            lastKind = kind
            lastShowActions = showActions
            lastRowIndex = rowIndex
        }

        const committedEnd = writeIdx
        committedCount = next.n
        let tailUpdated = false
        if (p.State === "streaming" && p.Tail && next.k > previewOffset) {
            clearPreview()
            const availTail = Math.max(0, blockModel.count - committedEnd)
            const keep = Math.min(availTail, Math.max(0, Number(p.Tail.Keep) || 0))
            const appendStr = p.Tail.Append !== undefined && p.Tail.Append !== null ? String(p.Tail.Append) : ""
            if (appendStr.length > 0 && keep > 0) {
                const target = committedEnd + keep - 1
                const curRow = blockModel.get(target)
                const nextBody = curRow.body + appendStr
                blockModel.setProperty(target, "body", nextBody)
                if (curRow.kind === "table") {
                    hasTableChange = true
                    if (target < tableDirtyFrom)
                        tableDirtyFrom = target
                }
                const nextStyled = curRow.role === "assistant"
                    && (curRow.kind === "text" || curRow.kind === "heading" || curRow.kind === "list")
                    && isSafeStyledHtml(nextBody)
                if (curRow.styled !== nextStyled)
                    blockModel.setProperty(target, "styled", nextStyled)
            }
            const tailBlocks = Array.isArray(p.Tail.Blocks) ? p.Tail.Blocks : []
            let tIdx = committedEnd + keep
            let pConv = -1, pRole = "", pKind = "", pMsgId = -1, pActions = false
            if (tIdx > 0) {
                const prevRow = blockModel.get(tIdx - 1)
                pConv = prevRow.conv
                pRole = prevRow.role
                pKind = prevRow.kind
                pMsgId = prevRow.msgId
                pActions = prevRow.showActions
            }
            for (let j = 0; j < tailBlocks.length; ++j) {
                const tb = tailBlocks[j]
                if (!tb || typeof tb !== "object")
                    continue
                const msgId = Number(tb.ID) || 0
                const conv = Number(tb.Conversation) || 0
                const role = tb.Role !== undefined ? String(tb.Role) : ""
                const kind = tb.Kind !== undefined ? String(tb.Kind) : ""
                const body = tb.Text !== undefined ? String(tb.Text) : ""
                const lang = tb.Language !== undefined ? String(tb.Language) : ""
                const rawModel = tb.Model !== undefined && tb.Model !== null ? String(tb.Model) : ""
                const styled = role === "assistant"
                    && (kind === "text" || kind === "heading" || kind === "list")
                    && isSafeStyledHtml(body)
                const rowIndex = tIdx++
                if (kind === "table" || (rowIndex < blockModel.count && blockModel.get(rowIndex).kind === "table")) {
                    hasTableChange = true
                    if (rowIndex < tableDirtyFrom)
                        tableDirtyFrom = rowIndex
                }
                const newConv = rowIndex > 0 && conv !== pConv
                const afterUser = rowIndex > 0 && pRole === "user"
                const afterActions = rowIndex > 0 && pActions
                const firstInMsg = rowIndex === 0 || newConv || msgId !== pMsgId || role !== pRole
                putRow(rowIndex, {
                    msgId: msgId,
                    conv: conv,
                    role: role,
                    kind: kind,
                    prevKind: firstInMsg ? "" : pKind,
                    body: body,
                    lang: lang,
                    answerModel: role === "assistant" && firstInMsg ? rawModel : "",
                    status: "",
                    styled: styled,
                    firstInMsg: firstInMsg,
                    newConv: newConv,
                    afterUser: afterUser,
                    afterActions: afterActions,
                    viewType: rowViewType(role, kind),
                    editable: false,
                    edited: false,
                    unsent: false,
                    attachmentChars: 0,
                    answerMsg: 0,
                    ended: 0,
                    millis: 0,
                    rating: "",
                    showActions: false,
                    tableText: "",
                    tableMode: 0,
                    foldAnchor: false,
                    foldGroup: -1,
                    foldHidden: false,
                    foldExpanded: false,
                    foldHeadNewConv: false,
                    foldHeadTopGap: -1
                })
                pConv = conv
                pRole = role
                pKind = kind
                pMsgId = msgId
                pActions = false
            }
            while (blockModel.count > tIdx) {
                const remIdx = blockModel.count - 1
                if (blockModel.get(remIdx).kind === "table") {
                    hasTableChange = true
                    if (Math.max(0, tIdx - 1) < tableDirtyFrom)
                        tableDirtyFrom = Math.max(0, tIdx - 1)
                }
                blockModel.remove(remIdx)
            }
            tailCount = tIdx - committedEnd
            tailUpdated = true
        } else if (p.State !== "streaming" || (added > 0 && p.More !== true)) {
            while (blockModel.count > committedEnd) {
                const remIdx = blockModel.count - 1
                if (blockModel.get(remIdx).kind === "table") {
                    hasTableChange = true
                    if (Math.max(0, committedEnd - 1) < tableDirtyFrom)
                        tableDirtyFrom = Math.max(0, committedEnd - 1)
                }
                blockModel.remove(remIdx)
            }
            tailCount = 0
        } else {
            tailCount = Math.max(0, blockModel.count - committedEnd)
        }

        if (hasTableChange)
            syncTableGroups(tableDirtyFrom)

        if (p.State === "streaming" && !p.Tail && p.Delta && next.k > previewOffset)
            appendPreview(p.Delta)
        previewOffset = next.k

        const liveCommitted = committedEnd > 0
            && blockModel.get(committedEnd - 1).answerMsg === 0
            && blockModel.get(committedEnd - 1).status === ""
        if (p.State === "streaming" && !hasPreview && blockModel.count > 0
                && blockModel.get(blockModel.count - 1).role === "assistant"
                && (tailCount > 0 || (liveCommitted && (p.More === true || (liveMatch && !hasPendingSend))))) {
            const sameAsCommitted = lastRole === "assistant" && lastMsgFirstIndex >= 0
                && committedEnd > 0
                && blockModel.get(committedEnd - 1).msgId === blockModel.get(blockModel.count - 1).msgId
            liveHeaderRow = sameAsCommitted ? lastMsgFirstIndex : committedEnd
            if (desktop) {
                const liveRow = blockModel.get(liveHeaderRow)
                liveHeaderModel = liveRow.answerModel.length > 0 ? liveRow.answerModel : liveModel
            } else {
                liveHeaderModel = ""
            }
        } else {
            liveHeaderRow = -1
            liveHeaderModel = ""
        }
        // Preserve the confirmed live model if the first committed row omitted Model.
        const finishLiveModel = prevLiveHeaderModel.length > 0 ? prevLiveHeaderModel : prevLiveModel
        if (!replay && desktop && prevLiveRow >= 0 && liveHeaderRow < 0
                && prevLiveRow < firstNew && prevLiveRow < committedEnd
                && prevLiveRow < blockModel.count && finishLiveModel.length > 0) {
            const prevRow = blockModel.get(prevLiveRow)
            if (prevRow.role === "assistant" && prevRow.firstInMsg && prevRow.answerModel.length === 0)
                blockModel.setProperty(prevLiveRow, "answerModel", finishLiveModel)
        }

        if (added || tailUpdated)
            needsLayoutPass = true
        if (read >= 0)
            showRead(firstNew, read, blocks)
        // After the blocks: the answers of earlier turns are not the awaited one.
        if (awaits) {
            awaitedAfter = lastUserId
            if (desktop && liveModel.length > 0)
                awaitedModel = liveModel
        } else if (p.More !== true) {
            awaitedModel = ""
        }
        if (p.More !== true)
            caughtUp = true
        if (answered && isShown) {
            let answeredModel = ""
            if (answeredRole === "assistant" && answeredFirstRow >= 0 && answeredFirstRow < blockModel.count)
                answeredModel = blockModel.get(answeredFirstRow).answerModel
            else if (answeredRole === "notice" && desktop)
                answeredModel = prevAwaitedModel || prevLiveHeaderModel || prevLiveModel || liveModel
            say(answeredWith === "limit" ? "Câu trả lời quá dài nên đã dừng."
                : answeredWith === "refused" ? headerStatusText(answeredWith, answeredModel)
                : (isClaudeAnswerModel(answeredModel) ? "Claude đã trả lời xong" : "Gemini đã trả lời xong"),
                Accessible.Polite)
        }
        if (holdingEdit && p.More !== true && !editedRange()) {
            // Reset dropped the edited message from the page: end the hold cleanly.
            endEditHold(false)
            atTail = true
            needsLayoutPass = true
        }
        hasNewMessages = !followTail
        scheduleTailLayout()
    }

    Item {
        id: emptyBox
        width: panel.columnWidth
        y: panel.showTopNotice && transcript.headerItem ? transcript.headerItem.naturalHeight : 0
        height: Math.max(0, panel.height - y)
        clip: true
        visible: panel.height > 0 && panel.isEmptyState
        // Over the transcript, which would take the presses on the button.
        z: 1

        Column {
            id: emptyCol
            x: 0
            y: Math.max(0, Math.round((parent.height - height) / 2))
            width: parent.width
            spacing: panel.theme.gap

            Text {
                id: emptyTitle
                objectName: "aiEmptyTitle"
                visible: panel.placeholderTitle.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(Math.ceil(implicitWidth), parent.width)
                horizontalAlignment: Text.AlignHCenter
                text: panel.placeholderTitle
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.family: panel.theme.sansFamily
                font.pixelSize: panel.theme.titleSize
                font.weight: Font.DemiBold
                lineHeightMode: Text.FixedHeight
                lineHeight: panel.theme.titleLine
                color: panel.theme.text
            }

            Text {
                id: emptyText
                objectName: "aiEmptyText"
                // Keep the title and actions when the explanation would clip.
                visible: panel.placeholderText.length > 0 && emptyBox.height >= panel.emptyHeight
                anchors.horizontalCenter: parent.horizontalCenter
                width: Math.min(Math.ceil(implicitWidth), parent.width)
                horizontalAlignment: Text.AlignHCenter
                text: panel.placeholderText
                textFormat: Text.PlainText
                wrapMode: Text.Wrap
                font.family: panel.theme.sansFamily
                font.pixelSize: panel.theme.bodySize
                font.weight: Font.Normal
                lineHeightMode: Text.FixedHeight
                lineHeight: panel.theme.bodyLine
                color: panel.theme.secondary
            }

            Grid {
                id: emptyButtons
                visible: panel.placeholderAction !== null
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: panel.theme.gap
                readonly property bool stacked: !!emptyOther.entry
                    && emptyAction.implicitWidth + spacing + emptyOther.implicitWidth > panel.columnWidth
                readonly property real neededHeight: emptyAction.implicitHeight
                    + (stacked ? spacing + emptyOther.implicitHeight : 0)
                columns: emptyOther.entry && !stacked ? 2 : 1
                horizontalItemAlignment: Grid.AlignHCenter

                AiAction {
                    id: emptyAction
                    objectName: "aiEmptyAction"
                    visible: panel.placeholderAction !== null
                    theme: panel.theme
                    text: panel.placeholderAction ? panel.placeholderAction.text : ""
                    enabled: panel.placeholderAction !== null && panel.placeholderAction.enabled
                    ink: enabled ? panel.theme.accent : panel.theme.disabled
                    onClicked: panel.placeholderAction.run(emptyAction)
                }

                AiAction {
                    id: emptyOther
                    readonly property var entry: panel.placeholderAction && panel.placeholderAction.other || null
                    objectName: "aiEmptyOther"
                    visible: entry !== null
                    theme: panel.theme
                    text: entry ? entry.text : ""
                    enabled: emptyAction.enabled
                    ink: enabled ? panel.theme.secondary : panel.theme.disabled
                    onClicked: entry.run(emptyOther)
                }
            }
        }
    }

    C.Control {
        id: transcriptHost
        objectName: "transcriptFocus"
        anchors.fill: parent
        anchors.leftMargin: -panel.theme.gap
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 0
        rightPadding: 0
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: true
        background: null

        Keys.onPressed: event => {
            if (!panel.handleTranscriptTab(event))
                panel.handleScrollKey(event)
        }
        onActiveFocusChanged: {
            if (activeFocus && focusReason === Qt.BacktabFocusReason && !panel.skipBackRedirect) {
                const buttons = panel.tabButtonsInView()
                if (buttons.length > 0)
                    buttons[buttons.length - 1].forceActiveFocus(Qt.BacktabFocusReason)
            }
        }

        contentItem: ListView {
            id: transcript
            objectName: "transcript"
            activeFocusOnTab: false
            // Up and Down scroll a step (handleScrollKey), not to another row.
            keyNavigationEnabled: false
            clip: true
            cacheBuffer: 64
            topMargin: 0
            bottomMargin: 0
            boundsBehavior: Flickable.StopAtBounds
            model: blockModel

            TapHandler {
                onTapped: {
                    if (transcriptHost.activeFocus)
                        transcriptHost.focusReason = Qt.MouseFocusReason
                    else
                        transcriptHost.forceActiveFocus(Qt.MouseFocusReason)
                }
            }

            onContentYChanged: {
                panel.contentMoved()
                panel.updateTipGeometry()
            }
            onContentHeightChanged: {
                panel.scheduleTailLayout()
                panel.updateTipGeometry()
            }
            onHeightChanged: {
                if (panel.holdingEdit && !panel.hasPendingSend && !panel.autoScrolling) {
                    panel.keepEditedVisible()
                    panel.updateTipGeometry()
                    return
                }
                if (panel.pendingEditRestore && !panel.autoScrolling) {
                    panel.applyEditRestore()
                    panel.updateTipGeometry()
                    return
                }
                if (panel.hasPendingSend && panel.followTail && !panel.autoScrolling)
                    panel.jumpToEnd()
                panel.scheduleTailLayout()
                panel.updateTipGeometry()
            }
            onMovementEnded: panel.scheduleTailLayout()

            header: Item {
                id: transcriptHeader
                width: transcript.width
                readonly property real naturalHeight: panel.notice.length > 0 ? topNoticeRow.implicitHeight + 12 : 0
                readonly property real innerHeight: panel.showTopNotice ? naturalHeight : 0
                height: innerHeight
                implicitHeight: innerHeight
                visible: panel.showTopNotice

                Item {
                    id: topNoticeRow
                    objectName: "aiTopNotice"
                    x: panel.theme.gap
                    y: 0
                    width: panel.columnWidth
                    implicitHeight: Math.max(24, topNoticeText.implicitHeight + 6)
                    height: implicitHeight

                    AiGlyph {
                        objectName: "aiTopNoticeIcon"
                        x: 0
                        y: Math.round((topNoticeRow.height - height) / 2)
                        width: panel.theme.icon
                        name: "info"
                        color: panel.theme.secondary
                    }

                    Text {
                        id: topNoticeText
                        objectName: "aiTopNoticeText"
                        x: panel.theme.icon + 8
                        y: Math.round((topNoticeRow.height - height) / 2)
                        width: Math.min(Math.ceil(implicitWidth), Math.max(0, topNoticeRow.width - x))
                        text: panel.notice
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.family: panel.theme.sansFamily
                        font.pixelSize: panel.theme.metaSize
                        font.weight: Font.Normal
                        lineHeightMode: Text.FixedHeight
                        lineHeight: panel.theme.metaLine
                        color: panel.theme.secondary
                    }
                }
            }

            delegate: DelegateChooser {
                role: "viewType"

                DelegateChoice {
                    roleValue: "user"
                    Item {
                        id: uRow
                        width: ListView.view ? ListView.view.width : 0
                        readonly property bool isFoldAnchor: panel.desktop && Boolean(model && model.foldAnchor)
                        readonly property bool isFoldExpanded: Boolean(model && model.foldExpanded)
                        readonly property bool foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                        readonly property bool effNewConv: isFoldAnchor && !isFoldExpanded && model.foldHeadTopGap >= 0
                            ? Boolean(model.foldHeadNewConv)
                            : Boolean(model && model.newConv)
                        readonly property real topGap: isFoldAnchor && !isFoldExpanded && model.foldHeadTopGap >= 0
                            ? model.foldHeadTopGap
                            : (model.newConv ? 10 : (index === 0 ? 0 : (model.afterActions ? 24 : 12)))
                        readonly property real contentW: Math.max(0, width - panel.theme.gap - panel.theme.gutter)
                        readonly property real maxBubbleW: Math.floor(contentW * panel.theme.limit)
                        visible: !foldHidden
                        implicitHeight: foldHidden ? 0 : (uCol.implicitHeight + topGap)
                        readonly property int rowModelIndex: index
                        readonly property Item editButton: foldHidden ? null : pencil.item
                        readonly property Item foldButton: isFoldAnchor ? foldToggle : null
                        readonly property Item bubbleItem: userBubbleRect

                        HoverHandler { id: overMessage }

                        Loader {
                            id: pencil
                            active: !uRow.foldHidden && panel.canEdit && model.editable === true && model.conv === panel.lastConv
                            x: uCol.x + userBubbleRect.x - panel.theme.unit - width
                            y: uCol.y + userBubbleRect.y + Math.round((userBubbleRect.height - height) / 2)
                            width: panel.theme.target
                            height: width
                            sourceComponent: T.AbstractButton {
                                id: edit
                                objectName: "editMessage"
                                visible: overMessage.hovered || (foldToggle.visible && foldToggle.hovered) || activeFocus
                                hoverEnabled: true
                                focusPolicy: Qt.StrongFocus
                                activeFocusOnTab: false
                                Accessible.role: Accessible.Button
                                Accessible.name: "Sửa tin"
                                onClicked: {
                                    panel.clearTip()
                                    panel.editRequested(model.answerMsg)
                                }
                                Keys.onReturnPressed: event => {
                                    if (!event.isAutoRepeat) {
                                        event.accepted = true
                                        clicked()
                                    }
                                }
                                Keys.onEnterPressed: event => {
                                    if (!event.isAutoRepeat) {
                                        event.accepted = true
                                        clicked()
                                    }
                                }
                                Keys.onSpacePressed: event => {
                                    event.accepted = event.isAutoRepeat
                                }

                                function syncTip() {
                                    panel.handleTipChanged(uRow, edit, "Sửa tin", visible && (hovered || visualFocus), !visualFocus)
                                }
                                onHoveredChanged: syncTip()
                                onVisibleChanged: syncTip()
                                onVisualFocusChanged: {
                                    if (visualFocus)
                                        panel.ensureItemVisible(edit)
                                    syncTip()
                                }
                                Component.onDestruction: if (panel.tipBtn === edit) panel.clearTip()
                                background: Rectangle {
                                    radius: panel.theme.button
                                    color: edit.hovered || edit.visualFocus || edit.down ? panel.theme.hover : "transparent"
                                    border.width: edit.visualFocus ? panel.theme.focus : 0
                                    border.color: panel.theme.accent
                                }
                                contentItem: Item {
                                    AiGlyph {
                                        anchors.centerIn: parent
                                        width: panel.theme.icon
                                        name: "pencil"
                                        color: panel.theme.secondary
                                    }
                                }
                            }
                        }

                        Column {
                            id: uCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: panel.theme.gap
                            anchors.rightMargin: panel.theme.gutter
                            anchors.top: parent.top
                            anchors.topMargin: uRow.topGap
                            spacing: 4

                            Rectangle {
                                visible: uRow.effNewConv
                                width: parent.width
                                height: panel.theme.line
                                color: panel.theme.hairline
                            }

                            Rectangle {
                                id: userBubbleRect
                                objectName: "userBubble"
                                anchors.right: parent.right
                                readonly property bool showBody: !uRow.isFoldAnchor || uRow.isFoldExpanded
                                readonly property bool showToggle: uRow.isFoldAnchor
                                readonly property real bodyW: showBody ? Math.ceil(userText.implicitWidth) : 0
                                readonly property real toggleW: showToggle ? Math.ceil(foldToggle.implicitWidth) : 0
                                width: Math.min(uRow.maxBubbleW, Math.max(bodyW, toggleW) + 24)
                                height: showBody
                                    ? (Math.ceil(userText.implicitHeight) + 16 + (showToggle ? (4 + foldToggle.implicitHeight) : 0))
                                    : (foldToggle.implicitHeight + 12)
                                radius: panel.theme.round
                                color: panel.theme.bubble
                                border.width: 0

                                Rectangle {
                                    objectName: "userCornerPatch"
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    readonly property real effR: Math.min(parent.radius, parent.width / 2, parent.height / 2)
                                    width: Math.min(effR + 4, Math.max(0, parent.width - effR))
                                    height: Math.min(effR + 4, Math.max(0, parent.height - effR))
                                    radius: panel.theme.corner
                                    color: parent.color
                                }

                                Text {
                                    id: userText
                                    objectName: "blockText"
                                    visible: userBubbleRect.showBody
                                    x: 12
                                    y: 8
                                    width: Math.max(0, userBubbleRect.width - 24)
                                    text: model.body
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    font.family: panel.theme.sansFamily
                                    font.pixelSize: panel.theme.bodySize
                                    font.weight: Font.Normal
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: panel.theme.bodyLine
                                    color: panel.theme.text
                                }

                                T.AbstractButton {
                                    id: foldToggle
                                    objectName: "editFoldToggle"
                                    visible: userBubbleRect.showToggle
                                    x: 12
                                    y: userBubbleRect.showBody ? (userText.y + Math.ceil(userText.implicitHeight) + 4) : 6
                                    implicitWidth: Math.min(Math.max(0, uRow.maxBubbleW - 24), Math.ceil(foldLabel.implicitWidth) + 8)
                                    implicitHeight: Math.max(20, Math.ceil(foldLabel.implicitHeight) + 4)
                                    leftPadding: 4
                                    rightPadding: 4
                                    topPadding: 0
                                    bottomPadding: 0
                                    hoverEnabled: true
                                    focusPolicy: Qt.StrongFocus
                                    activeFocusOnTab: false
                                    text: uRow.isFoldExpanded ? "Thu gọn" : "Xem bản cũ"
                                    Accessible.role: Accessible.Button
                                    Accessible.name: foldToggle.text
                                    onClicked: panel.toggleFold(uRow.rowModelIndex)
                                    onVisualFocusChanged: if (visualFocus) panel.ensureItemVisible(foldToggle)
                                    PointHandler {
                                        onActiveChanged: if (active) foldToggle.focusReason = Qt.MouseFocusReason
                                    }
                                    Keys.onReturnPressed: event => {
                                        if (!event.isAutoRepeat) {
                                            event.accepted = true
                                            clicked()
                                        }
                                    }
                                    Keys.onEnterPressed: event => {
                                        if (!event.isAutoRepeat) {
                                            event.accepted = true
                                            clicked()
                                        }
                                    }
                                    Keys.onSpacePressed: event => {
                                        if (!event.isAutoRepeat)
                                            clicked()
                                        event.accepted = true
                                    }
                                    background: Rectangle {
                                        radius: panel.theme.button
                                        color: foldToggle.hovered || foldToggle.down ? panel.theme.hover : "transparent"
                                        border.width: foldToggle.visualFocus ? panel.theme.focus : 0
                                        border.color: panel.theme.accent
                                    }
                                    contentItem: Text {
                                        id: foldLabel
                                        text: foldToggle.text
                                        textFormat: Text.PlainText
                                        elide: Text.ElideRight
                                        font.family: panel.theme.sansFamily
                                        font.pixelSize: panel.theme.metaSize
                                        font.weight: Font.Medium
                                        lineHeightMode: Text.FixedHeight
                                        lineHeight: panel.theme.metaLine
                                        color: panel.theme.accent
                                        horizontalAlignment: Text.AlignHCenter
                                        verticalAlignment: Text.AlignVCenter
                                    }
                                }
                            }

                            Text {
                                objectName: "editedMark"
                                visible: model.edited
                                anchors.right: parent.right
                                text: "Đã sửa"
                                textFormat: Text.PlainText
                                font.family: panel.theme.sansFamily
                                font.pixelSize: panel.theme.metaSize
                                lineHeightMode: Text.FixedHeight
                                lineHeight: panel.theme.editedLine
                                color: panel.theme.secondary
                            }
                        }
                    }
                }

                DelegateChoice {
                    roleValue: "notice"
                    NoticeRow {
                        width: ListView.view ? ListView.view.width : 0
                        noticeText: model.body
                        newConv: model.newConv
                        firstInMsg: model.firstInMsg
                        afterUser: model.afterUser
                        rowIndex: index
                        foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                    }
                }

                DelegateChoice {
                    roleValue: "error"
                    Item {
                        id: eRow
                        width: ListView.view ? ListView.view.width : 0
                        readonly property real topGap: model.newConv ? 10 : (model.afterUser ? 12 : (index === 0 ? 0 : (model.firstInMsg ? 12 : 8)))
                        readonly property bool isAssistant: model.role === "assistant"
                        readonly property string headerModelId: isAssistant && Boolean(model && model.firstInMsg)
                            ? (model.answerModel || "") : ""
                        readonly property string headerStatus: isAssistant && Boolean(model && model.firstInMsg)
                            ? panel.headerStatusText(model.status, eRow.headerModelId) : ""
                        readonly property bool docked: index === panel.dockedNoticeRow
                        readonly property bool foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                            && !(index === panel.errorNoticeRow && panel.noticeActions.length > 0)
                        visible: !docked && !foldHidden
                        implicitHeight: (docked || foldHidden) ? 0 : eCol.implicitHeight + topGap
                        readonly property int rowModelIndex: index
                        readonly property Item copyCodeBtn: null
                        readonly property Item answerActionsItem: null
                        readonly property Item noticeStrip: eStrip

                        Column {
                            id: eCol
                            anchors.left: parent.left
                            anchors.right: parent.right
                            anchors.leftMargin: panel.theme.gap
                            anchors.rightMargin: panel.theme.gutter
                            anchors.top: parent.top
                            anchors.topMargin: eRow.topGap
                            spacing: 4

                            Rectangle {
                                visible: model.newConv
                                width: parent.width
                                height: panel.theme.line
                                color: panel.theme.hairline
                            }

                            Loader {
                                active: model.firstInMsg && eRow.isAssistant
                                visible: active
                                width: active ? parent.width : 0
                                sourceComponent: AssistantHeader {
                                    modelId: eRow.headerModelId
                                    statusText: eRow.headerStatus
                                }
                            }

                            Text {
                                visible: model.firstInMsg && !eRow.isAssistant && model.role !== "notice"
                                text: model.role
                                textFormat: Text.PlainText
                                font.family: panel.theme.sansFamily
                                font.pixelSize: panel.theme.bodySize
                                font.weight: Font.DemiBold
                                lineHeightMode: Text.FixedHeight
                                lineHeight: 20
                                color: panel.theme.secondary
                            }

                            AiStrip {
                                id: eStrip
                                width: parent.width
                                theme: panel.theme
                                kind: "error"
                                text: model.body
                                textObjectName: "blockText"
                                tabStop: false
                                announces: false
                                actions: eRow.rowModelIndex === panel.errorNoticeRow ? panel.noticeActions : []
                                onActionFocused: button => panel.ensureItemVisible(button)
                            }
                        }
                    }
                }

                DelegateChoice {
                    roleValue: "prose"
                    Item {
                        id: pRow
                        width: ListView.view ? ListView.view.width : 0
                        readonly property bool isAssistant: model.role === "assistant"
                        readonly property bool isList: isAssistant && model.kind === "list"
                        readonly property bool isHeading: isAssistant && model.kind === "heading"
                        readonly property bool isLiveHeader: isAssistant && Boolean(model && model.firstInMsg) && index === panel.liveHeaderRow
                        readonly property string headerModelId: isAssistant && Boolean(model && model.firstInMsg)
                            ? ((model.answerModel && model.answerModel.length > 0)
                                ? model.answerModel : (isLiveHeader && panel.desktop ? (panel.liveHeaderModel || panel.liveModel) : ""))
                            : ""
                        readonly property string headerStatus: isAssistant && Boolean(model && model.firstInMsg)
                            ? (isLiveHeader ? "Đang trả lời…" : panel.headerStatusText(model.status, pRow.headerModelId)) : ""
                        readonly property int rowModelIndex: index
                        readonly property Item copyCodeBtn: null
                        readonly property Item answerActionsItem: pActionsLoader.item
                        readonly property real topGap: model.newConv ? 10
                            : (model.afterUser ? 12
                            : (index === 0 ? 0
                            : (model.firstInMsg ? 12
                            : (isList && model.prevKind === "list" ? 0
                            : (isList || model.prevKind === "code" || model.prevKind === "diff" || model.prevKind === "table" ? 8 : 3)))))
                        readonly property bool foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                        visible: !foldHidden
                        implicitHeight: foldHidden ? 0 : (pBody.y + pBody.implicitHeight + (pActionsLoader.active ? panel.theme.unit + pActionsLoader.height : 0))

                        Rectangle {
                            id: pDivider
                            visible: model.newConv
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: pRow.topGap
                            height: panel.theme.line
                            color: panel.theme.hairline
                        }

                        readonly property real contentTop: pRow.topGap + (model.newConv ? panel.theme.line + 4 : 0)

                        Loader {
                            active: model.firstInMsg && pRow.isAssistant
                            visible: active
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: pRow.contentTop
                            sourceComponent: AssistantHeader {
                                modelId: pRow.headerModelId
                                statusText: pRow.headerStatus
                                live: pRow.isLiveHeader
                            }
                        }

                        Text {
                            visible: model.firstInMsg && !pRow.isAssistant
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: pRow.contentTop
                            text: model.role
                            textFormat: Text.PlainText
                            font.family: panel.theme.sansFamily
                            font.pixelSize: panel.theme.bodySize
                            font.weight: Font.DemiBold
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 20
                            color: panel.theme.secondary
                        }

                        Item {
                            id: pBody
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: pRow.contentTop + (model.firstInMsg ? 24 : 0)
                            implicitHeight: proseText.implicitHeight

                            Text {
                                visible: pRow.isList
                                x: 6
                                y: 0
                                width: 14
                                text: "•"
                                textFormat: Text.PlainText
                                horizontalAlignment: Text.AlignHCenter
                                font.family: panel.theme.sansFamily
                                font.pixelSize: panel.theme.bodySize
                                font.weight: Font.DemiBold
                                lineHeightMode: Text.FixedHeight
                                lineHeight: panel.theme.bodyLine
                                color: panel.theme.accent
                            }

                            Text {
                                id: proseText
                                objectName: "blockText"
                                readonly property bool linkEligible: pRow.isAssistant && model.styled
                                    && (model.kind === "text" || model.kind === "heading" || model.kind === "list")
                                readonly property var linkView: linkEligible ? AiLinks.formatStyledLinks(model.body) : null
                                readonly property bool hasLinks: linkView !== null && linkView.links.length > 0
                                anchors.left: parent.left
                                anchors.leftMargin: pRow.isList ? 20 : 0
                                anchors.right: parent.right
                                text: hasLinks ? linkView.text : model.body
                                textFormat: model.styled ? Text.StyledText : Text.PlainText
                                linkColor: panel.theme.accent
                                wrapMode: Text.Wrap
                                font.family: panel.theme.sansFamily
                                font.pixelSize: panel.theme.bodySize
                                font.weight: pRow.isHeading ? Font.DemiBold : Font.Normal
                                lineHeightMode: Text.FixedHeight
                                lineHeight: panel.theme.bodyLine
                                color: panel.theme.text
                                onLinkActivated: link => {
                                    if (proseText.hasLinks)
                                        panel.openLinkTarget(link, proseText.linkView.links)
                                }

                                // Hover-only cursor hint so scrolling and flicking keep all mouse events.
                                HoverHandler {
                                    objectName: "linkHover"
                                    enabled: proseText.hasLinks
                                    cursorShape: proseText.hoveredLink.length > 0 ? Qt.PointingHandCursor : Qt.ArrowCursor
                                }
                            }
                        }

                        Loader {
                            id: pActionsLoader
                            objectName: "answerActionsLoader"
                            active: Boolean(model && model.showActions)
                            visible: active
                            x: 0
                            y: pBody.y + pBody.implicitHeight + panel.theme.unit
                            width: active ? Math.max(0, pRow.width - panel.theme.gutter) : 0
                            height: active && item ? item.implicitHeight : 0
                            sourceComponent: AiAnswerActions {
                                theme: panel.theme
                                message: model.answerMsg
                                ended: model.ended
                                millis: model.millis
                                rating: model.rating
                                ratingPending: panel.isRatingPending(model.answerMsg)
                                copied: panel.copiedMessage === model.answerMsg
                                todayKey: panel.todayKey
                                cut: model.status === "limit"
                                continuable: panel.canContinue && panel.continueRow === pRow.rowModelIndex
                                continueReady: panel.continueReady
                                onContinueClicked: panel.continueRequested()
                                onCopyClicked: msg => panel.requestCopy(msg)
                                onRateClicked: (msg, val) => panel.requestRate(msg, val)
                                onTipChanged: (btn, text, shown, byPointer) => panel.handleTipChanged(pRow, btn, text, shown, byPointer)
                                onFocusEntered: item => panel.ensureItemVisible(item)
                            }
                        }
                    }
                }

                DelegateChoice {
                    roleValue: "code"
                    Item {
                        id: cRow
                        width: ListView.view ? ListView.view.width : 0
                        readonly property bool isLiveHeader: Boolean(model && model.firstInMsg) && index === panel.liveHeaderRow
                        readonly property string headerModelId: Boolean(model && model.firstInMsg)
                            ? ((model.answerModel && model.answerModel.length > 0)
                                ? model.answerModel : (isLiveHeader && panel.desktop ? (panel.liveHeaderModel || panel.liveModel) : ""))
                            : ""
                        readonly property string headerStatus: Boolean(model && model.firstInMsg)
                            ? (isLiveHeader ? "Đang trả lời…" : panel.headerStatusText(model.status, cRow.headerModelId)) : ""
                        readonly property int rowModelIndex: index
                        readonly property Item copyCodeBtn: copyBtnLoader.item
                        readonly property Item answerActionsItem: cActionsLoader.item
                        readonly property real topGap: model.newConv ? 10 : (model.afterUser ? 12 : (index === 0 ? 0 : (model.firstInMsg ? 12 : 8)))
                        readonly property real contentTop: cRow.topGap + (model.newConv ? panel.theme.line + 4 : 0)
                        readonly property bool foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                        visible: !foldHidden
                        implicitHeight: foldHidden ? 0 : (codeBox.y + codeBox.implicitHeight + (cActionsLoader.active ? panel.theme.unit + cActionsLoader.height : 0))

                        Rectangle {
                            visible: model.newConv
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: cRow.topGap
                            height: panel.theme.line
                            color: panel.theme.hairline
                        }

                        Loader {
                            active: model.firstInMsg
                            visible: active
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: cRow.contentTop
                            sourceComponent: AssistantHeader {
                                modelId: cRow.headerModelId
                                statusText: cRow.headerStatus
                                live: cRow.isLiveHeader
                            }
                        }

                        Rectangle {
                            id: codeBox
                            objectName: "codeBlock"
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: cRow.contentTop + (model.firstInMsg ? 24 : 0)
                            implicitHeight: panel.theme.bar + codeFlick.height
                            radius: panel.theme.well
                            color: panel.theme.code
                            border.width: 0
                            clip: true
                            property bool copied: false
                            property bool copying: false

                            Column {
                                id: codeCol
                                width: parent.width

                                Item {
                                    objectName: "codeBar"
                                    width: parent.width
                                    height: panel.theme.bar

                                    Text {
                                        objectName: "codeLang"
                                        x: 12
                                        y: Math.round((parent.height - height) / 2)
                                        width: Math.min(Math.ceil(implicitWidth), Math.max(0, (copyBtnLoader.active ? copyBtnLoader.x - 8 : parent.width - 12) - x))
                                        text: model.lang || (model.kind === "diff" ? "diff" : (model.kind === "table" ? "bảng" : "code"))
                                        textFormat: Text.PlainText
                                        elide: Text.ElideRight
                                        font.family: panel.theme.sansFamily
                                        font.pixelSize: panel.theme.metaSize
                                        font.weight: Font.Medium
                                        lineHeightMode: Text.FixedHeight
                                        lineHeight: panel.theme.metaLine
                                        color: panel.theme.secondary
                                    }

                                    Loader {
                                        id: copyBtnLoader
                                        active: model.kind === "code" || model.kind === "diff"
                                        visible: active
                                        anchors.right: parent.right
                                        anchors.rightMargin: 12
                                        anchors.verticalCenter: parent.verticalCenter
                                        sourceComponent: C.ToolButton {
                                            id: copyBtn
                                            objectName: model.kind === "code" ? "copyCode" : "copyDiff"
                                            height: panel.theme.bar
                                            implicitHeight: panel.theme.bar
                                            leftPadding: 0
                                            rightPadding: 0
                                            topPadding: 0
                                            bottomPadding: 0
                                            focusPolicy: Qt.StrongFocus
                                            activeFocusOnTab: false
                                            hoverEnabled: true
                                            onVisualFocusChanged: if (visualFocus) panel.ensureItemVisible(copyBtn)
                                            text: codeBox.copied ? "Đã sao chép" : "Sao chép"
                                            Accessible.name: copyBtn.text
                                            font.family: panel.theme.sansFamily
                                            font.pixelSize: panel.theme.metaSize
                                            font.weight: Font.Medium
                                            Keys.onReturnPressed: event => { event.accepted = true; copyBtn.clicked() }
                                            Keys.onEnterPressed: event => { event.accepted = true; copyBtn.clicked() }

                                            Timer {
                                                id: copiedReset
                                                interval: 2000
                                                repeat: false
                                                running: false
                                                onTriggered: codeBox.copied = false
                                            }

                                            readonly property bool panelShown: panel.isShown
                                            onPanelShownChanged: {
                                                if (!panelShown) {
                                                    copiedReset.stop()
                                                    codeBox.copied = false
                                                }
                                            }
                                            Component.onDestruction: copiedReset.stop()

                                            contentItem: Row {
                                                spacing: 4
                                                AiGlyph {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    width: panel.theme.icon
                                                    name: codeBox.copied ? "check" : "copy"
                                                    color: codeBox.copied ? panel.theme.success : panel.theme.text
                                                }
                                                Text {
                                                    anchors.verticalCenter: parent.verticalCenter
                                                    text: copyBtn.text
                                                    textFormat: Text.PlainText
                                                    font: copyBtn.font
                                                    lineHeightMode: Text.FixedHeight
                                                    lineHeight: panel.theme.metaLine
                                                    color: codeBox.copied ? panel.theme.success : panel.theme.text
                                                }
                                            }
                                            background: Rectangle {
                                                radius: panel.theme.button
                                                color: copyBtn.hovered || copyBtn.down ? panel.theme.hover : "transparent"

                                                // Draw the focus ring outside the glyph and text without changing codeCopy's measured box.
                                                Rectangle {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: -6
                                                    anchors.rightMargin: -6
                                                    anchors.topMargin: 1
                                                    anchors.bottomMargin: 1
                                                    visible: copyBtn.visualFocus
                                                    color: "transparent"
                                                    radius: panel.theme.button
                                                    border.width: panel.theme.focus
                                                    border.color: panel.theme.accent
                                                }
                                            }
                                            onClicked: {
                                                codeBox.copying = true
                                                codeEdit.selectAll()
                                                codeEdit.copy()
                                                codeEdit.deselect()
                                                codeBox.copying = false
                                                codeBox.copied = true
                                                copiedReset.restart()
                                            }
                                        }
                                    }

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: panel.theme.line
                                        color: panel.theme.hairline
                                    }
                                }

                                Flickable {
                                    id: codeFlick
                                    objectName: "codeText"
                                    readonly property bool scrollsX: contentWidth > width + 1
                                    width: parent.width
                                    height: Math.max(panel.theme.monoLine, codeEdit.implicitHeight) + 20 + (scrollsX ? hScrollBar.implicitHeight : 0)
                                    clip: true
                                    flickableDirection: Flickable.HorizontalFlick
                                    boundsBehavior: Flickable.StopAtBounds
                                    interactive: contentWidth > width
                                    contentWidth: Math.max(width, codeEdit.implicitWidth + 24)
                                    contentHeight: height
                                    C.ScrollBar.horizontal: C.ScrollBar {
                                        id: hScrollBar
                                        policy: C.ScrollBar.AsNeeded
                                    }

                                    TextEdit {
                                        id: codeEdit
                                        objectName: "blockText"
                                        x: 12
                                        y: 8
                                        width: Math.max(codeFlick.width - 24, implicitWidth)
                                        text: model.body
                                        textFormat: TextEdit.PlainText
                                        wrapMode: TextEdit.NoWrap
                                        readOnly: true
                                        selectByMouse: true
                                        font.family: panel.theme.fixedFamily
                                        font.pixelSize: panel.theme.monoSize
                                        font.weight: Font.Normal
                                        color: panel.theme.text
                                        selectionColor: panel.theme.selection
                                        selectedTextColor: panel.theme.text
                                        readonly property Item rowItem: cRow
                                        readonly property bool wantsHold: (selectionStart !== selectionEnd || codePress.active) && !codeBox.copying
                                        onWantsHoldChanged: panel.setCodeHold(codeEdit, wantsHold)
                                        Component.onDestruction: panel.setCodeHold(codeEdit, false)
                                        PointHandler {
                                            id: codePress
                                            acceptedButtons: Qt.LeftButton
                                        }
                                    }
                                }
                            }
                        }

                        Loader {
                            id: cActionsLoader
                            objectName: "answerActionsLoader"
                            active: Boolean(model && model.showActions)
                            visible: active
                            x: 0
                            y: codeBox.y + codeBox.implicitHeight + panel.theme.unit
                            width: active ? Math.max(0, cRow.width - panel.theme.gutter) : 0
                            height: active && item ? item.implicitHeight : 0
                            sourceComponent: AiAnswerActions {
                                theme: panel.theme
                                message: model.answerMsg
                                ended: model.ended
                                millis: model.millis
                                rating: model.rating
                                ratingPending: panel.isRatingPending(model.answerMsg)
                                copied: panel.copiedMessage === model.answerMsg
                                todayKey: panel.todayKey
                                cut: model.status === "limit"
                                continuable: panel.canContinue && panel.continueRow === cRow.rowModelIndex
                                continueReady: panel.continueReady
                                onContinueClicked: panel.continueRequested()
                                onCopyClicked: msg => panel.requestCopy(msg)
                                onRateClicked: (msg, val) => panel.requestRate(msg, val)
                                onTipChanged: (btn, text, shown, byPointer) => panel.handleTipChanged(cRow, btn, text, shown, byPointer)
                                onFocusEntered: item => panel.ensureItemVisible(item)
                            }
                        }
                    }
                }

                DelegateChoice {
                    roleValue: "table"
                    Item {
                        id: tRow
                        width: ListView.view ? ListView.view.width : 0
                        readonly property bool merged: model.tableMode === 1
                        readonly property bool isLiveHeader: !merged && Boolean(model && model.firstInMsg) && index === panel.liveHeaderRow
                        readonly property string headerModelId: !merged && Boolean(model && model.firstInMsg)
                            ? ((model.answerModel && model.answerModel.length > 0)
                                ? model.answerModel : (isLiveHeader && panel.desktop ? (panel.liveHeaderModel || panel.liveModel) : ""))
                            : ""
                        readonly property string headerStatus: !merged && Boolean(model && model.firstInMsg)
                            ? (isLiveHeader ? "Đang trả lời…" : panel.headerStatusText(model.status, tRow.headerModelId)) : ""
                        readonly property int rowModelIndex: index
                        readonly property Item copyCodeBtn: null
                        readonly property Item answerActionsItem: tActionsLoader.item
                        readonly property real topGap: merged ? 0 : (model.newConv ? 10 : (model.afterUser ? 12 : (index === 0 ? 0 : (model.firstInMsg ? 12 : 8))))
                        readonly property real contentTop: tRow.topGap + (!merged && model.newConv ? panel.theme.line + 4 : 0)
                        readonly property bool foldHidden: panel.desktop && Boolean(model && model.foldHidden && !model.foldExpanded)
                        visible: !foldHidden && (!merged || tActionsLoader.active)
                        implicitHeight: foldHidden ? 0 : (merged
                            ? (tActionsLoader.active ? panel.theme.unit + tActionsLoader.height : 0)
                            : (tableView.y + tableView.height + (tActionsLoader.active ? panel.theme.unit + tActionsLoader.height : 0)))

                        Rectangle {
                            visible: !tRow.merged && model.newConv
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: tRow.topGap
                            height: panel.theme.line
                            color: panel.theme.hairline
                        }

                        Loader {
                            active: !tRow.merged && model.firstInMsg
                            visible: active
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: tRow.contentTop
                            sourceComponent: AssistantHeader {
                                modelId: tRow.headerModelId
                                statusText: tRow.headerStatus
                                live: tRow.isLiveHeader
                            }
                        }

                        Loader {
                            id: tableView
                            active: !tRow.merged
                            visible: active
                            anchors.left: parent.left
                            anchors.leftMargin: panel.theme.gap
                            anchors.right: parent.right
                            anchors.rightMargin: panel.theme.gutter
                            y: tRow.contentTop + (!tRow.merged && model.firstInMsg ? 24 : 0)
                            height: active && item ? item.implicitHeight : 0
                            sourceComponent: AiTableBlock {
                                theme: panel.theme
                                hostPanel: panel
                                rowItem: tRow
                                rawText: model.tableText.length > 0 ? model.tableText : model.body
                                forceRaw: model.tableMode === 2
                            }
                        }

                        Loader {
                            id: tActionsLoader
                            objectName: "answerActionsLoader"
                            active: Boolean(model && model.showActions)
                            visible: active
                            x: 0
                            y: tRow.merged ? panel.theme.unit : (tableView.y + tableView.height + panel.theme.unit)
                            width: active ? Math.max(0, tRow.width - panel.theme.gutter) : 0
                            height: active && item ? item.implicitHeight : 0
                            sourceComponent: AiAnswerActions {
                                theme: panel.theme
                                message: model.answerMsg
                                ended: model.ended
                                millis: model.millis
                                rating: model.rating
                                ratingPending: panel.isRatingPending(model.answerMsg)
                                copied: panel.copiedMessage === model.answerMsg
                                todayKey: panel.todayKey
                                cut: model.status === "limit"
                                continuable: panel.canContinue && panel.continueRow === tRow.rowModelIndex
                                continueReady: panel.continueReady
                                onContinueClicked: panel.continueRequested()
                                onCopyClicked: msg => panel.requestCopy(msg)
                                onRateClicked: (msg, val) => panel.requestRate(msg, val)
                                onTipChanged: (btn, text, shown, byPointer) => panel.handleTipChanged(tRow, btn, text, shown, byPointer)
                                onFocusEntered: item => panel.ensureItemVisible(item)
                            }
                        }
                    }
                }
            }

            footer: Item {
                id: transcriptFooter
                function layoutPending() { pendingCol.forceLayout() }
                function layoutQueued() {
                    for (let i = 0; i < queuedRepeater.count; ++i) {
                        const row = queuedRepeater.itemAt(i)
                        if (row) {
                            if (row.metaRow)
                                row.metaRow.forceLayout()
                            row.forceLayout()
                        }
                    }
                    queuedCol.forceLayout()
                }
                width: transcript.width
                readonly property real pendingTopGap: panel.hasPendingSend ? (panel.blockCount === 0 ? 0 : (panel.lastShowActions ? 24 : 12)) : 0
                readonly property real pendingHeight: panel.hasPendingSend ? pendingCol.implicitHeight + pendingTopGap : 0
                readonly property real previewTopGap: panel.showPreviewHeader && (panel.blockCount > 0 || panel.hasPendingSend) ? 12 : 0
                readonly property real bodyTop: previewCol.y + previewBody.y
                readonly property real bodyHeight: panel.hasPreview ? previewBody.height : 0
                readonly property real previewHeight: panel.showPreviewHeader ? previewCol.implicitHeight + previewTopGap : 0
                readonly property real queuedTopGap: panel.hasQueued && (panel.blockCount > 0 || panel.hasPendingSend || panel.showPreviewHeader) ? 12 : 0
                readonly property real queuedHeight: panel.hasQueued ? queuedCol.implicitHeight + queuedTopGap : 0
                readonly property real noticeTopGap: liveNoticeLoader.active && (panel.blockCount > 0 || panel.hasPendingSend || panel.showPreviewHeader || panel.hasQueued) ? 12 : 0
                readonly property real noticeHeight: liveNoticeLoader.active ? liveNoticeLoader.implicitHeight : 0
                readonly property real tailPad: !liveNoticeLoader.active && (panel.blockCount > 0 || panel.hasPendingSend || panel.showPreviewHeader || panel.hasQueued) ? panel.tailRoom : 0
                height: pendingHeight + previewHeight + queuedHeight + noticeTopGap + noticeHeight + tailPad
                implicitHeight: height
                visible: panel.hasPendingSend || panel.showPreviewHeader || panel.hasQueued || liveNoticeLoader.active || tailPad > 0

                onHeightChanged: panel.scheduleTailLayout()
                onYChanged: panel.scheduleTailLayout()

                Column {
                    id: pendingCol
                    visible: panel.hasPendingSend
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: panel.theme.gap
                    anchors.rightMargin: panel.theme.gutter
                    y: transcriptFooter.pendingTopGap
                    spacing: 4
                    readonly property real maxBubbleW: Math.floor(Math.max(0, width) * panel.theme.limit)

                    Rectangle {
                        id: pendingUserBubble
                        objectName: "pendingUserBubble"
                        anchors.right: parent.right
                        width: Math.min(pendingCol.maxBubbleW, Math.ceil(pendingUserText.implicitWidth) + 24)
                        height: Math.ceil(pendingUserText.implicitHeight) + 16
                        radius: panel.theme.round
                        color: panel.theme.bubble
                        border.width: 0

                        Rectangle {
                            objectName: "userCornerPatch"
                            anchors.right: parent.right
                            anchors.bottom: parent.bottom
                            readonly property real effR: Math.min(parent.radius, parent.width / 2, parent.height / 2)
                            width: Math.min(effR + 4, Math.max(0, parent.width - effR))
                            height: Math.min(effR + 4, Math.max(0, parent.height - effR))
                            radius: panel.theme.corner
                            color: parent.color
                        }

                        Text {
                            id: pendingUserText
                            objectName: "pendingUserText"
                            x: 12
                            y: 8
                            width: Math.max(0, pendingUserBubble.width - 24)
                            text: panel.pendingBody
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.family: panel.theme.sansFamily
                            font.pixelSize: panel.theme.bodySize
                            font.weight: Font.Normal
                            lineHeightMode: Text.FixedHeight
                            lineHeight: panel.theme.bodyLine
                            color: panel.theme.text
                        }
                    }

                    Text {
                        objectName: "sendingStatus"
                        visible: panel.hasPendingSend && (!panel.pendingTaken || panel.pendingUnconfirmed)
                        anchors.right: parent.right
                        text: panel.pendingUnconfirmed ? "Chưa xác nhận" : "Đang gửi…"
                        textFormat: Text.PlainText
                        font.family: panel.theme.sansFamily
                        font.pixelSize: panel.theme.metaSize
                        font.weight: Font.Normal
                        lineHeightMode: Text.FixedHeight
                        lineHeight: panel.theme.metaLine
                        color: panel.theme.secondary
                    }
                }

                Column {
                    id: previewCol
                    visible: panel.showPreviewHeader
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: panel.theme.gap
                    anchors.rightMargin: panel.theme.gutter
                    y: transcriptFooter.pendingHeight + transcriptFooter.previewTopGap
                    spacing: 4

                    Loader {
                        active: panel.showPreviewHeader
                        visible: active
                        width: active ? parent.width : 0
                        sourceComponent: AssistantHeader {
                            modelId: panel.desktop ? panel.liveModel : ""
                            statusText: panel.thinking ? "Đang suy luận…" : "Đang trả lời…"
                            live: true
                        }
                    }

                    Column {
                        id: previewBody
                        objectName: "previewBody"
                        width: parent.width
                        spacing: 0

                        Repeater {
                            model: panel.settled
                            Text {
                                required property string chunk
                                width: parent.width
                                text: chunk
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                font.family: panel.theme.sansFamily
                                font.pixelSize: panel.theme.bodySize
                                font.weight: Font.Normal
                                lineHeightMode: Text.FixedHeight
                                lineHeight: panel.theme.bodyLine
                                color: panel.theme.text
                            }
                        }
                        Text {
                            visible: panel.activeChunk.length > 0
                            width: parent.width
                            text: panel.activeChunk
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.family: panel.theme.sansFamily
                            font.pixelSize: panel.theme.bodySize
                            font.weight: Font.Normal
                            lineHeightMode: Text.FixedHeight
                            lineHeight: panel.theme.bodyLine
                            color: panel.theme.text
                        }
                    }
                }

                Column {
                    id: queuedCol
                    visible: panel.hasQueued
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: panel.theme.gap
                    anchors.rightMargin: panel.theme.gutter
                    y: transcriptFooter.pendingHeight + transcriptFooter.previewHeight + transcriptFooter.queuedTopGap
                    spacing: panel.theme.gap
                    readonly property real maxBubbleW: Math.floor(Math.max(0, width) * panel.theme.limit)

                    Repeater {
                        id: queuedRepeater
                        model: queuedModel

                        Column {
                            id: qRow
                            required property int index
                            required property string qToken
                            required property string qBody
                            required property int qFiles
                            readonly property alias metaRow: qMetaRow
                            objectName: "queuedMessage"
                            width: queuedCol.width
                            spacing: 2
                            readonly property string itemToken: qToken
                            readonly property bool isOpening: panel.openingQueueToken.length > 0 && panel.openingQueueToken === itemToken
                            readonly property bool isHeld: panel.queueHeld && !isOpening
                            readonly property string statusText: isOpening ? "Đang gửi…" : (isHeld ? "Chưa gửi" : "Đang chờ gửi")
                            readonly property string bodyText: qBody

                            Rectangle {
                                id: qBubble
                                objectName: "queuedUserBubble"
                                anchors.right: parent.right
                                width: Math.min(queuedCol.maxBubbleW, Math.ceil(qBubbleText.implicitWidth) + 24)
                                height: Math.ceil(qBubbleText.implicitHeight) + 16
                                radius: panel.theme.round
                                color: panel.theme.bubble
                                border.width: 0

                                Rectangle {
                                    objectName: "userCornerPatch"
                                    anchors.right: parent.right
                                    anchors.bottom: parent.bottom
                                    readonly property real effR: Math.min(parent.radius, parent.width / 2, parent.height / 2)
                                    width: Math.min(effR + 4, Math.max(0, parent.width - effR))
                                    height: Math.min(effR + 4, Math.max(0, parent.height - effR))
                                    radius: panel.theme.corner
                                    color: parent.color
                                }

                                Text {
                                    id: qBubbleText
                                    objectName: "queuedUserText"
                                    x: 12
                                    y: 8
                                    width: Math.max(0, qBubble.width - 24)
                                    text: qRow.bodyText
                                    textFormat: Text.PlainText
                                    wrapMode: Text.Wrap
                                    font.family: panel.theme.sansFamily
                                    font.pixelSize: panel.theme.bodySize
                                    font.weight: Font.Normal
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: panel.theme.bodyLine
                                    color: panel.theme.text
                                }
                            }

                            Row {
                                id: qMetaRow
                                anchors.right: parent.right
                                spacing: panel.theme.step

                                Text {
                                    id: qStatus
                                    objectName: "queuedStatus"
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: qRow.statusText
                                    textFormat: Text.PlainText
                                    font.family: panel.theme.sansFamily
                                    font.pixelSize: panel.theme.metaSize
                                    font.weight: Font.Normal
                                    lineHeightMode: Text.FixedHeight
                                    lineHeight: panel.theme.metaLine
                                    color: qRow.isHeld ? panel.theme.warning : panel.theme.secondary
                                }

                                AiAction {
                                    id: qSendBtn
                                    objectName: "queueSend"
                                    visible: qRow.isHeld && qRow.index === 0
                                    enabled: visible && panel.canSendQueue && !panel.queueSendPending
                                    activeFocusOnTab: visible && enabled
                                    theme: panel.theme
                                    text: "Gửi"
                                    sidePadding: 8
                                    textSize: panel.theme.metaSize
                                    textLine: panel.theme.metaLine
                                    ink: enabled ? panel.theme.accent : panel.theme.disabled
                                    onVisualFocusChanged: if (visualFocus) panel.ensureItemVisible(qRow)
                                    onClicked: panel.queueSendRequested()
                                }

                                AiAction {
                                    id: qCancelBtn
                                    objectName: "queueCancel"
                                    visible: !qRow.isOpening
                                    enabled: visible && !panel.isQueueBusy(qRow.itemToken)
                                    activeFocusOnTab: visible && enabled
                                    theme: panel.theme
                                    text: "Hủy"
                                    sidePadding: 8
                                    textSize: panel.theme.metaSize
                                    textLine: panel.theme.metaLine
                                    ink: enabled ? panel.theme.secondary : panel.theme.disabled
                                    onVisualFocusChanged: if (visualFocus) panel.ensureItemVisible(qRow)
                                    onClicked: if (qRow.itemToken.length > 0) panel.queueCancelRequested(qRow.itemToken)
                                }
                            }
                        }
                    }
                }

                Loader {
                    id: liveNoticeLoader
                    objectName: "liveNoticeLoader"
                    x: panel.theme.gap
                    y: transcriptFooter.pendingHeight + transcriptFooter.previewHeight + transcriptFooter.queuedHeight + transcriptFooter.noticeTopGap
                    width: Math.max(0, transcriptFooter.width - panel.theme.gap - panel.theme.gutter)
                    active: panel.errorNotice.length > 0
                    sourceComponent: Component {
                        AiStrip {
                            objectName: "liveNotice"
                            textObjectName: "liveNoticeText"
                            theme: panel.theme
                            kind: "error"
                            text: panel.errorNotice
                            actions: panel.errorActions
                        }
                    }
                }
            }
        }
    }

    Item {
        id: scrollFrame
        objectName: "scrollFrame"
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        width: panel.theme.gutter
        z: 4
        visible: transcript.height > 1 && transcript.contentHeight > transcript.height + 1

        HoverHandler { id: scrollHover }

        MouseArea {
            id: scrollDrag
            anchors.fill: parent
            preventStealing: true
            property real grabFrac: 0.5

            function moveTo(mouseY) {
                if (scrollFrame.height <= 1)
                    return
                if (panel.holdingEdit && !panel.hasPendingSend)
                    panel.editUserScrolled = true
                panel.pendingEditRestore = null
                panel.pendingResetPlace = null
                panel.resetEditedPending = false
                let bestCy = transcript.contentY
                let bestScore = Infinity
                for (let pass = 0; pass < 3; ++pass) {
                    const grab = Math.max(0, Math.min(scrollThumb.height, grabFrac * scrollThumb.height))
                    const maxOff = Math.max(1, scrollFrame.height - scrollThumb.height)
                    const frac = Math.max(0, Math.min(1, (mouseY - grab) / maxOff))
                    if (frac <= 0) {
                        transcript.positionViewAtBeginning()
                        transcript.forceLayout()
                        transcript.positionViewAtBeginning()
                        break
                    }
                    if (frac >= 1) {
                        transcript.positionViewAtEnd()
                        transcript.forceLayout()
                        transcript.positionViewAtEnd()
                        // positionViewAtEnd() stops short of the footer.
                        transcript.contentY = panel.maxContentY()
                        break
                    }
                    const beforeCh = transcript.contentHeight
                    const beforeOy = transcript.originY
                    const targetCy = beforeOy + frac * Math.max(0, beforeCh - transcript.height)
                    transcript.contentY = targetCy
                    transcript.forceLayout()
                    const settled = Math.abs(transcript.contentHeight - beforeCh) < 1
                        && Math.abs(transcript.originY - beforeOy) < 1
                    const contains = scrollThumb.y <= mouseY && mouseY <= scrollThumb.y + scrollThumb.height
                    const score = (contains ? 0 : 1000) + Math.abs(scrollThumb.y + grab - mouseY)
                    if (score < bestScore) {
                        bestScore = score
                        bestCy = targetCy
                    }
                    if (settled || contains)
                        break
                    if (pass === 2) {
                        transcript.contentY = bestCy
                        transcript.forceLayout()
                    }
                }
                panel.pruneCodeHolds()
                panel.atTail = panel.endShown()
                if (panel.atTail && !panel.holdingCode)
                    panel.hasNewMessages = false
            }

            onPressed: mouse => {
                if (mouse.y >= scrollThumb.y && mouse.y <= scrollThumb.y + scrollThumb.height)
                    grabFrac = (mouse.y - scrollThumb.y) / Math.max(1, scrollThumb.height)
                else {
                    grabFrac = 0.5
                    moveTo(mouse.y)
                }
            }

            onPressedChanged: {
                if (!pressed) {
                    panel.pruneCodeHolds()
                    panel.holdEnded()
                }
            }

            onPositionChanged: mouse => {
                if (pressed)
                    moveTo(mouse.y)
            }
        }

        AiScrollThumb {
            id: scrollThumb
            theme: panel.theme
            view: transcript
            thumbWidth: scrollHover.hovered || scrollDrag.pressed ? panel.theme.over : panel.theme.thumb
            minHeight: panel.theme.minimum
            thumbColor: scrollHover.hovered || scrollDrag.pressed ? panel.theme.secondary : panel.theme.outline
            x: Math.round((scrollFrame.width - width) / 2)
        }
    }

    C.Button {
        id: newMessagesBtn
        objectName: "newMessages"
        visible: panel.newBelow && panel.height > 0
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 8
        anchors.horizontalCenter: parent.horizontalCenter
        z: 10
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: true
        text: "Tin mới"
        Accessible.name: "Tin mới"
        font.family: panel.theme.sansFamily
        font.pixelSize: panel.theme.metaSize
        font.weight: Font.Medium
        highlighted: true
        leftPadding: 12
        rightPadding: 12
        topPadding: 5
        bottomPadding: 5
        Keys.onReturnPressed: event => { event.accepted = true; newMessagesBtn.clicked() }
        Keys.onEnterPressed: event => { event.accepted = true; newMessagesBtn.clicked() }
        background: Rectangle {
            radius: panel.theme.radius
            color: panel.theme.accent
            border.width: newMessagesBtn.visualFocus ? panel.theme.focus : panel.theme.line
            border.color: newMessagesBtn.visualFocus ? panel.theme.text : panel.theme.panel
        }
        contentItem: Text {
            text: newMessagesBtn.text
            textFormat: Text.PlainText
            font: newMessagesBtn.font
            lineHeightMode: Text.FixedHeight
            lineHeight: panel.theme.metaLine
            color: panel.theme.accentText
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        onClicked: panel.scrollToLatest()
    }

    Rectangle {
        id: tipRect
        objectName: "answerTip"
        visible: panel.tipShown && panel.isShown
        z: 20
        height: panel.theme.tip
        radius: panel.theme.button
        readonly property bool forEdit: panel.tipBtn !== null && panel.tipBtn.objectName === "editMessage"
        color: forEdit ? panel.theme.raised : panel.theme.text
        border.width: forEdit ? panel.theme.line : 0
        border.color: panel.theme.outline

        Repeater {
            model: tipRect.forEdit ? 0 : 3
            Rectangle {
                z: -1
                x: 0
                y: panel.theme.unit - index
                width: tipRect.width
                height: tipRect.height
                radius: tipRect.radius
                color: Qt.alpha(panel.theme.shadow, panel.theme.shadow.a / 3)
            }
        }

        Text {
            id: tipLabel
            objectName: "answerTipText"
            anchors.centerIn: parent
            text: panel.tipText
            textFormat: Text.PlainText
            font.family: panel.theme.sansFamily
            font.pixelSize: panel.theme.metaSize
            font.weight: tipRect.forEdit ? Font.Medium : Font.Normal
            lineHeightMode: Text.FixedHeight
            lineHeight: panel.theme.metaLine
            color: tipRect.forEdit ? panel.theme.text : panel.theme.panel
        }
    }
}
