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
        property int savedBodyWidth: -1
        property int savedBodyHeight: -1
        property int storedConfigWidth: -1
        property int storedConfigHeight: -1
        property int configWriteCount: 0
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
        readonly property bool aiTabActive: resolvedTab === "ai"
        readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
        readonly property int naturalExpandedWidth: clampedPopupWidth + (paddingMenu * 2) + 8
        readonly property int naturalExpandedHeight: Math.max(156, Math.round(contentCol.implicitHeight) + 28)
        readonly property int clampedExpandedWidth: Math.round(aiResizeModel.effectiveWidth)
        readonly property int targetExpandedHeight: Math.round(aiResizeModel.effectiveHeight)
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
        readonly property int _windowWidth: committedWindowWidth > 0 ? committedWindowWidth : targetWindowWidth
        readonly property int _windowHeight: committedWindowHeight > 0 ? committedWindowHeight : targetWindowHeight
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

        function syncSavedBodyWidth() {
            if (aiResizeModel.dragging)
                return
            const nextW = savedBodyWidth > 0 ? Math.round(savedBodyWidth) : -1
            if (aiResizeModel.userWidth !== nextW)
                aiResizeModel.userWidth = nextW
        }

        function syncSavedBodyHeight() {
            if (aiResizeModel.dragging)
                return
            const nextH = savedBodyHeight > 0 ? Math.round(savedBodyHeight) : -1
            if (aiResizeModel.userHeight !== nextH)
                aiResizeModel.userHeight = nextH
        }

        function commitBodySizeToConfig(nextW, nextH) {
            let wrote = false
            if (storedConfigWidth !== nextW) {
                storedConfigWidth = nextW
                savedBodyWidth = nextW
                wrote = true
            }
            if (storedConfigHeight !== nextH) {
                storedConfigHeight = nextH
                savedBodyHeight = nextH
                wrote = true
            }
            if (wrote)
                configWriteCount++
        }

        function reconstructFromConfig(cfgW, cfgH) {
            if (aiResizeModel.dragging)
                aiResizeModel.end()
            aiTrialLoader.active = false
            aiTrialLoader.setSource("")
            resolvedTab = "media"
            aiResizeModel.reset()
            storedConfigWidth = cfgW
            storedConfigHeight = cfgH
            savedBodyWidth = cfgW
            savedBodyHeight = cfgH
            configWriteCount = 0
            syncSavedBodyWidth()
            syncSavedBodyHeight()
            committedWindowWidth = 0
            committedWindowHeight = 0
            sizeCommitPending = false
            anchorLeftX = computeAnchorLeftX(targetWindowWidth)
            applyPendingWindowGeometry()
            resetCommitStats()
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
                found.Layout.fillHeight = morphHost.aiTabActive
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
            const prevW = committedWindowWidth
            const nextW = targetWindowWidth
            const nextH = targetWindowHeight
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
            if (prevW > 0 && nextW !== prevW) {
                const nextLeft = computeAnchorLeftX(nextW)
                if (nextLeft !== anchorLeftX) {
                    anchorLeftX = nextLeft
                    collapsedCenterOffsetX = computeCenterOffset(pillCenterX, 68, nextW)
                }
            } else if (hasAvailableScreenRect) {
                const minLeft = availableScreenLeft
                const maxLeft = Math.max(minLeft, Math.round(minLeft + availableScreenWidth - nextW))
                const clampedLeft = Math.max(minLeft, Math.min(maxLeft, anchorLeftX))
                if (clampedLeft !== anchorLeftX) {
                    anchorLeftX = clampedLeft
                    collapsedCenterOffsetX = computeCenterOffset(pillCenterX, 68, nextW)
                }
            }
            if (changed)
                totalCommitEvents++
        }

        function scheduleWindowGeometryCommit() {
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
            committedWindowWidth = 0
            committedWindowHeight = 0
            applyPendingWindowGeometry()
            const nextLeft = computeAnchorLeftX(_windowWidth)
            if (nextLeft !== anchorLeftX) {
                anchorLeftX = nextLeft
                collapsedCenterOffsetX = computeCenterOffset(pillCenterX, 68, _windowWidth)
            }
        }

        onSavedBodyWidthChanged: syncSavedBodyWidth()
        onSavedBodyHeightChanged: syncSavedBodyHeight()
        onTargetWindowWidthChanged: scheduleWindowGeometryCommit()
        onTargetWindowHeightChanged: scheduleWindowGeometryCommit()
        onAvailableScreenRectChanged: if (hasAvailableScreenRect) scheduleWindowGeometryCommit()
        onResolvedTabChanged: {
            if (aiResizeModel.dragging)
                aiResizeModel.end()
        }
        onAiTabActiveChanged: syncAiLoaderLayout()
        onHostVisibleChanged: {
            if (!hostVisible) {
                if (aiResizeModel.dragging)
                    aiResizeModel.end()
                if (sizeCommitPending)
                    applyPendingWindowGeometry()
            }
        }
        Component.onCompleted: {
            syncSavedBodyWidth()
            syncSavedBodyHeight()
            anchorLeftX = computeAnchorLeftX(targetWindowWidth)
            syncAiLoaderLayout()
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
            onDragCompleted: (nextW, nextH) => {
                if (nextW !== morphHost.savedBodyWidth || nextH !== morphHost.savedBodyHeight)
                    morphHost.commitBodySizeToConfig(nextW, nextH)
            }
        }

        // Emulated LayerShell window bounds placed at (anchorLeftX, anchorTopY).
        Item {
            id: winSurface
            visible: morphHost.hostVisible
            x: morphHost.anchorLeftX
            y: morphHost.anchorTopY
            width: morphHost._windowWidth
            height: morphHost._windowHeight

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
                        height: (morphHost.aiTabActive && morphHost._aiLoaderItem !== null)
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

                        AiChatLoader {
                            id: aiTrialLoader
                            objectName: "aiTrialLoader"
                            Layout.fillWidth: true
                            Layout.fillHeight: morphHost.aiTabActive
                            active: false
                            visible: morphHost.resolvedTab === "ai"
                            availableHeight: 350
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
                            item.active = Qt.binding(() => morphHost.popupSettled)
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
            morphHost.savedBodyWidth = -1
            morphHost.savedBodyHeight = -1
            morphHost.storedConfigWidth = -1
            morphHost.storedConfigHeight = -1
            morphHost.configWriteCount = 0
            aiResizeModel.reset()
            morphHost.resolvedTab = "media"
            aiTrialLoader.setSource("")
            aiTrialLoader.active = false
            tryVerify(() => aiTrialLoader.item === null, 500)
            morphHost.committedWindowWidth = 0
            morphHost.committedWindowHeight = 0
            morphHost.sizeCommitPending = false
            morphHost.anchorLeftX = morphHost.computeAnchorLeftX(morphHost.targetWindowWidth)
            morphHost.applyPendingWindowGeometry()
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
            aiTrialLoader.setSource("TrialChat.qml", { transportEnabled: false, availableHeight: 350 })
            tryVerify(() => aiTrialLoader.status === Loader.Ready || aiTrialLoader.status === Loader.Error, 5000)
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

        function test_handles_active_and_resizable_on_all_tabs() {
            failOnWarning(/.*/)
            const handles = ensureHandlesReady()
            const names = ["aiResizeLeft", "aiResizeRight", "aiResizeBottom", "aiResizeBottomLeft", "aiResizeBottomRight"]
            const cursors = [Qt.SizeHorCursor, Qt.SizeHorCursor, Qt.SizeVerCursor, Qt.SizeBDiagCursor, Qt.SizeFDiagCursor]
            const nonAiTabs = ["media", "live", "privacy", "timer", "shelf"]

            for (let t = 0; t < nonAiTabs.length; ++t) {
                aiResizeModel.reset()
                morphHost.resolvedTab = nonAiTabs[t]
                waitForPolish(contentCol)
                waitFrames(2)

                compare(handles.active, true, "Handles must be active on settled tab " + nonAiTabs[t])
                compare(aiTrialLoader.active, false, "Non-AI tab " + nonAiTabs[t] + " must not activate AI loader")
                compare(aiTrialLoader.item, null, "Non-AI tab " + nonAiTabs[t] + " must not load AI")

                const bodyBox = boxInScene(islandBody)
                for (let i = 0; i < names.length; ++i) {
                    const strip = findOne(handles, names[i], false)
                    compare(findHandler(strip, DragHandler).enabled, true,
                        names[i] + " DragHandler must be enabled on " + nonAiTabs[t])
                    compare(findHandler(strip, HoverHandler).enabled, true,
                        names[i] + " HoverHandler must be enabled on " + nonAiTabs[t])
                    compare(findHandler(strip, HoverHandler).cursorShape, cursors[i],
                        names[i] + " cursorShape on " + nonAiTabs[t])
                    verify(!overlaps(boxInScene(strip), bodyBox),
                        names[i] + " must not overlap islandBody on " + nonAiTabs[t])
                }

                // Horizontal symmetric drag on right handle works on every non-AI tab.
                const w0 = islandBody.width
                const h0 = islandBody.height
                const center0 = bodyBox.x + bodyBox.w / 2
                const top0 = bodyBox.y
                const right = findOne(handles, "aiResizeRight", false)
                const pr = right.mapToItem(scene, right.width / 2, right.height / 2)
                mousePress(scene, pr.x, pr.y)
                mouseMove(scene, pr.x + 25, pr.y)
                mouseRelease(scene, pr.x + 25, pr.y)
                waitFrames(3)

                compare(aiResizeModel.dragging, false)
                compare(islandBody.width, w0 + 50, "Right drag width growth on " + nonAiTabs[t])
                compare(islandBody.height, h0, "Right drag must preserve height on " + nonAiTabs[t])
                fuzzyCompare(boxInScene(islandBody).x + boxInScene(islandBody).w / 2, center0, 1)
                compare(scene.dismissClicks, 0, "Right drag must not dismiss on " + nonAiTabs[t])

                // Vertical drag on bottom handle works on every non-AI tab.
                const bottom = findOne(handles, "aiResizeBottom", false)
                const pb = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
                mousePress(scene, pb.x, pb.y)
                mouseMove(scene, pb.x, pb.y + 60)
                mouseRelease(scene, pb.x, pb.y + 60)
                waitFrames(3)

                compare(islandBody.width, w0 + 50, "Bottom drag must keep width on " + nonAiTabs[t])
                compare(islandBody.height, h0 + 60, "Bottom drag height growth on " + nonAiTabs[t])
                fuzzyCompare(boxInScene(islandBody).y, top0, 0.5)
                compare(aiTrialLoader.active, false, "Dragging on " + nonAiTabs[t] + " must never load AI")
                compare(scene.dismissClicks, 0, "Bottom drag must not dismiss on " + nonAiTabs[t])
            }

            // AI tab also keeps all 5 handles active and resizable.
            aiResizeModel.reset()
            openAiTab()
            compare(handles.active, true, "Handles must be active on AI tab")
            for (let i = 0; i < names.length; ++i) {
                const strip = findOne(handles, names[i], false)
                compare(findHandler(strip, DragHandler).enabled, true)
                compare(findHandler(strip, HoverHandler).enabled, true)
            }
        }

        function test_shared_size_500x600_roundtrip_all_tabs_and_async_ai() {
            failOnWarning(/.*/)
            const handles = ensureHandlesReady()

            // 1. Before any explicit resize, natural per-tab sizing is preserved.
            const nonAiTabs = ["media", "live", "privacy", "timer", "shelf"]
            const naturalH = {}
            for (let i = 0; i < nonAiTabs.length; ++i) {
                morphHost.resolvedTab = nonAiTabs[i]
                waitForPolish(contentCol)
                waitFrames(1)
                compare(islandBody.width, morphHost.naturalExpandedWidth, "Natural width on " + nonAiTabs[i])
                compare(islandBody.height, morphHost.naturalExpandedHeight, "Natural height on " + nonAiTabs[i])
                naturalH[nonAiTabs[i]] = islandBody.height
            }
            verify(naturalH["media"] !== naturalH["privacy"], "Natural per-tab heights must differ before resize")
            compare(aiResizeModel.userWidth, -1)
            compare(aiResizeModel.userHeight, -1)

            // 2. Drag corner on Play (media) to exact 500 x 600 outer BODY dimensions.
            morphHost.resolvedTab = "media"
            waitForPolish(contentCol)
            waitFrames(2)
            const br = findOne(handles, "aiResizeBottomRight", false)
            const dxTo500 = (500 - islandBody.width) / 2
            const dyTo600 = 600 - islandBody.height
            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            mousePress(scene, p.x, p.y)
            mouseMove(scene, p.x + dxTo500, p.y + dyTo600)
            mouseRelease(scene, p.x + dxTo500, p.y + dyTo600)
            waitFrames(3)

            compare(islandBody.width, 500, "Play body width after corner drag")
            compare(islandBody.height, 600, "Play body height after corner drag")
            compare(aiResizeModel.userWidth, 500)
            compare(aiResizeModel.userHeight, 600)
            const anchor500 = morphHost.anchorLeftX

            // 3. Roundtrip Play -> Live -> Timer -> Privacy -> Shelf -> AI (async loading & ready) -> Play.
            const seq = [
                { id: "live", stub: "liveStub", naturalH: morphHost.liveStubHeight },
                { id: "timer", stub: "timerStub", naturalH: 160 },
                { id: "privacy", stub: "privacyStub", naturalH: 140 },
                { id: "shelf", stub: "shelfStub", naturalH: morphHost.shelfStubHeight }
            ]
            for (let i = 0; i < seq.length; ++i) {
                morphHost.resolvedTab = seq[i].id
                waitForPolish(contentCol)
                waitFrames(2)
                compare(islandBody.width, 500, "Shared width 500 on " + seq[i].id)
                compare(islandBody.height, 600, "Shared height 600 on " + seq[i].id)
                compare(morphHost.anchorLeftX, anchor500, "Centered anchor must not drift on " + seq[i].id)
                compare(aiTrialLoader.active, false, "Non-AI tab " + seq[i].id + " must not load AI")
                const stub = findOne(contentCol, seq[i].stub, false)
                compare(Math.round(stub.width), 500 - 24, seq[i].id + " content must expand horizontally")
                compare(Math.round(stub.height), seq[i].naturalH, seq[i].id + " controls must not stretch vertically")
            }

            // Async AI loading phase AND Ready phase both keep exact 500 x 600 body.
            morphHost.resolvedTab = "ai"
            aiTrialLoader.active = true
            aiTrialLoader.setSource("TrialChat.qml", { transportEnabled: false, availableHeight: 350 })
            compare(aiTrialLoader.status, Loader.Loading, "AI must load asynchronously")
            const placeholder = findOne(aiTrialLoader, "aiLoadingPlaceholder", false)
            compare(placeholder.visible, true, "Loading placeholder must show during async AI load")
            compare(islandBody.width, 500, "Body width must stay 500 immediately on AI selection (loading)")
            compare(islandBody.height, 600, "Body height must stay 600 immediately on AI selection (loading)")
            waitFrames(1)
            compare(islandBody.width, 500, "Body width must stay 500 during async AI loading")
            compare(islandBody.height, 600, "Body height must stay 600 during async AI loading")
            tryVerify(() => aiTrialLoader.status === Loader.Ready && aiTrialLoader.item !== null, 5000,
                "TrialChat must finish loading")
            waitForPolish(morphHost)
            waitFrames(2)
            compare(islandBody.width, 500, "Body width must stay 500 after AI Ready")
            compare(islandBody.height, 600, "Body height must stay 600 after AI Ready")
            compare(Math.round(aiTrialLoader.width), 500 - 24, "AI content must expand horizontally")
            compare(Math.round(aiTrialLoader.height), 600 - 28 - 12 - 8 - 30 - 8,
                "AI content must fill extra vertical space")
            compare(morphHost.anchorLeftX, anchor500, "Anchor must stay centered on AI")

            // Return AI -> Play.
            aiTrialLoader.active = false
            aiTrialLoader.setSource("")
            morphHost.resolvedTab = "media"
            waitForPolish(contentCol)
            waitFrames(2)
            compare(islandBody.width, 500, "Play width 500 after roundtrip")
            compare(islandBody.height, 600, "Play height 600 after roundtrip")

            // 4. Close and reopen preserves 500 x 600 across tabs.
            morphHost.morphSettled = false
            morphHost.isExpanded = false
            morphHost.hostVisible = false
            waitFrames(1)
            morphHost.hostVisible = true
            morphHost.isExpanded = true
            morphHost.morphSettled = true
            waitForPolish(morphHost)
            waitFrames(2)
            compare(islandBody.width, 500, "Play width 500 after close/reopen")
            compare(islandBody.height, 600, "Play height 600 after close/reopen")
            morphHost.resolvedTab = "timer"
            waitForPolish(contentCol)
            waitFrames(2)
            compare(islandBody.width, 500, "Timer width 500 after close/reopen")
            compare(islandBody.height, 600, "Timer height 600 after close/reopen")

            // 5. Screen change clamps without overwriting preference and restores when space returns.
            morphHost.triggerScreenChange(480, 520)
            waitFrames(2)
            compare(aiResizeModel.userWidth, 500, "Screen change must not reset/overwrite userWidth")
            compare(aiResizeModel.userHeight, 600, "Screen change must not reset/overwrite userHeight")
            compare(islandBody.width, 480 - morphHost.shadowPad * 2, "Width must clamp to smaller screen")
            compare(islandBody.height, 520 - morphHost.anchorTopY - morphHost.shadowPad * 2,
                "Height must clamp to smaller screen")

            morphHost.triggerScreenChange(900, 860)
            waitFrames(2)
            compare(islandBody.width, 500, "Width 500 must restore when screen expands back")
            compare(islandBody.height, 600, "Height 600 must restore when screen expands back")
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

            // Same <= 1 commit per frame invariant when dragging on a non-AI tab (Play).
            aiTrialLoader.active = false
            aiTrialLoader.setSource("")
            aiResizeModel.reset()
            morphHost.resolvedTab = "media"
            waitForPolish(contentCol)
            waitFrames(2)
            const playBodyW0 = islandBody.width
            const playBodyH0 = islandBody.height
            morphHost.resetCommitStats()
            const brPlay = findOne(handles, "aiResizeBottomRight", false)
            const pp = brPlay.mapToItem(scene, brPlay.width / 2, brPlay.height / 2)
            mousePress(scene, pp.x, pp.y)
            for (let step = 1; step <= 30; ++step)
                mouseMove(scene, pp.x + step, pp.y + step * 2)
            mouseRelease(scene, pp.x + 30, pp.y + 60)
            waitFrames(3)
            compare(islandBody.width, playBodyW0 + 60)
            compare(islandBody.height, playBodyH0 + 60)
            verify(morphHost.totalCommitEvents >= 1, "Non-AI drag must commit geometry")
            verify(morphHost.maxWidthCommitsPerFrame <= 1,
                "Expected <= 1 width commit per frame on Play, got " + morphHost.maxWidthCommitsPerFrame)
            verify(morphHost.maxHeightCommitsPerFrame <= 1,
                "Expected <= 1 height commit per frame on Play, got " + morphHost.maxHeightCommitsPerFrame)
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
            // and MUST NOT rewrite anchorLeftX or collapsedCenterOffsetX.
            morphHost.shelfStubHeight = 360
            waitForPolish(contentCol)
            waitFrames(2)
            compare(winSurface.width, morphHost.targetWindowWidth)
            compare(winSurface.height, morphHost.targetWindowHeight)
            compare(morphHost.anchorLeftX, 240, "Shelf height growth must not rewrite anchorLeftX")
            compare(morphHost.collapsedCenterOffsetX, 12, "Shelf height growth must not rewrite collapsedCenterOffsetX")

            // Switch to Live and grow Live height -> same invariant.
            morphHost.resolvedTab = "live"
            waitForPolish(contentCol)
            morphHost.liveStubHeight = 390
            waitForPolish(contentCol)
            waitFrames(2)
            compare(winSurface.width, morphHost.targetWindowWidth)
            compare(winSurface.height, morphHost.targetWindowHeight)
            compare(morphHost.anchorLeftX, 240, "Live height growth must not rewrite anchorLeftX")
            compare(morphHost.collapsedCenterOffsetX, 12, "Live height growth must not rewrite collapsedCenterOffsetX")

            // Switch across all five existing tabs without rewriting horizontal anchor.
            const tabs = ["media", "privacy", "timer", "shelf", "live"]
            for (let i = 0; i < tabs.length; ++i) {
                morphHost.resolvedTab = tabs[i]
                waitForPolish(contentCol)
                waitFrames(2)
                compare(winSurface.width, morphHost.targetWindowWidth, "Tab " + tabs[i] + " width must match target")
                compare(winSurface.height, morphHost.targetWindowHeight, "Tab " + tabs[i] + " height must match target")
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

        function test_one_edge_drag_remembers_both_dimensions_and_min_restore() {
            failOnWarning(/.*/)
            const handles = ensureHandlesReady()
            morphHost.resolvedTab = "media"
            waitForPolish(contentCol)
            waitFrames(2)

            const playNatH = islandBody.height
            const right = findOne(handles, "aiResizeRight", false)
            const dx = (500 - islandBody.width) / 2
            const pr = right.mapToItem(scene, right.width / 2, right.height / 2)
            mousePress(scene, pr.x, pr.y)
            mouseMove(scene, pr.x + dx, pr.y)
            mouseRelease(scene, pr.x + dx, pr.y)
            waitFrames(3)

            compare(islandBody.width, 500)
            compare(islandBody.height, playNatH)
            compare(aiResizeModel.userWidth, 500)
            compare(aiResizeModel.userHeight, playNatH)

            // Shorter tabs keep BOTH final dimensions (500 x playNatH).
            const shorter = ["live", "privacy", "timer", "shelf"]
            for (let i = 0; i < shorter.length; ++i) {
                morphHost.resolvedTab = shorter[i]
                waitForPolish(contentCol)
                waitFrames(2)
                compare(islandBody.width, 500, "Width preserved on " + shorter[i])
                compare(islandBody.height, playNatH, "Height preserved from horizontal-only drag on " + shorter[i])
            }

            // Tab with taller natural minimum (AI) temporarily expands height without overwriting userHeight.
            openAiTab()
            const aiMinH = morphHost.naturalExpandedHeight
            verify(aiMinH > playNatH, "AI natural min height must exceed Play height")
            compare(islandBody.width, 500)
            compare(islandBody.height, aiMinH)
            compare(aiResizeModel.userHeight, playNatH, "Taller tab minimum must not overwrite userHeight")

            // Switching back to Play/Privacy restores 500 x playNatH immediately.
            aiTrialLoader.active = false
            aiTrialLoader.setSource("")
            morphHost.resolvedTab = "privacy"
            waitForPolish(contentCol)
            waitFrames(2)
            compare(islandBody.width, 500)
            compare(islandBody.height, playNatH, "User height must restore after leaving taller tab")

            // Single-edge bottom drag from fresh natural defaults remembers BOTH width and height.
            aiResizeModel.reset()
            morphHost.resolvedTab = "timer"
            waitForPolish(contentCol)
            waitFrames(2)
            const natW = islandBody.width
            const bottom = findOne(handles, "aiResizeBottom", false)
            const pb = bottom.mapToItem(scene, bottom.width / 2, bottom.height / 2)
            mousePress(scene, pb.x, pb.y)
            mouseMove(scene, pb.x, pb.y + 120)
            mouseRelease(scene, pb.x, pb.y + 120)
            waitFrames(3)
            const targetH = islandBody.height
            compare(aiResizeModel.userWidth, natW)
            compare(aiResizeModel.userHeight, targetH)
            morphHost.resolvedTab = "privacy"
            waitForPolish(contentCol)
            waitFrames(2)
            compare(islandBody.width, natW)
            compare(islandBody.height, targetH)
        }

        function test_persistence_reconstruction_and_no_accidental_writes() {
            failOnWarning(/.*/)
            verify(morphHost.savedBodyWidth !== undefined, "morphHost must mirror savedBodyWidth config binding")
            verify(morphHost.savedBodyHeight !== undefined, "morphHost must mirror savedBodyHeight config binding")
            verify(typeof morphHost.reconstructFromConfig === "function",
                "morphHost must support simulating widget reconstruction from stored config")

            // 1. Fresh default config (-1, -1) preserves natural per-tab sizing and popupWidth with 0 writes.
            morphHost.reconstructFromConfig(-1, -1)
            waitForPolish(contentCol)
            waitFrames(2)
            compare(morphHost.configWriteCount, 0, "Reconstruction with default -1 must not write config")
            compare(islandBody.width, morphHost.naturalExpandedWidth)
            morphHost.popupWidth = 400
            waitForPolish(contentCol)
            waitFrames(2)
            compare(islandBody.width, 400 + (morphHost.paddingMenu * 2) + 8,
                "Configured popupWidth must remain natural default until explicit resize")
            compare(morphHost.configWriteCount, 0, "Changing popupWidth must not write body size config")
            morphHost.popupWidth = 348
            waitForPolish(contentCol)
            waitFrames(2)

            // 2. Stationary click on active handle must not write config or lock size.
            const handles = ensureHandlesReady()
            const right = findOne(handles, "aiResizeRight", false)
            const pr = right.mapToItem(scene, right.width / 2, right.height / 2)
            mouseClick(scene, pr.x, pr.y)
            waitFrames(2)
            compare(morphHost.configWriteCount, 0, "Stationary click must not write config")
            compare(aiResizeModel.userWidth, -1)
            compare(aiResizeModel.userHeight, -1)

            // 3. Explicit drag writes config ONCE at drag completion (never during move).
            const br = findOne(handles, "aiResizeBottomRight", false)
            const p = br.mapToItem(scene, br.width / 2, br.height / 2)
            const dxTo500 = (500 - islandBody.width) / 2
            const dyTo600 = 600 - islandBody.height
            mousePress(scene, p.x, p.y)
            for (let step = 1; step <= 10; ++step) {
                mouseMove(scene, p.x + (dxTo500 * step) / 10, p.y + (dyTo600 * step) / 10)
                compare(morphHost.configWriteCount, 0, "Must not write config during active drag")
            }
            mouseRelease(scene, p.x + dxTo500, p.y + dyTo600)
            waitFrames(3)
            compare(morphHost.configWriteCount, 1, "Must write config exactly once at drag completion")
            compare(morphHost.storedConfigWidth, 500)
            compare(morphHost.storedConfigHeight, 600)

            // 4. Tab switches, content growth, screen clamp/restore, and no-op drag must NOT write config.
            morphHost.resolvedTab = "live"
            morphHost.liveStubHeight = 340
            waitForPolish(contentCol)
            waitFrames(2)
            morphHost.resolvedTab = "shelf"
            morphHost.shelfStubHeight = 320
            waitForPolish(contentCol)
            waitFrames(2)
            morphHost.triggerScreenChange(460, 480)
            waitFrames(2)
            compare(islandBody.width, 460 - morphHost.shadowPad * 2)
            compare(islandBody.height, 480 - morphHost.anchorTopY - morphHost.shadowPad * 2)
            compare(morphHost.storedConfigWidth, 500, "Screen clamp must not overwrite stored width")
            compare(morphHost.storedConfigHeight, 600, "Screen clamp must not overwrite stored height")
            morphHost.triggerScreenChange(900, 860)
            waitFrames(2)
            compare(islandBody.width, 500)
            compare(islandBody.height, 600)
            compare(morphHost.configWriteCount, 1, "Tab switches, content changes, and screen clamp must not write config")

            // Dragging out and back to unchanged 500 x 600 must NOT write config.
            const br2 = findOne(handles, "aiResizeBottomRight", false)
            const p2 = br2.mapToItem(scene, br2.width / 2, br2.height / 2)
            mousePress(scene, p2.x, p2.y)
            mouseMove(scene, p2.x + 15, p2.y + 20)
            compare(islandBody.width, 530)
            compare(islandBody.height, 620)
            mouseMove(scene, p2.x, p2.y)
            compare(islandBody.width, 500)
            compare(islandBody.height, 600)
            mouseRelease(scene, p2.x, p2.y)
            waitFrames(2)
            compare(morphHost.configWriteCount, 1, "Unchanged final dimensions must not write config")

            // 5. Re-creating widget from stored config (500 x 600) restores 500 x 600 across every tab with 0 writes.
            morphHost.reconstructFromConfig(500, 600)
            waitForPolish(contentCol)
            waitFrames(2)
            compare(morphHost.configWriteCount, 0, "Widget reconstruction must not write config")
            const allNonAi = ["media", "live", "timer", "privacy", "shelf"]
            for (let i = 0; i < allNonAi.length; ++i) {
                morphHost.resolvedTab = allNonAi[i]
                waitForPolish(contentCol)
                waitFrames(2)
                compare(islandBody.width, 500, "Reconstructed width 500 on " + allNonAi[i])
                compare(islandBody.height, 600, "Reconstructed height 600 on " + allNonAi[i])
            }
            openAiTab()
            compare(islandBody.width, 500, "Reconstructed width 500 on AI")
            compare(islandBody.height, 600, "Reconstructed height 600 on AI")
            compare(morphHost.configWriteCount, 0)

            // 6. Ordinary 5-tab build (no aiTrialLoader child) resizes all 5 tabs cleanly.
            const fiveTabRig = Qt.createQmlObject(`
                import QtQuick
                import QtQuick.Layouts
                Item {
                    id: fHost
                    width: 900; height: 860
                    property string resolvedTab: "media"
                    property int shadowPad: 16
                    property int savedBodyWidth: -1
                    property int savedBodyHeight: -1
                    property int naturalExpandedWidth: 368
                    readonly property int naturalExpandedHeight: Math.max(156, Math.round(fCol.implicitHeight) + 28)
                    readonly property alias model: fModel
                    readonly property alias body: fBody
                    readonly property alias handles: fHandles
                    AiResizeModel {
                        id: fModel
                        minWidth: fHost.naturalExpandedWidth
                        minHeight: fHost.naturalExpandedHeight
                        maxWidth: 600; maxHeight: 800
                        availableWidth: 868; availableHeight: 825
                    }
                    Rectangle {
                        id: fBody
                        x: 200; y: 20
                        width: Math.round(fModel.effectiveWidth)
                        height: Math.round(fModel.effectiveHeight)
                        ColumnLayout {
                            id: fCol
                            anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
                            anchors.leftMargin: 12; anchors.rightMargin: 12; anchors.topMargin: 6
                            spacing: 8
                            Item { Layout.fillWidth: true; implicitHeight: 42 }
                            Item { visible: fHost.resolvedTab === "media"; Layout.fillWidth: true; implicitHeight: 220 }
                            Item { visible: fHost.resolvedTab === "live"; Layout.fillWidth: true; implicitHeight: 180 }
                            Item { visible: fHost.resolvedTab === "privacy"; Layout.fillWidth: true; implicitHeight: 140 }
                            Item { visible: fHost.resolvedTab === "timer"; Layout.fillWidth: true; implicitHeight: 160 }
                            Item { visible: fHost.resolvedTab === "shelf"; Layout.fillWidth: true; implicitHeight: 150 }
                        }
                    }
                    Item {
                        anchors.left: fBody.left; anchors.leftMargin: -8
                        anchors.right: fBody.right; anchors.rightMargin: -8
                        anchors.top: fBody.top; anchors.bottom: fBody.bottom; anchors.bottomMargin: -8
                        AiResizeHandles { id: fHandles; model: fModel; active: true }
                    }
                }
            `, scene, "fiveTabRig")
            try {
                waitForPolish(fiveTabRig)
                const fBr = findOne(fiveTabRig.handles, "aiResizeBottomRight", false)
                const fp = fBr.mapToItem(scene, fBr.width / 2, fBr.height / 2)
                const fDx = (500 - fiveTabRig.body.width) / 2
                const fDy = 600 - fiveTabRig.body.height
                mousePress(scene, fp.x, fp.y)
                mouseMove(scene, fp.x + fDx, fp.y + fDy)
                mouseRelease(scene, fp.x + fDx, fp.y + fDy)
                waitFrames(2)
                const fiveTabs = ["media", "live", "timer", "privacy", "shelf"]
                for (let i = 0; i < fiveTabs.length; ++i) {
                    fiveTabRig.resolvedTab = fiveTabs[i]
                    waitForPolish(fiveTabRig)
                    compare(fiveTabRig.body.width, 500, "5-tab build width on " + fiveTabs[i])
                    compare(fiveTabRig.body.height, 600, "5-tab build height on " + fiveTabs[i])
                }
            } finally {
                fiveTabRig.destroy()
            }
        }
    }
}
