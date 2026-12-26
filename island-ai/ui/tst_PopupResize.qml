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
        property int expandedWidth: -1
        property int expandedHeight: -1
        property bool includeAiTab: true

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
            readonly property bool popupResizable: !rootStub.useMonolithicMorph
                && (rootStub.inPanel || rootStub.previewPopupOpen)
                && popupCardItem !== null
            readonly property int preferredBodyWidth: popupResizable
                ? Math.round(popupAiResizeModel.effectiveWidth)
                : bodyWidth
            readonly property int preferredBodyHeight: popupResizable
                ? Math.round(popupAiResizeModel.effectiveHeight)
                : bodyHeight

            implicitWidth: bodyWidth
            implicitHeight: bodyHeight
            Layout.preferredWidth: preferredBodyWidth
            Layout.preferredHeight: preferredBodyHeight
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
                userWidth: rootStub.expandedWidth > 0
                    ? (Math.round(rootStub.expandedWidth) + fullRoot.aiPreviewChromeWidth)
                    : -1
                userHeight: rootStub.expandedHeight > 0
                    ? (Math.round(rootStub.expandedHeight) + fullRoot.aiPreviewChromeHeight)
                    : -1
                onUpperWidthChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()
                onUpperHeightChanged: if (fullRoot.popupResizable) fullRoot.syncLayoutBounds()
            }

            function syncLayoutBounds() {
                syncCalls += 1
                const minW = Math.max(1, Math.round(bodyWidth))
                const minH = Math.max(1, Math.round(bodyHeight))
                const maxW = popupResizable ? Math.max(minW, Math.round(popupAiResizeModel.upperWidth)) : minW
                const maxH = popupResizable ? Math.max(minH, Math.round(popupAiResizeModel.upperHeight)) : minH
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
            }

            onBodyWidthChanged: syncLayoutBounds()
            onBodyHeightChanged: syncLayoutBounds()
            onPopupResizableChanged: syncLayoutBounds()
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
                    Layout.fillWidth: fullRoot.popupResizable
                    Layout.fillHeight: fullRoot.popupResizable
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
                            readonly property bool aiTabActive: resolvedTab === "ai"
                            readonly property var hostWindow: rootStub.activeHostWindow
                            readonly property var tabSpecs: {
                                const tabs = [
                                    { id: "media" },
                                    { id: "live" },
                                    { id: "privacy" },
                                    { id: "timer" },
                                    { id: "shelf" }
                                ]
                                if (rootStub.includeAiTab)
                                    tabs.push({ id: "ai" })
                                return tabs
                            }
                            readonly property string resolvedTab: {
                                for (let i = 0; i < tabSpecs.length; ++i) {
                                    if (tabSpecs[i].id === activeTab)
                                        return activeTab
                                }
                                return "media"
                            }

                            property int windowSyncCalls: 0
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
                                    found.Layout.fillHeight = popupRoot.aiTabActive
                            }

                            Component {
                                id: aiLoaderComponent
                                AiChatLoader {
                                    objectName: "aiTrialLoader"
                                    Layout.fillWidth: true
                                    active: popupRoot.resolvedTab === "ai"
                                    visible: active
                                    availableHeight: 350
                                    Component.onCompleted: setSource("TrialChat.qml", {
                                        transportEnabled: false,
                                        availableHeight: 350
                                    })
                                }
                            }

                            onAiTabActiveChanged: syncAiLoaderLayout()
                            Component.onCompleted: {
                                if (rootStub.includeAiTab)
                                    aiLoaderComponent.createObject(mainCol)
                                syncAiLoaderLayout()
                            }

                            ColumnLayout {
                                id: mainCol
                                objectName: "popupMainCol"
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.margins: rootStub.paddingMenu
                                spacing: 10
                                width: Math.max(popupRoot.clampedPopupWidth, parent.width - (rootStub.paddingMenu * 2))
                                height: (popupRoot.aiTabActive && popupRoot._aiLoaderItem !== null)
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
                                    objectName: "mediaStub"
                                    visible: popupRoot.resolvedTab === "media"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
                                    Layout.fillWidth: true
                                    implicitHeight: 190
                                }
                                Item {
                                    objectName: "liveStub"
                                    visible: popupRoot.resolvedTab === "live"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
                                    Layout.fillWidth: true
                                    implicitHeight: 165
                                }
                                Item {
                                    objectName: "privacyStub"
                                    visible: popupRoot.resolvedTab === "privacy"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
                                    Layout.fillWidth: true
                                    implicitHeight: 150
                                }
                                Item {
                                    objectName: "timerStub"
                                    visible: popupRoot.resolvedTab === "timer"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
                                    Layout.fillWidth: true
                                    implicitHeight: 210
                                }
                                Item {
                                    objectName: "shelfStub"
                                    visible: popupRoot.resolvedTab === "shelf"
                                    Layout.preferredWidth: popupRoot.clampedPopupWidth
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

        property int nativeSavedBodyW: -1
        property int nativeSavedBodyH: -1

        function hostPadW() {
            return rootStub.inPanel && !rootStub.usePlainHostWindow
                ? Math.ceil(hostWindowStub.leftPadding + hostWindowStub.rightPadding)
                : 0
        }

        function hostPadH() {
            return rootStub.inPanel && !rootStub.usePlainHostWindow
                ? Math.ceil(hostWindowStub.topPadding + hostWindowStub.bottomPadding)
                : 0
        }

        // Mirrors Plasma AppletPopup clamping current size to [Layout.minimum, Layout.maximum]
        // without snapping back to minimum.
        function applyPlasmaBoundsClamp() {
            const clampedW = Math.max(fullRoot.Layout.minimumWidth,
                Math.min(fullRoot.Layout.maximumWidth, Math.round(fullRoot.width)))
            const clampedH = Math.max(fullRoot.Layout.minimumHeight,
                Math.min(fullRoot.Layout.maximumHeight, Math.round(fullRoot.height)))
            fullRoot.width = clampedW
            fullRoot.height = clampedH
            rootStub.activeHostWindow.width = clampedW + hostPadW()
            rootStub.activeHostWindow.height = clampedH + hostPadH()
        }

        // Mirrors user resizing AppletPopup natively and Plasma saving that popup size.
        function simulateNativeResize(targetBodyW, targetBodyH) {
            const clampedW = Math.max(fullRoot.Layout.minimumWidth,
                Math.min(fullRoot.Layout.maximumWidth, Math.round(targetBodyW)))
            const clampedH = Math.max(fullRoot.Layout.minimumHeight,
                Math.min(fullRoot.Layout.maximumHeight, Math.round(targetBodyH)))
            nativeSavedBodyW = clampedW
            nativeSavedBodyH = clampedH
            fullRoot.width = clampedW
            fullRoot.height = clampedH
            rootStub.activeHostWindow.width = clampedW + hostPadW()
            rootStub.activeHostWindow.height = clampedH + hostPadH()
            settle()
        }

        // Mirrors Plasma AppletPopup close & reopen: restores native saved size when present,
        // otherwise falls back to Layout.preferredWidth/Height, always clamped to [min, max].
        function simulateCloseAndReopen(nextTab) {
            rootStub.activeHostWindow.visible = false
            settle()
            if (nextTab !== undefined)
                rootStub.activeTab = nextTab
            rootStub.activeHostWindow.visible = true
            settle()
            const wantW = nativeSavedBodyW > 0 ? nativeSavedBodyW : fullRoot.Layout.preferredWidth
            const wantH = nativeSavedBodyH > 0 ? nativeSavedBodyH : fullRoot.Layout.preferredHeight
            const clampedW = Math.max(fullRoot.Layout.minimumWidth,
                Math.min(fullRoot.Layout.maximumWidth, Math.round(wantW)))
            const clampedH = Math.max(fullRoot.Layout.minimumHeight,
                Math.min(fullRoot.Layout.maximumHeight, Math.round(wantH)))
            fullRoot.width = clampedW
            fullRoot.height = clampedH
            rootStub.activeHostWindow.width = clampedW + hostPadW()
            rootStub.activeHostWindow.height = clampedH + hostPadH()
            settle()
        }

        function init() {
            rootStub.inPanel = true
            rootStub.useMonolithicMorph = false
            rootStub.previewPopupOpen = true
            rootStub.usePlainHostWindow = false
            rootStub.includeAiTab = true
            rootStub.expandedWidth = -1
            rootStub.expandedHeight = -1
            nativeSavedBodyW = -1
            nativeSavedBodyH = -1
            hostWindowStub.visible = true
            plainWindowStub.visible = true
            hostWindowStub.leftPadding = 4
            hostWindowStub.rightPadding = 4
            hostWindowStub.topPadding = 4
            hostWindowStub.bottomPadding = 4
            rootStub.popupWidth = 368
            rootStub.availableScreenRect = Qt.rect(0, 0, 1920, 1080)
            rootStub.activeTab = "media"
            popupCardLoader.active = false
            popupCardLoader.active = Qt.binding(() => !rootStub.useMonolithicMorph)
            settle()
            fullRoot.width = fullRoot.Layout.preferredWidth
            fullRoot.height = fullRoot.Layout.preferredHeight
            rootStub.activeHostWindow.width = fullRoot.width + hostPadW()
            rootStub.activeHostWindow.height = fullRoot.height + hostPadH()
            fullRoot.syncCalls = 0
            if (fullRoot.popupCardItem)
                fullRoot.popupCardItem.windowSyncCalls = 0
            settle()
        }

        function test_all_tabs_resizable_bounds_and_default_fit() {
            failOnWarning(/.*/)
            const tabs = [
                { id: "media", h: 190 },
                { id: "live", h: 165 },
                { id: "privacy", h: 150 },
                { id: "timer", h: 210 },
                { id: "shelf", h: 140 },
                { id: "ai", h: 350 }
            ]
            for (let i = 0; i < tabs.length; ++i) {
                rootStub.activeTab = tabs[i].id
                settle()
                if (tabs[i].id === "ai") {
                    const aiLoader = findOne(fullRoot, "aiTrialLoader")
                    verify(aiLoader !== null, "aiTrialLoader must exist in 6-tab overlay mode")
                    tryVerify(() => aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
                    settle()
                }
                const expectedW = 368 + 12
                const expectedH = 30 + 10 + tabs[i].h + 12
                compare(fullRoot.bodyWidth, expectedW, "tab=" + tabs[i].id)
                compare(fullRoot.bodyHeight, expectedH, "tab=" + tabs[i].id)
                compare(fullRoot.Layout.minimumWidth, expectedW, "minW on " + tabs[i].id)
                compare(fullRoot.Layout.minimumHeight, expectedH, "minH on " + tabs[i].id)
                compare(fullRoot.Layout.maximumWidth, 600, "maxW on " + tabs[i].id)
                compare(fullRoot.Layout.maximumHeight, 800, "maxH on " + tabs[i].id)
                compare(hostWindowStub.minimumWidth, expectedW + 8, "win minW on " + tabs[i].id)
                compare(hostWindowStub.minimumHeight, expectedH + 8, "win minH on " + tabs[i].id)
                compare(hostWindowStub.maximumWidth, 608, "win maxW on " + tabs[i].id)
                compare(hostWindowStub.maximumHeight, 808, "win maxH on " + tabs[i].id)
                compare(fullRoot.Layout.preferredWidth, expectedW, "default prefW on " + tabs[i].id)
                compare(fullRoot.Layout.preferredHeight, expectedH, "default prefH on " + tabs[i].id)
                verify(fullRoot.Layout.minimumWidth < fullRoot.Layout.maximumWidth, "minW < maxW on " + tabs[i].id)
                verify(fullRoot.Layout.minimumHeight < fullRoot.Layout.maximumHeight, "minH < maxH on " + tabs[i].id)
                compare(popupCardLoader.Layout.fillWidth, true, "fillWidth on " + tabs[i].id)
                compare(popupCardLoader.Layout.fillHeight, true, "fillHeight on " + tabs[i].id)
                compare(fullRoot.popupCardItem.windowSyncCalls, 0,
                    "no forced sync to minimum on " + tabs[i].id)
            }

            // Screen-bound clamping applies to both non-AI (Play) and AI tabs with Plasma frame padding.
            const clampTabs = [
                { id: "media", naturalH: 30 + 10 + 190 + 12 },
                { id: "ai", naturalH: 30 + 10 + 350 + 12 }
            ]
            for (let c = 0; c < clampTabs.length; ++c) {
                rootStub.availableScreenRect = Qt.rect(0, 0, 1920, 1080)
                rootStub.usePlainHostWindow = false
                rootStub.activeTab = clampTabs[c].id
                settle()
                if (clampTabs[c].id === "ai") {
                    const aiLoader = findOne(fullRoot, "aiTrialLoader")
                    tryVerify(() => aiLoader !== null && aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
                    settle()
                }
                const naturalW = 368 + 12
                const naturalH = clampTabs[c].naturalH

                // KVM 1280x800 with top+bottom panels -> available height 686 clamps outer window to 686 (body 678).
                rootStub.availableScreenRect = Qt.rect(0, 41, 1280, 686)
                settle()
                compare(fullRoot.Layout.maximumWidth, 600, "KVM maxW on " + clampTabs[c].id)
                compare(fullRoot.Layout.maximumHeight, 686 - 8, "KVM maxH on " + clampTabs[c].id)
                compare(hostWindowStub.maximumWidth, 608)
                compare(hostWindowStub.maximumHeight, 686)

                // Laptop 1366x768 with 36 px top panel -> available height 732 clamps outer window to 732 (body 724).
                rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
                settle()
                compare(fullRoot.Layout.maximumWidth, 600)
                compare(fullRoot.Layout.maximumHeight, 732 - 8)
                compare(hostWindowStub.maximumHeight, 732)

                // Available area smaller than minimum -> minimum wins (max == min).
                rootStub.availableScreenRect = Qt.rect(0, 36, 320, 200)
                settle()
                compare(fullRoot.Layout.minimumWidth, naturalW)
                compare(fullRoot.Layout.maximumWidth, naturalW)
                compare(fullRoot.Layout.minimumHeight, naturalH)
                compare(fullRoot.Layout.maximumHeight, naturalH)

                // Plain host window without padding properties works with 0 QWARN.
                rootStub.usePlainHostWindow = true
                rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
                settle()
                compare(fullRoot.Layout.maximumWidth, 600)
                compare(fullRoot.Layout.maximumHeight, 732)
            }
        }

        function test_user_resize_500x600_across_tabs_async_ai_and_reopen() {
            failOnWarning(/.*/)
            const mainCol = findOne(fullRoot, "popupMainCol")
            const tabBar = findOne(fullRoot, "popupTabBar")
            verify(mainCol !== null && tabBar !== null)

            // Start on Play (media) and user-resize natively to 500 x 600.
            rootStub.activeTab = "media"
            settle()
            const syncBeforeResize = fullRoot.syncCalls
            simulateNativeResize(500, 600)
            compare(Math.round(fullRoot.width), 500, "Play body width after native resize")
            compare(Math.round(fullRoot.height), 600, "Play body height after native resize")
            compare(hostWindowStub.width, 508, "Play window width includes frame padding")
            compare(hostWindowStub.height, 608, "Play window height includes frame padding")
            compare(fullRoot.syncCalls, syncBeforeResize, "resize must not trigger syncLayoutBounds loop")
            compare(fullRoot.popupCardItem.windowSyncCalls, 0, "no forced sync to minimum during resize")

            // Verify every non-AI tab stays 500 x 600, uses extra width, and never stretches vertically.
            const nonAiTabs = [
                { id: "media", stub: "mediaStub", h: 190 },
                { id: "live", stub: "liveStub", h: 165 },
                { id: "privacy", stub: "privacyStub", h: 150 },
                { id: "timer", stub: "timerStub", h: 210 },
                { id: "shelf", stub: "shelfStub", h: 140 }
            ]
            for (let i = 0; i < nonAiTabs.length; ++i) {
                const t = nonAiTabs[i]
                rootStub.activeTab = t.id
                settle()
                applyPlasmaBoundsClamp()
                settle()
                const modStub = findOne(fullRoot, t.stub)
                verify(modStub !== null, "missing stub " + t.stub)
                compare(Math.round(fullRoot.width), 500, "body width preserved on " + t.id)
                compare(Math.round(fullRoot.height), 600, "body height preserved on " + t.id)
                compare(hostWindowStub.width, 508, "window width preserved on " + t.id)
                compare(hostWindowStub.height, 608, "window height preserved on " + t.id)
                compare(Math.round(popupCardLoader.width), 500, "card fills width on " + t.id)
                compare(Math.round(popupCardLoader.height), 600, "card fills height on " + t.id)
                compare(Math.round(mainCol.width), 500 - 12, "mainCol uses extra width on " + t.id)
                compare(Math.round(tabBar.width), 500 - 12, "tab bar fills extra width on " + t.id)
                compare(Math.round(tabBar.height), 30, "tab bar height stays fixed on " + t.id)
                compare(Math.round(modStub.width), 500 - 12, "non-AI module uses extra width on " + t.id)
                compare(Math.round(modStub.height), t.h, "non-AI module keeps natural height on " + t.id)
                compare(Math.round(mainCol.height), 30 + 10 + t.h, "mainCol keeps natural height on " + t.id)
                compare(fullRoot.popupCardItem.windowSyncCalls, 0, "no forced sync on " + t.id)
            }

            // Switch to AI tab: must remain 500 x 600 through async Loading -> Ready transition.
            const aiLoader = findOne(fullRoot, "aiTrialLoader")
            verify(aiLoader !== null)
            const placeholder = findOne(aiLoader, "aiLoadingPlaceholder")
            verify(placeholder !== null)
            rootStub.activeTab = "ai"
            compare(aiLoader.status, Loader.Loading, "AI tab must load asynchronously")
            compare(aiLoader.item, null)
            compare(placeholder.visible, true)
            applyPlasmaBoundsClamp()
            waitForPolish(mainCol)
            compare(Math.round(fullRoot.width), 500, "body width preserved during async AI loading")
            compare(Math.round(fullRoot.height), 600, "body height preserved during async AI loading")
            compare(Math.round(mainCol.width), 500 - 12)
            compare(Math.round(mainCol.height), 600 - 12)
            compare(Math.round(aiLoader.width), 500 - 12)
            compare(Math.round(aiLoader.height), 600 - 12 - 30 - 10)
            if (aiLoader.status === Loader.Loading) {
                compare(Math.round(placeholder.width), 500 - 12)
                compare(Math.round(placeholder.height), 600 - 12 - 30 - 10)
            }

            tryVerify(() => aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000,
                "AiChatLoader must reach Ready")
            settle()
            applyPlasmaBoundsClamp()
            settle()
            compare(placeholder.visible, false)
            compare(Math.round(fullRoot.width), 500, "body width preserved when AI Ready")
            compare(Math.round(fullRoot.height), 600, "body height preserved when AI Ready")
            compare(hostWindowStub.width, 508)
            compare(hostWindowStub.height, 608)
            compare(Math.round(mainCol.width), 500 - 12)
            compare(Math.round(mainCol.height), 600 - 12)
            compare(Math.round(aiLoader.height), 600 - 12 - 30 - 10)
            compare(Math.round(aiLoader.item.height), 600 - 12 - 30 - 10)

            // Switch back from AI -> Timer -> Play: 500 x 600 stays intact, AI unloads cleanly.
            rootStub.activeTab = "timer"
            settle()
            applyPlasmaBoundsClamp()
            settle()
            compare(aiLoader.active, false)
            compare(aiLoader.item, null)
            compare(Math.round(fullRoot.width), 500)
            compare(Math.round(fullRoot.height), 600)
            compare(fullRoot.popupCardItem.windowSyncCalls, 0)

            rootStub.activeTab = "media"
            settle()
            applyPlasmaBoundsClamp()
            settle()
            compare(Math.round(fullRoot.width), 500)
            compare(Math.round(fullRoot.height), 600)

            // Close and reopen preserves Plasma's natively remembered 500 x 600 across tabs.
            simulateCloseAndReopen("media")
            compare(Math.round(fullRoot.width), 500, "reopen on Play keeps native 500 width")
            compare(Math.round(fullRoot.height), 600, "reopen on Play keeps native 600 height")
            compare(hostWindowStub.width, 508)
            compare(hostWindowStub.height, 608)

            simulateCloseAndReopen("ai")
            tryVerify(() => aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
            settle()
            applyPlasmaBoundsClamp()
            settle()
            compare(Math.round(fullRoot.width), 500, "reopen on AI keeps native 500 width")
            compare(Math.round(fullRoot.height), 600, "reopen on AI keeps native 600 height")
            compare(Math.round(aiLoader.item.height), 600 - 12 - 30 - 10)

            // Transient screen shrink clamps window cleanly without mutating R1 config keys.
            rootStub.availableScreenRect = Qt.rect(0, 41, 1280, 520)
            settle()
            applyPlasmaBoundsClamp()
            settle()
            compare(fullRoot.Layout.maximumHeight, 520 - 8)
            compare(Math.round(fullRoot.height), 520 - 8)
            compare(rootStub.expandedWidth, -1, "Classic Detached must not write transient width to R1 config")
            compare(rootStub.expandedHeight, -1, "Classic Detached must not write transient height to R1 config")

            // Restoring screen size allows native remembered 500 x 600 on reopen.
            rootStub.availableScreenRect = Qt.rect(0, 0, 1920, 1080)
            simulateCloseAndReopen("media")
            compare(Math.round(fullRoot.width), 500)
            compare(Math.round(fullRoot.height), 600)
        }

        function test_r1_config_preferred_size_when_no_native_saved_value() {
            failOnWarning(/.*/)
            rootStub.expandedWidth = 500
            rootStub.expandedHeight = 600
            settle()

            const tabs = ["media", "live", "privacy", "timer", "shelf", "ai"]
            for (let i = 0; i < tabs.length; ++i) {
                rootStub.activeTab = tabs[i]
                settle()
                if (tabs[i] === "ai") {
                    const aiLoader = findOne(fullRoot, "aiTrialLoader")
                    tryVerify(() => aiLoader !== null && aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
                    settle()
                }
                compare(fullRoot.Layout.preferredWidth, 500, "R1 prefW honored on " + tabs[i])
                compare(fullRoot.Layout.preferredHeight, 600, "R1 prefH honored on " + tabs[i])
                verify(fullRoot.Layout.minimumWidth <= fullRoot.Layout.preferredWidth)
                verify(fullRoot.Layout.preferredWidth <= fullRoot.Layout.maximumWidth)
                verify(fullRoot.Layout.minimumHeight <= fullRoot.Layout.preferredHeight)
                verify(fullRoot.Layout.preferredHeight <= fullRoot.Layout.maximumHeight)
            }

            // Reopen with no native saved size opens at R1 preferred 500 x 600.
            simulateCloseAndReopen("media")
            compare(Math.round(fullRoot.width), 500)
            compare(Math.round(fullRoot.height), 600)

            // Smaller screen clamps preferredHeight to upperHeight without mutating expandedHeight.
            rootStub.availableScreenRect = Qt.rect(0, 41, 1280, 520)
            settle()
            compare(fullRoot.Layout.maximumHeight, 520 - 8)
            compare(fullRoot.Layout.preferredHeight, 520 - 8)
            compare(rootStub.expandedHeight, 600)

            // Expanded preview adds preview chrome so inner body honors R1 500 x 600.
            rootStub.availableScreenRect = Qt.rect(0, 0, 1920, 1080)
            rootStub.inPanel = false
            rootStub.previewPopupOpen = true
            settle()
            compare(fullRoot.Layout.preferredWidth, 500 + 28)
            compare(fullRoot.Layout.preferredHeight, 600 + 34 + 10 + 28)

            // Collapsed preview ignores R1 expanded dimensions and stays compact.
            rootStub.previewPopupOpen = false
            settle()
            compare(fullRoot.Layout.preferredWidth, fullRoot.bodyWidth)
            compare(fullRoot.Layout.preferredHeight, 34 + 28)
        }

        function test_ai_content_fills_extra_height_and_width() {
            failOnWarning(/.*/)
            // Start above the 400 px compact breakpoint so header font stays 16 px during width+height growth.
            rootStub.popupWidth = 410
            rootStub.activeTab = "ai"
            settle()
            fullRoot.width = fullRoot.bodyWidth
            fullRoot.height = fullRoot.bodyHeight
            settle()
            const mainCol = findOne(fullRoot, "popupMainCol")
            const tabBar = findOne(fullRoot, "popupTabBar")
            const aiLoader = findOne(fullRoot, "aiTrialLoader")
            verify(mainCol !== null && tabBar !== null && aiLoader !== null)
            tryVerify(() => aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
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

            // Simulate Plasma resizing AppletPopup across multiple steps without loops.
            const syncBefore = fullRoot.syncCalls
            fullRoot.width = 480
            fullRoot.height = 560
            settle()
            fullRoot.width = 540
            fullRoot.height = 680
            settle()
            compare(fullRoot.syncCalls, syncBefore, "resizing fullRoot must not trigger syncLayoutBounds loop")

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
            compare(fullRoot.popupCardItem.windowSyncCalls, 0)
        }

        function test_preview_mode_all_tabs_and_collapsed_lock() {
            failOnWarning(/.*/)
            rootStub.inPanel = false
            rootStub.previewPopupOpen = true
            settle()

            const previewChromeW = 28
            const previewChromeH = 34 + 10 + 28
            const tabs = [
                { id: "media", stub: "mediaStub", h: 190 },
                { id: "live", stub: "liveStub", h: 165 },
                { id: "privacy", stub: "privacyStub", h: 150 },
                { id: "timer", stub: "timerStub", h: 210 },
                { id: "shelf", stub: "shelfStub", h: 140 },
                { id: "ai", stub: null, h: 350 }
            ]
            const mainCol = findOne(fullRoot, "popupMainCol")
            verify(mainCol !== null)

            for (let i = 0; i < tabs.length; ++i) {
                const t = tabs[i]
                rootStub.activeTab = t.id
                settle()
                if (t.id === "ai") {
                    const aiLoader = findOne(fullRoot, "aiTrialLoader")
                    tryVerify(() => aiLoader !== null && aiLoader.status === Loader.Ready && aiLoader.item !== null, 5000)
                    settle()
                }
                const naturalW = 368 + 12 + previewChromeW
                const naturalH = 30 + 10 + t.h + 12 + previewChromeH
                compare(fullRoot.Layout.minimumWidth, naturalW, "preview minW on " + t.id)
                compare(fullRoot.Layout.minimumHeight, naturalH, "preview minH on " + t.id)
                // Preview mode adds only preview chrome so IslandPopup body caps at 600 x 800.
                compare(fullRoot.Layout.maximumWidth, 600 + previewChromeW, "preview maxW on " + t.id)
                compare(fullRoot.Layout.maximumHeight, 800 + previewChromeH, "preview maxH on " + t.id)

                fullRoot.width = 500 + previewChromeW
                fullRoot.height = 600 + previewChromeH
                settle()
                compare(Math.round(popupCardLoader.width), 500, "preview card width on " + t.id)
                compare(Math.round(popupCardLoader.height), 600, "preview card height on " + t.id)
                compare(Math.round(mainCol.width), 500 - 12, "preview mainCol width on " + t.id)
                if (t.stub) {
                    const modStub = findOne(fullRoot, t.stub)
                    compare(Math.round(modStub.width), 500 - 12, "preview module width on " + t.id)
                    compare(Math.round(modStub.height), t.h, "preview module natural height on " + t.id)
                } else {
                    const aiLoader = findOne(fullRoot, "aiTrialLoader")
                    compare(Math.round(aiLoader.item.height), 600 - 12 - 30 - 10)
                }
            }

            // Collapsed preview stays locked to preview strip height and does not re-sync on screen changes.
            rootStub.activeTab = "media"
            rootStub.previewPopupOpen = false
            settle()
            const collapsedW = 368 + 12 + previewChromeW
            const collapsedH = 34 + 28
            compare(fullRoot.Layout.minimumWidth, collapsedW)
            compare(fullRoot.Layout.maximumWidth, collapsedW)
            compare(fullRoot.Layout.minimumHeight, collapsedH)
            compare(fullRoot.Layout.maximumHeight, collapsedH)
            compare(popupCardLoader.visible, false)
            compare(popupCardLoader.Layout.fillWidth, false)
            compare(popupCardLoader.Layout.fillHeight, false)

            const syncBefore = fullRoot.syncCalls
            rootStub.availableScreenRect = Qt.rect(0, 36, 1366, 732)
            settle()
            compare(fullRoot.syncCalls, syncBefore, "collapsed preview must not re-sync on screen changes")

            // Re-expanding preview restores all-tab resize bounds.
            rootStub.previewPopupOpen = true
            settle()
            compare(fullRoot.Layout.maximumWidth, 600 + previewChromeW)
            compare(fullRoot.Layout.maximumHeight, 732)
            compare(popupCardLoader.Layout.fillWidth, true)
            compare(popupCardLoader.Layout.fillHeight, true)
        }

        function test_standard_five_tab_install_without_ai_loader() {
            failOnWarning(/.*/)
            rootStub.includeAiTab = false
            popupCardLoader.active = false
            popupCardLoader.active = Qt.binding(() => !rootStub.useMonolithicMorph)
            settle()

            verify(findOne(fullRoot, "aiTrialLoader") === null,
                "Standard 5-tab install must not instantiate AiChatLoader")
            compare(fullRoot.popupCardItem._aiLoaderItem, null)
            compare(fullRoot.popupCardItem.tabSpecs.length, 5)

            const mainCol = findOne(fullRoot, "popupMainCol")
            const tabs = [
                { id: "media", stub: "mediaStub", h: 190 },
                { id: "live", stub: "liveStub", h: 165 },
                { id: "privacy", stub: "privacyStub", h: 150 },
                { id: "timer", stub: "timerStub", h: 210 },
                { id: "shelf", stub: "shelfStub", h: 140 }
            ]
            simulateNativeResize(500, 600)
            for (let i = 0; i < tabs.length; ++i) {
                const t = tabs[i]
                rootStub.activeTab = t.id
                settle()
                applyPlasmaBoundsClamp()
                settle()
                compare(fullRoot.Layout.maximumWidth, 600, "5-tab maxW on " + t.id)
                compare(fullRoot.Layout.maximumHeight, 800, "5-tab maxH on " + t.id)
                compare(Math.round(fullRoot.width), 500, "5-tab bodyW on " + t.id)
                compare(Math.round(fullRoot.height), 600, "5-tab bodyH on " + t.id)
                compare(Math.round(mainCol.width), 500 - 12, "5-tab mainCol width on " + t.id)
                compare(Math.round(mainCol.height), 30 + 10 + t.h, "5-tab mainCol height on " + t.id)
                compare(Math.round(findOne(fullRoot, t.stub).width), 500 - 12)
                compare(Math.round(findOne(fullRoot, t.stub).height), t.h)
            }
        }
    }
}
