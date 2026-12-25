import QtQuick
import QtQuick.Layouts
import QtTest

Item {
    id: scene
    width: 900
    height: 900

    property int afterAnimatingCount: 0

    Connections {
        target: scene.Window.window
        function onAfterAnimating() { scene.afterAnimatingCount += 1 }
    }

    // Stub host mirroring main.qml fullRepresentation + IslandPopup.qml sizing/layout contract
    // (Plasma types like PlasmoidItem/Kirigami are unavailable in the offscreen runner).
    Item {
        id: rootStub
        property bool inPanel: true
        property bool useMonolithicMorph: false
        property bool previewPopupOpen: true
        property string activeTab: "media"
        property rect availableScreenRect: Qt.rect(0, 0, 1920, 1080)
        property int screenW: 1920
        property int screenH: 1080
        property int desktopAvailW: 1920
        property int desktopAvailH: 1044
        property int popupWidth: 368
        property int paddingMenu: 6

        function resolvePanelScreen() {
            return {
                width: screenW,
                height: screenH,
                desktopAvailableWidth: desktopAvailW,
                desktopAvailableHeight: desktopAvailH
            }
        }

        // Mirrors Plasma AppletPopup host window (4 px frame padding per edge in Breeze).
        QtObject {
            id: hostWindowStub
            property bool visible: true
            property real leftPadding: 4
            property real rightPadding: 4
            property real topPadding: 4
            property real bottomPadding: 4
            property int width: 388
            property int height: 408
            property int minimumWidth: 388
            property int minimumHeight: 408
            property int maximumWidth: 388
            property int maximumHeight: 408
        }

        // Plain window object without PlasmaWindow padding properties (guards 0 QWARN).
        QtObject {
            id: plainWindowStub
            property bool visible: true
            property int width: 380
            property int height: 400
            property int minimumWidth: 380
            property int minimumHeight: 400
            property int maximumWidth: 380
            property int maximumHeight: 400
        }
        property bool usePlainHostWindow: false
        readonly property var activeHostWindow: usePlainHostWindow ? plainWindowStub : hostWindowStub

        Item {
            id: fullRoot
            width: 380
            height: 400

            readonly property int previewMargin: rootStub.inPanel ? 0 : 14
            readonly property Item popupCardItem: popupCardLoader.item
            readonly property int cardImplicitWidth: popupCardItem ? popupCardItem.implicitWidth : 340
            readonly property int cardImplicitHeight: popupCardItem ? popupCardItem.implicitHeight : 160
            readonly property int bodyWidth: rootStub.inPanel
                ? cardImplicitWidth
                : (Math.max(340, previewStrip.implicitWidth, cardImplicitWidth) + previewMargin * 2)
            readonly property int bodyHeight: rootStub.inPanel
                ? cardImplicitHeight
                : (previewStrip.implicitHeight + (rootStub.previewPopupOpen ? cardImplicitHeight + 10 : 0) + previewMargin * 2)

            readonly property int aiPreviewChromeWidth: rootStub.inPanel ? 0 : (previewMargin * 2)
            readonly property int aiPreviewChromeHeight: rootStub.inPanel ? 0 : (previewStrip.implicitHeight + 10 + previewMargin * 2)
            readonly property var popupHostWindow: (rootStub.inPanel && popupCardItem) ? popupCardItem.hostWindow : null
            readonly property int aiWindowPadWidth: popupHostWindow
                ? Math.max(0, Math.ceil((popupHostWindow.leftPadding || 0) + (popupHostWindow.rightPadding || 0)))
                : 0
            readonly property int aiWindowPadHeight: popupHostWindow
                ? Math.max(0, Math.ceil((popupHostWindow.topPadding || 0) + (popupHostWindow.bottomPadding || 0)))
                : 0
            readonly property bool hasAvailableScreenRect: rootStub.availableScreenRect.width > 0 && rootStub.availableScreenRect.height > 0
            readonly property int aiAvailableWidth: {
                if (hasAvailableScreenRect)
                    return Math.round(rootStub.availableScreenRect.width)
                const sc = rootStub.resolvePanelScreen()
                if (sc)
                    return sc.desktopAvailableWidth > 0 ? Math.min(sc.width, sc.desktopAvailableWidth) : sc.width
                return 600 + aiPreviewChromeWidth + aiWindowPadWidth
            }
            readonly property int aiAvailableHeight: {
                if (hasAvailableScreenRect)
                    return Math.round(rootStub.availableScreenRect.height)
                const sc = rootStub.resolvePanelScreen()
                if (sc)
                    return sc.desktopAvailableHeight > 0 ? Math.min(sc.height, sc.desktopAvailableHeight) : sc.height
                return 800 + aiPreviewChromeHeight + aiWindowPadHeight
            }
            readonly property bool aiPopupActive: !rootStub.useMonolithicMorph
                && (rootStub.inPanel || rootStub.previewPopupOpen)
                && popupCardItem !== null
                && popupCardItem.resolvedTab === "ai"

            implicitWidth: bodyWidth
            implicitHeight: bodyHeight
            Layout.preferredWidth: bodyWidth
            Layout.preferredHeight: bodyHeight
            Layout.minimumWidth: 1
            Layout.minimumHeight: 1
            Layout.maximumWidth: 2000
            Layout.maximumHeight: 2000

            property int syncCalls: 0

            AiResizeModel {
                id: popupAiResizeModel
                minWidth: Math.max(1, Math.round(fullRoot.bodyWidth))
                minHeight: Math.max(1, Math.round(fullRoot.bodyHeight))
                maxWidth: 600 + fullRoot.aiPreviewChromeWidth
                maxHeight: 800 + fullRoot.aiPreviewChromeHeight
                availableWidth: Math.max(0, fullRoot.aiAvailableWidth - fullRoot.aiWindowPadWidth)
                availableHeight: Math.max(0, fullRoot.aiAvailableHeight - fullRoot.aiWindowPadHeight)
                onUpperWidthChanged: if (fullRoot.aiPopupActive) fullRoot.syncLayoutBounds()
                onUpperHeightChanged: if (fullRoot.aiPopupActive) fullRoot.syncLayoutBounds()
            }

            function syncLayoutBounds() {
                const w = Math.max(1, Math.round(bodyWidth))
                const h = Math.max(1, Math.round(bodyHeight))
                const minW = w
                const minH = h
                const maxW = aiPopupActive ? Math.max(minW, Math.round(popupAiResizeModel.upperWidth)) : minW
                const maxH = aiPopupActive ? Math.max(minH, Math.round(popupAiResizeModel.upperHeight)) : minH
                if (minW > Layout.maximumWidth) {
                    Layout.maximumWidth = maxW
                    Layout.minimumWidth = minW
                } else {
                    Layout.minimumWidth = minW
                    Layout.maximumWidth = maxW
                }
                if (minH > Layout.maximumHeight) {
                    Layout.maximumHeight = maxH
                    Layout.minimumHeight = minH
                } else {
                    Layout.minimumHeight = minH
                    Layout.maximumHeight = maxH
                }
                const padW = rootStub.inPanel && !rootStub.usePlainHostWindow
                    ? Math.ceil(hostWindowStub.leftPadding + hostWindowStub.rightPadding)
                    : 0
                const padH = rootStub.inPanel && !rootStub.usePlainHostWindow
                    ? Math.ceil(hostWindowStub.topPadding + hostWindowStub.bottomPadding)
                    : 0
                rootStub.activeHostWindow.minimumWidth = Layout.minimumWidth + padW
                rootStub.activeHostWindow.minimumHeight = Layout.minimumHeight + padH
                rootStub.activeHostWindow.maximumWidth = Layout.maximumWidth + padW
                rootStub.activeHostWindow.maximumHeight = Layout.maximumHeight + padH
                if (!aiPopupActive && popupCardItem) {
                    syncCalls += 1
                    popupCardItem.scheduleWindowSizeSync()
                }
            }

            onBodyWidthChanged: syncLayoutBounds()
            onBodyHeightChanged: syncLayoutBounds()
            onAiPopupActiveChanged: syncLayoutBounds()
            Component.onCompleted: syncLayoutBounds()

            ColumnLayout {
                id: fullCol
                anchors.fill: parent
                anchors.margins: fullRoot.previewMargin
                spacing: 10

                Item {
                    id: previewStrip
                    visible: !rootStub.inPanel
                    Layout.fillWidth: true
                    implicitWidth: 340
                    implicitHeight: 34
                }

                Loader {
                    id: popupCardLoader
                    active: !rootStub.useMonolithicMorph
                    visible: active && (rootStub.inPanel || rootStub.previewPopupOpen)
                    Layout.alignment: Qt.AlignHCenter | Qt.AlignTop
                    Layout.fillWidth: fullRoot.aiPopupActive
                    Layout.fillHeight: fullRoot.aiPopupActive
                    Layout.preferredWidth: item ? item.implicitWidth : 340
                    Layout.preferredHeight: item ? item.implicitHeight : 160

                    onItemChanged: fullRoot.syncLayoutBounds()

                    sourceComponent: Component {
                        Item {
                            id: popupRoot
                            objectName: "popupCardStub"
                            property string activeTab: rootStub.activeTab
                            property int popupWidth: rootStub.popupWidth
                            property bool attachWindowGlass: rootStub.inPanel
                            readonly property int clampedPopupWidth: Math.max(300, Math.min(440, popupWidth))
                            readonly property bool aiResizable: resolvedTab === "ai"
                            readonly property var hostWindow: rootStub.activeHostWindow
                            readonly property var tabSpecs: [
                                { id: "media" },
                                { id: "live" },
                                { id: "privacy" },
                                { id: "timer" },
                                { id: "shelf" },
                                { id: "ai" }
                            ]
                            readonly property string resolvedTab: {
                                for (let i = 0; i < tabSpecs.length; ++i) {
                                    if (tabSpecs[i].id === activeTab)
                                        return activeTab
                                }
                                return "media"
                            }

                            property int windowSyncCalls: 0
                            property int lastSyncedW: 0
                            property int lastSyncedH: 0
                            property Item _aiLoaderItem: null

                            implicitWidth: mainCol.implicitWidth + (rootStub.paddingMenu * 2)
                            implicitHeight: mainCol.implicitHeight + (rootStub.paddingMenu * 2)

                            function syncAiLoaderLayout() {
                                let found = null
                                const kids = mainCol.children
                                for (let i = 0; i < kids.length; ++i) {
                                    if (kids[i] && kids[i].objectName === "aiTrialLoader") {
                                        found = kids[i]
                                        break
                                    }
                                }
                                _aiLoaderItem = found
                                if (found)
                                    found.Layout.fillHeight = popupRoot.aiResizable
                            }

                            function desiredWindowSize() {
                                const w = hostWindow
                                if (aiResizable || !w || !attachWindowGlass || !w.visible)
                                    return null
                                const minW = Math.round(w.minimumWidth || 0)
                                const maxW = Math.round(w.maximumWidth || 0)
                                const minH = Math.round(w.minimumHeight || 0)
                                const maxH = Math.round(w.maximumHeight || 0)
                                if (minW <= 0 || minH <= 0)
                                    return null
                                const targetW = (maxW > 0 && maxW < minW) ? maxW : minW
                                const targetH = (maxH > 0 && maxH < minH) ? maxH : minH
                                return { w: targetW, h: targetH }
                            }

                            function scheduleWindowSizeSync() {
                                const target = desiredWindowSize()
                                if (!target)
                                    return
                                windowSyncCalls += 1
                                lastSyncedW = target.w
                                lastSyncedH = target.h
                            }

                            onAiResizableChanged: syncAiLoaderLayout()
                            Component.onCompleted: syncAiLoaderLayout()

                            ColumnLayout {
                                id: mainCol
                                objectName: "popupMainCol"
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.margins: rootStub.paddingMenu
                                spacing: 10
                                width: popupRoot.aiResizable
                                    ? Math.max(popupRoot.clampedPopupWidth, parent.width - (rootStub.paddingMenu * 2))
                                    : popupRoot.clampedPopupWidth
                                height: popupRoot.aiResizable
                                    ? Math.max(mainCol.implicitHeight, parent.height - (rootStub.paddingMenu * 2))
                                    : mainCol.implicitHeight
                                onChildrenChanged: popupRoot.syncAiLoaderLayout()

                                Item {
                                    id: tabBar
                                    objectName: "popupTabBar"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
                                    Layout.fillWidth: true
                                    implicitHeight: 30
                                }

                                Item {
                                    visible: popupRoot.resolvedTab === "media"
                                    Layout.fillWidth: true
                                    implicitHeight: 190
                                }
                                Item {
                                    visible: popupRoot.resolvedTab === "live"
                                    Layout.fillWidth: true
                                    implicitHeight: 165
                                }
                                Item {
                                    visible: popupRoot.resolvedTab === "privacy"
                                    Layout.fillWidth: true
                                    implicitHeight: 150
                                }
                                Item {
                                    visible: popupRoot.resolvedTab === "timer"
                                    Layout.fillWidth: true
                                    implicitHeight: 210
                                }
                                Loader {
                                    id: aiTrialLoader
                                    objectName: "aiTrialLoader"
                                    Layout.fillWidth: true
                                    active: popupRoot.resolvedTab === "ai"
                                    visible: active
                                    sourceComponent: Component {
                                        TrialChat {
                                            transportEnabled: false
                                            availableHeight: 350
                                        }
                                    }
                                }
                                Item {
                                    visible: popupRoot.resolvedTab === "shelf"
                                    Layout.fillWidth: true
                                    implicitHeight: 140
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    TestCase {
        name: "PopupResize"
        when: windowShown

        function findOne(node, objName, seen) {
            seen = seen || []
            if (!node || seen.indexOf(node) !== -1)
                return null
            seen.push(node)
            if (node.objectName === objName)
                return node
            if (node.contentItem) {
                const hit = findOne(node.contentItem, objName, seen)
                if (hit)
                    return hit
            }
            for (let i = 0; node.children && i < node.children.length; ++i) {
                const hit = findOne(node.children[i], objName, seen)
                if (hit)
                    return hit
            }
            return null
        }

        function waitFrames(n) {
            for (let i = 0; i < (n || 2); ++i) {
                const before = scene.afterAnimatingCount
                if (scene.Window.window)
                    scene.Window.window.update()
                tryVerify(() => scene.afterAnimatingCount > before, 1000, "Frame did not render")
            }
        }

        function settle() {
            waitForPolish(fullRoot)
            waitFrames(1)
        }

        function init() {
            rootStub.inPanel = true
            rootStub.useMonolithicMorph = false
            rootStub.previewPopupOpen = true
            rootStub.usePlainHostWindow = false
            hostWindowStub.leftPadding = 4
            hostWindowStub.rightPadding = 4
            hostWindowStub.topPadding = 4
            hostWindowStub.bottomPadding = 4
            rootStub.popupWidth = 368
            rootStub.availableScreenRect = Qt.rect(0, 0, 1920, 1080)
            rootStub.activeTab = "media"
            fullRoot.width = fullRoot.bodyWidth
            fullRoot.height = fullRoot.bodyHeight
            fullRoot.syncCalls = 0
            settle()
        }

        function test_non_ai_tabs_locked_to_body() {
            failOnWarning(/.*/)
            const tabs = [
                { id: "media", h: 190 },
                { id: "live", h: 165 },
                { id: "privacy", h: 150 },
                { id: "timer", h: 210 },
                { id: "shelf", h: 140 }
            ]
            for (let i = 0; i < tabs.length; ++i) {
                rootStub.activeTab = tabs[i].id
                settle()
                const expectedW = 368 + 12
                const expectedH = 30 + 10 + tabs[i].h + 12
                compare(fullRoot.aiPopupActive, false)
                compare(fullRoot.bodyWidth, expectedW, "tab=" + tabs[i].id)
                compare(fullRoot.bodyHeight, expectedH, "tab=" + tabs[i].id)
                compare(fullRoot.Layout.minimumWidth, expectedW, "minW locked on " + tabs[i].id)
                compare(fullRoot.Layout.maximumWidth, expectedW, "maxW locked on " + tabs[i].id)
                compare(fullRoot.Layout.minimumHeight, expectedH, "minH locked on " + tabs[i].id)
                compare(fullRoot.Layout.maximumHeight, expectedH, "maxH locked on " + tabs[i].id)
                compare(fullRoot.Layout.preferredWidth, expectedW, "prefW on " + tabs[i].id)
                compare(fullRoot.Layout.preferredHeight, expectedH, "prefH on " + tabs[i].id)
                compare(popupCardLoader.Layout.fillWidth, false)
                compare(popupCardLoader.Layout.fillHeight, false)
                const desired = fullRoot.popupCardItem.desiredWindowSize()
                verify(desired !== null, "non-AI tab must keep window sync active")
                compare(desired.w, expectedW + 8)
                compare(desired.h, expectedH + 8)
            }

            // Screen rect changes on a non-AI tab must not trigger extra syncLayoutBounds/windowSync calls.
            const syncBefore = fullRoot.syncCalls
            rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
            settle()
            compare(fullRoot.syncCalls, syncBefore, "non-AI tab must not re-sync when availableScreenRect changes")
        }

        function test_ai_tab_min_lt_max_and_clamps_to_screen() {
            failOnWarning(/.*/)
            rootStub.activeTab = "ai"
            settle()
            const naturalW = 368 + 12
            const naturalH = 30 + 10 + 350 + 12
            compare(fullRoot.aiPopupActive, true)
            compare(fullRoot.bodyWidth, naturalW)
            compare(fullRoot.bodyHeight, naturalH)
            compare(fullRoot.Layout.minimumWidth, naturalW)
            compare(fullRoot.Layout.minimumHeight, naturalH)
            // Decision 2: 600 x 800 applies to the island body, matching IslandMorphWindow.
            compare(fullRoot.Layout.maximumWidth, 600)
            compare(fullRoot.Layout.maximumHeight, 800)
            compare(hostWindowStub.minimumWidth, naturalW + 8)
            compare(hostWindowStub.minimumHeight, naturalH + 8)
            compare(hostWindowStub.maximumWidth, 608)
            compare(hostWindowStub.maximumHeight, 808)
            compare(fullRoot.Layout.preferredWidth, naturalW)
            compare(fullRoot.Layout.preferredHeight, naturalH)
            verify(fullRoot.Layout.minimumWidth < fullRoot.Layout.maximumWidth)
            verify(fullRoot.Layout.minimumHeight < fullRoot.Layout.maximumHeight)
            compare(fullRoot.popupCardItem.desiredWindowSize(), null,
                "desiredWindowSize must return null on AI tab so Plasma controls popup size")

            // KVM 1280x800 with top+bottom panels -> available height 686 clamps outer window to 686 (body 678)
            // while body width still reaches 600 (window 608).
            rootStub.availableScreenRect = Qt.rect(0, 41, 1280, 686)
            settle()
            compare(fullRoot.Layout.maximumWidth, 600)
            compare(fullRoot.Layout.maximumHeight, 686 - 8)
            compare(hostWindowStub.maximumWidth, 608)
            compare(hostWindowStub.maximumHeight, 686)

            // Laptop 1366x768 with 36 px top panel -> available height 732 clamps outer window to 732 (body 724).
            rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
            settle()
            compare(fullRoot.Layout.maximumWidth, 600)
            compare(fullRoot.Layout.maximumHeight, 732 - 8)
            compare(hostWindowStub.maximumHeight, 732)

            // Available area smaller than minimum -> minimum wins (max == min).
            rootStub.availableScreenRect = Qt.rect(0, 36, 320, 300)
            settle()
            compare(fullRoot.Layout.minimumWidth, naturalW)
            compare(fullRoot.Layout.maximumWidth, naturalW)
            compare(fullRoot.Layout.minimumHeight, naturalH)
            compare(fullRoot.Layout.maximumHeight, naturalH)

            // Plain host window without leftPadding/rightPadding/topPadding/bottomPadding must work with 0 QWARN.
            rootStub.usePlainHostWindow = true
            rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
            settle()
            compare(fullRoot.Layout.maximumWidth, 600)
            compare(fullRoot.Layout.maximumHeight, 732)
        }

        function test_ai_to_timer_restores_lock_and_syncs() {
            failOnWarning(/.*/)
            rootStub.activeTab = "ai"
            settle()
            verify(fullRoot.Layout.minimumWidth < fullRoot.Layout.maximumWidth)
            verify(fullRoot.Layout.minimumHeight < fullRoot.Layout.maximumHeight)
            compare(popupCardLoader.Layout.fillWidth, true)
            compare(popupCardLoader.Layout.fillHeight, true)

            const syncBefore = fullRoot.popupCardItem.windowSyncCalls
            rootStub.activeTab = "timer"
            settle()
            const timerW = 368 + 12
            const timerH = 30 + 10 + 210 + 12
            compare(fullRoot.aiPopupActive, false)
            compare(fullRoot.Layout.minimumWidth, timerW)
            compare(fullRoot.Layout.maximumWidth, timerW)
            compare(fullRoot.Layout.minimumHeight, timerH)
            compare(fullRoot.Layout.maximumHeight, timerH)
            compare(popupCardLoader.Layout.fillWidth, false)
            compare(popupCardLoader.Layout.fillHeight, false)
            verify(fullRoot.popupCardItem.windowSyncCalls > syncBefore,
                "switching AI -> Timer must invoke scheduleWindowSizeSync")
            compare(fullRoot.popupCardItem.lastSyncedW, timerW + 8)
            compare(fullRoot.popupCardItem.lastSyncedH, timerH + 8)
        }

        function test_ai_content_fills_extra_height_and_width() {
            failOnWarning(/.*/)
            // Start above the 400 px compact breakpoint so header font stays 16 px during width+height growth.
            rootStub.popupWidth = 410
            rootStub.activeTab = "ai"
            settle()
            const mainCol = findOne(fullRoot, "popupMainCol")
            const tabBar = findOne(fullRoot, "popupTabBar")
            const aiLoader = findOne(fullRoot, "aiTrialLoader")
            verify(mainCol !== null && tabBar !== null && aiLoader !== null)
            tryVerify(() => aiLoader.status === Loader.Ready && aiLoader.item !== null)
            settle()

            const chat = aiLoader.item
            const header = findOne(chat, "aiHeaderTitle")
            const transcript = findOne(chat, "transcript")
            const composer = findOne(chat, "aiComposer")
            verify(header !== null && transcript !== null && composer !== null)

            const hAtMin = {
                tab: tabBar.height,
                header: header.height,
                transcript: transcript.height,
                composer: composer.height,
                chat: chat.height
            }

            // Simulate Plasma resizing AppletPopup to 540 x 680.
            fullRoot.width = 540
            fullRoot.height = 680
            settle()

            compare(Math.round(popupCardLoader.width), 540)
            compare(Math.round(popupCardLoader.height), 680)
            compare(Math.round(mainCol.width), 540 - 12)
            compare(Math.round(mainCol.height), 680 - 12)
            compare(Math.round(aiLoader.width), 540 - 12)
            compare(Math.round(aiLoader.height), 680 - 12 - Math.round(tabBar.height) - 10)
            compare(Math.round(chat.height), Math.round(aiLoader.height))
            compare(tabBar.height, hAtMin.tab, "tab bar height must stay fixed")
            compare(header.height, hAtMin.header, "header height must stay fixed")
            // From 520 px the composer's controls are 32 px, not 28.
            compare(hAtMin.composer, 76)
            compare(composer.height, 80)
            const deltaChat = chat.height - hAtMin.chat
            verify(deltaChat > 250, "TrialChat must absorb extra height, delta=" + deltaChat)
            // From 520 px the panel's padding is 16, not 12, at the top and at the bottom,
            // and the composer is 4 px taller.
            verify(Math.abs((transcript.height - hAtMin.transcript) - (deltaChat - 8 - 4)) <= 2,
                "transcript must grow by full extra height: transcriptDelta="
                + (transcript.height - hAtMin.transcript) + " chatDelta=" + deltaChat)
            compare(fullRoot.popupCardItem.desiredWindowSize(), null)
        }

        function test_preview_mode_chrome_and_fill() {
            failOnWarning(/.*/)
            rootStub.inPanel = false
            rootStub.previewPopupOpen = true
            rootStub.activeTab = "ai"
            settle()

            const previewChromeW = 28
            const previewChromeH = 34 + 10 + 28
            const naturalW = 368 + 12 + 28
            const naturalH = 30 + 10 + 350 + 12 + (34 + 10 + 28)
            compare(fullRoot.Layout.minimumWidth, naturalW)
            compare(fullRoot.Layout.minimumHeight, naturalH)
            // Preview mode adds only preview chrome so popupCardLoader (IslandPopup body) caps at 600 x 800.
            compare(fullRoot.Layout.maximumWidth, 600 + previewChromeW)
            compare(fullRoot.Layout.maximumHeight, 800 + previewChromeH)

            const aiLoader = findOne(fullRoot, "aiTrialLoader")
            tryVerify(() => aiLoader !== null && aiLoader.status === Loader.Ready && aiLoader.item !== null)
            fullRoot.width = 560
            fullRoot.height = 720
            settle()
            compare(Math.round(popupCardLoader.width), 560 - 28)
            compare(Math.round(popupCardLoader.height), 720 - 28 - 34 - 10)
            compare(Math.round(aiLoader.item.height), 720 - 28 - 34 - 10 - 12 - 30 - 10)
        }
    }
}
