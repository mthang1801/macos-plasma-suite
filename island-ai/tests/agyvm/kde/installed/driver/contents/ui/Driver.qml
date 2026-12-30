import QtQuick
import QtQuick.Layouts
import QtQuick.Window
import QtTest
import org.kde.plasma.workspace.dbus as DBus

// The driver of the VM trial of the installed product. It stands beside the
// Island in a panel, asks "trial serve" what to do and does it through the
// Island's and the tab's own buttons. The product has no code for it.
// An item of its own, so that rehearse.sh can use it without Plasma.
Item {
    id: driver

    readonly property string bus: "com.macosglass.IslandTrial"
    readonly property string screenName: driver.Screen.name || "screen"
    // Its own name: two panels on one screen would take each other's commands.
    readonly property string tag: Math.random().toString(36).slice(2, 8)
    readonly property string ident: driver.screenName + "#" + driver.tag
    property bool fast: false
    property bool asking: false
    property var notifications: notificationsLoader.item

    Loader { id: notificationsLoader; source: "Notifications.qml" }
    TestEvent { id: pointer }

    function send(member, signature, values, then) {
        const done = call => {
            // A string reply is an object here: an empty one would not be falsy.
            const value = call.isError ? "" : String(call.value)
            call.destroy()
            if (then)
                then(value)
        }
        DBus.SessionBus.asyncCall({ service: driver.bus, path: "/Driver", iface: driver.bus, member: member, signature: signature, arguments: values }, done, done)
    }

    Timer {
        interval: driver.fast ? 10 : 150
        repeat: true
        running: true
        onTriggered: {
            if (driver.asking)
                return
            driver.asking = true
            driver.send("Next", "(s)", [new DBus.string(driver.ident)], raw => {
                driver.asking = false
                if (!raw)
                    return
                const asked = JSON.parse(raw)
                let result
                try {
                    result = driver.run(asked.command)
                } catch (e) {
                    result = { error: "exception", detail: String(e) }
                }
                driver.send("Done", "(sus)", [new DBus.string(driver.ident), new DBus.uint32(asked.id), new DBus.string(JSON.stringify(result))])
            })
        }
    }

    // ---- finding the Island and its tab ----

    // Breadth first over everything an object holds, popups and menus included.
    function walk(from, passes, first) {
        const seen = [from]
        const found = []
        for (let i = 0; i < seen.length && i < 20000; ++i) {
            const item = seen[i]
            if (passes(item)) {
                found.push(item)
                if (first)
                    break
            }
            const more = []
            for (const name of ["children", "data"]) {
                const list = item[name]
                if (list && list.length !== undefined)
                    for (let j = 0; j < list.length; ++j)
                        more.push(list[j])
            }
            for (const name of ["contentItem", "item", "footerItem"]) {
                const child = item[name]
                if (child && typeof child === "object")
                    more.push(child)
            }
            for (const child of more)
                if (child && typeof child === "object" && seen.indexOf(child) === -1)
                    seen.push(child)
        }
        return found
    }

    function island() {
        let top = driver
        while (top.parent)
            top = top.parent
        return walk(top, item => typeof item.openTab === "function" && item.activeTab !== undefined, true)[0] || null
    }

    // The window the Island opens into, on Wayland.
    function morph(of) {
        const list = of.data
        for (let i = 0; i < list.length; ++i)
            if (list[i] && list[i].isExpanded !== undefined && typeof list[i].collapse === "function")
                return list[i]
        return null
    }

    function tabOf(of) {
        const window = morph(of)
        const roots = []
        if (window && window.contentItem)
            roots.push(window.contentItem)
        if (of.fullRepresentationItem)
            roots.push(of.fullRepresentationItem)
        for (const root of roots) {
            const loader = walk(root, item => item.objectName === "aiTrialLoader" && item.item, true)[0]
            if (loader)
                return loader.item
        }
        return null
    }

    function visibly(item) {
        return item.visible !== false
    }

    function shown(item, root) {
        for (let p = item; p && p !== root; p = p.parent)
            if (p.visible === false)
                return false
        return !root || root.visible !== false
    }

    // ---- what the tab shows ----

    function panelOf(tab) {
        return walk(tab, item => typeof item.countText === "function", true)[0] || null
    }

    function composerOf(tab) {
        return walk(tab, item => item.inputMethodComposing !== undefined && item.readOnly !== undefined && item.cursorPosition !== undefined
                    && item.wrapMode !== undefined && item.placeholderText !== undefined, true)[0] || null
    }

    function named(tab, name) {
        return walk(tab, item => item.objectName === name && visibly(item), false)
    }

    function isMorph(of, window) {
        return window !== null && of.useMonolithicMorph !== false
    }

    function activeSurface(found) {
        const window = morph(found)
        if (isMorph(found, window))
            return window.contentItem || null
        return found.popupCardRef || found.fullRepresentationItem || null
    }

    function isCompact(item) {
        return !!item
            && item.mainPillItem !== undefined
            && item.morphedAway !== undefined
            && typeof item.pillClicked === "function"
            && (item.primaryTargetTab !== undefined || item.defaultTargetTab !== undefined)
    }

    function compactOf(found) {
        if (!found)
            return null
        if (isCompact(found.compactInstance))
            return found.compactInstance
        if (isCompact(found.compactRepresentationItem))
            return found.compactRepresentationItem
        return walk(found, item => isCompact(item) && shown(item, found), true)[0] || null
    }

    function compactTarget(found) {
        const window = morph(found)
        if (isMorph(found, window) && (window.morphActive === true || window.pendingExpandOnFrame === true))
            return null
        const compact = compactOf(found)
        if (!compact || compact.visible === false || compact.morphedAway === true || compact.autoHidden === true)
            return null
        const pill = compact.mainPillItem
        const panelWin = pill ? pill.Window.window : null
        if (!pill || !panelWin || panelWin.visible !== true || !shown(pill, panelWin.contentItem))
            return null
        if (pill.opacity < 0.99 || (pill.parent && pill.parent.opacity < 0.99) || compact.opacity < 0.99)
            return null
        if (pill.width < 20 || pill.height < 16)
            return null
        const desiredW = Number(compact.desiredMainWidth || 0)
        if (desiredW > 0 && Math.abs(pill.width - desiredW) > 2)
            return null
        return { compact: compact, pill: pill }
    }

    function handlesReady(window) {
        if (!window || !window.contentItem)
            return false
        const names = ["aiResizeLeft", "aiResizeRight", "aiResizeBottom", "aiResizeBottomLeft", "aiResizeBottomRight"]
        for (let i = 0; i < names.length; ++i) {
            const strip = walk(window.contentItem, item => item.objectName === names[i] && shown(item, window.contentItem), true)[0]
            if (!strip || strip.width <= 0 || strip.height <= 0 || !strip.parent || strip.parent.active !== true)
                return false
        }
        return true
    }

    function aiLoaderReady(surface) {
        if (!surface)
            return false
        const loader = walk(surface, item => item.objectName === "aiTrialLoader", true)[0]
        return !!loader && loader.active === true && loader.status === Loader.Ready
            && !!loader.item && loader.showingPlaceholder !== true
    }

    function state() {
        const found = island()
        if (!found)
            return { island: false }
        const window = morph(found)
        const morphMode = isMorph(found, window)
        const tab = tabOf(found)
        const result = {
            island: true,
            expanded: morphMode ? window.isExpanded === true : found.expanded === true,
            activeTab: String(found.activeTab),
            monolithic: morphMode,
            screen: driver.screenName,
            scale: driver.Screen.devicePixelRatio,
            width: driver.Screen.width,
            height: driver.Screen.height,
            fits: morphMode && window.visible && !!window.screen && window.screen.name === driver.Screen.name
                && window.anchorTopY >= 0 && window.anchorLeftX >= 0
                && window.anchorTopY + window.height <= driver.Screen.height
                && window.anchorLeftX + window.width <= driver.Screen.width,
            tab: tab !== null
        }
        if (!tab)
            return result
        const composer = composerOf(tab)
        const panel = panelOf(tab)
        const editStrip = walk(tab, item => item.objectName === "aiEditStrip" && visibly(item), true)[0]
        const liveHeader = panel && shown(panel, tab)
            ? walk(panel, item => item.objectName === "assistantLabel" && item.live === true && shown(item, panel), true)[0]
            : null
        const liveStatus = liveHeader
            ? walk(liveHeader, item => item.objectName === "assistantStatus" && shown(item, liveHeader), true)[0]
            : null
        const sendBtn = walk(tab, item => item.objectName === "aiSend" && shown(item, tab), true)[0]
        const stopBesideBtn = walk(tab, item => item.objectName === "aiStopBeside" && shown(item, tab), true)[0]
        const strip = tab.stripSpec
        const trouble = tab.troubleSpec
        Object.assign(result, {
            phase: String(tab.phase),
            trouble: String(tab.trouble),
            says: String(tab.troubleSays),
            version: String(tab.troubleVersion),
            note: String(tab.note),
            strip: strip ? String(strip.text) : "",
            editStrip: editStrip ? String(editStrip.text) : "",
            liveStatus: liveStatus ? String(liveStatus.text) : "",
            stopButton: !!sendBtn && sendBtn.showStopButton === true,
            stopBeside: !!stopBesideBtn && stopBesideBtn.enabled === true,
            title: trouble ? String(trouble.title) : "",
            words: trouble ? String(trouble.text) : "",
            starting: tab.starting === true,
            chat: String(tab.viewedChat),
            chatTitle: String(tab.chatTitle),
            shown: tab.isShown === true,
            gone: tab.helperGone === true,
            owned: tab.serviceOwned === true,
            pending: tab.pending === true,
            recording: tab.recordingActive === true,
            canRecord: tab.canRecord === true,
            history: tab.historyOpen === true,
            model: tab.currentModelChoice ? String(tab.currentModelChoice.Value) : "",
            staged: tab.stagedCount,
            readOnly: tab.chatReadOnly,
            refused: tab.refusedReason,
            share: tab.shareNoticeMode,
            text: composer ? String(composer.text) : ""
        })
        return result
    }

    // Read the labels on the actual rows. Leave the original in the picture.
    function messages(tab, hover) {
        const list = named(tab, "transcript")[0]
        if (!list)
            return { error: "no-transcript" }
        const users = []
        for (let i = list.model.count - 1; i >= 0; --i) {
            const block = list.model.get(i)
            if (block.role !== "user" || (hover && block.body !== hover))
                continue
            list.positionViewAtIndex(i, ListView.Beginning)
            list.forceLayout()
            const row = list.itemAtIndex(i)
            if (!row)
                return { error: "no-row" }
            const bubble = named(row, "userBubble")[0]
            if (!bubble)
                return { error: "no-bubble" }
            if (hover) {
                if (!pointer.mouseMove(bubble, bubble.width / 2, bubble.height / 2, 0, Qt.NoButton, Qt.NoModifier)
                        || !named(row, "editMessage").length)
                    return { error: "no-pencil" }
                return {}
            }
            const marks = named(row, "editedMark")
            if (marks.some(m => m.height <= 0 || m.mapToItem(bubble, 0, 0).y < bubble.height))
                return { error: "misplaced-mark" }
            users.unshift({ text: block.body, marks: marks.map(m => m.text) })
        }
        return hover ? { error: "no-message" } : { users: users }
    }

    function queuedRows(panel) {
        if (!panel || !shown(panel, panel))
            return []
        return walk(panel, item => item.objectName === "queuedMessage" && shown(item, panel), false)
            .sort((a, b) => Number(a.index) - Number(b.index))
    }

    function queueState(tab) {
        const panel = panelOf(tab)
        if (!panel)
            return { error: "no-panel" }
        const items = queuedRows(panel).map(row => {
            const textNode = walk(row, item => item.objectName === "queuedUserText" && shown(item, row), true)[0]
            const statusNode = walk(row, item => item.objectName === "queuedStatus" && shown(item, row), true)[0]
            const sendBtn = walk(row, item => item.objectName === "queueSend" && shown(item, row), true)[0]
            const cancelBtn = walk(row, item => item.objectName === "queueCancel" && shown(item, row), true)[0]
            return {
                text: textNode ? String(textNode.text) : "",
                status: statusNode ? String(statusNode.text) : "",
                send: sendBtn ? String(sendBtn.text) : "",
                sendEnabled: !!sendBtn && sendBtn.enabled === true,
                cancel: cancelBtn ? String(cancelBtn.text) : "",
                cancelEnabled: !!cancelBtn && cancelBtn.enabled === true
            }
        })
        return { held: panel.queueHeld === true, items: items }
    }

    function queueAct(tab, buttonName, text) {
        const panel = panelOf(tab)
        if (!panel)
            return { error: "no-panel" }
        const rows = queuedRows(panel)
        const row = text
            ? rows.find(r => {
                const t = walk(r, item => item.objectName === "queuedUserText" && shown(item, r), true)[0]
                return t && String(t.text) === text
            })
            : rows[0]
        if (!row)
            return { error: "no-queued-row" }
        const button = walk(row, item => item.objectName === buttonName && shown(item, row), true)[0]
        return press(button)
    }

    function resizeState(found) {
        const window = morph(found)
        if (isMorph(found, window)) {
            const m = window.aiResizeModel || null
            const surface = window.contentItem || null
            return {
                mode: "morph",
                expanded: window.isExpanded === true,
                visible: window.visible === true,
                popupSettled: window.popupSettled === true,
                activeTab: String(found.activeTab),
                resolvedTab: window.resolvedTab !== undefined ? String(window.resolvedTab) : String(found.activeTab),
                bodyWidth: Number(window.bodyWidth || 0),
                bodyHeight: Number(window.bodyHeight || 0),
                windowWidth: Math.round(window.width || 0),
                windowHeight: Math.round(window.height || 0),
                anchorLeftX: Math.round(window.anchorLeftX || 0),
                effectiveWidth: m ? Math.round(m.effectiveWidth || 0) : 0,
                effectiveHeight: m ? Math.round(m.effectiveHeight || 0) : 0,
                minWidth: m ? Math.round(m.minWidth || 0) : 0,
                minHeight: m ? Math.round(m.minHeight || 0) : 0,
                upperWidth: m ? Math.round(m.upperWidth || 0) : 0,
                upperHeight: m ? Math.round(m.upperHeight || 0) : 0,
                savedWidth: window.savedBodyWidth !== undefined ? Number(window.savedBodyWidth) : -1,
                savedHeight: window.savedBodyHeight !== undefined ? Number(window.savedBodyHeight) : -1,
                dragging: !!m && m.dragging === true,
                handlesActive: handlesReady(window),
                aiLoaded: aiLoaderReady(surface),
                compactReady: compactTarget(found) !== null,
                fits: window.visible === true && !!window.screen && window.screen.name === driver.Screen.name
                    && window.anchorTopY >= 0 && window.anchorLeftX >= 0
                    && window.anchorTopY + window.height <= driver.Screen.height
                    && window.anchorLeftX + window.width <= driver.Screen.width
            }
        }
        const fr = found.fullRootRef || null
        const card = found.popupCardRef || null
        const win = card ? card.hostWindow : null
        const bodyW = card ? Math.round(card.width || 0) : 0
        const bodyH = card ? Math.round(card.height || 0) : 0
        const visible = !!win && win.visible === true
        return {
            mode: "classic",
            expanded: found.expanded === true,
            visible: visible,
            popupSettled: found.expanded === true && visible && !!card && card.visible === true && bodyW > 0 && bodyH > 0,
            activeTab: String(found.activeTab),
            resolvedTab: card && card.resolvedTab !== undefined ? String(card.resolvedTab) : String(found.activeTab),
            bodyWidth: bodyW,
            bodyHeight: bodyH,
            fullWidth: fr ? Math.round(fr.width || 0) : 0,
            fullHeight: fr ? Math.round(fr.height || 0) : 0,
            windowWidth: win ? Math.round(win.width || 0) : 0,
            windowHeight: win ? Math.round(win.height || 0) : 0,
            minWidth: fr ? Math.round(fr.Layout.minimumWidth || 0) : 0,
            minHeight: fr ? Math.round(fr.Layout.minimumHeight || 0) : 0,
            upperWidth: fr ? Math.round(fr.Layout.maximumWidth || 0) : 0,
            upperHeight: fr ? Math.round(fr.Layout.maximumHeight || 0) : 0,
            savedWidth: window && window.savedBodyWidth !== undefined ? Number(window.savedBodyWidth) : -1,
            savedHeight: window && window.savedBodyHeight !== undefined ? Number(window.savedBodyHeight) : -1,
            dragging: false,
            handlesActive: false,
            aiLoaded: aiLoaderReady(card),
            compactReady: compactTarget(found) !== null,
            fits: visible && (!win.screen || win.screen.name === driver.Screen.name)
        }
    }

    function switchTab(found, tabId) {
        if (!tabId)
            return { error: "no-tab-id" }
        const surface = activeSurface(found)
        if (!surface)
            return { error: "no-surface" }
        const btn = walk(surface, item => item.isSelected !== undefined
            && item.modelData && item.modelData.id === tabId
            && typeof item.clicked === "function" && shown(item, surface), true)[0]
        if (!btn)
            return { error: "no-tab-button" }
        return press(btn)
    }

    function clickPrimaryPill(found) {
        const target = compactTarget(found)
        if (!target)
            return { error: "compact-not-ready" }
        let clicked = false
        const onClicked = () => { clicked = true }
        target.compact.pillClicked.connect(onClicked)
        let ok = false
        try {
            ok = pointer.mouseClick(target.pill, target.pill.width / 2, target.pill.height / 2, Qt.LeftButton, Qt.NoModifier, 0)
        } finally {
            target.compact.pillClicked.disconnect(onClicked)
        }
        if (!ok || !clicked)
            return { error: ok ? "pill-click-missed" : "pill-click-failed" }
        return {}
    }

    function resizeIsland(found, rawW, rawH) {
        const wantW = Number(rawW)
        const wantH = Number(rawH)
        if (!isFinite(wantW) || !isFinite(wantH) || wantW <= 0 || wantH <= 0)
            return { error: "bad-size" }
        const window = morph(found)
        if (isMorph(found, window)) {
            if (!window.popupSettled)
                return { error: "not-settled" }
            if (!handlesReady(window))
                return { error: "handles-inactive" }
            const m = window.aiResizeModel
            if (!m)
                return { error: "no-resize-model" }
            const minW = Math.round(m.minWidth || 0)
            const minH = Math.round(m.minHeight || 0)
            const upperW = Math.round(m.upperWidth || 0)
            const upperH = Math.round(m.upperHeight || 0)
            if (wantW < minW || wantW > upperW || wantH < minH || wantH > upperH)
                return { error: "out-of-bounds", minW: minW, upperW: upperW, minH: minH, upperH: upperH }
            const startW = m.effectiveWidth
            const startH = m.effectiveHeight
            // Symmetric horizontal delta matches AiResizeModel bottomRight widthFactor=2.
            m.begin()
            m.dragTo("bottomRight", (wantW - startW) / 2, wantH - startH)
            m.end()
            if (typeof window.update === "function")
                window.update()
            return {
                mode: "morph",
                width: Math.round(m.effectiveWidth),
                height: Math.round(m.effectiveHeight)
            }
        }
        const fr = found.fullRootRef || null
        const card = found.popupCardRef || null
        const win = card ? card.hostWindow : null
        if (!fr || !card || !win || !win.visible)
            return { error: "no-popup-window" }
        const padW = Math.max(0, Math.round(fr.aiWindowPadWidth || 0))
        const padH = Math.max(0, Math.round(fr.aiWindowPadHeight || 0))
        const minW = Math.max(1, Math.round(fr.Layout.minimumWidth))
        const minH = Math.max(1, Math.round(fr.Layout.minimumHeight))
        const maxW = Math.max(minW, Math.round(fr.Layout.maximumWidth))
        const maxH = Math.max(minH, Math.round(fr.Layout.maximumHeight))
        if (wantW < minW || wantW > maxW || wantH < minH || wantH > maxH)
            return { error: "out-of-bounds", minW: minW, maxW: maxW, minH: minH, maxH: maxH }
        win.width = wantW + padW
        win.height = wantH + padH
        if (typeof win.update === "function")
            win.update()
        return {
            mode: "classic",
            width: wantW,
            height: wantH,
            padW: padW,
            padH: padH
        }
    }

    // ---- acting ----

    function press(button) {
        if (!button)
            return { error: "no-button" }
        if (button.enabled === false)
            return { error: "off" }
        if (typeof button.confirmed === "function") {
            if (button.guarded)
                return { error: "guarded" }
            button.forceActiveFocus(Qt.TabFocusReason)
            button.pressKey({ isAutoRepeat: false })
            return {}
        }
        if (typeof button.clicked === "function")
            button.clicked()
        else if (typeof button.triggered === "function")
            button.triggered()
        else
            return { error: "not-a-button" }
        return {}
    }

    function run(c) {
        if (c.op === "fast") {
            fast = c.on === "1"
            return {}
        }
        if (c.op === "state")
            return state()
        if (c.op === "dnd-state")
            return notifications.status()
        if (c.op === "notify" || c.op === "dnd") {
            if (!notifications)
                return { error: "no-notification-manager" }
            return c.op === "notify" ? notifications.open() : notifications.quiet(c.on === "1")
        }
        const found = island()
        if (!found)
            return { error: "no-island" }
        if (c.op === "open") {
            found.openTab(c.tab || "ai")
            return {}
        }
        if (c.op === "close") {
            const window = morph(found)
            if (isMorph(found, window))
                window.collapse()
            else
                found.expanded = false
            return {}
        }
        if (c.op === "pill-click")
            return clickPrimaryPill(found)
        if (c.op === "tab")
            return switchTab(found, c.tab)
        if (c.op === "resize-state")
            return resizeState(found)
        if (c.op === "resize")
            return resizeIsland(found, c.width, c.height)
        const tab = tabOf(found)
        if (!tab)
            return { error: "no-tab" }
        if (c.op === "type") {
            const composer = composerOf(tab)
            if (!composer || composer.readOnly)
                return { error: "no-composer" }
            composer.text = c.text
            composer.cursorPosition = composer.text.length
            return {}
        }
        if (c.op === "hover" || c.op === "marks")
            return messages(tab, c.text)
        if (c.op === "queue")
            return queueState(tab)
        if (c.op === "queue-send")
            return queueAct(tab, "queueSend", c.text)
        if (c.op === "queue-cancel")
            return queueAct(tab, "queueCancel", c.text)
        if (c.op === "click" && c.name === "editMessage") {
            const pencil = named(tab, c.name)[0]
            if (!pencil || !pointer.mouseClick(pencil, pencil.width / 2, pencil.height / 2, Qt.LeftButton, Qt.NoModifier, 0))
                return { error: "no-pencil" }
            return {}
        }
        if (c.op === "click")
            return press(named(tab, c.name)[0])
        // A worded button, or an entry of a menu, by its words.
        if (c.op === "press")
            return press(walk(tab, item => visibly(item) && (item.text === c.text && typeof item.clicked === "function"
                                            || item.entry !== undefined && item.entry.text === c.text), false)
                         .sort((a, b) => (a.entry === undefined) - (b.entry === undefined))[0])
        // "count" in the messages that are done, "live" in the one still coming.
        if (c.op === "answer" || c.op === "count") {
            const panel = panelOf(tab)
            if (!panel)
                return { error: "no-panel" }
            let live = ""
            for (let i = 0; i < panel.settled.count; ++i)
                live += panel.settled.get(i).chunk
            live += panel.activeChunk
            if (c.op === "answer") {
                const list = named(panel, "transcript")[0]
                if (!list)
                    return { error: "no-transcript" }
                let done = ""
                let stopped = false
                for (let i = 0; i < list.model.count; ++i) {
                    const row = list.model.get(i)
                    if (row.role === "assistant")
                        done += row.body
                    if (row.role === "assistant" && row.status === "stopped")
                        stopped = true
                }
                const head = "Đáp " + c.tag + " "
                const end = "Hết " + c.tag + "."
                const match = (done + live).split(head)[1]?.match(/^của agy [0-9.]+, lượt ([0-9]+)\./)
                return { stopped: stopped, heads: done.split(head).length - 1, live: live.split(head).length - 1,
                    ends: done.split(end).length - 1, turn: match ? Number(match[1]) : 0,
                    ordered: done.indexOf(end) > done.indexOf(head) }
            }
            return { count: panel.countText(c.needle), live: live.split(c.needle).length - 1 }
        }
        if (c.op === "rows")
            return { rows: named(tab, "aiHistoryRow").map(row => String(row.title)) }
        if (c.op === "attach") {
            tab.attachUrls(["file://" + c.note, "file://" + c.picture])
            return {}
        }
        if (c.op === "models") {
            const menu = named(tab, "aiModelMenu")[0]
            return { open: !!menu && menu.opened && menu.modelCount > 0 }
        }
        if (c.op === "model") {
            const menu = named(tab, "aiModelMenu")[0]
            const row = named(tab, "aiModelRow").find(r => r.modelData.Value === c.value)
            if (!menu || !row || row.isCurrent)
                return { error: "no-model" }
            menu.chooseModel(row.index)
            return {}
        }
        if (c.op === "row-more" || c.op === "row") {
            const row = named(tab, "aiHistoryRow").find(item => String(item.title).indexOf(c.title) !== -1)
            if (!row)
                return { error: "no-row" }
            if (c.op === "row")
                return press(row)
            row.openMore(false)
            return {}
        }
        // What the file dialog of an export would answer.
        if (c.op === "export") {
            const exporter = walk(tab, item => typeof item.answer === "function" && item.dialogOpen !== undefined, true)[0]
            if (!exporter || !exporter.dialogOpen)
                return { error: "no-dialog" }
            exporter.answer("file://" + c.path)
            return {}
        }
        if (c.op === "exported") {
            const exporter = walk(tab, item => typeof item.answer === "function" && item.dialogOpen !== undefined, true)[0]
            return { state: exporter && exporter.shown ? String(exporter.shown.State) : "" }
        }
        return { error: "no-such-op" }
    }
}
