import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

AiPopup {
    id: popup
    objectName: "aiMention"

    property bool composing: false
    property var matches: []
    property var decoratedFolders: []
    property bool hasReply: false
    property bool partial: false
    property int currentIndex: 0
    property int debounceMs: 120
    property string pendingQuery: ""
    property bool findPending: false
    property bool suppressCloseSignal: false

    signal findRequested(string query)
    signal pickRequested(int index)
    signal chooseFoldersRequested()
    signal closedExternally()

    readonly property bool noFolder: hasReply && decoratedFolders.length === 0
    readonly property bool isEmpty: hasReply && decoratedFolders.length > 0 && matches.length === 0
    readonly property bool showResults: matches.length > 0
    readonly property bool showPartial: hasReply && partial && decoratedFolders.length > 0

    readonly property real rowHeight: 36
    readonly property real headerHeight: 24
    readonly property real statusHeight: 30
    readonly property real partialChrome: showPartial ? (4 + 1 + statusHeight) : 0
    // Where not even one row fits, the menu scrolls.
    readonly property real maxListHeight: Math.max(rowHeight, Math.min(5 * rowHeight,
        room - topPadding - bottomPadding - headerHeight - partialChrome))
    readonly property real listViewHeight: showResults
        ? Math.min(matches.length * rowHeight, maxListHeight)
        : 0
    readonly property bool hasOverflow: showResults && resultsList.contentHeight > resultsList.height + 0.5

    // The composer keeps the focus and walks the list.
    focus: false
    menuWidth: theme.mention
    bodyHeight: headerHeight
        + (showResults ? listViewHeight : 0)
        + (noFolder ? (statusHeight + rowHeight) : 0)
        + (isEmpty ? statusHeight : 0)
        + partialChrome
    closePolicy: C.Popup.CloseOnPressOutsideParent

    function scheduleFind(query) {
        pendingQuery = String(query)
        findPending = true
        if (composing) {
            findTimer.stop()
            return
        }
        findTimer.restart()
    }

    function pauseFind() {
        if (findTimer.running) {
            findPending = true
            findTimer.stop()
        }
    }

    function resumeFind() {
        if (opened && !composing && findPending && !findTimer.running)
            findTimer.restart()
    }

    function stopFind() {
        findPending = false
        findTimer.stop()
    }

    function closeSilently() {
        stopFind()
        if (!visible && !opened)
            return
        suppressCloseSignal = true
        close()
        suppressCloseSignal = false
    }

    function moveSelection(delta) {
        if (!showResults || matches.length === 0)
            return
        currentIndex = (currentIndex + delta + matches.length) % matches.length
        resultsList.positionViewAtIndex(currentIndex, ListView.Contain)
        sayMark()
    }

    function spoken(match) {
        const where = location(match)
        return String(match.Name || "") + (where.length > 0 ? ", " + where : "")
    }

    function sayMark() {
        const match = opened ? selectedMatch() : null
        if (match)
            say(spoken(match) + ", " + (currentIndex + 1) + "/" + matches.length)
    }

    function selectedMatch() {
        if (!showResults || currentIndex < 0 || currentIndex >= matches.length)
            return null
        return matches[currentIndex]
    }

    function folderLabel(folderId) {
        const id = String(folderId || "")
        for (let i = 0; i < decoratedFolders.length; ++i) {
            if (decoratedFolders[i].folderId === id)
                return decoratedFolders[i].mentionLabel
        }
        return ""
    }

    // Files with the same name differ only in their folder.
    function location(match) {
        const label = folderLabel(match.Folder)
        const rel = String(match.Rel || "")
        const slash = rel.lastIndexOf("/")
        if (slash < 0 || matches.filter(m => m.Name === match.Name).length < 2)
            return label
        return label + "/" + rel.slice(0, slash)
    }

    function fileGlyph(name) {
        const lower = String(name || "").toLowerCase()
        if (lower.endsWith(".pdf"))
            return "pdf"
        if (lower.endsWith(".png") || lower.endsWith(".jpg") || lower.endsWith(".jpeg"))
            return "image"
        return "file"
    }

    onMatchesChanged: {
        currentIndex = 0
        if (resultsList.count > 0)
            resultsList.positionViewAtIndex(0, ListView.Beginning)
        // Once the rest of the answer is in too.
        Qt.callLater(popup.sayMark)
    }

    onClosed: {
        stopFind()
        if (!suppressCloseSignal)
            closedExternally()
    }

    Component.onDestruction: stopFind()

    Timer {
        id: findTimer
        objectName: "aiMentionFindTimer"
        interval: popup.debounceMs
        repeat: false
        running: false
        onTriggered: {
            if (popup.opened && !popup.composing) {
                popup.findPending = false
                popup.findRequested(popup.pendingQuery)
            }
        }
    }

    Text {
        id: headerLabel
        objectName: "aiMentionLabel"
        width: parent.width
        height: popup.headerHeight
        leftPadding: 8
        rightPadding: 8
        text: "Tìm tệp bằng @"
        textFormat: Text.PlainText
        elide: Text.ElideRight
        verticalAlignment: Text.AlignVCenter
        font.family: popup.theme.sansFamily
        font.pixelSize: popup.theme.metaSize
        font.weight: Font.DemiBold
        color: popup.theme.secondary
    }

    // Results list with thin vertical scrollbar when overflowing.
    Item {
        id: listFrame
        visible: popup.showResults
        x: 0
        y: popup.headerHeight
        width: parent.width
        height: popup.listViewHeight

        ListView {
            id: resultsList
            objectName: "aiMentionList"
            x: 0
            y: 0
            width: Math.max(0, parent.width - (popup.hasOverflow ? 8 : 0))
            height: parent.height
            clip: true
            activeFocusOnTab: false
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height + 0.5
            model: popup.showResults ? popup.matches : null

            // ListView sets y of its delegates; root height matches rowHeight.
            delegate: Rectangle {
                id: rowRect
                objectName: "aiMentionRow"
                required property var modelData
                required property int index
                readonly property bool isActive: popup.currentIndex === index
                readonly property string fileName: String(modelData && modelData.Name !== undefined ? modelData.Name : "")
                readonly property string locText: modelData ? popup.location(modelData) : ""

                width: resultsList.width
                height: popup.rowHeight
                // The software renderer ignores an empty clip and draws a row just past the edge.
                opacity: y < resultsList.contentY + resultsList.height && y + height > resultsList.contentY ? 1 : 0
                radius: popup.theme.button
                color: isActive ? popup.theme.bubble : "transparent"
                border.width: 0
                Accessible.role: Accessible.ListItem
                Accessible.name: modelData ? popup.spoken(modelData) : ""
                Accessible.selectable: true
                Accessible.selected: isActive
                Accessible.onPressAction: popup.pickRequested(index)

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 8

                    AiGlyph {
                        Layout.preferredWidth: 16
                        Layout.preferredHeight: 16
                        Layout.alignment: Qt.AlignVCenter
                        name: popup.fileGlyph(rowRect.fileName)
                        width: 16
                        color: rowRect.isActive ? popup.theme.accent : popup.theme.text
                    }

                    // The name's own width where it fits; it is what gets cut.
                    Item {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.alignment: Qt.AlignVCenter
                        implicitHeight: popup.theme.labelLine

                        Text {
                            objectName: "aiMentionName"
                            width: Math.min(implicitWidth, parent.width)
                            text: rowRect.fileName
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.family: popup.theme.sansFamily
                            font.pixelSize: popup.theme.labelSize
                            font.weight: Font.Medium
                            lineHeightMode: Text.FixedHeight
                            lineHeight: popup.theme.labelLine
                            color: rowRect.isActive ? popup.theme.accent : popup.theme.text
                        }
                    }

                    Text {
                        objectName: "aiMentionLocation"
                        visible: rowRect.locText.length > 0
                        Layout.maximumWidth: Math.round(rowRect.width * 0.45)
                        Layout.alignment: Qt.AlignVCenter
                        text: rowRect.locText
                        textFormat: Text.PlainText
                        elide: Text.ElideMiddle
                        horizontalAlignment: Text.AlignRight
                        maximumLineCount: 1
                        font.family: popup.theme.sansFamily
                        font.pixelSize: popup.theme.metaSize
                        lineHeightMode: Text.FixedHeight
                        lineHeight: popup.theme.metaLine
                        color: popup.theme.secondary
                    }
                }

                Connections {
                    target: popup
                    function onStirred(where) {
                        if (popup.under(rowRect, where))
                            popup.currentIndex = rowRect.index
                    }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: popup.pickRequested(rowRect.index)
                }
            }
        }

        Rectangle {
            id: vTrack
            visible: popup.hasOverflow
            x: parent.width - 4
            y: 0
            width: 4
            height: parent.height
            radius: 2
            color: popup.theme.hairline

            Rectangle {
                readonly property real ratio: resultsList.contentHeight > 0
                    ? Math.min(1, resultsList.height / resultsList.contentHeight)
                    : 1
                readonly property real maxY: Math.max(0, vTrack.height - height)
                readonly property real scrollRange: Math.max(1, resultsList.contentHeight - resultsList.height)
                width: 4
                height: Math.max(16, Math.round(vTrack.height * ratio))
                y: Math.round(maxY * Math.max(0, Math.min(1, resultsList.contentY / scrollRange)))
                radius: 2
                color: popup.theme.outline
            }
        }
    }

    // No-folder state.
    Item {
        visible: popup.noFolder
        x: 0
        y: popup.headerHeight
        width: parent.width
        height: popup.statusHeight + popup.rowHeight

        RowLayout {
            x: 10
            y: 0
            width: Math.max(0, parent.width - 20)
            height: popup.statusHeight
            spacing: 8

            AiGlyph {
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.alignment: Qt.AlignVCenter
                name: "folderPlain"
                color: popup.theme.accent
            }

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: "Bạn chưa thêm thư mục."
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.pixelSize: 13
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.text
            }
        }

        Rectangle {
            objectName: "aiMentionChooseFolder"
            x: 0
            y: popup.statusHeight
            width: parent.width
            height: popup.rowHeight
            radius: popup.theme.button
            color: popup.theme.hover
            border.width: 0

            Text {
                x: 10
                width: Math.max(0, parent.width - 20)
                anchors.verticalCenter: parent.verticalCenter
                text: "Chọn thư mục…"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.pixelSize: 13
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.accent
            }

            MouseArea {
                anchors.fill: parent
                onClicked: popup.chooseFoldersRequested()
            }
        }
    }

    // Empty state.
    RowLayout {
        visible: popup.isEmpty
        x: 10
        y: popup.headerHeight
        width: Math.max(0, parent.width - 20)
        height: popup.statusHeight
        spacing: 8

        AiGlyph {
            Layout.preferredWidth: 18
            Layout.preferredHeight: 18
            Layout.alignment: Qt.AlignVCenter
            name: "find"
            color: popup.theme.accent
        }

        Text {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            text: "Không tìm thấy tệp."
            textFormat: Text.PlainText
            elide: Text.ElideRight
            maximumLineCount: 1
            font.pixelSize: 13
            lineHeightMode: Text.FixedHeight
            lineHeight: 18
            color: popup.theme.text
        }
    }

    // Partial search footer.
    Item {
        visible: popup.showPartial
        x: 0
        y: popup.bodyHeight - (1 + popup.statusHeight)
        width: parent.width
        height: 1 + popup.statusHeight

        Rectangle {
            x: 0
            y: 0
            width: parent.width
            height: 1
            color: popup.theme.hairline
        }

        RowLayout {
            x: 10
            y: 1
            width: Math.max(0, parent.width - 20)
            height: popup.statusHeight
            spacing: 8

            AiGlyph {
                Layout.preferredWidth: 18
                Layout.preferredHeight: 18
                Layout.alignment: Qt.AlignVCenter
                name: "warn"
                color: popup.theme.accent
            }

            Text {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                text: "Mới tìm trong một phần thư mục"
                textFormat: Text.PlainText
                elide: Text.ElideRight
                maximumLineCount: 1
                font.pixelSize: 13
                lineHeightMode: Text.FixedHeight
                lineHeight: 18
                color: popup.theme.text
            }
        }
    }
}
