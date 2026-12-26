import QtQuick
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
            for (const name of ["contentItem", "item"]) {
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

    function state() {
        const found = island()
        if (!found)
            return { island: false }
        const window = morph(found)
        const tab = tabOf(found)
        const result = {
            island: true,
            expanded: window ? window.isExpanded === true : found.expanded === true,
            activeTab: String(found.activeTab),
            monolithic: window !== null,
            screen: driver.screenName,
            scale: driver.Screen.devicePixelRatio,
            width: driver.Screen.width,
            height: driver.Screen.height,
            fits: !!window && window.visible && window.screen.name === driver.Screen.name
                && window.anchorTopY >= 0 && window.anchorLeftX >= 0
                && window.anchorTopY + window.height <= driver.Screen.height
                && window.anchorLeftX + window.width <= driver.Screen.width,
            tab: tab !== null
        }
        if (!tab)
            return result
        const composer = composerOf(tab)
        const editStrip = walk(tab, item => item.objectName === "aiEditStrip" && visibly(item), true)[0]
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
            found.openTab("ai")
            return {}
        }
        if (c.op === "close") {
            const window = morph(found)
            if (window)
                window.collapse()
            else
                found.expanded = false
            return {}
        }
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
