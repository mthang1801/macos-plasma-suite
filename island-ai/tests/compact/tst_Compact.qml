import QtQuick
import QtQuick.Controls
import QtQuick.Window
import QtTest

// Contract tests for IslandCompact.qml with optional aiBusy activity state.
Item {
    id: scene
    width: 480
    height: 64

    // Plain QtTest has no Plasma KI18n context globals; provide matching local helpers.
    function i18n(text) {
        let out = String(text)
        for (let i = 1; i < arguments.length; ++i)
            out = out.replace("%" + i, String(arguments[i]))
        return out
    }
    function i18np(singular, plural, count) {
        let out = Number(count) === 1 ? String(singular) : String(plural)
        for (let i = 2; i < arguments.length; ++i)
            out = out.replace("%" + (i - 1), String(arguments[i]))
        return out
    }

    Item {
        id: host
        anchors.fill: parent
    }

    Component {
        id: fakeMediaComp
        QtObject {
            property bool showInIsland: false
            property string artSource: ""
            property string playerIcon: "multimedia-player-symbolic"
            property string trackTitle: ""
            property bool isPlaying: false
            property int playPauseCalls: 0
            property int lastVolumeDelta: 0
            function playPause() { playPauseCalls += 1 }
            function adjustVolume(delta) { lastVolumeDelta = delta }
        }
    }

    Component {
        id: fakeLiveComp
        QtObject {
            property bool hasBanner: false
            property string bannerIcon: "bluetooth-active-symbolic"
            property color bannerAccent: "#0A84FF"
            property string bannerTitle: ""
            property int bannerPercent: -1
            property bool hasActiveJobs: false
            property int activeJobsCount: 0
            property int jobsPercentage: 0
        }
    }

    Component {
        id: fakePrivacyComp
        QtObject {
            property int activeCount: 0
            property color primaryColor: "#FF9F0A"
            property string primaryCategory: "microphone"
            property var activeServices: []
        }
    }

    Component {
        id: fakeTimerComp
        QtObject {
            property bool hasActiveTimer: false
            property bool completed: false
            property bool isBreakMode: false
            property string formattedRemaining: "25:00"
        }
    }

    Component {
        id: fakeShelfComp
        QtObject {
            property int count: 0
            function addUrls(payload) { return 0 }
        }
    }

    Component {
        id: fakeContinuityComp
        QtObject {
            property bool hasIncomingCall: false
            property var incomingCall: null
            property bool hasBanner: false
            property string bannerIcon: "smartphone-symbolic"
            property color bannerAccent: "#0A84FF"
            property string bannerTitle: ""
            property string bannerOtp: ""
            property string bannerKind: ""
            property int bannerUid: 0
            property var notifications: []
            property int expandedAncsUid: 0
        }
    }

    SignalSpy {
        id: clickSpy
        signalName: "pillClicked"
    }
    SignalSpy { id: hoverSpy; signalName: "hoverExpandTriggered" }

    TestCase {
        id: tc
        name: "Compact"
        when: windowShown

        property var comp: null
        property var pill: null
        property var ctrls: null

        function init() {
            if (Window.window) {
                Window.window.requestActivate()
                tryVerify(() => Window.window.active, 1000)
            }
        }

        function cleanup() {
            clickSpy.target = null
            hoverSpy.target = null
            if (pill) {
                pill.destroy()
                pill = null
            }
            if (ctrls) {
                for (const key of Object.keys(ctrls)) {
                    if (ctrls[key])
                        ctrls[key].destroy()
                }
                ctrls = null
            }
            if (comp) {
                comp.destroy()
                comp = null
            }
            wait(0)
        }

        function mount(props) {
            ctrls = {
                media: fakeMediaComp.createObject(scene),
                live: fakeLiveComp.createObject(scene),
                privacy: fakePrivacyComp.createObject(scene),
                timer: fakeTimerComp.createObject(scene),
                shelf: fakeShelfComp.createObject(scene),
                continuity: fakeContinuityComp.createObject(scene)
            }
            comp = Qt.createComponent(Qt.resolvedUrl("IslandCompact.qml"))
            verify(comp.status === Component.Ready, "IslandCompact.qml must load: " + comp.errorString())
            const initProps = Object.assign({
                mediaCtrl: ctrls.media,
                liveCtrl: ctrls.live,
                privacyCtrl: ctrls.privacy,
                timerCtrl: ctrls.timer,
                shelfCtrl: ctrls.shelf,
                continuityCtrl: ctrls.continuity,
                animateVisualizer: false
            }, props || {})
            pill = comp.createObject(host, initProps)
            verify(pill !== null, "IslandCompact instance must be created")
            pill.anchors.centerIn = host
            clickSpy.target = pill; clickSpy.clear()
            hoverSpy.target = pill; hoverSpy.clear()
            waitForPolish(scene)
            return pill
        }

        function setRememberedTab(tabId) {
            // Conditional assignment keeps RED failures on emitted tab, not missing property errors.
            if (typeof pill.rememberedTab === "string") pill.rememberedTab = tabId
            waitForPolish(scene)
        }

        function clickPill(target) {
            clickSpy.clear(); mouseClick(target); compare(clickSpy.count, 1)
            return clickSpy.signalArguments[0][0]
        }

        function hoverPill(target) {
            mouseMove(host, 2, 2); wait(10); hoverSpy.clear()
            mouseMove(target, target.width / 2, target.height / 2); tryCompare(hoverSpy, "count", 1, 1000)
            mouseMove(host, 2, 2)
            return hoverSpy.signalArguments[0][0]
        }

        function showMedia(playing) {
            ctrls.media.showInIsland = true; ctrls.media.isPlaying = !!playing; ctrls.media.trackTitle = "Synthetic Song"
            waitForPolish(scene)
        }

        function setAiBusy(value) {
            compare(typeof pill.aiBusy, "boolean", "IslandCompact must expose optional bool property aiBusy")
            pill.aiBusy = value
            waitForPolish(scene)
        }

        function secondaryPillOf(root) {
            const main = root.mainPillItem
            verify(main !== null && main.parent !== null, "mainPillItem and its row must exist")
            const kids = main.parent.children
            for (let i = 0; i < kids.length; ++i) {
                if (kids[i] !== main && kids[i] instanceof Rectangle)
                    return kids[i]
            }
            return null
        }

        function walk(node, fn, seen) {
            seen = seen || []
            if (!node || node.visible === false || seen.indexOf(node) !== -1)
                return
            seen.push(node)
            fn(node)
            const lists = [node.contentItem ? [node.contentItem] : null, node.contentData, node.data, node.children]
            for (let i = 0; i < lists.length; ++i) {
                const list = lists[i]
                for (let j = 0; list && j < list.length; ++j)
                    walk(list[j], fn, seen)
            }
        }

        function visibleTexts(root) {
            const out = []
            walk(root, n => {
                if (n instanceof Text && String(n.text).length > 0)
                    out.push(n)
            })
            return out
        }

        function nonTextAccessibleNames(root) {
            const out = []
            walk(root, n => {
                // Only Item derivatives accept Accessible without QML attachment warnings.
                if (!(n instanceof Item) || n instanceof Text || n instanceof TextEdit)
                    return
                if (n.Accessible && n.Accessible.name) {
                    const s = String(n.Accessible.name).trim()
                    if (s.length > 0)
                        out.push(s)
                }
            })
            return out
        }

        function hasVisibleBadgeGraphic(secPill) {
            let found = false
            walk(secPill, n => {
                if (n === secPill || n instanceof MouseArea || n instanceof HoverHandler)
                    return
                // Any visible leaf visual (icon, glyph, dot or text) with positive bounds counts.
                if (n.width > 0 && n.height > 0 && n.children && n.children.length === 0)
                    found = true
                if (n instanceof Text && String(n.text).trim().length > 0 && n.width > 0 && n.height > 0)
                    found = true
            })
            return found
        }

        function waitMainVisible() {
            const main = pill.mainPillItem
            tryVerify(() => main.visible && main.opacity > 0.99 && main.width >= Math.max(54, pill.desiredMainWidth - 2),
                4000, "mainPill did not settle visible")
            waitForPolish(scene)
            return main
        }

        function waitMainHidden() {
            const main = pill.mainPillItem
            tryVerify(() => !main.visible && main.opacity < 0.01 && main.width <= 1.5,
                4000, "mainPill did not return to auto-hidden state")
            waitForPolish(scene)
        }

        function waitSecondaryVisible() {
            const sec = secondaryPillOf(pill)
            verify(sec !== null, "secondaryPill must exist")
            tryVerify(() => sec.visible && sec.width >= Math.max(24, pill.desiredSecondaryWidth - 2) && sec.height >= 20,
                4000, "secondaryPill did not settle visible")
            waitForPolish(scene)
            return sec
        }

        function test_plain_island_baseline_without_ai() {
            failOnWarning(/.*/)
            mount({ idleMode: 0, expanded: false })
            compare(pill.primaryKind, "idle")
            compare(pill.autoHidden, true)
            waitMainHidden()

            ctrls.media.showInIsland = true
            ctrls.media.trackTitle = "Synthetic Song"
            ctrls.shelf.count = 2
            waitForPolish(scene)
            compare(pill.primaryKind, "media")
            compare(pill.secondaryKind, "shelf")
            compare(pill.hasSplitPill, true)
            const main = waitMainVisible()
            const sec = waitSecondaryVisible()
            mouseClick(main)
            compare(clickSpy.count, 1)
            compare(clickSpy.signalArguments[0][0], "media")
            mouseClick(sec)
            compare(clickSpy.count, 2)
            compare(clickSpy.signalArguments[1][0], "shelf")
        }

        function test_ai_busy_idle_hidden_primary_click_and_restore() {
            failOnWarning(/.*/)
            mount({ idleMode: 0, expanded: false })
            compare(typeof pill.aiBusy, "boolean", "IslandCompact must expose optional bool property aiBusy")
            compare(pill.aiBusy, false, "aiBusy must default to false")
            compare(pill.primaryKind, "idle")
            compare(pill.autoHidden, true)
            waitMainHidden()

            setAiBusy(true)
            compare(pill.primaryKind, "ai")
            compare(pill.secondaryKind, "")
            compare(pill.hasSplitPill, false)
            compare(pill.autoHidden, false)
            compare(pill.defaultTargetTab, "ai")

            const main = waitMainVisible()
            const texts = visibleTexts(main)
            const aiLabel = texts.find(t => String(t.text) === "AI đang xử lý") || null
            verify(aiLabel !== null, "primary AI pill must show exact text 'AI đang xử lý'")
            verify(!aiLabel.truncated && aiLabel.width > 0 && aiLabel.height > 0, "primary AI text must be visible and untruncated")
            verify(aiLabel.paintedWidth <= main.width + 1, "primary AI text must fit inside mainPill")

            const a11yNames = nonTextAccessibleNames(pill)
            verify(a11yNames.indexOf("AI đang xử lý") !== -1,
                "primary AI pill must expose accessible name 'AI đang xử lý', got: " + JSON.stringify(a11yNames))

            clickSpy.clear()
            mouseClick(main)
            compare(clickSpy.count, 1)
            compare(clickSpy.signalArguments[0][0], "ai")

            setAiBusy(false)
            compare(pill.primaryKind, "idle")
            compare(pill.autoHidden, true)
            verify(pill.defaultTargetTab !== "ai", "idle defaultTargetTab must restore to non-AI tab")
            waitMainHidden()
            verify(visibleTexts(main).every(t => String(t.text) !== "AI đang xử lý"), "AI text must hide when idle")
            verify(nonTextAccessibleNames(pill).indexOf("AI đang xử lý") === -1, "AI accessible name must clear when idle")

            // Visible idle capsule (idleMode = 1) also restores cleanly after busy ends.
            pill.idleMode = 1
            waitForPolish(scene)
            compare(pill.autoHidden, false)
            waitMainVisible()
            setAiBusy(true)
            compare(pill.primaryKind, "ai")
            waitMainVisible()
            setAiBusy(false)
            compare(pill.primaryKind, "idle")
            compare(pill.autoHidden, false)
            waitMainVisible()
            verify(visibleTexts(main).every(t => String(t.text) !== "AI đang xử lý"), "idleMode=1 must not keep AI text")
        }

        function test_existing_activity_priority_with_ai_secondary_data() {
            return [
                { tag: "privacy", kind: "privacy", tab: "privacy" },
                { tag: "jobs", kind: "jobs", tab: "live" },
                { tag: "timer", kind: "timer", tab: "timer" },
                { tag: "media", kind: "media", tab: "media" },
                { tag: "shelf", kind: "shelf", tab: "shelf" }
            ]
        }

        function test_existing_activity_priority_with_ai_secondary(d) {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            if (d.kind === "privacy") {
                ctrls.privacy.activeCount = 1
                ctrls.privacy.activeServices = [{ appName: "SynthMic", categoryLabel: "Mic" }]
            } else if (d.kind === "jobs") {
                ctrls.live.hasActiveJobs = true
                ctrls.live.activeJobsCount = 1
                ctrls.live.jobsPercentage = 55
            } else if (d.kind === "timer") {
                ctrls.timer.hasActiveTimer = true
                ctrls.timer.formattedRemaining = "14:20"
            } else if (d.kind === "media") {
                ctrls.media.showInIsland = true
                ctrls.media.trackTitle = "Synthetic Track"
            } else if (d.kind === "shelf") {
                ctrls.shelf.count = 3
            }
            waitForPolish(scene)
            compare(pill.primaryKind, d.kind)
            compare(pill.secondaryKind, "")

            setAiBusy(true)
            compare(pill.primaryKind, d.kind)
            compare(pill.defaultTargetTab, d.tab)
            compare(pill.secondaryKind, "ai")
            compare(pill.hasSplitPill, true)
            compare(pill.secondaryTargetTab, "ai")

            const main = waitMainVisible()
            const sec = waitSecondaryVisible()
            const mainRight = main.mapToItem(scene, main.width, 0).x
            const secLeft = sec.mapToItem(scene, 0, 0).x
            verify(mainRight <= secLeft + 0.5, d.tag + ": primary and secondary pills must not overlap")
            verify(hasVisibleBadgeGraphic(sec), d.tag + ": secondary AI badge must render visible content")

            const secA11y = nonTextAccessibleNames(sec)
            verify(secA11y.some(name => name.indexOf("AI") !== -1),
                d.tag + ": secondary AI badge must expose accessible name, got: " + JSON.stringify(secA11y))

            clickSpy.clear()
            mouseClick(main)
            compare(clickSpy.count, 1)
            compare(clickSpy.signalArguments[0][0], d.tab)
            mouseClick(sec)
            compare(clickSpy.count, 2)
            compare(clickSpy.signalArguments[1][0], "ai")

            setAiBusy(false)
            compare(pill.primaryKind, d.kind)
            compare(pill.secondaryKind, "")
            compare(pill.hasSplitPill, false)
            compare(sec.visible, false)
        }

        function test_call_and_banners_exclude_ai_split_data() {
            return [
                { tag: "call", kind: "call" },
                { tag: "continuity_banner", kind: "continuity_banner" },
                { tag: "banner", kind: "banner" }
            ]
        }

        function test_call_and_banners_exclude_ai_split(d) {
            failOnWarning(/.*/)
            mount({ idleMode: 0, expanded: false })
            if (d.kind === "call") {
                ctrls.continuity.hasIncomingCall = true
                ctrls.continuity.incomingCall = { caller: "Synthetic Caller" }
            } else if (d.kind === "continuity_banner") {
                ctrls.continuity.hasBanner = true
                ctrls.continuity.bannerTitle = "Synthetic Notice"
            } else if (d.kind === "banner") {
                ctrls.live.hasBanner = true
                ctrls.live.bannerTitle = "Synthetic Device"
            }
            setAiBusy(true)
            compare(pill.primaryKind, d.kind)
            compare(pill.secondaryKind, "")
            compare(pill.hasSplitPill, false)
            const sec = secondaryPillOf(pill)
            compare(sec.visible, false)

            const main = waitMainVisible()
            clickSpy.clear()
            mouseClick(main)
            compare(clickSpy.count, 1)
            compare(clickSpy.signalArguments[0][0], "live")

            // Once call/banner ends while AI is still busy, AI becomes primary.
            ctrls.continuity.hasIncomingCall = false
            ctrls.continuity.hasBanner = false
            ctrls.live.hasBanner = false
            waitForPolish(scene)
            compare(pill.primaryKind, "ai")
            compare(pill.defaultTargetTab, "ai")
            waitMainVisible()
            verify(visibleTexts(main).some(t => String(t.text) === "AI đang xử lý"),
                d.tag + ": clearing banner must reveal primary AI pill")
        }

        function test_two_original_activities_unchanged_when_ai_busy() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            ctrls.timer.hasActiveTimer = true
            ctrls.timer.formattedRemaining = "05:00"
            ctrls.media.showInIsland = true
            ctrls.media.trackTitle = "Synthetic Track"
            waitForPolish(scene)
            compare(pill.primaryKind, "timer")
            compare(pill.secondaryKind, "media")
            compare(pill.hasSplitPill, true)

            setAiBusy(true)
            compare(pill.primaryKind, "timer")
            compare(pill.secondaryKind, "media")
            compare(pill.hasSplitPill, true)
            compare(pill.defaultTargetTab, "timer")
            compare(pill.secondaryTargetTab, "media")

            const main = waitMainVisible()
            const sec = waitSecondaryVisible()
            clickSpy.clear()
            mouseClick(main)
            compare(clickSpy.count, 1)
            compare(clickSpy.signalArguments[0][0], "timer")
            mouseClick(sec)
            compare(clickSpy.count, 2)
            compare(clickSpy.signalArguments[1][0], "media")

            // Ending one original activity promotes AI into secondary; ending both promotes AI to primary.
            ctrls.media.showInIsland = false
            waitForPolish(scene)
            compare(pill.primaryKind, "timer")
            compare(pill.secondaryKind, "ai")
            compare(pill.secondaryTargetTab, "ai")

            ctrls.timer.hasActiveTimer = false
            waitForPolish(scene)
            compare(pill.primaryKind, "ai")
            compare(pill.secondaryKind, "")
            compare(pill.defaultTargetTab, "ai")
        }

        function test_remembered_tab_ai_over_media_and_privacy() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            showMedia(true); setRememberedTab("ai")
            const main = waitMainVisible()
            clickSpy.clear()
            mouseClick(main, main.width / 2, main.height / 2, Qt.MiddleButton)
            compare(ctrls.media.playPauseCalls, 1); compare(clickSpy.count, 0)
            mouseWheel(main, main.width / 2, main.height / 2, 0, 120)
            compare(ctrls.media.lastVolumeDelta, 5); compare(clickSpy.count, 0)
            compare(clickPill(main), "ai")
            ctrls.privacy.activeCount = 1; ctrls.privacy.activeServices = [{ appName: "SynthMic", categoryLabel: "Mic" }]
            waitForPolish(scene); compare(pill.primaryKind, "privacy")
            compare(clickPill(waitMainVisible()), "ai")
        }

        function test_remembered_tab_hover_over_privacy() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false, hoverToExpand: true, hoverIntentMs: 80 })
            ctrls.privacy.activeCount = 1; ctrls.privacy.activeServices = [{ appName: "SynthCam", categoryLabel: "Cam" }]
            waitForPolish(scene)
            const main = waitMainVisible()
            compare(hoverPill(main), "privacy")
            setRememberedTab("ai")
            compare(hoverPill(main), "ai")
        }

        function test_remembered_tab_other_tabs_and_changed_after_close() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            showMedia(false); setRememberedTab("timer")
            compare(clickPill(waitMainVisible()), "timer")
            ctrls.media.showInIsland = false; ctrls.timer.hasActiveTimer = true; waitForPolish(scene)
            for (const tab of ["shelf", "live", "privacy", "media"]) {
                pill.expanded = true; setRememberedTab(tab); pill.expanded = false; waitForPolish(scene)
                compare(clickPill(waitMainVisible()), tab)
            }
        }

        function test_remembered_tab_empty_and_disabled_fallback() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            const initialRemembered = pill.rememberedTab
            compare(clickPill(waitMainVisible()), "media")
            ctrls.timer.hasActiveTimer = true; waitForPolish(scene)
            compare(clickPill(waitMainVisible()), "timer")
            ctrls.timer.hasActiveTimer = false; showMedia(false); setRememberedTab("timer")
            compare(clickPill(waitMainVisible()), "timer")
            pill.enableTimer = false; waitForPolish(scene)
            compare(clickPill(waitMainVisible()), "media")
            ctrls.media.showInIsland = false; pill.enableMedia = false; waitForPolish(scene)
            compare(clickPill(waitMainVisible()), "live")
            compare(initialRemembered, "")
        }

        function test_remembered_tab_keeps_secondary_and_primary_ai_shortcut() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            setRememberedTab("shelf"); setAiBusy(true)
            compare(pill.primaryKind, "ai"); compare(clickPill(waitMainVisible()), "ai")
            showMedia(false); compare(pill.secondaryKind, "ai")
            compare(clickPill(waitSecondaryVisible()), "ai")
            compare(clickPill(waitMainVisible()), "shelf")
            setAiBusy(false); setRememberedTab("ai")
            ctrls.privacy.activeCount = 1; ctrls.timer.hasActiveTimer = true; waitForPolish(scene)
            compare(pill.secondaryKind, "timer")
            compare(clickPill(waitSecondaryVisible()), "timer")
            compare(clickPill(waitMainVisible()), "ai")
        }

        function test_remembered_tab_keeps_call_banner_and_drop() {
            failOnWarning(/.*/)
            mount({ idleMode: 1, expanded: false })
            setRememberedTab("ai")
            ctrls.continuity.hasIncomingCall = true; ctrls.continuity.incomingCall = { caller: "Synth Caller" }
            waitForPolish(scene); compare(clickPill(waitMainVisible()), "live")
            ctrls.continuity.hasIncomingCall = false; ctrls.continuity.hasBanner = true
            ctrls.continuity.bannerTitle = "OTP"; ctrls.continuity.bannerKind = "otp"; ctrls.continuity.bannerUid = 42
            ctrls.continuity.notifications = [{ source: "ancs", uid: 42 }]; waitForPolish(scene)
            compare(clickPill(waitMainVisible()), "live"); compare(ctrls.continuity.expandedAncsUid, 42)
            ctrls.continuity.hasBanner = false; ctrls.live.hasBanner = true; ctrls.live.bannerTitle = "Headphones"
            waitForPolish(scene); compare(clickPill(waitMainVisible()), "live")
            verify(pill.children.some(c => typeof c.containsDrag === "boolean" && c.enabled), "drop target must stay enabled")
            ctrls.live.hasBanner = false; waitForPolish(scene)
            compare(clickPill(waitMainVisible()), "ai")
        }

        function test_remembered_tab_ai_only_all_core_disabled() {
            failOnWarning(/.*/)
            mount({
                idleMode: 1,
                expanded: false,
                hoverToExpand: true,
                hoverIntentMs: 80,
                enableMedia: false,
                enableLive: false,
                enablePrivacy: false,
                enableTimer: false,
                enableShelf: false
            })
            showMedia(true)
            ctrls.timer.hasActiveTimer = true
            ctrls.privacy.activeCount = 1
            waitForPolish(scene)
            compare(pill.primaryKind, "idle")
            const main = waitMainVisible()
            compare(clickPill(main), "media")
            setRememberedTab("timer")
            compare(pill.hasValidRememberedTab, false)
            compare(clickPill(main), "media")
            setRememberedTab("ai")
            compare(pill.hasValidRememberedTab, true)
            compare(clickPill(main), "ai")
            compare(hoverPill(main), "ai")
            setRememberedTab("")
            setAiBusy(true)
            compare(pill.primaryKind, "ai")
            compare(clickPill(waitMainVisible()), "ai")
        }
    }
}
