import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as C
import QtTest
import "AiDraft.js" as AiDraft

Item {
    id: scene
    width: 900
    height: 860

    property int afterAnimatingCount: 0
    property int frameSwappedCount: 0
    property int dismissClicks: 0

    // Stub host mirroring IslandMorphWindow.qml's sizing contract without org.kde.layershell.
    Item {
        id: morphHost
        anchors.fill: parent

        property string resolvedTab: "media"
        property int popupWidth: 348
        property int paddingMenu: 6
        property int shadowPad: 16
        property int screenW: 900
        property int screenH: 860
        property int desktopAvailW: 900
        property int desktopAvailH: 860
        property rect availableScreenRect: Qt.rect(0, 0, 0, 0)
        property int anchorTopY: 3
        property real pillCenterX: 450
        property bool hostVisible: true
        property bool isExpanded: true
        property bool morphSettled: true
        property bool animEnabled: false
        property int liveStubHeight: 180
        property int shelfStubHeight: 150
        property int collapsedCenterOffsetX: 0
        property int syncAiLoaderCalls: 0

        readonly property bool popupSettled: hostVisible && isExpanded && morphSettled
        readonly property bool aiResizable: resolvedTab === "ai"
        readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
        readonly property int naturalExpandedWidth: clampedPopupWidth + (paddingMenu * 2) + 8
        readonly property int naturalExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)
        readonly property int clampedExpandedWidth: aiResizable ? Math.round(aiResizeModel.effectiveWidth) : naturalExpandedWidth
        readonly property int targetExpandedHeight: aiResizable ? Math.round(aiResizeModel.effectiveHeight) : naturalExpandedHeight
        readonly property int targetWindowWidth: clampedExpandedWidth + (shadowPad * 2)
        readonly property int targetWindowHeight: Math.max(400, targetExpandedHeight + (shadowPad * 2))
        readonly property bool hasAvailableScreenRect: availableScreenRect.width > 0 && availableScreenRect.height > 0
        readonly property int availableScreenLeft: hasAvailableScreenRect ? Math.max(0, Math.round(availableScreenRect.x)) : 0
        readonly property int availableScreenWidth: hasAvailableScreenRect
            ? Math.round(availableScreenRect.width)
            : (desktopAvailW > 0 ? Math.min(screenW, desktopAvailW) : screenW)
        readonly property int availableScreenBottomY: hasAvailableScreenRect
            ? Math.round(availableScreenRect.y + availableScreenRect.height)
            : (desktopAvailH > 0 ? Math.min(screenH, desktopAvailH) : screenH)

        property int committedWindowWidth: 0
        property int committedWindowHeight: 0
        readonly property int _aiWindowWidth: committedWindowWidth > 0 ? committedWindowWidth : targetWindowWidth
        readonly property int _aiWindowHeight: committedWindowHeight > 0 ? committedWindowHeight : targetWindowHeight
        property int anchorLeftX: 0
        property bool sizeCommitPending: false
        property Item _aiLoaderItem: null
        property int widthCommitsThisFrame: 0
        property int heightCommitsThisFrame: 0
        property int maxWidthCommitsPerFrame: 0
        property int maxHeightCommitsPerFrame: 0
        property int totalCommitEvents: 0

        function resetCommitStats() {
            widthCommitsThisFrame = 0
            heightCommitsThisFrame = 0
            maxWidthCommitsPerFrame = 0
            maxHeightCommitsPerFrame = 0
            totalCommitEvents = 0
        }

        function syncAiLoaderLayout() {
            syncAiLoaderCalls++
            let found = null
            const kids = contentCol.children
            for (let i = 0; i < kids.length; ++i) {
                if (kids[i] && kids[i].objectName === "aiTrialLoader") {
                    found = kids[i]
                    break
                }
            }
            _aiLoaderItem = found
            if (found)
                found.Layout.fillHeight = morphHost.aiResizable
        }

        function computeCenterOffset(centerX, pillW, winW) {
            const w = (winW !== undefined && winW > 0) ? winW : targetWindowWidth
            const winCenterX = anchorLeftX + (w / 2)
            const maxOffset = Math.max(0, Math.floor((w - Math.max(54, pillW)) / 2) - 4)
            const raw = Math.round((centerX || winCenterX) - winCenterX)
            return Math.max(-maxOffset, Math.min(maxOffset, raw))
        }

        function computeAnchorLeftX(winW) {
            const minLeft = hasAvailableScreenRect ? availableScreenLeft : 0
            const effScreenW = hasAvailableScreenRect ? availableScreenWidth : screenW
            const maxLeft = Math.max(minLeft, Math.round(minLeft + effScreenW - winW))
            return Math.max(minLeft, Math.min(maxLeft, Math.round(pillCenterX - (winW / 2))))
        }

        function applyPendingWindowGeometry() {
            sizeCommitPending = false
            if (!aiResizable)
                return
            const nextW = Math.round(aiResizeModel.effectiveWidth) + (shadowPad * 2)
            const nextH = Math.max(400, Math.round(aiResizeModel.effectiveHeight) + (shadowPad * 2))
            let changed = false
            if (nextW !== committedWindowWidth) {
                committedWindowWidth = nextW
                widthCommitsThisFrame++
                if (widthCommitsThisFrame > maxWidthCommitsPerFrame)
                    maxWidthCommitsPerFrame = widthCommitsThisFrame
                changed = true
            }
            if (nextH !== committedWindowHeight) {
                committedWindowHeight = nextH
                heightCommitsThisFrame++
                if (heightCommitsThisFrame > maxHeightCommitsPerFrame)
                    maxHeightCommitsPerFrame = heightCommitsThisFrame
                changed = true
            }
            const nextLeft = computeAnchorLeftX(nextW)
            if (nextLeft !== anchorLeftX) {
                anchorLeftX = nextLeft
                collapsedCenterOffsetX = computeCenterOffset(pillCenterX, 68, nextW)
            }
            if (changed)
                totalCommitEvents++
        }

        function scheduleWindowGeometryCommit() {
            if (!aiResizable)
                return
            if (!hostVisible) {
                applyPendingWindowGeometry()
                return
            }
            sizeCommitPending = true
            if (scene.Window.window)
                scene.Window.window.update()
        }

        function onFrameTick() {
            if (hostVisible && sizeCommitPending)
                applyPendingWindowGeometry()
            widthCommitsThisFrame = 0
            heightCommitsThisFrame = 0
        }

        function triggerScreenChange(newW, newH) {
            screenW = newW
            screenH = newH
            desktopAvailW = newW
            desktopAvailH = newH
            availableScreenRect = Qt.rect(0, 0, 0, 0)
            aiResizeModel.reset()
            committedWindowWidth = 0
            committedWindowHeight = 0
            if (aiResizable)
                applyPendingWindowGeometry()
        }

        onTargetWindowWidthChanged: scheduleWindowGeometryCommit()
        onTargetWindowHeightChanged: scheduleWindowGeometryCommit()
        onAiResizableChanged: {
            syncAiLoaderLayout()
            if (aiResizable) {
                applyPendingWindowGeometry()
            } else {
                sizeCommitPending = false
                if (aiResizeModel.dragging)
                    aiResizeModel.end()
                const nonAiWinW = naturalExpandedWidth + (shadowPad * 2)
                const maxLeft = Math.max(0, Math.round(screenW - nonAiWinW))
                anchorLeftX = Math.max(0, Math.min(maxLeft, Math.round(pillCenterX - (nonAiWinW / 2))))
                collapsedCenterOffsetX = computeCenterOffset(pillCenterX, 68, nonAiWinW)
            }
        }
        onHostVisibleChanged: {
            if (!hostVisible) {
                if (aiResizeModel.dragging)
                    aiResizeModel.end()
                if (sizeCommitPending)
                    applyPendingWindowGeometry()
            }
        }
        Component.onCompleted: {
            anchorLeftX = computeAnchorLeftX(targetWindowWidth)
            syncAiLoaderLayout()
            if (aiResizable)
                applyPendingWindowGeometry()
        }

        AiResizeModel {
            id: aiResizeModel
            minWidth: morphHost.naturalExpandedWidth
            minHeight: morphHost.naturalExpandedHeight
            maxWidth: 600
            maxHeight: 800
            availableWidth: Math.max(0, morphHost.availableScreenWidth - (morphHost.shadowPad * 2))
            availableHeight: Math.max(0, morphHost.availableScreenBottomY - morphHost.anchorTopY - (morphHost.shadowPad * 2))
        }

        // Emulated LayerShell window bounds placed at (anchorLeftX, anchorTopY).
        Item {
            id: winSurface
            visible: morphHost.hostVisible
            x: morphHost.anchorLeftX
            y: morphHost.anchorTopY
            width: morphHost.aiResizable ? morphHost._aiWindowWidth : morphHost.targetWindowWidth
            height: morphHost.aiResizable ? morphHost._aiWindowHeight : morphHost.targetWindowHeight

            MouseArea {
                id: dismissArea
                anchors.fill: parent
                onClicked: scene.dismissClicks++
            }

            Rectangle {
                id: islandBody
                objectName: "islandBody"
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                width: morphHost.isExpanded ? morphHost.clampedExpandedWidth : 68
                height: morphHost.isExpanded ? morphHost.targetExpandedHeight : 24
                radius: 24
                clip: true
                color: "#191e27"

                Behavior on width {
                    enabled: morphHost.animEnabled && !aiResizeModel.dragging
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }
                Behavior on height {
                    enabled: morphHost.animEnabled && !aiResizeModel.dragging
                    NumberAnimation { duration: 180; easing.type: Easing.OutCubic }
                }

                MouseArea {
                    anchors.fill: parent
                    onClicked: mouse => { mouse.accepted = true }
                }

                Item {
                    id: contentWrapper
                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    width: morphHost.clampedExpandedWidth
                    height: morphHost.targetExpandedHeight

                    ColumnLayout {
                        id: contentCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.top: parent.top
                        anchors.leftMargin: 12
                        anchors.rightMargin: 12
                        anchors.topMargin: 6
                        height: (morphHost.aiResizable && morphHost._aiLoaderItem !== null)
                            ? Math.max(contentCol.implicitHeight, contentWrapper.height - 28)
                            : contentCol.implicitHeight
                        spacing: 8
                        onChildrenChanged: morphHost.syncAiLoaderLayout()

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: 12
                        }

                        Item {
                            Layout.fillWidth: true
                            implicitHeight: 30
                        }

                        Item {
                            objectName: "mediaStub"
                            visible: morphHost.resolvedTab === "media"
                            Layout.fillWidth: true
                            implicitHeight: 220
                        }

                        Item {
                            objectName: "liveStub"
                            visible: morphHost.resolvedTab === "live"
                            Layout.fillWidth: true
                            implicitHeight: morphHost.liveStubHeight
                        }

                        Item {
                            objectName: "privacyStub"
                            visible: morphHost.resolvedTab === "privacy"
                            Layout.fillWidth: true
                            implicitHeight: 140
                        }

                        Item {
                            objectName: "timerStub"
                            visible: morphHost.resolvedTab === "timer"
                            Layout.fillWidth: true
                            implicitHeight: 160
                        }

                        Loader {
                            id: aiTrialLoader
                            objectName: "aiTrialLoader"
                            Layout.fillWidth: true
                            Layout.fillHeight: morphHost.aiResizable
                            active: false
                            visible: morphHost.resolvedTab === "ai"
                        }

                        Item {
                            objectName: "shelfStub"
                            visible: morphHost.resolvedTab === "shelf"
                            Layout.fillWidth: true
                            implicitHeight: morphHost.shelfStubHeight
                        }
                    }
                }
            }

            // Wrapper sits 8 px outside islandBody in the 16 px shadowPad margin.
            Item {
                id: handlesWrap
                anchors.left: islandBody.left
                anchors.leftMargin: -8
                anchors.right: islandBody.right
                anchors.rightMargin: -8
                anchors.top: islandBody.top
                anchors.bottom: islandBody.bottom
                anchors.bottomMargin: -8

                Loader {
                    id: handlesLoader
                    anchors.fill: parent
                    onLoaded: {
                        if (item)
                            item.active = Qt.binding(() => morphHost.aiResizable && morphHost.popupSettled)
                    }
                    Component.onCompleted: {
                        setSource(Qt.resolvedUrl("AiResizeHandles.qml"), { model: aiResizeModel })
                    }
                }
            }
        }
    }

    Connections {
        target: scene.Window.window
        function onAfterAnimating() {
            scene.afterAnimatingCount++
            morphHost.onFrameTick()
        }
        function onFrameSwapped() {
            scene.frameSwappedCount++
        }
    }

    TestCase {
        name: "AiResizeHost"
        when: windowShown

        function findAll(node, pred, out, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                findAll(node.contentItem, pred, out, seen, includeHidden)
            if (node.footerItem)
                findAll(node.footerItem, pred, out, seen, includeHidden)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findAll(node.data[i], pred, out, seen, includeHidden)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen, includeHidden)
            return out
        }

        function findOne(root, name, includeHidden) {
            const hits = findAll(root, n => n.objectName === name, [], [], Boolean(includeHidden))
            compare(hits.length, 1, "Expected exactly one node named " + name)
            return hits[0]
        }

        function findComposer(chat) {
            const views = findAll(chat, n => n instanceof C.ScrollView, [], [], false)
            for (let i = 0; i < views.length; ++i) {
                const areas = findAll(views[i], n => n instanceof C.TextArea && !n.readOnly, [], [], false)
                if (areas.length === 1)
                    return areas[0]
            }
            fail("Expected writable composer TextArea")
            return null
        }

        function findHandler(strip, kind) {
            for (let i = 0; strip.data && i < strip.data.length; ++i) {
                const obj = strip.data[i]
                if (obj instanceof kind)
                    return obj
            }
            return null
        }

        function boxInScene(item) {
            const p = item.mapToItem(scene, 0, 0)
            return { x: p.x, y: p.y, r: p.x + item.width, b: p.y + item.height, w: item.width, h: item.height }
        }

        function overlaps(a, b) {
            return a.x < b.r - 0.1 && a.r > b.x + 0.1 && a.y < b.b - 0.1 && a.b > b.y + 0.1
        }

        function waitFrames(n) {
            for (let i = 0; i < (n || 2); ++i) {
                const before = scene.afterAnimatingCount
                if (scene.Window.window)
                    scene.Window.window.update()
                tryVerify(() => scene.afterAnimatingCount > before, 1000, "Frame did not render")
            }
        }

        function init() {
            scene.dismissClicks = 0
            morphHost.animEnabled = false
            morphHost.screenW = 900
            morphHost.screenH = 860
            morphHost.desktopAvailW = 900
            morphHost.desktopAvailH = 860
            morphHost.availableScreenRect = Qt.rect(0, 0, 0, 0)
            morphHost.anchorTopY = 3
            morphHost.pillCenterX = 450
            morphHost.hostVisible = true
            morphHost.isExpanded = true
            morphHost.morphSettled = true
            morphHost.liveStubHeight = 180
            morphHost.shelfStubHeight = 150
            morphHost.collapsedCenterOffsetX = 0
            morphHost.syncAiLoaderCalls = 0
            morphHost.popupWidth = 348
            aiResizeModel.reset()
            morphHost.resolvedTab = "media"
            aiTrialLoader.setSource("")
            aiTrialLoader.active = false
            tryVerify(() => aiTrialLoader.item === null, 500)
            morphHost.committedWindowWidth = 0
            morphHost.committedWindowHeight = 0
            morphHost.sizeCommitPending = false
            morphHost.anchorLeftX = morphHost.computeAnchorLeftX(morphHost.targetWindowWidth)
            morphHost.resetCommitStats()
            waitForPolish(contentCol)
            waitFrames(2)
        }

        function cleanup() {
            if (aiResizeModel.dragging)
                aiResizeModel.end()
            aiTrialLoader.setSource("")
            aiTrialLoader.active = false
            morphHost.resolvedTab = "media"
            aiResizeModel.reset()
            AiDraft.clear()
        }

        function ensureHandlesReady() {
            tryVerify(() => handlesLoader.status === Loader.Ready || handlesLoader.status === Loader.Error, 1000)
            compare(handlesLoader.status, Loader.Ready,
                "AiResizeHandles.qml must load: " + (handlesLoader.status === Loader.Error ? "load error" : ""))
            verify(handlesLoader.item !== null, "AiResizeHandles instance must exist")
            return handlesLoader.item
        }

        function openAiTab() {
            ensureHandlesReady()
            morphHost.resolvedTab = "ai"
            aiTrialLoader.active = true
            aiTrialLoader.setSource("TrialChat.qml", { transportEnabled: false })
            tryVerify(() => aiTrialLoader.status === Loader.Ready || aiTrialLoader.status === Loader.Error, 1000)
            verify(aiTrialLoader.status === Loader.Ready && aiTrialLoader.item !== null,
                "TrialChat.qml must load in aiTrialLoader")
            morphHost.applyPendingWindowGeometry()
            waitForPolish(morphHost)
            waitFrames(2)
            return aiTrialLoader.item
        }

        function test_drag_right_grows_both_sides() {
            failOnWarning(/.*/)
            openAiTab()
            const handles = ensureHandlesReady()
            const right = findOne(handles, "aiResizeRight", false)
            const left = findOne(handles, "aiResizeLeft", false)
            const bl = findOne(handles, "aiResizeBottomLeft", false)
            const br = findOne(handles, "aiResizeBottomRight", false)
            const bottom = findOne(handles, "aiResizeBottom", false)

            compare(findHandler(left, HoverHandler).cursorShape, Qt.SizeHorCursor)
            compare(findHandler(right, HoverHandler).cursorShape, Qt.SizeHorCursor)
            compare(findHandler(bottom, HoverHandler).cursorShape, Qt.SizeVerCursor)
            compare(findHandler(bl, HoverHandler).cursorShape, Qt.SizeBDiagCursor)
            compare(findHandler(br, HoverHandler).cursorShape, Qt.SizeFDiagCursor)

            const w0 = islandBody.width
            const b0 = boxInScene(islandBody)
            const center0 = b0.x + b0.w / 2
            const anchor0 = morphHost.anchorLeftX

            // Drag right edge +20 px -> width grows +40 px symmetrically around pill center.
            const p = right.mapToItem(scene, right.width / 2, right.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x + 10, p.y)
            mouseMove(scene, p.x + 20, p.y)
            mouseRelease(scene, p.x + 20, p.y)
            waitFrames(3)

            compare(aiResizeModel.dragging, false)
            compare(islandBody.width, w0 + 40)
            compare(morphHost.anchorLeftX, anchor0 - 20)
            const b1 = boxInScene(islandBody)
            fuzzyCompare(b1.x, b0.x - 20, 1)
            fuzzyCompare(b1.r, b0.r + 20, 1)
            fuzzyCompare(b1.x + b1.w / 2, center0, 1)
            compare(scene.dismissClicks, 0, "Dragging resize handle must not trigger dismiss")

            // Drag left edge -15 px -> width grows another +30 px symmetrically.
            const pl = left.mapToItem(scene, left.width / 2, left.height / 2)
            mousePress(scene, pl.x, pl.y)
            mouseMove(scene, pl.x - 15, pl.y)
            mouseRelease(scene, pl.x - 15, pl.y)
            waitFrames(3)

            compare(islandBody.width, w0 + 70)
            fuzzyCompare(boxInScene(islandBody).x + boxInScene(islandBody).w / 2, center0, 1)
            compare(scene.dismissClicks, 0)
        }

        function test_drag_bottom_grows_height() {
            failOnWarning(/.*/)
            const chat = openAiTab()
            const handles = ensureHandlesReady()
            const bottom = findOne(handles, "aiResizeBottom", false)
            const header = findOne(chat, "aiHeaderTitle", false)
            const composer = findOne(chat, "aiComposer", false)
            const transcript = findOne(chat, "transcript", false)

            const h0 = islandBody.height
            const top0 = boxInScene(islandBody).y
            const headerH0 = header.height
            const composerH0 = composer.height
            const transcriptH0 = transcript.height

            const p = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x, p.y + 40)
            mouseMove(scene, p.x, p.y + 80)
            mouseRelease(scene, p.x, p.y + 80)
            waitFrames(3)

            compare(islandBody.height, h0 + 80)
            fuzzyCompare(boxInScene(islandBody).y, top0, 0.5)
            fuzzyCompare(header.height, headerH0, 0.5)
            fuzzyCompare(composer.height, composerH0, 0.5)
            fuzzyCompare(transcript.height, transcriptH0 + 80, 1.5)
            compare(scene.dismissClicks, 0)

            // Dragging upward past min clamps cleanly back to naturalExpandedHeight.
            const p2 = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p2.x, p2.y)
            mouseMove(scene, p2.x, p2.y - 240)
            mouseRelease(scene, p2.x, p2.y - 240)
            waitFrames(3)

            compare(islandBody.height, morphHost.naturalExpandedHeight)
        }

        function test_handles_inactive_on_other_tabs() {
            failOnWarning(/.*/)
            const handles = ensureHandlesReady()
            const names = ["aiResizeLeft", "aiResizeRight", "aiResizeBottom", "aiResizeBottomLeft", "aiResizeBottomRight"]
            const tabs = ["media", "live", "privacy", "timer", "shelf"]

            for (let t = 0; t < tabs.length; ++t) {
                morphHost.resolvedTab = tabs[t]
                waitForPolish(contentCol)
                waitFrames(1)
                compare(handles.active, false, "Handles must be inactive on tab " + tabs[t])
                const w0 = islandBody.width
                const h0 = islandBody.height

                for (let i = 0; i < names.length; ++i) {
                    const strip = findOne(handles, names[i], true)
                    compare(findHandler(strip, DragHandler).enabled, false,
                        names[i] + " DragHandler must be disabled on " + tabs[t])
                    compare(findHandler(strip, HoverHandler).enabled, false,
                        names[i] + " HoverHandler must be disabled on " + tabs[t])
                }

                const rightEdge = islandBody.mapToItem(scene, islandBody.width + 4, islandBody.height / 2)
                mousePress(scene, rightEdge.x, rightEdge.y)
                mouseMove(scene, rightEdge.x + 50, rightEdge.y + 50)
                mouseRelease(scene, rightEdge.x + 50, rightEdge.y + 50)
                waitFrames(2)
                compare(aiResizeModel.userWidth, -1)
                compare(aiResizeModel.userHeight, -1)
                compare(aiResizeModel.dragging, false)
                compare(islandBody.width, w0)
                compare(islandBody.height, h0)
            }
        }

        function test_other_tabs_keep_size() {
            failOnWarning(/.*/)
            const tabs = ["media", "live", "privacy", "timer", "shelf"]
            const baseline = {}
            for (let i = 0; i < tabs.length; ++i) {
                morphHost.resolvedTab = tabs[i]
                waitForPolish(contentCol)
                waitFrames(1)
                baseline[tabs[i]] = { w: islandBody.width, h: islandBody.height, anchorX: morphHost.anchorLeftX }
            }

            openAiTab()
            const handles = ensureHandlesReady()
            const br = findOne(handles, "aiResizeBottomRight", false)
            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x + 40, p.y + 90)
            mouseRelease(scene, p.x + 40, p.y + 90)
            waitFrames(3)

            const aiW = islandBody.width
            const aiH = islandBody.height
            const aiAnchorX = morphHost.anchorLeftX
            verify(aiW > morphHost.naturalExpandedWidth, "AI width must have grown")
            verify(aiH > morphHost.naturalExpandedHeight, "AI height must have grown")
            verify(aiAnchorX < baseline["media"].anchorX, "AI wider window must shift anchorLeftX left to stay centered")

            for (let i = 0; i < tabs.length; ++i) {
                morphHost.resolvedTab = tabs[i]
                waitForPolish(contentCol)
                waitFrames(1)
                compare(islandBody.width, baseline[tabs[i]].w, "Tab " + tabs[i] + " width changed")
                compare(islandBody.height, baseline[tabs[i]].h, "Tab " + tabs[i] + " height changed")
                compare(morphHost.anchorLeftX, baseline[tabs[i]].anchorX, "Tab " + tabs[i] + " anchorLeftX must restore")
            }

            // Returning to AI restores user size AND centered anchor without manual commit call.
            morphHost.resolvedTab = "ai"
            waitFrames(2)
            compare(islandBody.width, aiW, "AI width must persist across tab switches")
            compare(islandBody.height, aiH, "AI height must persist across tab switches")
            compare(morphHost.anchorLeftX, aiAnchorX, "AI anchorLeftX must restore on return")

            // Screen change resets AI size to natural minimum.
            morphHost.triggerScreenChange(1366, 768)
            waitFrames(2)
            compare(aiResizeModel.userWidth, -1)
            compare(aiResizeModel.userHeight, -1)
            compare(islandBody.width, morphHost.naturalExpandedWidth)
            compare(islandBody.height, morphHost.naturalExpandedHeight)
        }

        function test_resize_during_stream_keeps_anchor() {
            failOnWarning(/.*/)
            const chat = openAiTab()
            const handles = ensureHandlesReady()
            const bottom = findOne(handles, "aiResizeBottom", false)
            const list = findOne(chat, "transcript", false)

            const blocks = []
            for (let k = 1; k <= 20; ++k) {
                blocks.push({
                    ID: k, Conversation: 1,
                    Role: k % 2 ? "user" : "assistant",
                    Kind: "text",
                    Text: "Streaming anchor line " + k + " with enough words to overflow transcript height",
                    Language: ""
                })
            }
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 10, Next: "20:5", More: false, Blocks: blocks, Delta: "Hello" })
            waitForPolish(morphHost)
            tryVerify(() => list.atYEnd, 800, "Transcript must start at tail")

            // Part A: at tail -> resize while streaming keeps tail pinned.
            const p = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x, p.y + 80)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 10, Next: "20:15", More: false, Blocks: null, Delta: " streaming" })
            mouseMove(scene, p.x, p.y + 120)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 10, Next: "20:26", More: false, Blocks: null, Delta: " continues." })
            mouseRelease(scene, p.x, p.y + 120)
            waitFrames(3)
            tryVerify(() => list.atYEnd, 800, "Transcript at tail must stay at tail after resize")
            compare(findAll(chat, n => n.objectName === "newMessages", [], [], false).length, 0)

            // Part B: scrolled well up (> 120 px above tail so +40 px resize keeps tail out of view).
            verify(list.contentHeight > list.height + 160, "Transcript must overflow for scroll-up test")
            for (let s = 0; s < 12; ++s) {
                const dist = (list.originY + list.contentHeight + list.bottomMargin - list.height) - list.contentY
                if (dist >= 160 || list.contentY <= list.originY + 20)
                    break
                mouseWheel(list, list.width / 2, list.height / 2, 0, 360)
                wait(40)
                tryVerify(() => !list.moving, 1000)
            }
            tryVerify(() => !list.moving && !list.atYEnd, 1000, "Must scroll away from bottom")
            const distFromEnd = (list.originY + list.contentHeight + list.bottomMargin - list.height) - list.contentY
            verify(distFromEnd > 100, "Must be scrolled > 100 px above end, got " + distFromEnd)
            const pinnedY = list.contentY

            const p2 = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p2.x, p2.y)
            mouseMove(scene, p2.x, p2.y + 40)
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 10, Next: "20:42", More: false, Blocks: null, Delta: " new delta chunk" })
            mouseRelease(scene, p2.x, p2.y + 40)
            waitFrames(3)

            verify(Math.abs(list.contentY - pinnedY) <= 4 && !list.atYEnd,
                "contentY anchor must hold while scrolled up: pinned=" + pinnedY + " got=" + list.contentY)
            const badge = findAll(chat, n => n.objectName === "newMessages", [], [], false)
            compare(badge.length, 1, "Tin mới must show when scrolled up and streaming")

            // Verify tailLayout settles and does not loop.
            const timers = findAll(chat, n => n instanceof Timer && n.objectName === "tailLayout", [], [], true)
            for (let i = 0; i < timers.length; ++i)
                tryCompare(timers[i], "running", false, 500)
        }

        function test_drag_keeps_composer_focus() {
            failOnWarning(/.*/)
            const chat = openAiTab()
            const handles = ensureHandlesReady()
            const br = findOne(handles, "aiResizeBottomRight", false)
            const composer = findComposer(chat)

            composer.forceActiveFocus()
            composer.text = "Xin chào kiểm tra"
            tryVerify(() => composer.activeFocus, 500, "Composer must start focused")

            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x + 25, p.y + 30)
            compare(aiResizeModel.dragging, true)
            compare(composer.activeFocus, true, "Composer must keep focus during drag")
            compare(composer.text, "Xin chào kiểm tra", "Composer text must stay intact during drag")
            mouseRelease(scene, p.x + 25, p.y + 30)
            waitFrames(3)

            compare(aiResizeModel.dragging, false)
            compare(composer.activeFocus, true, "Composer must keep focus after drag")
            compare(composer.text, "Xin chào kiểm tra", "Composer text must stay intact after drag")
        }

        function test_one_geometry_commit_per_frame() {
            failOnWarning(/.*/)
            openAiTab()
            const handles = ensureHandlesReady()
            const br = findOne(handles, "aiResizeBottomRight", false)

            const w0 = morphHost.committedWindowWidth
            const bodyW0 = islandBody.width
            const bodyH0 = islandBody.height
            morphHost.resetCommitStats()

            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            for (let step = 1; step <= 30; ++step)
                mouseMove(scene, p.x + step, p.y + step * 2)
            // Release before waiting for the next frame so all 30 steps fall inside one frame burst.
            mouseRelease(scene, p.x + 30, p.y + 60)
            waitFrames(3)

            compare(islandBody.width, bodyW0 + 60)
            compare(islandBody.height, bodyH0 + 60)
            compare(morphHost.committedWindowWidth, w0 + 60)
            compare(morphHost.committedWindowHeight, Math.max(400, bodyH0 + 60 + morphHost.shadowPad * 2))
            verify(morphHost.totalCommitEvents >= 1, "At least one geometry commit must occur")
            verify(morphHost.maxWidthCommitsPerFrame <= 1,
                "Expected <= 1 width commit per frame, got " + morphHost.maxWidthCommitsPerFrame)
            verify(morphHost.maxHeightCommitsPerFrame <= 1,
                "Expected <= 1 height commit per frame, got " + morphHost.maxHeightCommitsPerFrame)
        }

        function test_handles_do_not_cover_content() {
            failOnWarning(/.*/)
            const chat = openAiTab()
            const handles = ensureHandlesReady()
            const snippet = "const longLine = \"" + "z".repeat(120) + "\""
            chat.acceptPage({
                State: "ready", Model: "gemini", Used: 1, Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Language: "js", Text: snippet }]
            })
            waitForPolish(morphHost)
            waitFrames(2)

            const copyBtn = findOne(chat, "copyCode", false)
            const composerBox = findOne(chat, "aiComposer", false)
            const sendBtn = findOne(chat, "aiSend", false)
            const attachBtn = findOne(chat, "aiAttach", false)
            const bodyBox = boxInScene(islandBody)
            const targets = [
                { name: "copyCode", box: boxInScene(copyBtn) },
                { name: "aiComposer", box: boxInScene(composerBox) },
                { name: "aiSend", box: boxInScene(sendBtn) },
                { name: "aiAttach", box: boxInScene(attachBtn) },
                { name: "islandBody", box: bodyBox }
            ]
            const names = ["aiResizeLeft", "aiResizeRight", "aiResizeBottom", "aiResizeBottomLeft", "aiResizeBottomRight"]
            for (let i = 0; i < names.length; ++i) {
                const sb = boxInScene(findOne(handles, names[i], false))
                for (let j = 0; j < targets.length; ++j)
                    verify(!overlaps(sb, targets[j].box),
                        names[i] + " must not overlap " + targets[j].name)
            }

            mouseClick(copyBtn, copyBtn.width / 2, copyBtn.height / 2)
            tryCompare(copyBtn, "text", "Đã sao chép", 350)

            const composer = findComposer(chat)
            mouseClick(composer, 4, composer.height / 2)
            tryVerify(() => composer.activeFocus, 500, "Composer left edge must be clickable")
            composer.focus = false
            copyBtn.forceActiveFocus()
            // Avoid the ScrollView's vertical scrollbar strip at the far right edge.
            mouseClick(composer, Math.max(4, composer.width - 16), composer.height / 2)
            tryVerify(() => composer.activeFocus, 500, "Composer right edge must be clickable")
            keyClick(Qt.Key_A)
            tryCompare(composer, "text", "a", 350)
        }

        function test_non_ai_height_and_tab_switches_keep_anchor() {
            failOnWarning(/.*/)
            morphHost.resolvedTab = "shelf"
            waitForPolish(contentCol)
            waitFrames(1)
            // Simulate openFromAnchor placing the window at anchorLeftX=240 while
            // the top-bar pill later shifted (pillCenterX=500, collapsedCenterOffsetX=12).
            morphHost.anchorLeftX = 240
            morphHost.collapsedCenterOffsetX = 12
            morphHost.pillCenterX = 500

            // Shelf grows (e.g. files added / file dialog layout change) -> height updates
            // declaratively and MUST NOT rewrite anchorLeftX or collapsedCenterOffsetX.
            morphHost.shelfStubHeight = 360
            waitForPolish(contentCol)
            compare(winSurface.width, morphHost.targetWindowWidth)
            compare(winSurface.height, morphHost.targetWindowHeight)
            compare(morphHost.anchorLeftX, 240, "Shelf height growth must not rewrite anchorLeftX")
            compare(morphHost.collapsedCenterOffsetX, 12, "Shelf height growth must not rewrite collapsedCenterOffsetX")

            // Switch to Live and grow Live height -> same invariant.
            morphHost.resolvedTab = "live"
            waitForPolish(contentCol)
            morphHost.liveStubHeight = 390
            waitForPolish(contentCol)
            compare(winSurface.width, morphHost.targetWindowWidth)
            compare(winSurface.height, morphHost.targetWindowHeight)
            compare(morphHost.anchorLeftX, 240, "Live height growth must not rewrite anchorLeftX")
            compare(morphHost.collapsedCenterOffsetX, 12, "Live height growth must not rewrite collapsedCenterOffsetX")

            // Switch across all five existing tabs without calling applyPendingWindowGeometry().
            const tabs = ["media", "privacy", "timer", "shelf", "live"]
            for (let i = 0; i < tabs.length; ++i) {
                morphHost.resolvedTab = tabs[i]
                waitForPolish(contentCol)
                compare(winSurface.width, morphHost.targetWindowWidth, "Tab " + tabs[i] + " width must bind declaratively")
                compare(winSurface.height, morphHost.targetWindowHeight, "Tab " + tabs[i] + " height must bind declaratively")
                compare(morphHost.anchorLeftX, 240, "Tab switch to " + tabs[i] + " must not rewrite anchorLeftX")
                compare(morphHost.collapsedCenterOffsetX, 12, "Tab switch to " + tabs[i] + " must not rewrite collapsedCenterOffsetX")
            }
        }

        function test_bottom_panel_1366x768_not_covered() {
            failOnWarning(/.*/)
            // 1366x768 screen with 28 px top panel and 44 px bottom Plasma panel -> usable bottom = 724.
            morphHost.screenW = 1366
            morphHost.screenH = 768
            morphHost.desktopAvailW = 1366
            morphHost.desktopAvailH = 768
            morphHost.availableScreenRect = Qt.rect(0, 28, 1366, 696)
            morphHost.anchorTopY = 3
            morphHost.pillCenterX = 683
            openAiTab()

            const handles = ensureHandlesReady()
            const bottom = findOne(handles, "aiResizeBottom", false)
            const p = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x, p.y + 380)
            mouseRelease(scene, p.x, p.y + 380)
            waitFrames(3)

            const panelTopY = 768 - 44
            compare(islandBody.height, panelTopY - morphHost.anchorTopY - (morphHost.shadowPad * 2),
                "AI body height must stop above 44 px bottom panel on 1366x768")
            verify(winSurface.y + winSurface.height <= panelTopY,
                "Window bottom (" + (winSurface.y + winSurface.height) + ") must not cover bottom panel at y=" + panelTopY)

            // Fallback when Plasma availableScreenRect is empty: Screen.desktopAvailableHeight=724.
            aiResizeModel.reset()
            morphHost.availableScreenRect = Qt.rect(0, 0, 0, 0)
            morphHost.desktopAvailH = panelTopY
            waitFrames(2)
            const p2 = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, p2.x, p2.y)
            mouseMove(scene, p2.x, p2.y + 380)
            mouseRelease(scene, p2.x, p2.y + 380)
            waitFrames(3)

            compare(islandBody.height, panelTopY - morphHost.anchorTopY - (morphHost.shadowPad * 2),
                "Fallback desktopAvailableHeight must also stop above 44 px bottom panel")
            verify(winSurface.y + winSurface.height <= panelTopY,
                "Fallback window bottom (" + (winSurface.y + winSurface.height) + ") must not cover bottom panel")
        }

        function test_hide_mid_drag_flushes_pending_commit() {
            failOnWarning(/.*/)
            openAiTab()
            const handles = ensureHandlesReady()
            const br = findOne(handles, "aiResizeBottomRight", false)
            const bodyW0 = islandBody.width
            const bodyH0 = islandBody.height

            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x + 30, p.y + 60)
            compare(aiResizeModel.dragging, true, "Must be actively dragging before hide")
            compare(morphHost.sizeCommitPending, true, "Pending commit must be queued before next frame")

            // Window becomes hidden mid-drag BEFORE afterAnimating fires.
            morphHost.hostVisible = false
            mouseRelease(scene, p.x + 30, p.y + 60)

            compare(aiResizeModel.dragging, false, "Dragging must end on hide")
            compare(morphHost.sizeCommitPending, false, "_sizeCommitPending must not stay stuck after hide")
            compare(morphHost.committedWindowWidth, bodyW0 + 60 + morphHost.shadowPad * 2,
                "Pending width must be flushed on hide")
            compare(morphHost.committedWindowHeight, Math.max(400, bodyH0 + 60 + morphHost.shadowPad * 2),
                "Pending height must be flushed on hide")

            // Re-open directly: must immediately have the committed size with no stuck flag.
            morphHost.hostVisible = true
            waitFrames(2)
            compare(morphHost.sizeCommitPending, false)
            compare(winSurface.width, bodyW0 + 60 + morphHost.shadowPad * 2)
            compare(winSurface.height, Math.max(400, bodyH0 + 60 + morphHost.shadowPad * 2))
            compare(islandBody.width, bodyW0 + 60)
            compare(islandBody.height, bodyH0 + 60)
        }

        function test_handles_inactive_during_open_close_morph() {
            failOnWarning(/.*/)
            openAiTab()
            const handles = ensureHandlesReady()

            // Open morph in flight: visible=true, isExpanded=true, morphSettled=false.
            morphHost.morphSettled = false
            compare(handles.active, false, "Handles must stay inactive during open morph animation")
            const w0 = islandBody.width
            const edgePt = islandBody.mapToItem(scene, islandBody.width + 4, islandBody.height / 2)
            mousePress(scene, edgePt.x, edgePt.y)
            mouseMove(scene, edgePt.x + 40, edgePt.y)
            mouseRelease(scene, edgePt.x + 40, edgePt.y)
            waitFrames(2)
            compare(aiResizeModel.userWidth, -1, "Drag during open morph must not resize")
            compare(islandBody.width, w0)

            // Inactive handle region passes click through to dismiss MouseArea.
            scene.dismissClicks = 0
            mouseClick(scene, edgePt.x, edgePt.y)
            compare(scene.dismissClicks, 1, "Click in inactive handle area must reach dismiss MouseArea")

            // Morph settles -> handles become active; stationary click on handle must NOT dismiss,
            // while click outside the 8 px handle strip (12 px out) still dismisses.
            morphHost.morphSettled = true
            compare(handles.active, true, "Handles must activate once popupSettled")
            scene.dismissClicks = 0
            mouseClick(scene, edgePt.x, edgePt.y)
            compare(scene.dismissClicks, 0, "Stationary click on active handle must not dismiss")
            compare(aiResizeModel.dragging, false)
            const outerPt = islandBody.mapToItem(scene, islandBody.width + 12, islandBody.height / 2)
            mouseClick(scene, outerPt.x, outerPt.y)
            compare(scene.dismissClicks, 1, "Click in outer shadow margin must still dismiss")

            // Close morph starts: morphSettled=false, isExpanded=false -> handles immediately inactive.
            morphHost.morphSettled = false
            morphHost.isExpanded = false
            compare(handles.active, false, "Handles must deactivate immediately during close morph")
        }

        function test_window_origin_compensation_and_sync_loader() {
            failOnWarning(/.*/)
            // 1. Verify syncAiLoaderLayout does NOT run per frame while dragging on AI tab.
            openAiTab()
            const handles = ensureHandlesReady()
            const br = findOne(handles, "aiResizeBottomRight", false)
            const callsBefore = morphHost.syncAiLoaderCalls
            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            for (let step = 1; step <= 6; ++step) {
                mouseMove(scene, p.x + step * 4, p.y + step * 5)
                waitFrames(1)
            }
            mouseRelease(scene, p.x + 24, p.y + 30)
            waitFrames(2)
            compare(morphHost.syncAiLoaderCalls, callsBefore,
                "syncAiLoaderLayout must not run per frame during resize drags")

            // 2. Directly exercise AiResizeHandles.windowOriginX compensation when a real Window's
            //    local origin shifts left under a dragging pointer (left-edge constant-step drag).
            const rigComp = Qt.createQmlObject(`
                import QtQuick
                Item {
                    width: 600; height: 500
                    property real originX: 440
                    property alias model: m
                    AiResizeModel {
                        id: m
                        minWidth: 368; minHeight: 400; maxWidth: 600; maxHeight: 800
                        availableWidth: 600; availableHeight: 800
                    }
                    Rectangle { id: b; x: 50; y: 20; width: m.effectiveWidth; height: m.effectiveHeight }
                    Item {
                        anchors.left: b.left; anchors.leftMargin: -8
                        anchors.right: b.right; anchors.rightMargin: -8
                        anchors.top: b.top; anchors.bottom: b.bottom; anchors.bottomMargin: -8
                        AiResizeHandles { model: m; active: true; windowOriginX: parent.parent.originX }
                    }
                }
            `, scene, "originRig")
            try {
                waitForPolish(rigComp)
                // Press on left handle at local x=46 (screen x=486, originX=440).
                mousePress(rigComp, 46, 100)
                // Move 1: screen x=466 (-20 px) -> local x=26 -> width grows +40 to 408.
                mouseMove(rigComp, 26, 100)
                compare(rigComp.model.effectiveWidth, 408)
                // Compositor shifts window origin left by 20 -> originX=420.
                rigComp.originX = 420
                // Move 2: screen x=446 (-40 px total) -> in shifted window local x is still 26.
                mouseMove(rigComp, 26, 100)
                compare(rigComp.model.effectiveWidth, 448,
                    "windowOriginX compensation must preserve total delta across shifted window frames")
                mouseRelease(rigComp, 26, 100)
                compare(rigComp.model.dragging, false)
            } finally {
                rigComp.destroy()
            }
        }
    }
}
