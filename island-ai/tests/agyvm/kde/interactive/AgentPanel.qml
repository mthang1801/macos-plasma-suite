import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

Rectangle {
    id: panel
    radius: 6
    color: colors.field
    border.width: 1
    border.color: panel.colors.border
    clip: true

    required property QtObject colors
    property string placeholderText: ""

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
    readonly property int maxChunkChars: 512
    readonly property int maxPreviewChunks: 128
    readonly property int blockCount: blockModel.count

    ListModel { id: blockModel }
    ListModel { id: previewModel }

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
        const code = s.charCodeAt(cut - 1)
        if (code >= 0xD800 && code <= 0xDBFF)
            cut -= 1
        return cut
    }

    function clearPreview() {
        if (previewModel.count > 0)
            previewModel.clear()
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
        while (remaining.length > 0) {
            if (previewModel.count > 0) {
                const lastIdx = previewModel.count - 1
                const cur = previewModel.get(lastIdx).chunkText
                const room = maxChunkChars - cur.length
                if (room > 0) {
                    const take = splitPoint(remaining, room)
                    if (take > 0) {
                        previewModel.setProperty(lastIdx, "chunkText", cur + remaining.slice(0, take))
                        remaining = remaining.slice(take)
                        continue
                    }
                }
            }
            if (previewModel.count >= maxPreviewChunks)
                previewModel.remove(0, 1)
            const cut = Math.max(1, splitPoint(remaining, maxChunkChars))
            previewModel.append({ chunkText: remaining.slice(0, cut) })
            remaining = remaining.slice(cut)
        }
        hasPreview = previewModel.count > 0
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
        if (blockModel.count === 0 && !hasPreview)
            return
        autoScrolling = true
        transcript.forceLayout()
        transcript.positionViewAtEnd()
        // Qt may stop at the last row, before the footer and bottom margin.
        if (!transcript.atYEnd)
            transcript.contentY = Math.ceil(maxContentY())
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
            const firstInMsg = blockModel.count === 0 || newConv || msgId !== lastMsgId || role !== lastRole
            blockModel.append({
                msgId: msgId,
                conv: conv,
                role: role,
                kind: kind,
                body: body,
                lang: lang,
                styled: styled,
                firstInMsg: firstInMsg,
                newConv: newConv
            })
            lastMsgId = msgId
            lastConv = conv
            lastRole = role
        }
        committedCount = next.n
        if (p.State === "streaming" && next.k > previewOffset)
            appendPreview(p.Delta)
        previewOffset = next.k
        followTail = shouldStick
        hasNewMessages = !shouldStick
        if (shouldStick)
            scheduleTailLayout()
    }

    Text {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.margins: 14
        visible: blockModel.count === 0 && !panel.hasPreview
        text: panel.placeholderText
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
        font.pixelSize: 12
        color: panel.colors.muted
    }

    Component {
        id: userBlockComp
        Item {
            id: userRow
            readonly property var ctx: parent
            readonly property string body: ctx ? ctx.body : ""
            readonly property real maxBubbleW: Math.max(60, Math.floor(width * 0.86))
            implicitHeight: userBubbleRect.height

            Text {
                id: userMeasure
                visible: false
                textFormat: Text.PlainText
                wrapMode: Text.NoWrap
                font.pixelSize: 12
                text: userRow.body
            }

            Rectangle {
                id: userBubbleRect
                anchors.right: parent.right
                width: Math.min(userRow.maxBubbleW, Math.max(44, Math.ceil(userMeasure.implicitWidth) + 22))
                height: userText.implicitHeight + 14
                radius: 10
                color: panel.colors.userBubble
                border.width: 1
                border.color: panel.colors.userBorder

                TextEdit {
                    id: userText
                    objectName: "blockText"
                    anchors.fill: parent
                    anchors.leftMargin: 11
                    anchors.rightMargin: 11
                    anchors.topMargin: 7
                    anchors.bottomMargin: 7
                    text: userRow.body
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    readOnly: true
                    selectByMouse: true
                    font.pixelSize: 12
                    color: panel.colors.text
                    selectionColor: panel.colors.accent
                    selectedTextColor: panel.colors.accentText
                }
            }
        }
    }

    Component {
        id: noticeBlockComp
        Rectangle {
            readonly property var ctx: parent
            implicitHeight: noticeText.implicitHeight + 10
            radius: 6
            color: panel.colors.noticeSurface
            border.width: 1
            border.color: panel.colors.codeBorder

            TextEdit {
                id: noticeText
                objectName: "blockText"
                anchors.fill: parent
                anchors.leftMargin: 9
                anchors.rightMargin: 9
                anchors.topMargin: 5
                anchors.bottomMargin: 5
                text: parent.ctx ? parent.ctx.body : ""
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                readOnly: true
                selectByMouse: true
                horizontalAlignment: TextEdit.AlignHCenter
                font.pixelSize: 11
                color: panel.colors.muted
                selectionColor: panel.colors.accent
                selectedTextColor: panel.colors.accentText
            }
        }
    }

    Component {
        id: errorBlockComp
        Rectangle {
            readonly property var ctx: parent
            implicitHeight: errorTextItem.implicitHeight + 12
            radius: 6
            color: panel.colors.errorSurface
            border.width: 1
            border.color: panel.colors.errorBorder

            TextEdit {
                id: errorTextItem
                objectName: "blockText"
                anchors.fill: parent
                anchors.leftMargin: 9
                anchors.rightMargin: 9
                anchors.topMargin: 6
                anchors.bottomMargin: 6
                text: parent.ctx ? parent.ctx.body : ""
                textFormat: TextEdit.PlainText
                wrapMode: TextEdit.Wrap
                readOnly: true
                selectByMouse: true
                font.pixelSize: 12
                color: panel.colors.errorText
                selectionColor: panel.colors.accent
                selectedTextColor: panel.colors.accentText
            }
        }
    }

    Component {
        id: proseBlockComp
        Item {
            id: proseRow
            readonly property var ctx: parent
            readonly property bool isList: Boolean(ctx && ctx.isAssistant && ctx.kind === "list")
            readonly property bool isHeading: Boolean(ctx && ctx.isAssistant && ctx.kind === "heading")
            implicitHeight: proseText.implicitHeight

            Text {
                visible: proseRow.isList
                anchors.left: parent.left
                anchors.top: parent.top
                width: 12
                text: "•"
                textFormat: Text.PlainText
                font.pixelSize: 12
                font.bold: true
                color: panel.colors.sparkle
            }

            Text {
                id: proseText
                objectName: "blockText"
                anchors.left: parent.left
                anchors.leftMargin: proseRow.isList ? 12 : 0
                anchors.right: parent.right
                text: proseRow.ctx ? proseRow.ctx.body : ""
                textFormat: (proseRow.ctx && proseRow.ctx.styled) ? Text.StyledText : Text.PlainText
                wrapMode: Text.Wrap
                font.pixelSize: proseRow.isHeading ? 13 : 12
                font.bold: proseRow.isHeading
                lineHeight: proseRow.isHeading ? 1.2 : 1.25
                color: panel.colors.text
                onLinkActivated: {}
            }
        }
    }

    Component {
        id: codeBlockComp
        Rectangle {
            id: codeBox
            readonly property var ctx: parent
            readonly property string kind: ctx ? ctx.kind : "code"
            readonly property string lang: ctx ? ctx.lang : ""
            readonly property string body: ctx ? ctx.body : ""
            implicitHeight: codeCol.implicitHeight
            radius: 7
            color: kind === "diff" ? panel.colors.diffSurface : panel.colors.codeSurface
            border.width: 1
            border.color: panel.colors.codeBorder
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
                    color: panel.colors.codeHeader

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: 9
                        anchors.verticalCenter: parent.verticalCenter
                        text: codeBox.lang || (codeBox.kind === "diff" ? "diff" : (codeBox.kind === "table" ? "bảng" : "code"))
                        textFormat: Text.PlainText
                        font.family: "monospace"
                        font.pixelSize: 10
                        color: panel.colors.muted
                    }

                    C.ToolButton {
                        id: copyBtn
                        objectName: codeBox.kind === "code" ? "copyCode" : "copyDiff"
                        visible: codeBox.kind === "code" || codeBox.kind === "diff"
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
                            color: codeBox.copied ? panel.colors.sparkle : panel.colors.text
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                        }
                        background: Rectangle {
                            radius: 4
                            color: copyBtn.hovered || copyBtn.down ? panel.colors.button : "transparent"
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
                        color: panel.colors.codeBorder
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
                        text: codeBox.body
                        textFormat: TextEdit.PlainText
                        wrapMode: TextEdit.NoWrap
                        readOnly: true
                        selectByMouse: true
                        font.family: "monospace"
                        font.pixelSize: 11
                        color: panel.colors.text
                        selectionColor: panel.colors.accent
                        selectedTextColor: panel.colors.accentText
                    }
                }
            }
        }
    }

    ListView {
        id: transcript
        objectName: "transcript"
        anchors.fill: parent
        anchors.margins: 1
        clip: true
        topMargin: 8
        bottomMargin: 8
        boundsBehavior: Flickable.StopAtBounds
        model: blockModel
        C.ScrollBar.vertical: C.ScrollBar {
            policy: C.ScrollBar.AsNeeded
        }

        onContentYChanged: {
            if (panel.autoScrolling)
                return
            if (panel.isNearEnd()) {
                panel.followTail = true
                panel.hasNewMessages = false
            } else if (!tailLayout.running || moving) {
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

        delegate: Item {
            id: rowItem
            width: ListView.view ? ListView.view.width : 0
            implicitHeight: rowCol.implicitHeight + topGap + 2
            readonly property real topGap: model.newConv ? 10 : (model.firstInMsg && index > 0 ? 10 : 3)
            readonly property bool isUser: model.role === "user"
            readonly property bool isNotice: model.role === "notice"
            readonly property bool isAssistant: model.role === "assistant"
            readonly property bool isError: model.kind === "error"
            readonly property bool isCodeLike: isAssistant && (model.kind === "code" || model.kind === "diff" || model.kind === "table")

            Column {
                id: rowCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.top: parent.top
                anchors.topMargin: rowItem.topGap
                spacing: 3

                Rectangle {
                    visible: model.newConv
                    width: parent.width
                    height: 1
                    color: panel.colors.codeBorder
                }

                Item {
                    visible: model.firstInMsg && !rowItem.isNotice
                    width: parent.width
                    height: roleRow.implicitHeight

                    Row {
                        id: roleRow
                        spacing: 4
                        anchors.right: rowItem.isUser ? parent.right : undefined
                        anchors.left: rowItem.isUser ? undefined : parent.left

                        Text {
                            visible: rowItem.isAssistant
                            text: "✦"
                            textFormat: Text.PlainText
                            font.pixelSize: 11
                            color: panel.colors.sparkle
                        }
                        Text {
                            text: rowItem.isUser ? "Bạn" : (rowItem.isAssistant ? "Gemini" : model.role)
                            textFormat: Text.PlainText
                            font.pixelSize: 10
                            font.bold: true
                            color: rowItem.isAssistant ? panel.colors.sparkle : panel.colors.muted
                        }
                    }
                }

                Loader {
                    id: bodyLoader
                    width: parent.width
                    readonly property string body: model.body
                    readonly property string kind: model.kind
                    readonly property string lang: model.lang
                    readonly property bool isAssistant: rowItem.isAssistant
                    readonly property bool styled: model.styled
                    sourceComponent: rowItem.isUser
                        ? userBlockComp
                        : (rowItem.isNotice && !rowItem.isError
                            ? noticeBlockComp
                            : (rowItem.isError
                                ? errorBlockComp
                                : (rowItem.isCodeLike ? codeBlockComp : proseBlockComp)))
                }
            }
        }

        footer: Item {
            width: transcript.width
            height: panel.hasPreview ? previewCol.implicitHeight + (panel.blockCount > 0 ? 10 : 4) : 0
            implicitHeight: height
            visible: panel.hasPreview

            onHeightChanged: {
                if (panel.followTail && !panel.autoScrolling)
                    panel.scheduleTailLayout()
            }

            Column {
                id: previewCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                anchors.top: parent.top
                anchors.topMargin: panel.blockCount > 0 ? 8 : 2
                spacing: 3

                Row {
                    spacing: 4
                    Text {
                        text: "✦"
                        textFormat: Text.PlainText
                        font.pixelSize: 11
                        color: panel.colors.sparkle
                    }
                    Text {
                        text: "Gemini"
                        textFormat: Text.PlainText
                        font.pixelSize: 10
                        font.bold: true
                        color: panel.colors.sparkle
                    }
                }

                Column {
                    width: parent.width
                    spacing: 0

                    Repeater {
                        model: previewModel
                        Text {
                            width: parent.width
                            text: model.chunkText
                            textFormat: Text.PlainText
                            wrapMode: Text.Wrap
                            font.pixelSize: 12
                            color: panel.colors.text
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
        text: "Tin mới ↓"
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
            border.color: panel.colors.field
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
