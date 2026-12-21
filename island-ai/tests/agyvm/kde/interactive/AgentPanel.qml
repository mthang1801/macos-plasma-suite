import QtQuick
import QtQml.Models
import QtQuick.Controls as C
import QtQuick.Layouts

Item {
    id: panel
    clip: false

    required property QtObject colors
    property string placeholderText: ""
    property string notice: ""
    readonly property bool transcriptFocusVisible: transcriptHost.visualFocus

    Rectangle {
        id: transcriptFocusOutline
        objectName: "transcriptFocusOutline"
        anchors.fill: parent
        anchors.margins: -4
        z: 5
        color: "transparent"
        border.width: 2
        border.color: panel.colors.accent
        visible: panel.transcriptFocusVisible
    }

    onNoticeChanged: {
        if (notice.length > 0) {
            if (!followTail && !isNearEnd())
                hasNewMessages = true
            else if (followTail && !autoScrolling)
                scheduleTailLayout()
        }
    }

    function showNotice(text) {
        notice = text === undefined || text === null ? "" : String(text)
    }

    component NoticeRow: Item {
        id: nRow
        property string noticeText: ""
        property bool newConv: false
        property bool firstInMsg: false
        property bool afterUser: false
        property int rowIndex: 0
        property string textObjectName: "blockText"
        implicitHeight: nCol.implicitHeight + topGap + 2
        readonly property real topGap: newConv ? 10 : (rowIndex === 0 || afterUser ? 0 : (firstInMsg ? 10 : 3))

        Column {
            id: nCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.leftMargin: 0
            anchors.rightMargin: 6
            anchors.top: parent.top
            anchors.topMargin: nRow.topGap
            spacing: 3

            Rectangle {
                visible: nRow.newConv
                width: parent.width
                height: 1
                color: panel.colors.line
            }

            Rectangle {
                width: parent.width
                implicitHeight: noticeTextItem.implicitHeight + 10
                radius: 6
                color: panel.colors.card
                border.width: 1
                border.color: panel.colors.line

                Text {
                    id: noticeTextItem
                    objectName: nRow.textObjectName
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 9
                    anchors.rightMargin: 9
                    y: 5
                    text: nRow.noticeText
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    horizontalAlignment: Text.AlignHCenter
                    font.pixelSize: 11
                    lineHeightMode: Text.FixedHeight
                    lineHeight: font.pixelSize * 1.5
                    color: panel.colors.sub
                }
            }
        }
    }

    property int committedCount: 0
    property int previewOffset: 0
    property int lastMsgId: -1
    property int lastConv: -1
    property string lastRole: ""
    property bool hasPreview: false
    property bool followTail: true
    property bool hasNewMessages: false
    property bool autoScrolling: false
    property bool disposed: false
    readonly property int maxChunkChars: 2048
    readonly property int maxPreviewChunks: 32
    readonly property int blockCount: blockModel.count
    property var settledChunks: []
    property string activeChunk: ""
    property bool needsLayoutPass: false

    ListModel { id: blockModel }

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
        if (settledChunks.length > 0)
            settledChunks = []
        if (activeChunk.length > 0)
            activeChunk = ""
        hasPreview = false
    }

    function clearAll() {
        blockModel.clear()
        clearPreview()
        committedCount = 0
        previewOffset = 0
        lastMsgId = -1
        lastConv = -1
        lastRole = ""
        hasNewMessages = false
        followTail = true
    }

    function appendPreview(delta) {
        if (typeof delta !== "string" || delta.length === 0)
            return
        let remaining = delta
        let cur = activeChunk
        let chunks = null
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
            if (chunks === null)
                chunks = settledChunks.slice()
            chunks.push(cur)
            if (chunks.length >= maxPreviewChunks)
                chunks.shift()
            const cut = Math.max(1, splitPoint(remaining, maxChunkChars))
            cur = remaining.slice(0, cut)
            remaining = remaining.slice(cut)
        }
        if (chunks !== null)
            settledChunks = chunks
        activeChunk = cur
        hasPreview = settledChunks.length > 0 || activeChunk.length > 0
    }

    function maxContentY() {
        const minY = transcript.originY - transcript.topMargin
        return Math.max(minY, transcript.originY + transcript.contentHeight + transcript.bottomMargin - transcript.height)
    }

    function isNearEnd() {
        if (transcript.contentHeight + transcript.topMargin + transcript.bottomMargin <= transcript.height + 1)
            return true
        return transcript.atYEnd || (maxContentY() - transcript.contentY) <= 28
    }

    function jumpToEnd() {
        if (blockModel.count === 0 && !hasPreview && notice.length === 0)
            return
        autoScrolling = true
        if (needsLayoutPass) {
            needsLayoutPass = false
            transcript.forceLayout()
            transcript.positionViewAtEnd()
        }
        if (!transcript.atYEnd)
            transcript.contentY = maxContentY()
        if (!transcript.atYEnd) {
            transcript.forceLayout()
            transcript.positionViewAtEnd()
            if (!transcript.atYEnd)
                transcript.contentY = maxContentY()
        }
        autoScrolling = false
    }

    // A panel-owned one-shot is destroyed along with the tab Loader.
    Timer {
        id: tailLayout
        objectName: "tailLayout"
        interval: 0
        onTriggered: if (!panel.disposed && panel.followTail) panel.jumpToEnd()
    }

    function scheduleTailLayout() {
        if (!disposed)
            tailLayout.start()
    }

    Component.onDestruction: {
        disposed = true
        tailLayout.stop()
    }

    function scrollToLatest() {
        hasNewMessages = false
        followTail = true
        needsLayoutPass = true
        jumpToEnd()
        scheduleTailLayout()
    }

    // Only the offline smoke fixture checks committed response markers.
    function countText(needle) {
        if (!needle)
            return 0
        let total = 0
        for (let i = 0; i < blockModel.count; ++i)
            total += blockModel.get(i).body.split(needle).length - 1
        return total
    }

    function acceptPage(p, isReplay) {
        const next = parseNext(p.Next)
        if (!next.valid)
            return
        if (isReplay)
            clearAll()
        const blocks = p.Blocks || []
        const added = next.n - committedCount
        if (added < 0 || added > blocks.length || (!added && next.k <= previewOffset))
            return
        const shouldStick = followTail || isNearEnd()
        if (added) {
            clearPreview()
            previewOffset = 0
        }

        for (let i = blocks.length - added; i < blocks.length; ++i) {
            const b = blocks[i]
            if (!b || typeof b !== "object")
                continue
            const msgId = Number(b.ID) || 0
            const conv = Number(b.Conversation) || 0
            const role = b.Role !== undefined ? String(b.Role) : ""
            const kind = b.Kind !== undefined ? String(b.Kind) : ""
            const body = b.Text !== undefined ? String(b.Text) : ""
            const lang = b.Language !== undefined ? String(b.Language) : ""
            const styled = role === "assistant"
                && (kind === "text" || kind === "heading" || kind === "list")
                && isSafeStyledHtml(body)
            const newConv = blockModel.count > 0 && conv !== lastConv
            const afterUser = blockModel.count > 0 && lastRole === "user"
            const firstInMsg = blockModel.count === 0 || newConv || msgId !== lastMsgId || role !== lastRole
            const viewType = role === "user"
                ? "user"
                : (role === "notice" && kind !== "error"
                    ? "notice"
                    : (kind === "error"
                        ? "error"
                        : (role === "assistant" && (kind === "code" || kind === "diff" || kind === "table")
                            ? "code"
                            : "prose")))
            blockModel.append({
                msgId: msgId,
                conv: conv,
                role: role,
                kind: kind,
                body: body,
                lang: lang,
                styled: styled,
                firstInMsg: firstInMsg,
                newConv: newConv,
                afterUser: afterUser,
                viewType: viewType
            })
            lastMsgId = msgId
            lastConv = conv
            lastRole = role
        }
        if (added)
            needsLayoutPass = true
        committedCount = next.n
        if (p.State === "streaming" && next.k > previewOffset)
            appendPreview(p.Delta)
        previewOffset = next.k
        followTail = shouldStick
        hasNewMessages = !shouldStick
        if (shouldStick)
            scheduleTailLayout()
    }

    Item {
        anchors.fill: parent
        clip: true
        anchors.topMargin: (blockModel.count === 0 && !panel.hasPreview && panel.notice.length > 0 && transcript.footerItem)
            ? transcript.topMargin + transcript.footerItem.height + 4
            : 0
        visible: blockModel.count === 0 && !panel.hasPreview

        Text {
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            anchors.margins: 14
            text: panel.placeholderText
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            horizontalAlignment: Text.AlignHCenter
            font.pixelSize: 12
            color: panel.colors.sub
        }
    }

    C.Control {
        id: transcriptHost
        objectName: "transcriptFocus"
        anchors.fill: parent
        padding: 0
        topPadding: 0
        bottomPadding: 0
        leftPadding: 0
        rightPadding: 0
        focusPolicy: Qt.StrongFocus
        activeFocusOnTab: true
        background: null

        contentItem: ListView {
            id: transcript
            objectName: "transcript"
            activeFocusOnTab: false
            clip: true
            cacheBuffer: 64
            topMargin: 3
            bottomMargin: 3
            boundsBehavior: Flickable.StopAtBounds
            model: blockModel
            property real lastContentY: 0
            TapHandler {
                onTapped: {
                    if (transcriptHost.activeFocus)
                        transcriptHost.focusReason = Qt.MouseFocusReason
                    else
                        transcriptHost.forceActiveFocus(Qt.MouseFocusReason)
                }
            }
        C.ScrollBar.vertical: C.ScrollBar {
            id: vbar
            policy: C.ScrollBar.AsNeeded
        }

        onContentYChanged: {
            const prevY = lastContentY
            lastContentY = contentY
            if (panel.autoScrolling)
                return
            if (panel.isNearEnd()) {
                panel.followTail = true
                panel.hasNewMessages = false
            } else if (moving || vbar.pressed || (contentY < prevY && !tailLayout.running)) {
                panel.followTail = false
            }
        }

        onMovementStarted: {
            if (!panel.isNearEnd())
                panel.followTail = false
        }

        onContentHeightChanged: {
            if (panel.followTail && !panel.autoScrolling)
                panel.scheduleTailLayout()
        }

        onHeightChanged: {
            if (panel.followTail && !panel.autoScrolling)
                panel.scheduleTailLayout()
        }

        delegate: DelegateChooser {
            role: "viewType"

            DelegateChoice {
                roleValue: "user"
                Item {
                    id: uRow
                    width: ListView.view ? ListView.view.width : 0
                    implicitHeight: uCol.implicitHeight + topGap + 12
                    readonly property real topGap: model.newConv ? 10 : (model.afterUser || index === 0 ? 0 : (model.firstInMsg ? 10 : 0))
                    readonly property real contentW: Math.max(0, width - 6)
                    readonly property real maxBubbleW: Math.floor(contentW * 0.85)

                    Column {
                        id: uCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 0
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: uRow.topGap
                        spacing: 3

                        Rectangle {
                            visible: model.newConv
                            width: parent.width
                            height: 1
                            color: panel.colors.line
                        }

                        Rectangle {
                            id: userBubbleRect
                            objectName: "userBubble"
                            anchors.right: parent.right
                            width: Math.min(uRow.maxBubbleW, Math.ceil(userText.implicitWidth) + 24)
                            height: Math.ceil(userText.implicitHeight) + 18
                            radius: 14
                            color: panel.colors.card
                            border.width: 0

                            Rectangle {
                                objectName: "userCornerPatch"
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                readonly property real effR: Math.min(parent.radius, parent.width / 2, parent.height / 2)
                                width: Math.min(effR + 4, Math.max(0, parent.width - effR))
                                height: Math.min(effR + 4, Math.max(0, parent.height - effR))
                                radius: 3
                                color: parent.color
                            }

                            Text {
                                id: userText
                                objectName: "blockText"
                                x: 12
                                y: 9
                                width: Math.max(0, userBubbleRect.width - 24)
                                text: model.body
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                font.pixelSize: 14
                                lineHeightMode: Text.FixedHeight
                                lineHeight: font.pixelSize * 1.5
                                color: panel.colors.fg
                            }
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
                }
            }

            DelegateChoice {
                roleValue: "error"
                Item {
                    id: eRow
                    width: ListView.view ? ListView.view.width : 0
                    implicitHeight: eCol.implicitHeight + topGap + 2
                    readonly property real topGap: model.newConv ? 10 : (model.afterUser || index === 0 ? 0 : (model.firstInMsg ? 10 : 3))
                    readonly property bool isAssistant: model.role === "assistant"

                    Column {
                        id: eCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 0
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: eRow.topGap
                        spacing: 3

                        Rectangle {
                            visible: model.newConv
                            width: parent.width
                            height: 1
                            color: panel.colors.line
                        }

                        Text {
                            objectName: eRow.isAssistant ? "assistantLabel" : ""
                            visible: model.firstInMsg && model.role !== "notice"
                            text: eRow.isAssistant ? "✦ Gemini" : model.role
                            textFormat: Text.PlainText
                            font.family: eRow.isAssistant ? "Noto Sans Symbols 2" : Qt.application.font.family
                            font.pixelSize: 14
                            font.bold: true
                            height: Math.round(font.pixelSize * 1.5)
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: eRow.isAssistant ? panel.colors.accent : panel.colors.sub
                        }

                        Rectangle {
                            width: parent.width
                            implicitHeight: errorTextItem.implicitHeight + 12
                            radius: 6
                            color: panel.colors.card
                            border.width: 1
                            border.color: panel.colors.line

                            Text {
                                id: errorTextItem
                                objectName: "blockText"
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.leftMargin: 9
                                anchors.rightMargin: 9
                                y: 6
                                text: model.body
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                font.pixelSize: 12
                                lineHeightMode: Text.FixedHeight
                                lineHeight: font.pixelSize * 1.5
                                color: panel.colors.fg
                            }
                        }
                    }
                }
            }

            DelegateChoice {
                roleValue: "prose"
                Item {
                    id: pRow
                    width: ListView.view ? ListView.view.width : 0
                    implicitHeight: pCol.implicitHeight + topGap + 2
                    readonly property real topGap: model.newConv ? 10 : (model.afterUser || index === 0 ? 0 : (model.firstInMsg ? 10 : 3))
                    readonly property bool isAssistant: model.role === "assistant"
                    readonly property bool isList: isAssistant && model.kind === "list"
                    readonly property bool isHeading: isAssistant && model.kind === "heading"

                    Column {
                        id: pCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 0
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: pRow.topGap
                        spacing: 0

                        Rectangle {
                            visible: model.newConv
                            width: parent.width
                            height: 1
                            color: panel.colors.line
                        }

                        Item {
                            visible: model.newConv
                            width: 1
                            height: 3
                        }

                        Text {
                            objectName: pRow.isAssistant ? "assistantLabel" : ""
                            visible: model.firstInMsg
                            text: pRow.isAssistant ? "✦ Gemini" : model.role
                            textFormat: Text.PlainText
                            font.family: pRow.isAssistant ? "Noto Sans Symbols 2" : Qt.application.font.family
                            font.pixelSize: 14
                            font.bold: true
                            height: Math.round(font.pixelSize * 1.5)
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: pRow.isAssistant ? panel.colors.accent : panel.colors.sub
                        }

                        Item {
                            width: parent.width
                            implicitHeight: proseText.implicitHeight

                            Text {
                                visible: pRow.isList
                                anchors.left: parent.left
                                anchors.top: parent.top
                                width: 12
                                text: "•"
                                textFormat: Text.PlainText
                                font.pixelSize: 14
                                font.bold: true
                                lineHeightMode: Text.FixedHeight
                                lineHeight: font.pixelSize * 1.5
                                color: panel.colors.accent
                            }

                            Text {
                                id: proseText
                                objectName: "blockText"
                                anchors.left: parent.left
                                anchors.leftMargin: pRow.isList ? 12 : 0
                                anchors.right: parent.right
                                text: model.body
                                textFormat: model.styled ? Text.StyledText : Text.PlainText
                                wrapMode: Text.Wrap
                                font.pixelSize: 14
                                font.bold: pRow.isHeading
                                lineHeightMode: Text.FixedHeight
                                lineHeight: font.pixelSize * 1.5
                                color: panel.colors.fg
                                onLinkActivated: {}
                            }
                        }
                    }
                }
            }

            DelegateChoice {
                roleValue: "code"
                Item {
                    id: cRow
                    width: ListView.view ? ListView.view.width : 0
                    implicitHeight: cCol.implicitHeight + topGap + 2
                    readonly property real topGap: model.newConv ? 10 : (model.afterUser || index === 0 ? 0 : (model.firstInMsg ? 10 : 3))

                    Column {
                        id: cCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.leftMargin: 0
                        anchors.rightMargin: 6
                        anchors.top: parent.top
                        anchors.topMargin: cRow.topGap
                        spacing: 3

                        Rectangle {
                            visible: model.newConv
                            width: parent.width
                            height: 1
                            color: panel.colors.line
                        }

                        Text {
                            objectName: "assistantLabel"
                            visible: model.firstInMsg
                            text: "✦ Gemini"
                            textFormat: Text.PlainText
                            font.family: "Noto Sans Symbols 2"
                            font.pixelSize: 14
                            font.bold: true
                            height: Math.round(font.pixelSize * 1.5)
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: panel.colors.accent
                        }

                        Rectangle {
                            id: codeBox
                            width: parent.width
                            implicitHeight: 24 + codeFlick.height
                            radius: 7
                            color: panel.colors.card
                            border.width: 1
                            border.color: panel.colors.line
                            clip: true
                            property bool copied: false

                            Timer {
                                id: copiedReset
                                interval: 1400
                                repeat: false
                                running: false
                                onTriggered: codeBox.copied = false
                            }

                            Component.onDestruction: copiedReset.stop()

                            Column {
                                id: codeCol
                                width: parent.width

                                Rectangle {
                                    width: parent.width
                                    height: 24
                                    color: panel.colors.card

                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 9
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: model.lang || (model.kind === "diff" ? "diff" : (model.kind === "table" ? "bảng" : "code"))
                                        textFormat: Text.PlainText
                                        font.family: "monospace"
                                        font.pixelSize: 10
                                        color: panel.colors.sub
                                    }

                                    C.ToolButton {
                                        id: copyBtn
                                        objectName: model.kind === "code" ? "copyCode" : "copyDiff"
                                        visible: model.kind === "code" || model.kind === "diff"
                                        anchors.right: parent.right
                                        anchors.rightMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        implicitHeight: 20
                                        leftPadding: 6
                                        rightPadding: 6
                                        topPadding: 0
                                        bottomPadding: 0
                                        text: codeBox.copied ? "Đã chép" : "Sao chép"
                                        Accessible.name: "Sao chép"
                                        font.pixelSize: 10
                                        contentItem: Text {
                                            text: copyBtn.text
                                            textFormat: Text.PlainText
                                            font: copyBtn.font
                                            color: codeBox.copied ? panel.colors.accent : panel.colors.fg
                                            horizontalAlignment: Text.AlignHCenter
                                            verticalAlignment: Text.AlignVCenter
                                        }
                                        background: Rectangle {
                                            radius: 4
                                            color: copyBtn.hovered || copyBtn.down ? panel.colors.bg : "transparent"
                                            border.width: copyBtn.activeFocus ? 1 : 0
                                            border.color: panel.colors.accent
                                        }
                                        onClicked: {
                                            codeEdit.selectAll()
                                            codeEdit.copy()
                                            codeEdit.deselect()
                                            codeBox.copied = true
                                            copiedReset.restart()
                                        }
                                    }

                                    Rectangle {
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.bottom: parent.bottom
                                        height: 1
                                        color: panel.colors.line
                                    }
                                }

                                Flickable {
                                    id: codeFlick
                                    width: parent.width
                                    height: codeEdit.implicitHeight + 14
                                    clip: true
                                    flickableDirection: Flickable.HorizontalFlick
                                    boundsBehavior: Flickable.StopAtBounds
                                    interactive: contentWidth > width
                                    contentWidth: Math.max(width, codeEdit.implicitWidth + 18)
                                    contentHeight: height
                                    C.ScrollBar.horizontal: C.ScrollBar {
                                        policy: C.ScrollBar.AsNeeded
                                    }

                                    TextEdit {
                                        id: codeEdit
                                        objectName: "blockText"
                                        x: 9
                                        y: 7
                                        width: Math.max(codeFlick.width - 18, implicitWidth)
                                        text: model.body
                                        textFormat: TextEdit.PlainText
                                        wrapMode: TextEdit.NoWrap
                                        readOnly: true
                                        selectByMouse: true
                                        font.family: "monospace"
                                        font.pixelSize: 11
                                        color: panel.colors.fg
                                        selectionColor: panel.colors.accent
                                        selectedTextColor: panel.colors.accentText
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        footer: Item {
            id: transcriptFooter
            width: transcript.width
            readonly property real previewHeight: panel.hasPreview ? previewCol.implicitHeight + (panel.blockCount > 0 ? (panel.lastRole === "user" ? 0 : 10) : 0) : 0
            readonly property real noticeHeight: liveNoticeLoader.active ? liveNoticeLoader.implicitHeight : 0
            height: previewHeight + noticeHeight
            implicitHeight: height
            visible: panel.hasPreview || liveNoticeLoader.active

            onHeightChanged: {
                if (panel.followTail && !panel.autoScrolling)
                    panel.scheduleTailLayout()
            }

            Column {
                id: previewCol
                visible: panel.hasPreview
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 0
                anchors.rightMargin: 6
                anchors.top: parent.top
                anchors.topMargin: panel.blockCount > 0 ? (panel.lastRole === "user" ? 0 : 10) : 0
                spacing: 0

                Text {
                    objectName: "assistantLabel"
                    text: "✦ Gemini"
                    textFormat: Text.PlainText
                    font.family: "Noto Sans Symbols 2"
                    font.pixelSize: 14
                    font.bold: true
                    height: Math.round(font.pixelSize * 1.5)
                    lineHeightMode: Text.FixedHeight
                    lineHeight: font.pixelSize * 1.5
                    color: panel.colors.accent
                }

                Column {
                    objectName: "previewBody"
                    width: parent.width
                    spacing: 0

                    Repeater {
                        model: panel.settledChunks
                        Text {
                            width: parent.width
                            text: modelData
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: 14
                            lineHeightMode: Text.FixedHeight
                            lineHeight: font.pixelSize * 1.5
                            color: panel.colors.fg
                        }
                    }
                    Text {
                        visible: panel.activeChunk.length > 0
                        width: parent.width
                        text: panel.activeChunk
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        font.pixelSize: 14
                        lineHeightMode: Text.FixedHeight
                        lineHeight: font.pixelSize * 1.5
                        color: panel.colors.fg
                    }
                }
            }

            Loader {
                id: liveNoticeLoader
                objectName: "liveNoticeLoader"
                y: transcriptFooter.previewHeight
                width: transcriptFooter.width
                active: panel.notice.length > 0
                sourceComponent: Component {
                    NoticeRow {
                        objectName: "liveNotice"
                        textObjectName: "liveNoticeText"
                        width: liveNoticeLoader.width
                        noticeText: panel.notice
                        newConv: false
                        firstInMsg: panel.blockCount > 0 || panel.hasPreview
                        afterUser: !panel.hasPreview && panel.lastRole === "user"
                        rowIndex: panel.blockCount + (panel.hasPreview ? 1 : 0)
                    }
                }
            }
        }
        }
    }

    C.Button {
        id: newMessagesBtn
        objectName: "newMessages"
        visible: panel.hasNewMessages
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 8
        anchors.horizontalCenter: parent.horizontalCenter
        z: 10
        text: "Tin mới"
        Accessible.name: "Tin mới"
        font.pixelSize: 11
        highlighted: true
        leftPadding: 12
        rightPadding: 12
        topPadding: 5
        bottomPadding: 5
        background: Rectangle {
            radius: 12
            color: panel.colors.accent
            border.width: 1
            border.color: panel.colors.bg
        }
        contentItem: Text {
            text: newMessagesBtn.text
            textFormat: Text.PlainText
            font: newMessagesBtn.font
            color: panel.colors.accentText
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
        }
        onClicked: panel.scrollToLatest()
    }
}
