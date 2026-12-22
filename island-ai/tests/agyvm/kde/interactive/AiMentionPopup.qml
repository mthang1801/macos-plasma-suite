import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts

C.Popup {
    id: popup
    objectName: "aiMention"

    required property QtObject theme
    property bool compact: true
    property real maxWidth: 346
    property real maxHeight: 237
    property real bottomOffset: 0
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

    readonly property real rowHeight: 34
    readonly property real headerHeight: 22
    readonly property real statusHeight: 30
    readonly property real padTotal: 14 // 2 * (1 px border + 6 px padding)
    readonly property real partialChrome: showPartial ? (4 + 1 + statusHeight) : 0
    readonly property real maxListHeight: Math.max(0, Math.min(5 * rowHeight, maxHeight - padTotal - headerHeight - partialChrome))
    readonly property real listViewHeight: showResults
        ? Math.min(matches.length * rowHeight, maxListHeight)
        : 0
    readonly property real bodyHeight: headerHeight
        + (showResults ? listViewHeight : 0)
        + (noFolder ? (statusHeight + rowHeight) : 0)
        + (isEmpty ? statusHeight : 0)
        + partialChrome
    readonly property bool hasOverflow: showResults && resultsList.contentHeight > resultsList.height + 0.5

    focus: false
    modal: false
    enter: null
    // Empty, not null: org.kde.desktop reads popup.exit.running.
    exit: Transition {}
    x: 0
    y: -height - 6 - bottomOffset
    width: compact ? maxWidth : Math.min(382, maxWidth)
    implicitHeight: bodyHeight + padTotal
    height: implicitHeight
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
    closePolicy: C.Popup.CloseOnPressOutsideParent

    background: Rectangle {
        radius: 14
        color: popup.theme.card
        border.width: 1
        border.color: popup.theme.line
    }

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
            return "clip"
        return "doc"
    }

    onMatchesChanged: {
        currentIndex = 0
        if (resultsList.count > 0)
            resultsList.positionViewAtIndex(0, ListView.Beginning)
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

    contentItem: Item {
        id: contentRoot
        implicitWidth: Math.max(0, popup.width - popup.padTotal)
        implicitHeight: popup.bodyHeight

        Text {
            id: headerLabel
            x: 10
            y: 0
            width: Math.max(0, parent.width - 20)
            height: popup.headerHeight
            text: "Tìm tệp bằng @"
            textFormat: Text.PlainText
            font.pixelSize: 13
            font.weight: Font.DemiBold
            lineHeightMode: Text.FixedHeight
            lineHeight: 18
            verticalAlignment: Text.AlignVCenter
            color: popup.theme.sub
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
                    radius: 10
                    color: isActive ? popup.theme.bg : "transparent"
                    border.width: 0

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 10
                        anchors.rightMargin: 10
                        spacing: 8

                        AiGlyph {
                            Layout.preferredWidth: 16
                            Layout.preferredHeight: 16
                            Layout.alignment: Qt.AlignVCenter
                            name: popup.fileGlyph(rowRect.fileName)
                            color: rowRect.isActive ? popup.theme.accent : popup.theme.fg
                        }

                        Text {
                            Layout.fillWidth: true
                            Layout.minimumWidth: 0
                            Layout.alignment: Qt.AlignVCenter
                            text: rowRect.fileName
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: rowRect.isActive ? popup.theme.accent : popup.theme.fg
                        }

                        Text {
                            visible: rowRect.locText.length > 0
                            Layout.maximumWidth: Math.round(rowRect.width * 0.45)
                            Layout.alignment: Qt.AlignVCenter
                            text: rowRect.locText
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                            horizontalAlignment: Text.AlignRight
                            maximumLineCount: 1
                            font.pixelSize: 13
                            lineHeightMode: Text.FixedHeight
                            lineHeight: 18
                            color: rowRect.isActive ? popup.theme.accent : popup.theme.sub
                        }
                    }

                    MouseArea {
                        anchors.fill: parent
                        hoverEnabled: true
                        onEntered: popup.currentIndex = rowRect.index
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
                radius: 3
                color: popup.theme.bg

                Rectangle {
                    readonly property real ratio: resultsList.contentHeight > 0
                        ? Math.min(1, resultsList.height / resultsList.contentHeight)
                        : 1
                    readonly property real maxY: Math.max(0, vTrack.height - height)
                    readonly property real scrollRange: Math.max(1, resultsList.contentHeight - resultsList.height)
                    width: 4
                    height: Math.max(16, Math.round(vTrack.height * ratio))
                    y: Math.round(maxY * Math.max(0, Math.min(1, resultsList.contentY / scrollRange)))
                    radius: 3
                    color: popup.theme.line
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
                    name: "folder"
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
                    color: popup.theme.fg
                }
            }

            Rectangle {
                objectName: "aiMentionChooseFolder"
                x: 0
                y: popup.statusHeight
                width: parent.width
                height: popup.rowHeight
                radius: 10
                color: popup.theme.bg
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
                color: popup.theme.fg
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
                color: popup.theme.line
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
                    color: popup.theme.fg
                }
            }
        }
    }
}
