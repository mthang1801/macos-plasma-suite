import QtQuick
import QtQuick.Controls as C
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest

Item {
    id: scene
    width: 640
    height: 760

    property int afterAnimatingCount: 0
    property int frameSwappedCount: 0
    property int stubCreated: 0
    property int stubDestroyed: 0

    Connections {
        target: scene.Window.window
        function onAfterAnimating() { scene.afterAnimatingCount += 1 }
        function onFrameSwapped() { scene.frameSwappedCount += 1 }
    }

    AiTheme { id: lightTheme; dark: false; panelWidth: 368 }
    AiTheme { id: darkTheme; dark: true; panelWidth: 368 }

    Component {
        id: trackedStubComponent
        Item {
            implicitHeight: 350
            property bool fileDialogOpen: false
            Component.onCompleted: scene.stubCreated += 1
            Component.onDestruction: scene.stubDestroyed += 1
        }
    }

    // Mirrors IslandPopup / IslandMorphWindow sizing, active tab, and fileDialogOpen contracts.
    T.Control {
        id: host
        width: 368
        height: mainCol.implicitHeight + 12
        padding: 0
        property color bgColor: "#ffffff"
        property string resolvedTab: "media"
        property real chatAvailableHeight: 350
        readonly property bool aiResizable: resolvedTab === "ai"
        readonly property bool fileDialogOpen: aiTrialLoader.item !== null
            && aiTrialLoader.item.fileDialogOpen === true

        background: Rectangle { color: host.bgColor }

        FocusScope {
            id: keyboardScope
            anchors.fill: parent
            focus: true

            Item {
                id: tabFocusAnchor
                focus: true
            }

            ColumnLayout {
                id: mainCol
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.margins: 6
                width: Math.max(0, host.width - 12)
                height: host.aiResizable
                    ? Math.max(mainCol.implicitHeight, host.height - 12)
                    : mainCol.implicitHeight
                spacing: 10

                Item {
                    id: tabBarStub
                    Layout.fillWidth: true
                    implicitHeight: 30

                    // Standard tab control with icon so KDE's one-time icon-theme
                    // init runs on host startup rather than during cold AI diagnostics.
                    C.ToolButton {
                        id: mediaTabStub
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        height: parent.height
                        focusPolicy: Qt.NoFocus
                        display: C.AbstractButton.IconOnly
                        icon.name: "multimedia-player-symbolic"
                        icon.width: 12
                        icon.height: 12
                    }
                }

                Item {
                    visible: host.resolvedTab === "media"
                    Layout.fillWidth: true
                    implicitHeight: 190
                }
                Item {
                    visible: host.resolvedTab === "live"
                    Layout.fillWidth: true
                    implicitHeight: 165
                }
                Item {
                    visible: host.resolvedTab === "privacy"
                    Layout.fillWidth: true
                    implicitHeight: 150
                }
                Item {
                    visible: host.resolvedTab === "timer"
                    Layout.fillWidth: true
                    implicitHeight: 210
                }

                AiChatLoader {
                    id: aiTrialLoader
                    objectName: "aiTrialLoader"
                    Layout.fillWidth: true
                    Layout.fillHeight: host.aiResizable
                    active: host.resolvedTab === "ai"
                    visible: active
                    availableHeight: host.chatAvailableHeight
                }

                Item {
                    visible: host.resolvedTab === "shelf"
                    Layout.fillWidth: true
                    implicitHeight: 140
                }
            }
        }
    }

    // Isolated synchronous baseline loader for cold comparison diagnostics only.
    Loader {
        id: syncBaselineLoader
        width: 368
        active: false
        visible: active
        asynchronous: false
    }

    // Production-style host with native default availableHeight on both loader and TrialChat.
    Component {
        id: nativeDefaultHostComponent
        ColumnLayout {
            width: 368
            spacing: 10
            property alias loader: nativeLoader

            Item {
                Layout.fillWidth: true
                implicitHeight: 30
            }

            AiChatLoader {
                id: nativeLoader
                Layout.fillWidth: true
                active: false
                visible: active
            }
        }
    }

    TestCase {
        name: "AiChatLoading"
        when: windowShown

        function findAll(node, pred, out, seen, includeHidden) {
            if (!node || (!includeHidden && !node.visible) || seen.indexOf(node) !== -1)
                return out
            seen.push(node)
            if (pred(node))
                out.push(node)
            if (node.contentItem)
                findAll(node.contentItem, pred, out, seen, includeHidden)
            for (let i = 0; node.data && i < node.data.length; ++i)
                findAll(node.data[i], pred, out, seen, includeHidden)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen, includeHidden)
            return out
        }

        function findNamed(root, name, includeHidden) {
            const hits = findAll(root, n => n.objectName === name, [], [], Boolean(includeHidden))
            return hits.length > 0 ? hits[0] : null
        }

        function applyPalette(textCol, baseCol, hostBg) {
            host.bgColor = hostBg
            const groups = [host.palette, host.palette.active, host.palette.inactive]
            for (let i = 0; i < groups.length; ++i) {
                if (!groups[i])
                    continue
                groups[i].text = textCol
                groups[i].windowText = textCol
                groups[i].base = baseCol
                groups[i].window = baseCol
            }
        }

        function lin(c) { return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4) }
        function lum(c) { return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b) }
        function contrast(fg, bg) {
            const a = fg.a !== undefined ? fg.a : 1
            const eff = Qt.rgba(fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a), 1)
            const l1 = lum(eff), l2 = lum(bg)
            return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)
        }

        function waitFrames(n) {
            for (let i = 0; i < (n || 1); ++i) {
                const before = scene.afterAnimatingCount
                if (scene.Window.window)
                    scene.Window.window.update()
                tryVerify(() => scene.afterAnimatingCount > before, 1500, "Frame did not render")
            }
        }

        // Match host.chatAvailableHeight on TrialChat so synthetic-height tests stay scale-independent.
        function prepareRealChatNoBus(avail) {
            const h = avail !== undefined ? avail : host.chatAvailableHeight
            aiTrialLoader.sourceComponent = undefined
            aiTrialLoader.setSource("TrialChat.qml", {
                transportEnabled: false,
                availableHeight: h
            })
        }

        function resetHost() {
            host.resolvedTab = "media"
            syncBaselineLoader.active = false
            syncBaselineLoader.setSource("")
            host.width = 368
            host.chatAvailableHeight = 350
            prepareRealChatNoBus(host.chatAvailableHeight)
            host.height = Qt.binding(() => mainCol.implicitHeight + 12)
            applyPalette("#141c2b", "#ffffff", "#ffffff")
            tabFocusAnchor.forceActiveFocus()
            tryVerify(() => aiTrialLoader.item === null && aiTrialLoader.status === Loader.Null, 1000)
            waitForPolish(mainCol)
        }

        function cleanup() {
            host.resolvedTab = "media"
            syncBaselineLoader.active = false
            syncBaselineLoader.setSource("")
            host.width = 368
            host.chatAvailableHeight = 350
            prepareRealChatNoBus(host.chatAvailableHeight)
            host.height = Qt.binding(() => mainCol.implicitHeight + 12)
            tryVerify(() => aiTrialLoader.item === null && aiTrialLoader.status === Loader.Null, 1000)
        }

        function test_00_inactive_and_regular_tabs() {
            failOnWarning(/.*/)
            // Verify fresh startup state before any AI activation.
            compare(aiTrialLoader.objectName, "aiTrialLoader")
            compare(aiTrialLoader.asynchronous, true, "AiChatLoader must load asynchronously")
            verify(String(aiTrialLoader.source).indexOf("TrialChat.qml") !== -1,
                "Default source must target TrialChat.qml, got " + aiTrialLoader.source)
            compare(aiTrialLoader.active, false)
            compare(aiTrialLoader.visible, false)
            compare(aiTrialLoader.status, Loader.Null)
            compare(aiTrialLoader.item, null)
            compare(aiTrialLoader.implicitHeight, 0)
            compare(host.fileDialogOpen, false)

            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            verify(placeholder !== null, "AiChatLoader must contain aiLoadingPlaceholder")
            compare(placeholder.visible, false, "Placeholder must stay hidden when inactive")

            // No delay timer or spinner animation loop inside AiChatLoader.
            const timers = findAll(aiTrialLoader, n => n instanceof Timer, [], [], true)
            compare(timers.length, 0, "AiChatLoader must not own any Timer")
            const anims = findAll(aiTrialLoader, n => n instanceof Animation, [], [], true)
            compare(anims.length, 0, "AiChatLoader must not own any spinner Animation")

            // All five regular tabs keep their own height and never activate the AI loader.
            const tabs = [
                { id: "media", h: 190 },
                { id: "live", h: 165 },
                { id: "privacy", h: 150 },
                { id: "timer", h: 210 },
                { id: "shelf", h: 140 }
            ]
            for (let i = 0; i < tabs.length; ++i) {
                host.resolvedTab = tabs[i].id
                waitForPolish(mainCol)
                compare(aiTrialLoader.active, false, "active on " + tabs[i].id)
                compare(aiTrialLoader.visible, false, "visible on " + tabs[i].id)
                compare(aiTrialLoader.item, null, "item on " + tabs[i].id)
                compare(placeholder.visible, false, "placeholder on " + tabs[i].id)
                compare(mainCol.implicitHeight, 30 + 10 + tabs[i].h, "height on " + tabs[i].id)
            }
        }

        function test_01_cold_async_diagnostic() {
            failOnWarning(/.*/)
            resetHost()
            prepareRealChatNoBus()
            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            const statusText = findNamed(aiTrialLoader, "aiLoadingText", true)
            verify(placeholder !== null && statusText !== null, "Loading placeholder and text must exist")

            const t0 = Date.now()
            host.resolvedTab = "ai"
            const tReturn = Date.now() - t0

            // Selection returns immediately while real TrialChat incubates asynchronously.
            compare(aiTrialLoader.status, Loader.Loading, "Cold AI selection must not block synchronously")
            compare(aiTrialLoader.item, null, "Real chat must not be synchronously ready on return")
            compare(placeholder.visible, true, "Loading placeholder must appear immediately on return")
            compare(statusText.text, "Đang mở AI…")
            compare(aiTrialLoader.Layout.preferredHeight, 350, "Placeholder height must match TrialChat from frame 1")

            const beforeFrame = scene.afterAnimatingCount
            if (scene.Window.window)
                scene.Window.window.update()
            tryVerify(() => scene.afterAnimatingCount > beforeFrame, 2000, "First frame did not render")
            const tFirstFrame = Date.now() - t0
            const firstFrameStatus = aiTrialLoader.status
            compare(mainCol.implicitHeight, 30 + 10 + 350, "Host layout implicitHeight on frame 1 must match TrialChat")
            compare(Math.round(aiTrialLoader.height), 350, "Loader rendered height on frame 1 must be 350")
            if (firstFrameStatus === Loader.Loading)
                compare(Math.round(placeholder.height), 350, "Placeholder rendered height on frame 1 must be 350")

            tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000, "Real TrialChat did not reach Ready")
            const tReady = Date.now() - t0
            verify(aiTrialLoader.item !== null, "Real TrialChat must be exposed at Ready")
            compare(aiTrialLoader.item.transportEnabled, false)
            compare(placeholder.visible, false, "Placeholder must hide when Ready")
            console.info("COLD_DIAG mode=async return_ms=" + tReturn
                + " first_frame_ms=" + tFirstFrame
                + " first_frame_status=" + firstFrameStatus
                + " ready_ms=" + tReady)
        }

        function test_02_select_ai_loading_accessible_ready_and_deselect() {
            failOnWarning(/.*/)
            resetHost()
            prepareRealChatNoBus()
            tabFocusAnchor.forceActiveFocus()
            compare(tabFocusAnchor.activeFocus, true)

            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            const statusText = findNamed(aiTrialLoader, "aiLoadingText", true)
            verify(placeholder !== null && statusText !== null)

            host.resolvedTab = "ai"

            // Immediately upon selection, before Ready:
            compare(aiTrialLoader.active, true)
            compare(aiTrialLoader.visible, true)
            compare(aiTrialLoader.asynchronous, true)
            compare(aiTrialLoader.status, Loader.Loading, "Must be asynchronously loading immediately")
            compare(aiTrialLoader.item, null)
            compare(host.fileDialogOpen, false)
            compare(placeholder.visible, true)
            compare(statusText.visible, true)
            compare(statusText.text, "Đang mở AI…")
            compare(statusText.Accessible.name, "Đang mở AI…")
            compare(statusText.Accessible.role, Accessible.StaticText)
            compare(aiTrialLoader.Layout.preferredHeight, 350)
            compare(tabFocusAnchor.activeFocus, true, "Loading state must not steal focus")

            tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000, "TrialChat must reach Ready")
            waitForPolish(mainCol)

            // Ready hides loading placeholder and exposes the real TrialChat.
            verify(aiTrialLoader.item !== null)
            compare(aiTrialLoader.item.transportEnabled, false)
            verify(typeof aiTrialLoader.item.acceptPage === "function", "item must be real TrialChat")
            compare(aiTrialLoader.item.fileDialogOpen, false)
            compare(host.fileDialogOpen, false)
            compare(placeholder.visible, false, "Placeholder must hide on Ready")
            compare(aiTrialLoader.Layout.preferredHeight, -1)
            compare(aiTrialLoader.implicitHeight, aiTrialLoader.item.implicitHeight,
                "Height must stay stable from placeholder to TrialChat")
            compare(aiTrialLoader.implicitHeight, 350)
            compare(mainCol.implicitHeight, 30 + 10 + 350,
                "Host layout implicitHeight must not jump when Ready")
            compare(tabFocusAnchor.activeFocus, true, "Ready transition must not steal existing focus")

            // Switching away destroys TrialChat (not kept alive when deselected).
            host.resolvedTab = "media"
            waitForPolish(mainCol)
            compare(aiTrialLoader.active, false)
            compare(aiTrialLoader.visible, false)
            compare(aiTrialLoader.status, Loader.Null)
            compare(aiTrialLoader.item, null)
            compare(placeholder.visible, false)
            compare(aiTrialLoader.Layout.preferredHeight, 0)
            compare(mainCol.implicitHeight, 30 + 10 + 190)
        }

        function test_03_placeholder_geometry_responsive_width_and_dark_light() {
            failOnWarning(/.*/)
            resetHost()
            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            const statusText = findNamed(aiTrialLoader, "aiLoadingText", true)
            verify(placeholder !== null && statusText !== null)

            // Verify placeholder implicitHeight follows availableHeight contract before Ready.
            const heights = [
                { avail: 240, want: 240 },
                { avail: 350, want: 350 },
                { avail: 500, want: 350 }
            ]
            for (let i = 0; i < heights.length; ++i) {
                host.resolvedTab = "media"
                host.chatAvailableHeight = heights[i].avail
                aiTrialLoader.setSource("TrialChat.qml", {
                    transportEnabled: false,
                    availableHeight: heights[i].avail
                })
                host.resolvedTab = "ai"
                compare(aiTrialLoader.status, Loader.Loading)
                compare(aiTrialLoader.Layout.preferredHeight, heights[i].want,
                    "Placeholder preferredHeight for avail=" + heights[i].avail)

                // Responsive width changes while loading must keep preferredHeight intact.
                const widths = [260, 300, 368, 440, 600]
                for (let w = 0; w < widths.length; ++w) {
                    host.width = widths[w]
                    compare(aiTrialLoader.Layout.preferredHeight, heights[i].want,
                        "Width change to " + widths[w] + " must not collapse preferredHeight")
                }

                // Wait for Ready and confirm zero implicitHeight jump against real TrialChat.
                tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000)
                waitForPolish(mainCol)
                compare(aiTrialLoader.implicitHeight, heights[i].want)
                compare(aiTrialLoader.item.implicitHeight, heights[i].want)
                compare(mainCol.implicitHeight, 30 + 10 + heights[i].want)
            }

            // Resized taller host (e.g. 600 x 680 AI resize) and responsive widths:
            // placeholder fills layout cleanly and keeps status text centered within bounds.
            host.resolvedTab = "media"
            host.chatAvailableHeight = 350
            host.width = 600
            host.height = 680
            aiTrialLoader.sourceComponent = trackedStubComponent
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            compare(aiTrialLoader.Layout.preferredHeight, 350)
            // Switch to Error state to hold placeholder across layout polish & frame render deterministically.
            ignoreWarning(/No such file or directory/)
            aiTrialLoader.sourceComponent = undefined
            aiTrialLoader.source = "MissingWidthCheckFile.qml"
            tryVerify(() => aiTrialLoader.status === Loader.Error, 2000)
            waitForPolish(mainCol)
            waitFrames(1)
            compare(mainCol.implicitHeight, 30 + 10 + 350)
            compare(Math.round(aiTrialLoader.width), 600 - 12)
            compare(Math.round(aiTrialLoader.height), 680 - 12 - 30 - 10)
            compare(Math.round(placeholder.width), Math.round(aiTrialLoader.width))
            compare(Math.round(placeholder.height), Math.round(aiTrialLoader.height))
            const centerDeltaY = Math.abs((statusText.y + statusText.height / 2) - (placeholder.height / 2))
            verify(centerDeltaY <= 1.5, "Status text must stay vertically centered, delta=" + centerDeltaY)

            // Responsive widths on polished placeholder keep text inside bounds and height stable.
            host.height = Qt.binding(() => mainCol.implicitHeight + 12)
            const widthsPolished = [260, 300, 368, 440, 600]
            for (let w = 0; w < widthsPolished.length; ++w) {
                host.width = widthsPolished[w]
                waitForPolish(mainCol)
                compare(mainCol.implicitHeight, 30 + 10 + 350, "host height at width " + widthsPolished[w])
                compare(Math.round(placeholder.width), widthsPolished[w] - 12, "placeholder width at " + widthsPolished[w])
                compare(Math.round(placeholder.height), 350, "placeholder height at " + widthsPolished[w])
                verify(statusText.width > 0 && statusText.width <= placeholder.width + 0.1,
                    "Status label must fit inside placeholder width " + widthsPolished[w])
            }

            // Light and dark themes match AiTheme tokens with >= 4.5 contrast and match TrialChat aiFrame.
            const themes = [
                { name: "light", text: "#141c2b", base: "#ffffff", ref: lightTheme },
                { name: "dark", text: "#f2f5fa", base: "#1e1e1e", ref: darkTheme }
            ]
            for (let t = 0; t < themes.length; ++t) {
                const tc = themes[t]
                host.resolvedTab = "media"
                host.width = 368
                host.height = Qt.binding(() => mainCol.implicitHeight + 12)
                applyPalette(tc.text, tc.base, tc.base)
                prepareRealChatNoBus()
                host.resolvedTab = "ai"

                compare(aiTrialLoader.status, Loader.Loading)
                verify(Qt.colorEqual(placeholder.color, tc.ref.panel),
                    tc.name + " placeholder color must match AiTheme.panel")
                verify(Qt.colorEqual(statusText.color, tc.ref.secondary),
                    tc.name + " loading text color must match AiTheme.secondary")
                compare(placeholder.radius, tc.ref.round)
                verify(contrast(statusText.color, placeholder.color) >= 4.5,
                    tc.name + " loading text contrast must be >= 4.5")

                tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000)
                const frame = findNamed(aiTrialLoader.item, "aiFrame", false)
                verify(frame !== null, "TrialChat must expose aiFrame")
                verify(Qt.colorEqual(frame.color, tc.ref.panel),
                    tc.name + " placeholder panel color must match TrialChat aiFrame")
            }
        }

        function test_04_cancel_while_loading_and_reselect() {
            failOnWarning(/.*/)
            resetHost()
            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            const statusText = findNamed(aiTrialLoader, "aiLoadingText", true)
            verify(placeholder !== null && statusText !== null)

            // Part A: cancel real TrialChat while Loading -> stays unloaded across frames.
            prepareRealChatNoBus()
            tabFocusAnchor.forceActiveFocus()
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            compare(aiTrialLoader.item, null)
            compare(placeholder.visible, true)

            host.resolvedTab = "timer"
            compare(aiTrialLoader.active, false)
            compare(aiTrialLoader.visible, false)
            compare(aiTrialLoader.status, Loader.Null)
            compare(aiTrialLoader.item, null)
            compare(placeholder.visible, false)
            compare(aiTrialLoader.Layout.preferredHeight, 0)
            compare(tabFocusAnchor.activeFocus, true)

            waitForPolish(mainCol)
            compare(mainCol.implicitHeight, 30 + 10 + 210)
            waitFrames(2)
            compare(aiTrialLoader.item, null, "Cancelled load must not finish after switching away")
            compare(aiTrialLoader.status, Loader.Null)
            compare(placeholder.visible, false)

            // Part B: tracked stub verifies zero leaked instances on cancel mid-load.
            scene.stubCreated = 0
            scene.stubDestroyed = 0
            aiTrialLoader.sourceComponent = trackedStubComponent
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            host.resolvedTab = "media"
            waitFrames(2)
            compare(aiTrialLoader.item, null)
            compare(scene.stubCreated - scene.stubDestroyed, 0,
                "Cancelled load must not leave any live instance")

            // Part C: reselect AI after cancellation -> loads cleanly to real TrialChat.
            prepareRealChatNoBus()
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            compare(aiTrialLoader.Layout.preferredHeight, 350)
            compare(placeholder.visible, true)
            compare(statusText.text, "Đang mở AI…")
            tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000)
            waitForPolish(mainCol)
            verify(aiTrialLoader.item !== null && typeof aiTrialLoader.item.acceptPage === "function")
            compare(mainCol.implicitHeight, 30 + 10 + 350)
            compare(placeholder.visible, false)
            compare(tabFocusAnchor.activeFocus, true)

            // Part D: rapid switch sequence ends cleanly at Ready.
            host.resolvedTab = "media"
            prepareRealChatNoBus()
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            host.resolvedTab = "shelf"
            prepareRealChatNoBus()
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000)
            verify(aiTrialLoader.item !== null)
            compare(placeholder.visible, false)
        }

        function test_05_error_state_localized_message_and_recovery() {
            failOnWarning(/.*/)
            resetHost()
            const placeholder = findNamed(aiTrialLoader, "aiLoadingPlaceholder", true)
            const statusText = findNamed(aiTrialLoader, "aiLoadingText", true)
            verify(placeholder !== null && statusText !== null)

            ignoreWarning(/No such file or directory/)
            aiTrialLoader.sourceComponent = undefined
            aiTrialLoader.source = "MissingAiChatForErrorTest.qml"
            tabFocusAnchor.forceActiveFocus()
            host.resolvedTab = "ai"

            tryVerify(() => aiTrialLoader.status === Loader.Error, 3000, "Missing source must enter Loader.Error")
            waitForPolish(mainCol)
            compare(aiTrialLoader.item, null)
            compare(host.fileDialogOpen, false)
            compare(placeholder.visible, true, "Error state must show message instead of collapsing")
            compare(statusText.visible, true)
            verify(statusText.text !== "Đang mở AI…", "Error state must not stay on loading text")
            verify(statusText.text.length > 0 && statusText.text.indexOf("Không") !== -1,
                "Error text must be a useful localized message, got: " + statusText.text)
            compare(statusText.Accessible.name, statusText.text)
            compare(statusText.Accessible.role, Accessible.AlertMessage)
            compare(aiTrialLoader.Layout.preferredHeight, 350, "Error state must preserve placeholder height")
            compare(mainCol.implicitHeight, 30 + 10 + 350, "Error state must preserve host layout height")
            compare(Math.round(aiTrialLoader.height), 350, "Error state rendered height must be 350")
            compare(tabFocusAnchor.activeFocus, true, "Error state must not steal focus")

            // Error color follows light and dark AiTheme with >= 4.5 contrast.
            verify(Qt.colorEqual(statusText.color, lightTheme.error))
            verify(contrast(statusText.color, placeholder.color) >= 4.5)
            applyPalette("#f2f5fa", "#1e1e1e", "#1e1e1e")
            verify(Qt.colorEqual(placeholder.color, darkTheme.panel))
            verify(Qt.colorEqual(statusText.color, darkTheme.error))
            verify(contrast(statusText.color, placeholder.color) >= 4.5)

            // Resizing width while in Error state keeps placeholder height intact.
            host.width = 480
            waitForPolish(mainCol)
            compare(aiTrialLoader.Layout.preferredHeight, 350)
            compare(Math.round(aiTrialLoader.height), 350)

            // Leaving AI tab clears error overlay cleanly.
            host.resolvedTab = "media"
            waitForPolish(mainCol)
            compare(aiTrialLoader.status, Loader.Null)
            compare(placeholder.visible, false)
            compare(aiTrialLoader.Layout.preferredHeight, 0)
            compare(mainCol.implicitHeight, 30 + 10 + 190)

            // Restoring valid TrialChat recovers cleanly.
            prepareRealChatNoBus()
            host.resolvedTab = "ai"
            compare(aiTrialLoader.status, Loader.Loading)
            compare(statusText.text, "Đang mở AI…")
            tryVerify(() => aiTrialLoader.status === Loader.Ready, 10000)
            verify(aiTrialLoader.item !== null)
            compare(placeholder.visible, false)
        }

        function test_06_cold_sync_diagnostic() {
            failOnWarning(/.*/)
            resetHost()
            syncBaselineLoader.active = false
            syncBaselineLoader.setSource("TrialChat.qml", { transportEnabled: false })

            const t0 = Date.now()
            syncBaselineLoader.active = true
            const tReturn = Date.now() - t0

            // Synchronous Loader blocks until Ready before returning.
            compare(syncBaselineLoader.status, Loader.Ready)
            verify(syncBaselineLoader.item !== null)
            compare(syncBaselineLoader.item.transportEnabled, false)

            const beforeFrame = scene.afterAnimatingCount
            if (scene.Window.window)
                scene.Window.window.update()
            tryVerify(() => scene.afterAnimatingCount > beforeFrame, 2000)
            const tFirstFrame = Date.now() - t0
            console.info("COLD_DIAG mode=sync return_ms=" + tReturn
                + " first_frame_ms=" + tFirstFrame
                + " ready_ms=" + tReturn)

            syncBaselineLoader.active = false
            syncBaselineLoader.setSource("")
            tryVerify(() => syncBaselineLoader.item === null, 1000)
        }

        function test_07_native_default_height_matches_screen() {
            failOnWarning(/.*/)
            resetHost()

            const nativeHost = createTemporaryObject(nativeDefaultHostComponent, scene)
            verify(nativeHost !== null)
            const loader = nativeHost.loader
            const placeholder = findNamed(loader, "aiLoadingPlaceholder", true)
            verify(placeholder !== null)

            const screenH = scene.Screen.desktopAvailableHeight
            const expectedAvail = screenH > 0 ? Math.max(0, screenH - 150) : 350
            const expectedHeight = Math.min(350, Math.max(0, expectedAvail))

            // On a low logical screen (e.g. offscreen at 2x scale), defaults shrink below 350.
            if (screenH > 0 && screenH < 500)
                verify(expectedHeight < 350, "Low screen must clamp below 350, got " + expectedHeight)

            try {
                loader.setSource("TrialChat.qml", { transportEnabled: false })
                loader.active = true

                compare(loader.status, Loader.Loading)
                compare(loader.availableHeight, expectedAvail)
                const initialPreferred = loader.Layout.preferredHeight
                compare(initialPreferred, expectedHeight,
                    "Native default placeholder preferredHeight must match screen-derived height")
                compare(placeholder.visible, true)

                tryVerify(() => loader.status === Loader.Ready, 10000,
                    "Native default TrialChat did not reach Ready")
                waitForPolish(nativeHost)

                verify(loader.item !== null)
                compare(loader.item.transportEnabled, false)
                compare(loader.item.availableHeight, expectedAvail)
                compare(loader.item.availableHeight, loader.availableHeight)
                compare(loader.item.implicitHeight, expectedHeight)
                compare(loader.implicitHeight, expectedHeight,
                    "Ready implicitHeight must match screen-derived height")
                compare(loader.implicitHeight, initialPreferred,
                    "Native default height must not jump between placeholder and TrialChat")
                compare(loader.Layout.preferredHeight, -1)
                compare(nativeHost.implicitHeight, 30 + 10 + expectedHeight)
                compare(placeholder.visible, false)
            } finally {
                loader.active = false
                tryVerify(() => loader.item === null && loader.status === Loader.Null, 1000)
            }
        }
    }
}
