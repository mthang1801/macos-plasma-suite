import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtQuick.Window
import QtTest
import "drawing.js" as Drawing
import "codeBlock.js" as CodeBlock

TestCase {
    id: tc
    name: "AnswerActions"
    width: 680
    height: 560
    visible: true
    when: windowShown

    AiTheme { id: theme }
    readonly property AiTheme hostTheme: theme

    Item {
        id: drawnPanel
        x: 20
        y: 20
        width: 366
        height: 350

        AgentPanel {
            id: hostPanel
            x: 12
            y: 52
            width: 342
            height: 202
            theme: theme
            notice: "Chạy trong môi trường cách ly, không dùng công cụ."
        }
    }

    DrawingCheck { id: drawing; test: tc; panel: drawnPanel }

    Component { id: actionsComponent; AiAnswerActions {} }
    Component { id: panelComponent; AgentPanel {} }
    Component {
        id: popupWinComponent
        Window {
            width: 380
            height: 360
            visible: true
            property alias panel: wp
            Item {
                width: 366
                height: 350
                AgentPanel {
                    id: wp
                    x: 12
                    y: 52
                    width: 342
                    height: 202
                    theme: tc.hostTheme
                    notice: "Chạy trong môi trường cách ly, không dùng công cụ."
                }
            }
        }
    }
    Component {
        id: tabHostComponent
        Item {
            width: 366
            height: 350
            property alias prevBtn: prevBtnItem
            property alias panel: tabPanel
            property alias nextBtn: nextBtnItem
            property var seenKeys: []
            Keys.onPressed: event => {
                seenKeys.push({ key: event.key, modifiers: event.modifiers, accepted: event.accepted })
            }
            C.Button {
                id: prevBtnItem
                objectName: "prevTabStop"
                x: 12
                y: 12
                width: 80
                height: 28
                text: "Trước"
                activeFocusOnTab: true
            }
            AgentPanel {
                id: tabPanel
                x: 12
                y: 52
                width: 342
                height: 202
                theme: tc.hostTheme
                notice: "Chạy trong môi trường cách ly, không dùng công cụ."
            }
            C.Button {
                id: nextBtnItem
                objectName: "nextTabStop"
                x: 12
                y: 262
                width: 120
                height: 28
                text: "Composer"
                activeFocusOnTab: true
            }
        }
    }

    function findAll(root, pred, out, seen) {
        if (!root || seen.indexOf(root) >= 0)
            return out
        seen.push(root)
        if (pred(root))
            out.push(root)
        if (root.contentItem)
            findAll(root.contentItem, pred, out, seen)
        if (root.headerItem)
            findAll(root.headerItem, pred, out, seen)
        if (root.footerItem)
            findAll(root.footerItem, pred, out, seen)
        if (root.item)
            findAll(root.item, pred, out, seen)
        for (let i = 0; root.children && i < root.children.length; ++i)
            findAll(root.children[i], pred, out, seen)
        for (let i = 0; root.data && i < root.data.length; ++i)
            findAll(root.data[i], pred, out, seen)
        return out
    }

    function findByName(root, name) {
        const list = findAll(root, n => n.objectName === name, [], [])
        return list.length > 0 ? list[0] : null
    }

    function findVisibleByName(root, name) {
        return findAll(root, n => n.objectName === name && n.visible, [], [])
    }

    function findTimers(root) {
        return findAll(root, n => n instanceof Timer && !(n.parent instanceof T.ScrollBar), [], [])
    }

    function glyphIn(item) {
        const list = findAll(item, n => n.paths !== undefined && n.visible, [], [])
        return list.length > 0 ? list[0] : null
    }

    function setupPanel(w, h, dark) {
        theme.dark = Boolean(dark)
        theme.panelWidth = w
        const pad = w >= 520 ? 16 : 12
        const top = pad + 32 + 8
        const bottom = (w >= 520 ? 80 : 76) + 8 + pad
        drawnPanel.width = w
        drawnPanel.height = h
        hostPanel.x = pad
        hostPanel.y = top
        hostPanel.width = w - pad * 2
        hostPanel.height = h - top - bottom
        hostPanel.visible = true
        hostPanel.notice = "Chạy trong môi trường cách ly, không dùng công cụ."
        hostPanel.errorNotice = ""
        hostPanel.errorActions = []
        hostPanel.clearAll()
        mouseMove(drawnPanel, 0, 0)
        hostPanel.focusTranscript()
        waitForPolish(drawnPanel)
        wait(20)
    }

    function flush() {
        waitForPolish(drawnPanel)
        wait(40)
    }

    function todayAt(hour, minute) {
        const n = new Date()
        return new Date(n.getFullYear(), n.getMonth(), n.getDate(), hour, minute, 0, 0).getTime()
    }

    function dayKey(d) {
        return d.getFullYear() + "-" + d.getMonth() + "-" + d.getDate()
    }

    function checkButton(btn, state, name, expectedGlyph, expectedColor) {
        verify(btn !== null, state + " missing " + name)
        drawing.matches(btn, state, name)
        const g = glyphIn(btn)
        verify(g !== null, state + " missing glyph inside " + name)
        compare(g.name, expectedGlyph, state + " " + name + " glyph name")
        compare(String(g.color), expectedColor, state + " " + name + " glyph color")
    }

    function cleanup() {
        hostPanel.clearAll()
        hostPanel.visible = true
        hostPanel.nowFn = function() { return new Date() }
        drawnPanel.y = 20
        mouseMove(drawnPanel, 0, 0)
    }

    function question(id, conv, text, extra = {}) {
        return Object.assign({ ID: id, Conversation: conv, Role: "user", Message: id,
                               Kind: "text", Text: text, Editable: true }, extra)
    }

    function test_pencil_moves_nothing() {
        setupPanel(366, 350, false)
        hostPanel.canEdit = true
        hostPanel.acceptPage({ Next: "2:0", Blocks: [question(2, 1, "Câu"),
            { Role: "assistant", ID: 3, Conversation: 1, Kind: "text", Message: 3, Text: "A", Status: "done" }] }, true)
        flush()
        const bubble = findByName(hostPanel, "userBubble")
        const bounds = () => bubble.mapToItem(hostPanel, 0, 0, bubble.width, bubble.height)
        const before = bounds()
        compare(findVisibleByName(hostPanel, "editMessage").length, 0)
        mouseMove(bubble, 5, 5)
        tryVerify(() => findVisibleByName(hostPanel, "editMessage").length === 1)
        compare(bounds(), before)
        mouseMove(drawnPanel, 0, 0)
        hostPanel.focusTranscript()
        keyClick(Qt.Key_Tab)
        const btn = findByName(hostPanel, "editMessage")
        verify(btn.activeFocus && btn.visible && btn.visualFocus)
        compare(btn.Accessible.name, "Sửa tin")
        compare(btn.Accessible.role, Accessible.Button)
        compare(bounds(), before)
        keyClick(Qt.Key_Tab)
        verify(findByName(hostPanel, "answerCopy").activeFocus)
        keyClick(Qt.Key_Backtab, Qt.ShiftModifier)
        verify(btn.activeFocus && btn.visible)
    }

    function test_edit_last_block_after_reset() {
        setupPanel(600, 472, true)
        hostPanel.canEdit = true
        const list = findByName(hostPanel, "transcript")
        hostPanel.acceptPage({ Next: "3:0", Blocks: [question(2, 1, "old"),
            question(2, 2, "first", { Editable: false }), question(2, 2, "last")] }, true)
        flush()
        compare(hostPanel.tabButtonsInView().length, 1)
        compare(hostPanel.tabButtonsInView()[0], findByName(list.itemAtIndex(2), "editMessage"))
        hostPanel.acceptPage({ Next: "4:0", Blocks: [question(4, 2, "new", { Edits: 2 })] }, false)
        flush()
        compare(findVisibleByName(hostPanel, "editedMark").length, 1)
        compare(findVisibleByName(list.itemAtIndex(2), "editedMark").length, 1)
        hostPanel.acceptPage({ Next: "5:0", Blocks: [question(6, 3, "later", { Edits: 4 })] }, false)
        flush()
        compare(findVisibleByName(list.itemAtIndex(3), "editedMark").length, 0)
        compare(hostPanel.tabButtonsInView().length, 1)
    }

    function test_edit_first_of_two_messages_marks_only_first() {
        setupPanel(600, 472, false)
        hostPanel.canEdit = true
        const list = findByName(hostPanel, "transcript")
        hostPanel.acceptPage({ Next: "4:0", Blocks: [
            question(2, 1, "Câu đầu"),
            { Role: "assistant", ID: 3, Conversation: 1, Kind: "text", Message: 3, Text: "Đáp đầu", Status: "done" },
            question(4, 1, "Câu hai"),
            { Role: "assistant", ID: 5, Conversation: 1, Kind: "text", Message: 5, Text: "Đáp hai", Status: "done" }
        ] }, true)
        flush()
        hostPanel.acceptPage({ Next: "5:0", Blocks: [question(6, 1, "Câu đầu đã sửa", { Edits: 2 })] }, false)
        flush()
        compare(findVisibleByName(hostPanel, "editedMark").length, 1)
        compare(findVisibleByName(list.itemAtIndex(0), "editedMark").length, 1, "first message must carry editedMark")
        compare(findVisibleByName(list.itemAtIndex(2), "editedMark").length, 0, "second message must not carry editedMark")
        compare(findVisibleByName(list.itemAtIndex(4), "editedMark").length, 0, "replacement message must not carry editedMark")
    }

    function test_drawing_data() {
        const rows = []
        for (const w of [366, 600])
            for (const dark of [false, true])
                for (const words of [1, 14])
                    rows.push({tag: [w, dark, words].join("-"), w, dark, words})
        return rows
    }

    function test_drawing(d) {
        setupPanel(d.w, d.w === 366 ? 350 : 472, d.dark)
        hostPanel.canEdit = true
        hostPanel.acceptPage({ Next: "1:0", Blocks: [question(2, 1, "Tokyo ".repeat(d.words), {Edited: true})] }, true)
        flush()
        const bubble = findByName(hostPanel, "userBubble")
        const box = item => item.mapToItem(hostPanel, 0, 0, item.width, item.height)
        mouseMove(bubble, 8, 8)
        const btn = findByName(hostPanel, "editMessage")
        verify(btn && btn.visible)
        compare(btn.width, 28)
        compare(btn.height, 28)
        compare(glyphIn(btn).name, "pencil")
        compare(box(btn).x + 32, box(bubble).x)
        verify(Math.abs(box(btn).y + 14 - box(bubble).y - bubble.height / 2) <= 0.5)
        const mark = findByName(hostPanel, "editedMark")
        verify(mark && mark.visible)
        compare(mark.text, "Đã sửa")
        compare(mark.font.pixelSize, 12)
        compare(mark.color, theme.secondary)
        compare(box(mark).x + mark.width, box(bubble).x + bubble.width)
        compare(box(mark).y, box(bubble).y + bubble.height + 4)
        mouseMove(btn, 14, 14)
        const tip = findByName(hostPanel, "answerTip")
        tryCompare(tip, "visible", true)
        compare(hostPanel.tipText, "Sửa tin")
        compare(tip.x, Math.max(0, box(btn).x + btn.width - tip.width))
        compare(tip.y, box(btn).y + btn.height + 4)
        compare(tip.color, theme.raised)
        compare(tip.border.color, theme.outline)
        compare(findByName(tip, "answerTipText").color, theme.text)
    }

    function test_answer_row_matches_drawing_data() {
        const rows = []
        for (const of of ["answer-copied", "answer-useful", "answer-not-useful", "stopped", "conversation"]) {
            for (const mode of ["light", "dark"]) {
                for (const [w, h] of [[366, 350], [600, 472]]) {
                    rows.push({
                        tag: of + "-" + mode + "-" + w,
                        of: of,
                        mode: mode,
                        dark: mode === "dark",
                        w: w,
                        h: h
                    })
                }
            }
        }
        return rows
    }

    function test_answer_row_matches_drawing(d) {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        const state = d.tag
        const drawn = Drawing.states[state]
        const tokens = Drawing.tokens[d.mode]
        setupPanel(d.w, d.h, d.dark)

        // Probe AiAnswerActions type directly so missing component fails clearly on RED.
        const probe = createTemporaryObject(actionsComponent, drawnPanel, { theme: theme })
        verify(probe !== null, "AiAnswerActions must be instantiable")
        probe.destroy()

        const now = new Date()
        // Pin "today" so drawing times match regardless of the clock or UTC timezone.
        const fakeToday = new Date(now.getFullYear(), 11, 24, 15, 0, 0, 0)
        const dec21SameYear = new Date(fakeToday.getFullYear(), 11, 21, 14, 32, 0, 0).getTime()
        const endedToday1431 = new Date(fakeToday.getFullYear(), 11, 24, 14, 31, 0, 0).getTime()
        const endedToday1432 = new Date(fakeToday.getFullYear(), 11, 24, 14, 32, 0, 0).getTime()
        hostPanel.nowFn = function() { return fakeToday }
        hostPanel.visible = false
        hostPanel.visible = true

        if (d.of === "conversation") {
            const blocks = [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question0.text, Language: "" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.reply0.text, Language: "",
                  Message: 2, Ended: endedToday1431, Millis: 3000, Status: "done", Rating: "" },
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question1.text, Language: "" }
            ]
            if (d.w >= 520)
                blocks.push({ ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.lead.text, Language: "" })
            blocks.push(
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "Dùng <b>set</b> để bỏ các tên trùng nhau.", Language: "" },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "list", Text: "Dùng <b>sorted</b> để xếp tên theo thứ tự.", Language: "" },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "code", Text: drawn.codeText.text, Language: drawn.codeLang.text,
                  Message: d.w >= 520 ? 0 : 4, Ended: d.w >= 520 ? 0 : endedToday1432, Millis: d.w >= 520 ? 0 : 8000,
                  Status: d.w >= 520 ? "" : "done", Rating: "" }
            )
            if (d.w >= 520)
                blocks.push({ ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.tail.text, Language: "",
                              Message: 4, Ended: endedToday1432, Millis: 8000, Status: "done", Rating: "" })
            hostPanel.acceptPage({ State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
            waitForPolish(drawnPanel)
            wait(40)
            hostPanel.scrollToLatest()
            waitForPolish(drawnPanel)
            wait(20)
            const rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
                .sort((a, b) => a.mapToItem(drawnPanel, 0, 0).y - b.mapToItem(drawnPanel, 0, 0).y)
            verify(rows.length >= 1, state + " expected answerActions")
            const lastRow = rows[rows.length - 1]
            drawing.matches(lastRow, state, "actions1")
            checkButton(findByName(lastRow, "answerCopy"), state, "copy1", "copy", tokens.secondary)
            checkButton(findByName(lastRow, "answerUseful"), state, "useful1", "thumbUp", tokens.secondary)
            checkButton(findByName(lastRow, "answerNotUseful"), state, "notUseful1", "thumbDown", tokens.secondary)
            drawing.matches(findByName(lastRow, "answerTime"), state, "time1")
            if (d.w >= 520 && rows.length >= 2) {
                const firstRow = rows[0]
                drawing.matches(firstRow, state, "actions0")
                checkButton(findByName(firstRow, "answerCopy"), state, "copy0", "copy", tokens.secondary)
                checkButton(findByName(firstRow, "answerUseful"), state, "useful0", "thumbUp", tokens.secondary)
                checkButton(findByName(firstRow, "answerNotUseful"), state, "notUseful0", "thumbDown", tokens.secondary)
                drawing.matches(findByName(firstRow, "answerTime"), state, "time0")
            }
            return
        }

        const isStopped = d.of === "stopped"
        const rating = d.of === "answer-useful" ? "up" : (d.of === "answer-not-useful" ? "down" : "")
        const ended = d.of === "answer-not-useful" ? dec21SameYear : endedToday1432
        const blocks = [
            { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: drawn.question0.text, Language: "" },
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: drawn.reply0.text, Language: "",
              Message: 2, Ended: ended, Millis: 8000, Status: isStopped ? "stopped" : "done", Rating: rating }
        ]
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: blocks }, true)
        waitForPolish(drawnPanel)
        wait(40)

        const row = findByName(hostPanel, "answerActions")
        verify(row !== null, state + " missing answerActions")
        const copyBtn = findByName(row, "answerCopy")
        const usefulBtn = findByName(row, "answerUseful")
        const notUsefulBtn = findByName(row, "answerNotUseful")
        const timeTxt = findByName(row, "answerTime")

        if (d.of === "answer-copied") {
            mouseClick(copyBtn)
            hostPanel.copyDone(2, true)
            waitForPolish(drawnPanel)
        } else if (d.of === "answer-useful") {
            const p = usefulBtn.mapToItem(drawnPanel, usefulBtn.width / 2, usefulBtn.height / 2)
            mouseMove(drawnPanel, p.x, p.y)
            waitForPolish(drawnPanel)
            tryCompare(usefulBtn, "hovered", true, 300)
        }

        drawing.matches(row, state, "actions0")
        checkButton(copyBtn, state, "copy0",
                    d.of === "answer-copied" ? "check" : "copy",
                    d.of === "answer-copied" ? tokens.success : tokens.secondary)
        checkButton(usefulBtn, state, "useful0",
                    d.of === "answer-useful" ? "thumbUpFilled" : "thumbUp",
                    d.of === "answer-useful" ? tokens.accent : tokens.secondary)
        checkButton(notUsefulBtn, state, "notUseful0",
                    d.of === "answer-not-useful" ? "thumbDownFilled" : "thumbDown",
                    d.of === "answer-not-useful" ? tokens.accent : tokens.secondary)
        drawing.matches(timeTxt, state, "time0")

        if (d.of === "answer-useful") {
            const tip = findByName(hostPanel, "answerTip")
            verify(tip !== null)
            tryCompare(tip, "visible", true, 600, state + " tip must be visible")
            drawing.matches(tip, state, "tip")
        }
        if (isStopped)
            drawing.matches(findByName(hostPanel, "assistantStatus"), state, "status")
    }

    function test_no_row_while_answering_or_after_failure() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        setupPanel(366, 350, false)
        const now = todayAt(14, 32)

        // Streaming preview and unfinished assistant block.
        hostPanel.acceptPage({
            State: "streaming", Next: "2:5", More: false, Delta: "Đang ",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi?" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một phần" }
            ]
        }, true)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 0, "no row while streaming")

        // Unstored finished block (Message absent / 0).
        hostPanel.acceptPage({
            State: "ready", Next: "3:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi?" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một phần" },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Không lưu", Status: "done" }
            ]
        }, true)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 0, "no row when Message is 0")

        // Answer without text (notice) with full metadata, error block with full metadata, empty assistant block.
        hostPanel.acceptPage({
            State: "ready", Next: "4:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi?" },
                { ID: 2, Conversation: 1, Role: "notice", Kind: "info", Text: "Đã dừng.",
                  Message: 10, Ended: now, Millis: 2000, Status: "stopped", Rating: "" },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "error", Text: "Lỗi.",
                  Message: 11, Ended: now, Millis: 2000, Status: "interrupted", Rating: "" },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "",
                  Message: 12, Ended: now, Millis: 2000, Status: "done", Rating: "" }
            ]
        }, true)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 0, "no row for notice, error or empty answer")

        // Interrupted answer with text DOES get a row and header "Lượt bị ngắt."
        hostPanel.acceptPage({
            State: "ready", Next: "2:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi?" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phần bị ngắt",
                  Message: 13, Ended: now, Millis: 4000, Status: "interrupted", Rating: "" }
            ]
        }, true)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 1, "interrupted answer with text has row")
        const statusTxt = findByName(hostPanel, "assistantStatus")
        verify(statusTxt !== null && statusTxt.visible)
        compare(statusTxt.text, "Lượt bị ngắt.")
    }

    function test_time_formats_data() {
        const now = new Date()
        const y = now.getFullYear()
        return [
            { tag: "today_8s", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 8000, text: "14:32 · 8 giây" },
            { tag: "dec21_8s", ended: new Date(y, 11, 21, 14, 32, 0, 0).getTime(), ms: 8000, text: "21/12 · 8 giây" },
            { tag: "today_400ms", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 400, text: "14:32 · 1 giây" },
            { tag: "today_72s", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 72000, text: "14:32 · 1 phút 12 giây" },
            { tag: "dec21_2025_8s", ended: new Date(2025, 11, 21, 14, 32, 0, 0).getTime(), ms: 8000, text: "21/12/2025 · 8 giây" },
            { tag: "today_59_6s", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 59600, text: "14:32 · 1 phút" },
            { tag: "today_60s", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 60000, text: "14:32 · 1 phút" },
            { tag: "today_3min", ended: new Date(y, 11, 24, 14, 32, 0, 0).getTime(), ms: 180000, text: "14:32 · 3 phút" }
        ]
    }

    function test_time_formats(d) {
        // Use 2026 as "today" so dec21of2025 is always a prior year regardless of host clock.
        const today = "2026-11-24"
        const ended = d.tag === "dec21_2025_8s" ? d.ended : new Date(2026, new Date(d.ended).getMonth(), new Date(d.ended).getDate(), 14, 32, 0, 0).getTime()
        const item = createTemporaryObject(actionsComponent, drawnPanel, {
            theme: theme,
            ended: ended,
            millis: d.ms,
            todayKey: today
        })
        verify(item !== null)
        compare(findByName(item, "answerTime").text, d.text)

        // Verify local 24-hour clock padding at midnight/morning.
        item.ended = new Date(2026, 11, 24, 9, 5, 0, 0).getTime()
        compare(findByName(item, "answerTime").text.slice(0, 5), "09:05")
    }

    function test_today_refreshes_on_show_and_new_block_without_timer() {
        const win = createTemporaryObject(popupWinComponent, null)
        verify(win !== null)
        const wp = win.panel
        const day1 = new Date(2026, 11, 24, 23, 59, 0, 0)
        const day2 = new Date(2026, 11, 25, 0, 1, 0, 0)
        const day3 = new Date(2027, 0, 1, 0, 5, 0, 0)
        const day4 = new Date(2028, 0, 2, 0, 10, 0, 0)
        const endedDay1 = new Date(2026, 11, 24, 14, 32, 0, 0).getTime()
        let fakeNow = day1

        wp.nowFn = function() { return fakeNow }
        wp.visible = false
        wp.visible = true
        wp.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Chào",
                       Message: 1, Ended: endedDay1, Millis: 8000, Status: "done", Rating: "" }]
        }, true)
        waitForPolish(win.contentItem)
        wait(40)
        compare(findByName(wp, "answerTime").text, "14:32 · 8 giây")

        // Panel has only tailLayout, answerCopiedTimer and the tip delay (no timer for "today").
        const timers = findTimers(wp)
        compare(timers.length, 3, "Expected only tailLayout, answerCopiedTimer and tipRest")

        // Mutate plain JS clock without reassigning nowFn: stays stale until shown again.
        fakeNow = day2
        waitForPolish(win.contentItem)
        wait(20)
        compare(findByName(wp, "answerTime").text, "14:32 · 8 giây", "todayKey must stay stale until show or block arrival")

        // Hide & show panel -> today recomputed.
        wp.visible = false
        wp.visible = true
        waitForPolish(win.contentItem)
        wait(20)
        compare(findByName(wp, "answerTime").text, "24/12 · 8 giây")

        // Cross into day 3 via Window.visible (wp.visible stays true).
        fakeNow = day3
        waitForPolish(win.contentItem)
        wait(20)
        compare(findByName(wp, "answerTime").text, "24/12 · 8 giây", "todayKey must stay stale until window shows again")
        win.visible = false
        compare(wp.visible, true)
        compare(wp.isShown, false)
        win.visible = true
        tryCompare(wp, "isShown", true, 500)
        waitForPolish(win.contentItem)
        wait(20)
        compare(findByName(wp, "answerTime").text, "24/12/2026 · 8 giây")

        // Cross into day 4, stays stale until new block arrives.
        fakeNow = day4
        waitForPolish(win.contentItem)
        wait(20)
        compare(findByName(wp, "answerTime").text, "24/12/2026 · 8 giây")
        wp.acceptPage({
            State: "ready", Next: "2:0", More: false, Delta: "",
            Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Mới",
                  Message: 2, Ended: day4.getTime(), Millis: 2000, Status: "done", Rating: "" }
            ]
        }, false)
        waitForPolish(win.contentItem)
        wait(40)
        const times = findAll(wp, n => n.objectName === "answerTime", [], [])
            .sort((a, b) => a.mapToItem(win.contentItem, 0, 0).y - b.mapToItem(win.contentItem, 0, 0).y)
        compare(times[0].text, "24/12/2026 · 8 giây")
        compare(times[1].text, "00:10 · 2 giây")
    }

    function test_rating_waits_for_rate_done_and_refused_reverts() {
        setupPanel(366, 350, false)
        const requests = []
        const onRate = function(msg, val) { requests.push({ msg: msg, val: val }) }
        hostPanel.rateRequested.connect(onRate)
        try {
            hostPanel.acceptPage({
                State: "ready", Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời",
                           Message: 5, Ended: todayAt(14, 32), Millis: 5000, Status: "done", Rating: "" }]
            }, true)
            flush()

            const row = findByName(hostPanel, "answerActions")
            const up = findByName(row, "answerUseful")
            const down = findByName(row, "answerNotUseful")
            compare(up.Accessible.name, "Hữu ích")
            compare(down.Accessible.name, "Chưa hữu ích")
            compare(up.Accessible.checked, false)
            compare(down.Accessible.checked, false)
            compare(row.Accessible.name, "Thao tác với câu trả lời")

            mouseClick(up)
            compare(requests.length, 1)
            compare(requests[0].msg, 5)
            compare(requests[0].val, "up")
            // Still unrated while waiting for broker confirmation.
            compare(glyphIn(up).name, "thumbUp")
            compare(up.Accessible.checked, false)

            // Second click while waiting is ignored.
            mouseClick(down)
            compare(requests.length, 1)

            // Accepted -> shows "up".
            hostPanel.rateDone(5, true, "up")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUpFilled")
            compare(up.Accessible.checked, true)
            compare(down.Accessible.checked, false)

            // Switch to "down", then refused -> stays/reverts to "up".
            mouseClick(down)
            compare(requests.length, 2)
            compare(requests[1].val, "down")
            compare(glyphIn(up).name, "thumbUpFilled")
            compare(glyphIn(down).name, "thumbDown")
            hostPanel.rateDone(5, false, "up")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUpFilled")
            compare(glyphIn(down).name, "thumbDown")
            compare(up.Accessible.checked, true)
            compare(down.Accessible.checked, false)

            // Toggle off -> emits "".
            mouseClick(up)
            compare(requests.length, 3)
            compare(requests[2].val, "")
            hostPanel.rateDone(5, true, "")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUp")
            compare(up.Accessible.checked, false)
        } finally {
            hostPanel.rateRequested.disconnect(onRate)
        }
    }

    function test_copy_mark_lasts_2s_moves_and_stops_on_clear_or_hide() {
        setupPanel(366, 350, false)
        const requests = []
        const onCopy = function(msg) { requests.push(msg) }
        hostPanel.copyRequested.connect(onCopy)
        try {
            hostPanel.acceptPage({
                State: "ready", Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một",
                      Message: 1, Ended: todayAt(14, 31), Millis: 2000, Status: "done", Rating: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Hai",
                      Message: 2, Ended: todayAt(14, 32), Millis: 3000, Status: "done", Rating: "" }
                ]
            }, true)
            flush()

            const rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
                .sort((a, b) => a.mapToItem(drawnPanel, 0, 0).y - b.mapToItem(drawnPanel, 0, 0).y)
            const copy1 = findByName(rows[0], "answerCopy")
            const copy2 = findByName(rows[1], "answerCopy")
            const copiedTimer = findByName(hostPanel, "answerCopiedTimer")
            verify(copiedTimer !== null, "Expected single answerCopiedTimer on panel")
            compare(copiedTimer.interval, 2000)
            compare(copiedTimer.running, false)

            // Failed copy shows no check mark and starts no timer.
            mouseClick(copy1)
            compare(requests.length, 1)
            compare(requests[0], 1)
            compare(glyphIn(copy1).name, "copy")
            hostPanel.copyDone(1, false)
            waitForPolish(drawnPanel)
            compare(glyphIn(copy1).name, "copy")
            compare(copy1.Accessible.name, "Sao chép")
            compare(copiedTimer.running, false)

            // Accepted copy shows check mark on answer 1.
            mouseClick(copy1)
            hostPanel.copyDone(1, true)
            waitForPolish(drawnPanel)
            compare(glyphIn(copy1).name, "check")
            compare(copy1.Accessible.name, "Đã sao chép câu trả lời")
            compare(glyphIn(copy2).name, "copy")
            compare(copiedTimer.running, true)

            // Copying answer 2 moves the mark.
            mouseClick(copy2)
            hostPanel.copyDone(2, true)
            waitForPolish(drawnPanel)
            compare(glyphIn(copy1).name, "copy")
            compare(copy1.Accessible.name, "Sao chép")
            compare(glyphIn(copy2).name, "check")
            compare(copy2.Accessible.name, "Đã sao chép câu trả lời")
            compare(copiedTimer.running, true)

            // Wait for 2 s expiry.
            tryCompare(copiedTimer, "running", false, 2800)
            compare(glyphIn(copy2).name, "copy")
            compare(copy2.Accessible.name, "Sao chép")

            // Hide stops timer and clears mark.
            mouseClick(copy1)
            hostPanel.copyDone(1, true)
            compare(copiedTimer.running, true)
            hostPanel.visible = false
            compare(copiedTimer.running, false)
            compare(hostPanel.copiedMessage, -1)
            hostPanel.visible = true
            waitForPolish(drawnPanel)
            compare(glyphIn(copy1).name, "copy")

            // clearAll during mark stops timer and clears mark.
            hostPanel.acceptPage({
                State: "ready", Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Ba",
                           Message: 9, Ended: todayAt(14, 33), Millis: 2000, Status: "done", Rating: "" }]
            }, true)
            flush()
            mouseClick(findByName(hostPanel, "answerCopy"))
            hostPanel.copyDone(9, true)
            compare(copiedTimer.running, true)
            hostPanel.clearAll()
            compare(copiedTimer.running, false)
            compare(hostPanel.copiedMessage, -1)
        } finally {
            hostPanel.copyRequested.disconnect(onCopy)
        }
    }

    function test_row_appears_in_later_page_than_first_block() {
        setupPanel(366, 350, false)
        // Page 1: prose block of interrupted answer (no Message/Status yet).
        hostPanel.acceptPage({
            State: "streaming", Next: "2:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Viết mã" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đây là mã:" }
            ]
        }, true)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 0)
        compare(findByName(hostPanel, "assistantStatus").visible, false)

        // Page 2: code block completes the same answer with interrupted status.
        hostPanel.acceptPage({
            State: "ready", Next: "3:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Viết mã" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đây là mã:" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "x = 1", Language: "python",
                  Message: 7, Ended: todayAt(14, 32), Millis: 5000, Status: "interrupted", Rating: "" }
            ]
        }, false)
        flush()
        compare(findVisibleByName(hostPanel, "answerActions").length, 1)
        compare(findByName(hostPanel, "assistantStatus").text, "Lượt bị ngắt.")
        const codeBox = findByName(hostPanel, "codeBlock")
        const row = findByName(hostPanel, "answerActions")
        verify(row.mapToItem(drawnPanel, 0, 0).y > codeBox.mapToItem(drawnPanel, 0, 0).y + codeBox.height,
               "Action row must sit below codeBlock")
    }

    function test_focus_order_keys_tooltips_and_bring_into_view() {
        setupPanel(366, 350, false)
        const copied = []
        const rated = []
        const onCopy = function(m) { copied.push(m) }
        const onRate = function(m, v) { rated.push({ m: m, v: v }) }
        hostPanel.copyRequested.connect(onCopy)
        hostPanel.rateRequested.connect(onRate)
        try {
            hostPanel.acceptPage({
                State: "ready", Next: "2:0", More: false, Delta: "",
                Blocks: [
                    { ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Một",
                      Message: 1, Ended: todayAt(14, 31), Millis: 2000, Status: "done", Rating: "" },
                    { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Hai",
                      Message: 2, Ended: todayAt(14, 32), Millis: 3000, Status: "done", Rating: "" }
                ]
            }, true)
            flush()

            const rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
                .sort((a, b) => a.mapToItem(drawnPanel, 0, 0).y - b.mapToItem(drawnPanel, 0, 0).y)
            compare(rows.length, 2)
            const order = [
                findByName(rows[0], "answerCopy"),
                findByName(rows[0], "answerUseful"),
                findByName(rows[0], "answerNotUseful"),
                findByName(rows[1], "answerCopy"),
                findByName(rows[1], "answerUseful"),
                findByName(rows[1], "answerNotUseful")
            ]

            order[0].forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(drawnPanel)
            // Focus ring visible, tooltip visible with "Sao chép".
            compare(order[0].background.border.width, theme.focus)
            compare(String(order[0].background.border.color), String(theme.accent))
            const tip = findByName(hostPanel, "answerTip")
            verify(tip.visible)
            compare(findByName(hostPanel, "answerTipText").text, "Sao chép")

            // Tab traverses copy, up, down of answer 1 then answer 2 in reading order.
            for (let i = 1; i < order.length; ++i) {
                keyClick(Qt.Key_Tab)
                waitForPolish(drawnPanel)
                verify(order[i].activeFocus, "Tab step " + i + " must focus " + order[i].objectName)
                verify(order[i].visualFocus, "Tab step " + i + " must show visualFocus")
            }
            // Only one tooltip at a time.
            compare(findVisibleByName(hostPanel, "answerTip").length, 1)
            compare(findByName(hostPanel, "answerTipText").text, "Chưa hữu ích · chỉ lưu trong Island")

            // Hovering another button moves the single tooltip to it.
            const p = order[1].mapToItem(drawnPanel, order[1].width / 2, order[1].height / 2)
            mouseMove(drawnPanel, p.x, p.y)
            waitForPolish(drawnPanel)
            tryCompare(findByName(hostPanel, "answerTipText"), "text", "Hữu ích · chỉ lưu trong Island", 600)
            tryVerify(() => findVisibleByName(hostPanel, "answerTip").length === 1, 600)

            // Enter and Space activate copy and rating.
            order[0].forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(copied.length, 1)
            compare(copied[0], 1)
            order[3].forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            compare(copied.length, 2)
            compare(copied[1], 2)
            order[1].forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Return)
            compare(rated.length, 1)
            compare(rated[0].v, "up")
            hostPanel.rateDone(1, true, "up")
            order[2].forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Space)
            compare(rated.length, 2)
            compare(rated[1].m, 1)
            compare(rated[1].v, "down")

            // Tooltip flips above when the row is at the bottom of the panel.
            hostPanel.acceptPage({
                State: "ready", Next: "8:0", More: false, Delta: "",
                Blocks: [
                    { ID: 3, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dòng 3\nDòng 3b\nDòng 3c" },
                    { ID: 4, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dòng 4\nDòng 4b\nDòng 4c" },
                    { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dòng 5" },
                    { ID: 6, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dòng 6" },
                    { ID: 7, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dòng 7" },
                    { ID: 8, Conversation: 1, Role: "assistant", Kind: "text", Text: "Cuối",
                      Message: 8, Ended: todayAt(14, 40), Millis: 1000, Status: "done", Rating: "" }
                ]
            }, false)
            flush()
            hostPanel.scrollToLatest()
            flush()
            const bottomRows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
                .sort((a, b) => a.mapToItem(drawnPanel, 0, 0).y - b.mapToItem(drawnPanel, 0, 0).y)
            const lastCopy = findByName(bottomRows[bottomRows.length - 1], "answerCopy")
            lastCopy.forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(drawnPanel)
            verify(tip.visible)
            verify(tip.mapToItem(hostPanel, 0, 0).y + tip.height <= lastCopy.mapToItem(hostPanel, 0, 0).y,
                   "Tooltip must flip above when below does not fit panel")

            // Bring into view when a row above the viewport receives focus.
            const list = findByName(hostPanel, "transcript")
            const firstRow = bottomRows[0]
            verify(firstRow.mapToItem(list, 0, 0).y < 0,
                   "Expected firstRow above viewport before focus test, got y=" + firstRow.mapToItem(list, 0, 0).y)
            const topCopy = findByName(firstRow, "answerCopy")
            topCopy.forceActiveFocus(Qt.TabFocusReason)
            waitForPolish(drawnPanel)
            const rect = firstRow.mapToItem(list, 0, 0, firstRow.width, firstRow.height)
            verify(rect.y >= -0.5 && rect.y + rect.height <= list.height + 0.5,
                   "Focused answer row must be brought into view: " + rect.y + ".." + (rect.y + rect.height))
        } finally {
            hostPanel.copyRequested.disconnect(onCopy)
            hostPanel.rateRequested.disconnect(onRate)
        }
    }

    function test_hundred_answers_create_only_visible_rows() {
        setupPanel(366, 350, false)
        const blocks = []
        for (let i = 1; i <= 100; ++i) {
            blocks.push({ ID: i * 2 - 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + i })
            blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đầu " + i })
            blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Cuối " + i,
                          Message: i * 2, Ended: todayAt(14, 32), Millis: 2000, Status: "done", Rating: "" })
        }
        hostPanel.acceptPage({ State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
        waitForPolish(drawnPanel)
        wait(40)
        const rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
        verify(rows.length > 0 && rows.length <= 6, "Expected only in-view answer rows for 100 answers, got " + rows.length)
        const loaders = findAll(hostPanel, n => n.objectName === "answerActionsLoader", [], [])
        const activeLoaders = loaders.filter(l => l.active)
        compare(activeLoaders.length, rows.length)
        verify(loaders.length > activeLoaders.length, "Non-last blocks must keep Loader inactive")
    }

    function test_late_and_unrequested_replies_ignored() {
        setupPanel(366, 350, false)
        const rateReqs = []
        const copyReqs = []
        const onRate = function(m, v) { rateReqs.push({ m: m, v: v }) }
        const onCopy = function(m) { copyReqs.push(m) }
        hostPanel.rateRequested.connect(onRate)
        hostPanel.copyRequested.connect(onCopy)
        try {
            hostPanel.acceptPage({
                State: "ready", Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Cũ",
                           Message: 1, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "up" }]
            }, true)
            flush()
            const copiedTimer = findByName(hostPanel, "answerCopiedTimer")
            const row = findByName(hostPanel, "answerActions")
            const copyBtn = findByName(row, "answerCopy")
            const up = findByName(row, "answerUseful")
            const down = findByName(row, "answerNotUseful")

            // Unrequested copyDone and rateDone must do nothing.
            hostPanel.copyDone(1, true)
            waitForPolish(drawnPanel)
            compare(hostPanel.copiedMessage, -1, "unrequested copyDone must not set copiedMessage")
            compare(copiedTimer.running, false, "unrequested copyDone must not start timer")
            compare(glyphIn(copyBtn).name, "copy")

            hostPanel.rateDone(1, true, "down")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUpFilled", "unrequested rateDone must not change rating")
            compare(glyphIn(down).name, "thumbDown")

            // Refused rateDone must not apply the refused value or clear an existing rating.
            mouseClick(down)
            compare(rateReqs.length, 1)
            hostPanel.rateDone(1, false, "down")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUpFilled", "refused rateDone(false, 'down') must keep 'up'")
            compare(glyphIn(down).name, "thumbDown")

            mouseClick(down)
            compare(rateReqs.length, 2, "pending must be cleared after refusal")
            hostPanel.rateDone(1, false, "")
            waitForPolish(drawnPanel)
            compare(glyphIn(up).name, "thumbUpFilled", "refused rateDone(false, '') must not wipe 'up'")
            compare(glyphIn(down).name, "thumbDown")

            // Start copy and rate requests, switch chat (clearAll), load chat with same message ID 1.
            mouseClick(copyBtn)
            compare(copyReqs.length, 1)
            mouseClick(down)
            compare(rateReqs.length, 3)

            hostPanel.clearAll()
            hostPanel.acceptPage({
                State: "ready", Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: 1, Conversation: 2, Role: "assistant", Kind: "text", Text: "Mới",
                           Message: 1, Ended: todayAt(14, 31), Millis: 3000, Status: "done", Rating: "" }]
            }, false)
            flush()
            const newRow = findByName(hostPanel, "answerActions")
            const newCopy = findByName(newRow, "answerCopy")
            const newUp = findByName(newRow, "answerUseful")
            const newDown = findByName(newRow, "answerNotUseful")

            // Late replies from the old conversation must be dropped.
            hostPanel.copyDone(1, true)
            hostPanel.rateDone(1, true, "down")
            waitForPolish(drawnPanel)
            compare(hostPanel.copiedMessage, -1, "late copyDone after clearAll must be dropped")
            compare(copiedTimer.running, false)
            compare(glyphIn(newCopy).name, "copy")
            compare(glyphIn(newUp).name, "thumbUp")
            compare(glyphIn(newDown).name, "thumbDown", "late rateDone after clearAll must be dropped")
        } finally {
            hostPanel.rateRequested.disconnect(onRate)
            hostPanel.copyRequested.disconnect(onCopy)
        }
    }

    function test_window_hidden_stops_copy_clears_tip_and_refreshes_today() {
        const win = createTemporaryObject(popupWinComponent, null)
        verify(win !== null)
        const wp = win.panel
        const day1 = new Date(2026, 11, 24, 23, 59, 0, 0)
        const day2 = new Date(2026, 11, 25, 0, 1, 0, 0)
        let fakeNow = day1
        wp.nowFn = function() { return fakeNow }
        wp.visible = false
        wp.visible = true
        wp.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Chào",
                       Message: 4, Ended: new Date(2026, 11, 24, 14, 32, 0, 0).getTime(), Millis: 5000, Status: "done", Rating: "" }]
        }, true)
        waitForPolish(win.contentItem)
        wait(40)

        const copyBtn = findByName(wp, "answerCopy")
        const copiedTimer = findByName(wp, "answerCopiedTimer")
        const tip = findByName(wp, "answerTip")
        verify(copyBtn !== null && copiedTimer !== null && tip !== null)

        // Open tooltip via keyboard focus and start copy check mark.
        copyBtn.forceActiveFocus(Qt.TabFocusReason)
        waitForPolish(win.contentItem)
        verify(tip.visible, "tip must be visible while window is shown")
        mouseClick(copyBtn)
        wp.copyDone(4, true)
        compare(copiedTimer.running, true)
        compare(wp.copiedMessage, 4)

        // Collapsing Window.window (wp.visible stays true) stops timer, clears mark and tip.
        fakeNow = day2
        win.visible = false
        compare(wp.visible, true)
        compare(wp.isShown, false)
        compare(copiedTimer.running, false, "answerCopiedTimer must stop when Window.window hides")
        compare(wp.copiedMessage, -1, "copiedMessage must clear when Window.window hides")
        compare(tip.visible, false, "answerTip must close when Window.window hides")

        // Late copyDone while window is hidden must not start timer or set mark.
        mouseClick(copyBtn)
        wp.copyDone(4, true)
        compare(copiedTimer.running, false, "late copyDone while window hidden must not start timer")
        compare(wp.copiedMessage, -1, "late copyDone while window hidden must not set copiedMessage")

        // Reopening window keeps tip closed and refreshes todayKey.
        win.visible = true
        tryCompare(wp, "isShown", true, 500)
        waitForPolish(win.contentItem)
        wait(20)
        compare(tip.visible, false, "answerTip must stay closed after reopening window")
        compare(findByName(wp, "answerTime").text, "24/12 · 5 giây", "reopening after midnight must refresh todayKey")
    }

    function test_tab_order_in_view_ruling_ppp() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        verify(host !== null)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        const blocks = []
        for (let i = 1; i <= 8; ++i) {
            blocks.push({ ID: i * 2 - 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + i })
            blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời " + i + "\nDòng hai của " + i })
            if (i === 2 || i === 5) {
                blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "print(" + i + ")", Language: "python",
                              Message: i * 2, Ended: todayAt(14, 30 + i), Millis: 2000, Status: "done", Rating: "" })
            } else {
                blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Xong " + i,
                              Message: i * 2, Ended: todayAt(14, 30 + i), Millis: 2000, Status: "done", Rating: "" })
            }
        }
        tp.acceptPage({ State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
        waitForPolish(host)
        wait(40)

        function expectedInView() {
            const items = []
            const copyCodes = findAll(tp, n => (n.objectName === "copyCode" || n.objectName === "copyDiff") && n.visible, [], [])
            for (let i = 0; i < copyCodes.length; ++i) {
                const r = copyCodes[i].mapToItem(list, 0, 0, copyCodes[i].width, copyCodes[i].height)
                if (r.y + r.height > 0 && r.y < list.height)
                    items.push({ item: copyCodes[i], y: copyCodes[i].mapToItem(list, 0, 0).y })
            }
            const actionRows = findAll(tp, n => n.objectName === "answerActions" && n.visible, [], [])
            for (let i = 0; i < actionRows.length; ++i) {
                const btns = [
                    findByName(actionRows[i], "answerCopy"),
                    findByName(actionRows[i], "answerUseful"),
                    findByName(actionRows[i], "answerNotUseful")
                ]
                for (let j = 0; j < btns.length; ++j) {
                    const b = btns[j]
                    const r = b.mapToItem(list, 0, 0, b.width, b.height)
                    if (r.y + r.height > 0 && r.y < list.height)
                        items.push({ item: b, y: r.y, order: j })
                }
            }
            items.sort((a, b) => Math.abs(a.y - b.y) > 0.5 ? a.y - b.y : (a.order || 0) - (b.order || 0))
            return items.map(e => e.item)
        }

        function verifyFocus(actual, wanted, msg) {
            const label = it => {
                if (!it)
                    return "null"
                const m = it.parent && it.parent.message !== undefined ? ("#" + it.parent.message) : ""
                return (it.objectName || it.toString()) + m
            }
            verify(actual === wanted, msg + " (got " + label(actual) + ", expected " + label(wanted) + ")")
        }

        function verifyRoundTrip(label) {
            const expected = expectedInView()
            verify(expected.length >= 3, label + ": expected at least 3 in-view buttons")
            // Forward Tab: prevBtn -> transcriptFocus -> expected buttons in order -> nextBtn (composer).
            host.prevBtn.forceActiveFocus(Qt.TabFocusReason)
            keyClick(Qt.Key_Tab)
            verifyFocus(Window.window.activeFocusItem, findByName(tp, "transcriptFocus"), label + ": Tab into transcriptFocus")
            for (let i = 0; i < expected.length; ++i) {
                keyClick(Qt.Key_Tab)
                waitForPolish(host)
                verifyFocus(Window.window.activeFocusItem, expected[i],
                            label + ": forward Tab step " + i)
            }
            keyClick(Qt.Key_Tab)
            waitForPolish(host)
            verifyFocus(Window.window.activeFocusItem, host.nextBtn, label + ": Tab after last in-view button must reach composer")

            // Reverse Shift+Tab (Key_Backtab): composer -> last button in view -> ... -> first -> transcriptFocus -> prevBtn.
            for (let i = expected.length - 1; i >= 0; --i) {
                keyClick(Qt.Key_Backtab)
                waitForPolish(host)
                verifyFocus(Window.window.activeFocusItem, expected[i],
                            label + ": reverse Backtab step " + i)
            }
            keyClick(Qt.Key_Backtab)
            waitForPolish(host)
            verifyFocus(Window.window.activeFocusItem, findByName(tp, "transcriptFocus"), label + ": Backtab from first button goes to transcriptFocus")
            keyClick(Qt.Key_Backtab)
            waitForPolish(host)
            verifyFocus(Window.window.activeFocusItem, host.prevBtn, label + ": Backtab from transcriptFocus leaves to prevBtn")
        }

        // (a) From top of 8-answer chat.
        list.positionViewAtBeginning()
        list.forceLayout()
        waitForPolish(host)
        verifyRoundTrip("top")
        const row1Before = findAll(tp, n => n.objectName === "answerActions" && n.message === 2, [], [])[0]
        verify(row1Before !== undefined)

        // (b) Scroll down to the end and back up so rows are recreated with scrambled children order.
        list.positionViewAtEnd()
        list.forceLayout()
        waitForPolish(host)
        wait(20)
        verify(findAll(tp, n => n.objectName === "answerActions" && n.message === 2, [], []).length === 0,
               "Expected message 2 row evicted at bottom so scrolling back recreates it")
        verifyRoundTrip("bottom_with_recreated_rows")
        list.positionViewAtIndex(0, ListView.Beginning)
        list.forceLayout()
        waitForPolish(host)
        wait(20)
        const row1After = findAll(tp, n => n.objectName === "answerActions" && n.message === 2, [], [])[0]
        verify(row1After !== undefined && row1After !== row1Before, "Expected message 2 row to be recreated")
        verifyRoundTrip("after_scroll_down_and_up")

        // (c) Scroll so answer 2 (with code block between answer 1 and answer 3) is in view.
        list.positionViewAtIndex(3, ListView.Beginning)
        list.forceLayout()
        waitForPolish(host)
        const withCode = expectedInView()
        const codeNames = withCode.map(it => it.objectName)
        verify(codeNames.indexOf("copyCode") >= 0, "Expected copyCode in view: " + codeNames.join(","))
        verifyRoundTrip("code_block_between")

        // (d) Only part of an action row in view at the top (top half clipped).
        const anyRow = findAll(tp, n => n.objectName === "answerActions" && n.visible, [], [])
            .sort((a, b) => a.mapToItem(list, 0, 0).y - b.mapToItem(list, 0, 0).y)[0]
        const rowYInList = anyRow.mapToItem(list, 0, 0).y
        list.contentY = list.contentY + rowYInList + 14
        list.forceLayout()
        waitForPolish(host)
        const partial = anyRow.mapToItem(list, 0, 0, anyRow.width, anyRow.height)
        verify(partial.y < 0 && partial.y + partial.height > 0, "Expected row partly in view at top, got y=" + partial.y + " h=" + partial.height)
        const partialExpected = expectedInView()
        verify(partialExpected.indexOf(findByName(anyRow, "answerCopy")) >= 0, "Partly visible row must be included in Tab order")
        host.prevBtn.forceActiveFocus(Qt.TabFocusReason)
        keyClick(Qt.Key_Tab)
        keyClick(Qt.Key_Tab)
        waitForPolish(host)
        verifyFocus(Window.window.activeFocusItem, findByName(anyRow, "answerCopy"), "Tab must visit partly visible row")
        // Verify Qt.Key_Tab with Qt.ShiftModifier also acts as Backtab.
        keyClick(Qt.Key_Tab, Qt.ShiftModifier)
        waitForPolish(host)
        verifyFocus(Window.window.activeFocusItem, findByName(tp, "transcriptFocus"), "Shift+Tab must return to transcriptFocus")
    }

    function test_time_label_elides_at_260_width() {
        setupPanel(260, 350, false)
        const day = new Date(2026, 11, 24, 15, 0, 0, 0)
        let fakeNow = day
        hostPanel.nowFn = function() { return fakeNow }
        hostPanel.visible = false
        hostPanel.visible = true
        hostPanel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Dài",
                       Message: 1, Ended: new Date(2025, 11, 21, 14, 32, 0, 0).getTime(), Millis: 72000, Status: "done", Rating: "" }]
        }, true)
        flush()
        const timeTxt = findByName(hostPanel, "answerTime")
        const scrollFrame = findByName(hostPanel, "scrollFrame")
        verify(timeTxt !== null && scrollFrame !== null)
        compare(timeTxt.elide, Text.ElideRight)
        const r = timeTxt.mapToItem(hostPanel, 0, 0, timeTxt.width, timeTxt.height)
        verify(r.x + r.width <= scrollFrame.x + 0.5,
               "timeLabel right edge " + (r.x + r.width) + " overlaps scrollFrame.x " + scrollFrame.x)
        verify(r.x + r.width <= hostPanel.width + 0.5,
               "timeLabel extends past panel width: " + (r.x + r.width) + " > " + hostPanel.width)
        compare(timeTxt.truncated, true, "Long timestamp at 260 px width must elide")
    }

    function test_gap_before_user_question_ruling_qqq() {
        setupPanel(600, 472, false)
        hostPanel.acceptPage({
            State: "ready", Next: "6:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Q1" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "A1",
                  Message: 2, Ended: todayAt(14, 31), Millis: 2000, Status: "done", Rating: "" },
                { ID: 3, Conversation: 1, Role: "user", Kind: "text", Text: "Q2" },
                { ID: 4, Conversation: 1, Role: "user", Kind: "text", Text: "Q3" },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "text", Text: "A không lưu" },
                { ID: 6, Conversation: 1, Role: "user", Kind: "text", Text: "Q4" }
            ]
        }, true)
        flush()
        const bubbles = findAll(hostPanel, n => n.objectName === "userBubble", [], [])
            .sort((a, b) => a.mapToItem(hostPanel, 0, 0).y - b.mapToItem(hostPanel, 0, 0).y)
        compare(bubbles.length, 4)
        const act = findByName(hostPanel, "answerActions")
        verify(act !== null)
        const aBottom = act.mapToItem(hostPanel, 0, act.height).y
        const q2Top = bubbles[1].mapToItem(hostPanel, 0, 0).y
        compare(Math.round(q2Top - aBottom), 24, "Gap between answer action row and next question must be 24 px")
        const q2Bottom = bubbles[1].mapToItem(hostPanel, 0, bubbles[1].height).y
        const q3Top = bubbles[2].mapToItem(hostPanel, 0, 0).y
        compare(Math.round(q3Top - q2Bottom), 12, "Gap between consecutive questions must stay 12 px")
        const texts = findAll(hostPanel, n => n.objectName === "blockText" && n.text === "A không lưu", [], [])
        compare(texts.length, 1)
        const aNoRowBottom = texts[0].mapToItem(hostPanel, 0, texts[0].height).y
        const q4Top = bubbles[3].mapToItem(hostPanel, 0, 0).y
        compare(Math.round(q4Top - aNoRowBottom), 12, "Gap after answer without action row must stay 12 px")
    }

    function test_transcript_focus_outline_clears_copy_button() {
        setupPanel(366, 350, false)
        hostPanel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời",
                       Message: 1, Ended: todayAt(14, 31), Millis: 2000, Status: "done", Rating: "" }]
        }, true)
        flush()
        hostPanel.focusTranscript()
        waitForPolish(drawnPanel)
        const outline = findByName(hostPanel, "transcriptFocusOutline")
        const copyBtn = findByName(hostPanel, "answerCopy")
        verify(outline !== null && outline.visible && copyBtn !== null)
        const oLeft = outline.mapToItem(hostPanel, 0, 0).x
        const cLeft = copyBtn.mapToItem(hostPanel, 0, 0).x
        verify(oLeft <= cLeft + 0.5, "transcriptFocusOutline left " + oLeft + " must clear copyBtn left " + cLeft)
    }

    function test_copy_done_when_delegate_scrolled_out_still_sets_mark() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|Cannot read|Cannot assign/)
        setupPanel(366, 350, false)
        const blocks = []
        for (let i = 1; i <= 30; ++i) {
            blocks.push({ ID: i, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời " + i,
                          Message: i, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" })
        }
        hostPanel.acceptPage({ State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
        flush()
        const list = findByName(hostPanel, "transcript")
        list.positionViewAtIndex(1, ListView.Beginning)
        list.forceLayout()
        waitForPolish(drawnPanel)
        const targetRow = findAll(hostPanel, n => n.objectName === "answerActions" && n.message === 2, [], [])[0]
        verify(targetRow !== null && targetRow !== undefined)
        const targetCopy = findByName(targetRow, "answerCopy")
        verify(targetCopy !== null)
        mouseClick(targetCopy)
        hostPanel.focusTranscript()
        // Scroll far away so delegate 2 leaves cacheBuffer before copyDone arrives.
        list.positionViewAtEnd()
        list.forceLayout()
        waitForPolish(drawnPanel)
        wait(40)
        tryVerify(() => findAll(hostPanel, n => n.objectName === "answerActions" && n.message === 2, [], []).length === 0, 500,
                  "Expected answer 2 delegate evicted from cacheBuffer")
        hostPanel.copyDone(2, true)
        compare(hostPanel.copiedMessage, 2)
        compare(findByName(hostPanel, "answerCopiedTimer").running, true)
        // Scrolling back shows the check mark.
        list.positionViewAtIndex(1, ListView.Beginning)
        list.forceLayout()
        waitForPolish(drawnPanel)
        const backRow = findAll(hostPanel, n => n.objectName === "answerActions" && n.message === 2, [], [])[0]
        verify(backRow !== null && backRow !== undefined)
        compare(glyphIn(findByName(backRow, "answerCopy")).name, "check")
    }

    function previewText() {
        const body = findByName(hostPanel, "previewBody")
        let out = ""
        for (const child of body.children) {
            if (child.visible && typeof child.text === "string")
                out += child.text
        }
        return out
    }

    // The line of the preview at the top of the view.
    function topLine(list) {
        const body = findByName(hostPanel, "previewBody")
        const at = list.mapToItem(body, 20, 10)
        const chunk = body.childAt(at.x, at.y)
        return chunk.text.split("\n")[Math.floor((at.y - chunk.y) / theme.bodyLine)]
    }

    function test_long_streaming_answer_is_whole_and_stays_put() {
        setupPanel(366, 350, false)
        const lines = []
        for (let i = 1; i <= 5500; ++i)
            lines.push("Dòng " + i + " của câu trả lời dài")
        const whole = lines.join("\n")
        verify(whole.length > 130000)
        const user = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Kể dài" }
        let k = 0
        const stream = to => {
            while (k < to) {
                const piece = whole.slice(k, Math.min(to, k + 4096))
                k += piece.length
                hostPanel.acceptPage({ State: "streaming", Next: "1:" + k, More: false, Delta: piece, Blocks: [user] }, false)
            }
        }
        stream(110000)
        flush()
        compare(previewText().length, 110000, "all that has come can be reached")
        compare(previewText(), whole.slice(0, 110000))
        tryVerify(() => hostPanel.endGap() <= 0.5, 5000, "the end is followed")

        const list = findByName(hostPanel, "transcript")
        list.contentY = list.originY + 1000
        flush()
        compare(hostPanel.followTail, false)
        const read = topLine(list)
        stream(whole.length)
        flush()
        compare(topLine(list), read, "what is being read does not move")
        compare(previewText(), whole)

        // The formatted rows come in pages and take the preview's place at once.
        const rows = lines.map(t => ({ ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: t }))
        Object.assign(rows[rows.length - 1], { Message: 2, Status: "done", Ended: todayAt(9, 0), Millis: 3000 })
        for (let from = 0; from < rows.length; from += 160) {
            const to = Math.min(rows.length, from + 160)
            hostPanel.acceptPage({ State: "ready", Next: (1 + to) + ":0", More: to < rows.length, Delta: "",
                                   Blocks: rows.slice(from, to) }, false)
            if (from === 0) {
                flush()
                verify(hostPanel.hasPreview, "the preview stays until the rows are all there")
                compare(topLine(list), read)
            }
        }
        flush()
        compare(hostPanel.hasPreview, false)
        compare(hostPanel.blockCount, rows.length + 1)
        compare(hostPanel.followTail, false)
        const row = list.indexAt(list.width / 2, list.contentY + 20)
        const line = Number(read.split(" ")[1])
        verify(Math.abs(row - line) <= 40, "was reading line " + line + ", now at row " + row)

        // The tab comes back in the middle of the answer.
        hostPanel.clearAll()
        for (let from = 0; from < whole.length; from += 32000) {
            const piece = whole.slice(from, from + 32000)
            hostPanel.acceptPage({ State: "streaming", Next: "1:" + (from + piece.length), More: from + 32000 < whole.length,
                                   Delta: piece, Blocks: [user] }, from === 0)
        }
        flush()
        compare(previewText(), whole, "in order, once")
        compare(hostPanel.blockCount, 1)
        tryVerify(() => hostPanel.endGap() <= 0.5, 5000, "and the end is followed")
    }

    function test_follow_tail_at_end_and_scrolled_up() {
        setupPanel(366, 350, false)
        const blocks = []
        for (let i = 1; i <= 6; ++i) {
            blocks.push({ ID: i * 2 - 1, Conversation: 1, Role: "user", Kind: "text", Text: "Câu hỏi " + i })
            blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời dài dòng " + i })
        }
        hostPanel.acceptPage({ State: "streaming", Next: blocks.length + ":5", More: false, Delta: "Đang ", Blocks: blocks }, true)
        waitForPolish(drawnPanel)
        hostPanel.scrollToLatest()
        waitForPolish(drawnPanel)
        wait(20)
        compare(hostPanel.atTail, true)
        compare(hostPanel.hasPreview, true)

        // Live Delta preview transitions to final prose block with action row while at tail.
        hostPanel.acceptPage({
            State: "streaming", Next: blocks.length + ":13", More: false, Delta: "viết tiếp", Blocks: []
        }, false)
        waitForPolish(drawnPanel)
        wait(20)
        hostPanel.acceptPage({
            State: "ready", Next: (blocks.length + 1) + ":0", More: false, Delta: "",
            Blocks: [{ ID: 12, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đang viết tiếp xong",
                       Message: 12, Ended: todayAt(14, 35), Millis: 3000, Status: "done", Rating: "" }]
        }, false)
        waitForPolish(drawnPanel)
        wait(40)
        compare(hostPanel.hasPreview, false)
        const list = findByName(hostPanel, "transcript")
        let rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
            .sort((a, b) => a.mapToItem(list, 0, 0).y - b.mapToItem(list, 0, 0).y)
        verify(rows.length >= 1)
        let lastRect = rows[rows.length - 1].mapToItem(list, 0, 0, rows[rows.length - 1].width, rows[rows.length - 1].height)
        verify(lastRect.y + lastRect.height <= list.height + 0.5,
               "Finished prose answer row must be fully in view at tail: " + (lastRect.y + lastRect.height) + " vs " + list.height)
        verify(hostPanel.endGap() <= 0.5, "Must remain at end after prose finalization: gap=" + hostPanel.endGap())

        // Live Delta preview transitions to a code block with action row while at tail.
        hostPanel.acceptPage({
            State: "streaming", Next: (blocks.length + 1) + ":6", More: false, Delta: "```py\n", Blocks: []
        }, false)
        waitForPolish(drawnPanel)
        wait(20)
        compare(hostPanel.hasPreview, true)
        hostPanel.acceptPage({
            State: "ready", Next: (blocks.length + 2) + ":0", More: false, Delta: "",
            Blocks: [{ ID: 13, Conversation: 1, Role: "assistant", Kind: "code", Text: "x = 1\ny = 2\nz = 3", Language: "python",
                       Message: 13, Ended: todayAt(14, 36), Millis: 4000, Status: "done", Rating: "" }]
        }, false)
        waitForPolish(drawnPanel)
        wait(40)
        compare(hostPanel.hasPreview, false)
        rows = findAll(hostPanel, n => n.objectName === "answerActions", [], [])
            .sort((a, b) => a.mapToItem(list, 0, 0).y - b.mapToItem(list, 0, 0).y)
        verify(rows.length >= 1)
        lastRect = rows[rows.length - 1].mapToItem(list, 0, 0, rows[rows.length - 1].width, rows[rows.length - 1].height)
        verify(lastRect.y + lastRect.height <= list.height + 0.5,
               "Finished code answer row must be fully in view at tail: " + (lastRect.y + lastRect.height) + " vs " + list.height)
        verify(hostPanel.endGap() <= 0.5, "Must remain at end after code finalization: gap=" + hostPanel.endGap())

        // Scroll up, then stream Delta preview and finalize a code block -> contentY must not move.
        list.contentY = list.originY
        waitForPolish(drawnPanel)
        wait(20)
        compare(hostPanel.followTail, false)
        const savedY = list.contentY
        hostPanel.acceptPage({
            State: "streaming", Next: (blocks.length + 2) + ":8", More: false, Delta: "Xem mã: ", Blocks: []
        }, false)
        waitForPolish(drawnPanel)
        wait(20)
        compare(list.contentY, savedY)
        hostPanel.acceptPage({
            State: "ready", Next: (blocks.length + 3) + ":0", More: false, Delta: "",
            Blocks: [{ ID: 14, Conversation: 1, Role: "assistant", Kind: "code", Text: "print(42)", Language: "python",
                       Message: 14, Ended: todayAt(14, 37), Millis: 5000, Status: "done", Rating: "" }]
        }, false)
        waitForPolish(drawnPanel)
        wait(40)
        compare(list.contentY, savedY)
        compare(hostPanel.followTail, false)
    }

    Component {
        id: glyphSwitchComponent
        Item {
            width: 48
            height: 48
            property string iconName: "thumbUp"
            property color iconColor: "#475569"
            property alias glyph: g
            AiGlyph {
                id: g
                width: 24
                name: parent.iconName
                color: parent.iconColor
            }
        }
    }

    function test_code_copy_accessible_name_when_copied() {
        setupPanel(366, 350, false)
        hostPanel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: "let x = 1", Language: "js" }]
        }, true)
        flush()
        const copyCode = findByName(hostPanel, "copyCode")
        verify(copyCode !== null)
        compare(copyCode.Accessible.name, "Sao chép")
        CodeBlock.waitPlaced(tc, copyCode)
        mouseClick(copyCode)
        tryCompare(copyCode, "text", "Đã sao chép", 500)
        compare(copyCode.Accessible.name, "Đã sao chép")
    }

    function talk(count) {
        const blocks = []
        for (let i = 1; i <= count; ++i) {
            blocks.push({ ID: i * 2 - 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + i })
            blocks.push({ ID: i * 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời " + i + "\nDòng hai của " + i,
                          Message: i * 2, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" })
        }
        return { State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }
    }

    function test_the_tip_waits_for_a_resting_pointer() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        tp.acceptPage(talk(1), true)
        waitForPolish(host)
        wait(40)
        const copy = findByName(tp, "answerCopy")
        const useful = findByName(tp, "answerUseful")
        const tip = findByName(tp, "answerTip")
        const words = findByName(tp, "answerTipText")

        mouseMove(copy, copy.width / 2, copy.height / 2)
        wait(250)
        compare(tip.visible, false, "a pointer that passes opens nothing")
        tryCompare(tip, "visible", true, 600)
        compare(words.text, "Sao chép")
        mouseMove(host, 2, host.height - 2)
        tryCompare(tip, "visible", false, 100)
        mouseMove(useful, useful.width / 2, useful.height / 2)
        wait(250)
        compare(tip.visible, false, "each button waits anew")
        tryCompare(tip, "visible", true, 600)
        mouseMove(host, 2, host.height - 2)
        tryCompare(tip, "visible", false, 100)

        copy.forceActiveFocus(Qt.TabFocusReason)
        compare(tip.visible, true, "a key does not wait")
    }

    function test_the_tip_says_that_the_answer_was_copied() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        tp.acceptPage(talk(1), true)
        waitForPolish(host)
        wait(40)
        const copy = findByName(tp, "answerCopy")
        const words = findByName(tp, "answerTipText")
        copy.forceActiveFocus(Qt.TabFocusReason)
        compare(words.text, "Sao chép")
        keyClick(Qt.Key_Return)
        tp.copyDone(2, true)
        compare(tp.copiedMessage, 2)
        compare(words.text, "Đã sao chép")
        verify(findByName(tp, "answerTip").width >= words.implicitWidth)
        tryCompare(words, "text", "Sao chép", 2600)
    }

    function test_code_and_answers_keep_the_copied_mark_as_long() {
        setupPanel(366, 350, false)
        hostPanel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: "let x = 1", Language: "js" }]
        }, true)
        flush()
        const copyCode = findByName(hostPanel, "copyCode")
        CodeBlock.waitPlaced(tc, copyCode)
        mouseClick(copyCode)
        compare(copyCode.text, "Đã sao chép")
        wait(1700)
        compare(copyCode.text, "Đã sao chép", "two seconds, as under an answer")
        tryCompare(copyCode, "text", "Sao chép", 600)
    }

    function test_a_finished_answer_is_said_once() {
        setupPanel(366, 350, false)
        const done = "Gemini đã trả lời xong"
        const q = id => ({ ID: id, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi " + id })
        const a = (id, status) => ({ ID: id, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp " + id,
                                     Message: id, Ended: todayAt(14, 30), Millis: 2000, Status: status, Rating: "" })
        const page = (state, n, blocks, extra) => hostPanel.acceptPage(Object.assign(
            { State: state, Next: n + ":0", More: false, Delta: "", Blocks: blocks }, extra || {}), false)

        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q(1), a(2, "done")] }, true)
        flush()
        compare(hostPanel.said, "", "an answer that was already there is not news")

        page("streaming", 3, [q(1), a(2, "done"), q(3)])
        page("streaming", 3, [q(1), a(2, "done"), q(3)], { Delta: "Đá" })
        compare(hostPanel.said, "")
        page("ready", 4, [q(1), a(2, "done"), q(3), a(4, "done")])
        compare(hostPanel.said, done)
        hostPanel.said = ""
        page("ready", 4, [q(1), a(2, "done"), q(3), a(4, "done")])
        page("ready", 5, [q(1), a(2, "done"), q(3), a(4, "done"), a(5, "done")])
        compare(hostPanel.said, "", "once per answer")

        page("streaming", 6, [q(1), a(2, "done"), q(3), a(4, "done"), a(5, "done"), q(6)])
        page("ready", 7, [q(1), a(2, "done"), q(3), a(4, "done"), a(5, "done"), q(6), a(7, "stopped")])
        compare(hostPanel.said, "", "a stopped answer is not a finished one")

        // It finished between two polls of "connecting": "streaming" was never seen.
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q(1), a(2, "done")] }, true)
        page("connecting", 3, [q(1), a(2, "done"), q(3)])
        page("ready", 4, [q(1), a(2, "done"), q(3), a(4, "done")])
        compare(hostPanel.said, done)
        hostPanel.said = ""

        // Another conversation is opened while the answer is awaited.
        page("streaming", 8, [q(1), a(2, "done"), q(3), a(4, "done"), a(5, "done"), q(6), a(7, "stopped"), q(8)])
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q(11), a(12, "done")] }, true)
        compare(hostPanel.said, "")
    }

    // An answer that was cut is finished too, and says that it was cut.
    function test_a_cut_answer_is_said_once() {
        setupPanel(366, 350, false)
        const cut = "Câu trả lời quá dài nên đã dừng."
        const q = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi" }
        const a = { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp",
                    Message: 2, Ended: todayAt(14, 30), Millis: 2000, Status: "limit", Rating: "" }
        hostPanel.acceptPage({ State: "streaming", Next: "1:0", More: false, Delta: "", Blocks: [q] }, true)
        flush()
        hostPanel.said = ""
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q, a] }, false)
        flush()
        compare(hostPanel.said, cut)
        compare(findVisibleByName(hostPanel, "answerActions").length, 1)
        compare(findVisibleByName(hostPanel, "answerCut").length, 1)
        hostPanel.said = ""
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q, a] }, true)
        flush()
        compare(hostPanel.said, "", "not of an answer that was already there")
    }

    // A refusal is an end too: with words it is an answer, without them a notice.
    function test_a_refused_answer_is_said_once_data() {
        return [{ tag: "with words", role: "assistant", text: "Không.", status: "refused" },
                { tag: "without", role: "notice", text: "[Gemini từ chối trả lời.]", status: "refused" }]
    }
    function test_a_refused_answer_is_said_once(d) {
        setupPanel(366, 350, false)
        const said = "Gemini từ chối trả lời."
        const q = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi" }
        const a = { ID: 2, Conversation: 1, Role: d.role, Kind: "text", Text: d.text,
                    Message: 2, Ended: todayAt(14, 30), Millis: 2000, Status: d.status, Rating: "" }
        hostPanel.acceptPage({ State: "streaming", Next: "1:0", More: false, Delta: "", Blocks: [q] }, true)
        flush()
        hostPanel.said = ""
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q, a] }, false)
        flush()
        compare(hostPanel.said, said)
        hostPanel.said = ""
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q, a] }, true)
        flush()
        compare(hostPanel.said, "", "not of an answer that was already there")
    }

    function test_a_notice_that_arrives_is_said() {
        setupPanel(366, 350, false)
        const q = { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Hỏi" }
        const note = (id, text) => ({ ID: id, Conversation: 1, Role: "notice", Kind: "error", Text: text })
        hostPanel.acceptPage({ State: "ready", Next: "2:0", More: false, Delta: "", Blocks: [q, note(2, "Cũ.")] }, true)
        flush()
        compare(hostPanel.said, "")
        hostPanel.acceptPage({ State: "interrupted", Next: "3:0", More: false, Delta: "",
                               Blocks: [q, note(2, "Cũ."), note(3, "Phiên bị ngắt.")] }, false)
        compare(hostPanel.said, "Phiên bị ngắt.")
    }

    function test_keys_scroll_the_conversation() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        const focus = findByName(tp, "transcriptFocus")
        tp.acceptPage(talk(20), true)
        waitForPolish(host)
        wait(40)
        focus.forceActiveFocus(Qt.TabFocusReason)
        const end = list.contentY
        const view = list.height - 48
        verify(tp.atTail, "a new conversation is read at its end")

        function moved(key, mods, by, what) {
            const from = list.contentY
            keyClick(key, mods)
            fuzzyCompare(list.contentY - from, by, 1, what)
        }
        moved(Qt.Key_Down, Qt.NoModifier, 0, "Down at the end")
        verify(tp.atTail)
        moved(Qt.Key_Up, Qt.NoModifier, -48, "Up")
        verify(!tp.atTail, "scrolling up leaves the end")
        moved(Qt.Key_Down, Qt.NoModifier, 48, "Down")
        verify(tp.atTail, "back at the end")
        moved(Qt.Key_PageUp, Qt.NoModifier, -view, "PageUp")
        moved(Qt.Key_Space, Qt.ShiftModifier, -view, "Shift+Space")
        moved(Qt.Key_PageDown, Qt.NoModifier, view, "PageDown")
        moved(Qt.Key_Space, Qt.NoModifier, view, "Space")
        fuzzyCompare(list.contentY, end, 1)
        verify(tp.atTail)
        keyClick(Qt.Key_Home)
        fuzzyCompare(list.contentY, list.originY, 1, "Home")
        verify(!tp.atTail)
        moved(Qt.Key_Up, Qt.NoModifier, 0, "Up at the start")
        keyClick(Qt.Key_End)
        verify(tp.atTail, "End")
        verify(tp.endShown(), "End shows the end")

        for (const mods of [Qt.ControlModifier, Qt.AltModifier, Qt.MetaModifier])
            moved(Qt.Key_Up, mods, 0, "a chord is not ours")
    }

    function test_reading_at_the_end_follows_and_reading_up_does_not() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        tp.acceptPage(talk(10), true)
        waitForPolish(host)
        wait(40)
        findByName(tp, "transcriptFocus").forceActiveFocus(Qt.TabFocusReason)
        keyClick(Qt.Key_End)
        keyClick(Qt.Key_Down)
        tp.acceptPage(talk(11), false)
        waitForPolish(host)
        wait(40)
        verify(tp.endShown(), "still at the end after more arrived")

        keyClick(Qt.Key_Up)
        const at = list.contentY
        tp.acceptPage(talk(12), false)
        waitForPolish(host)
        wait(40)
        fuzzyCompare(list.contentY, at, 1, "what is being read stays")
        verify(!tp.endShown())
    }

    function test_scroll_keys_from_an_answer_button_keep_the_keyboard() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        tp.acceptPage(talk(20), true)
        waitForPolish(host)
        wait(40)
        const copies = findAll(tp, n => n.objectName === "answerCopy" && n.visible, [], [])
        const last = copies.reduce((a, b) => a.mapToItem(list, 0, 0).y > b.mapToItem(list, 0, 0).y ? a : b)
        last.forceActiveFocus(Qt.TabFocusReason)
        let from = list.contentY
        keyClick(Qt.Key_PageUp)
        keyClick(Qt.Key_PageUp)
        fuzzyCompare(list.contentY - from, -2 * (list.height - 48), 1)
        compare(findByName(tp, "transcriptFocus").activeFocus, true, "the button left the view")
        from = list.contentY
        keyClick(Qt.Key_Up)
        fuzzyCompare(list.contentY - from, -48, 1)
    }

    // The list must not take Up and Down for itself and jump to another row.
    function test_up_and_down_from_an_answer_button_scroll_a_step() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        tp.acceptPage(talk(20), true)
        waitForPolish(host)
        wait(40)
        const copies = findAll(tp, n => n.objectName === "answerCopy" && n.visible, [], [])
        // One that stays in view after a step.
        const y = b => b.mapToItem(list, 0, 0).y
        const held = copies.filter(b => y(b) >= 0 && y(b) < list.height - 100).reduce((a, b) => y(a) > y(b) ? a : b)
        held.forceActiveFocus(Qt.TabFocusReason)
        const end = list.contentY
        keyClick(Qt.Key_Down)
        fuzzyCompare(list.contentY, end, 1, "Down at the end")
        keyClick(Qt.Key_Up)
        fuzzyCompare(list.contentY, end - 48, 1, "Up")
        compare(held.activeFocus, true, "the button keeps the keys")
        keyClick(Qt.Key_Down)
        fuzzyCompare(list.contentY, end, 1, "Down")
        compare(held.activeFocus, true)
    }

    function test_up_and_down_in_a_clicked_code_block_scroll_and_keep_the_selection() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        const page = talk(12)
        page.Blocks.push({ ID: 25, Conversation: 1, Role: "assistant", Kind: "code", Text: "let mot = 1\nlet hai = 2",
                           Language: "js", Message: 25, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" })
        page.Next = "25:0"
        tp.acceptPage(page, true)
        waitForPolish(host)
        wait(40)
        const code = findAll(tp, n => n.objectName === "blockText" && String(n.text).indexOf("let mot") === 0 && Boolean(n.select), [], [])[0]
        const end = list.contentY
        mouseClick(code, 4, 4)
        code.select(0, 7)
        compare(code.activeFocus, true)
        keyClick(Qt.Key_Up)
        fuzzyCompare(list.contentY, end - 48, 1, "Up")
        compare(code.selectedText, "let mot")
        keyClick(Qt.Key_Down)
        fuzzyCompare(list.contentY, end, 1, "Down")
        compare(code.selectedText, "let mot")
    }

    // A row far away is destroyed by the jump, with the focus in it.
    function test_home_and_end_from_a_far_row_keep_the_ring_data() {
        return [ { tag: "button-home", key: Qt.Key_Home, code: false }, { tag: "button-end", key: Qt.Key_End, code: false },
                 { tag: "code-home", key: Qt.Key_Home, code: true }, { tag: "code-end", key: Qt.Key_End, code: true } ]
    }
    function test_home_and_end_from_a_far_row_keep_the_ring(d) {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const page = talk(30)
        const code = { ID: 0, Conversation: 1, Role: "assistant", Kind: "code", Text: "let mot = 1", Language: "js",
                       Message: 0, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" }
        if (d.code)
            page.Blocks.splice(d.key === Qt.Key_Home ? page.Blocks.length : 2, 0,  // not the first row, which the list keeps
                               Object.assign({}, code, { ID: 100, Message: 100 }))
        page.Next = page.Blocks.length + ":0"
        tp.acceptPage(page, true)
        waitForPolish(host)
        wait(40)
        const focus = findByName(tp, "transcriptFocus")
        keyClick(Qt.Key_Tab)
        focus.forceActiveFocus(Qt.TabFocusReason)
        // To the end of the conversation the row is not at.
        keyClick(d.key === Qt.Key_Home ? Qt.Key_End : Qt.Key_Home)
        waitForPolish(host)
        wait(40)
        const held = d.code
            ? findAll(tp, n => n.objectName === "blockText" && String(n.text).indexOf("let mot") === 0 && Boolean(n.select), [], [])[0]
            : findAll(tp, n => n.objectName === "answerCopy" && n.visible, [], [])[0]
        verify(held)
        held.forceActiveFocus(Qt.TabFocusReason)
        compare(held.activeFocus, true)
        keyClick(d.key)
        wait(40)
        compare(focus.activeFocus, true)
        verify(tp.transcriptFocusVisible, "with its ring")
    }

    function test_keys_outside_the_conversation_do_not_scroll_it() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        tp.acceptPage(talk(20), true)
        waitForPolish(host)
        wait(40)
        host.nextBtn.forceActiveFocus(Qt.TabFocusReason)
        const at = list.contentY
        for (const key of [Qt.Key_Up, Qt.Key_PageUp, Qt.Key_Home, Qt.Key_Space])
            keyClick(key)
        compare(list.contentY, at)
    }

    function test_transcript_tab_ignores_other_modifiers() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        verify(host !== null)
        const tp = host.panel
        tp.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Text: "let a = 1", Language: "js",
                  Message: 1, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" }
            ]
        }, true)
        waitForPolish(host)
        wait(40)

        const transcriptFocus = findByName(tp, "transcriptFocus")
        const copyCode = findByName(tp, "copyCode")
        const answerCopy = findByName(tp, "answerCopy")
        const codeEdits = findAll(tp, n => n.objectName === "blockText" && n.readOnly === true && String(n.text) === "let a = 1", [], [])
        const codeEdit = codeEdits.length > 0 ? codeEdits[0] : null
        verify(transcriptFocus !== null, "missing transcriptFocus")
        verify(copyCode !== null, "missing copyCode")
        verify(answerCopy !== null, "missing answerCopy")
        verify(codeEdit !== null, "missing codeEdit")

        const combos = [
            { key: Qt.Key_Tab, mods: Qt.ControlModifier, label: "Ctrl+Tab" },
            { key: Qt.Key_Tab, mods: Qt.ControlModifier | Qt.ShiftModifier, label: "Ctrl+Shift+Tab" },
            { key: Qt.Key_Backtab, mods: Qt.ControlModifier, label: "Ctrl+Backtab" },
            { key: Qt.Key_Tab, mods: Qt.AltModifier, label: "Alt+Tab" },
            { key: Qt.Key_Backtab, mods: Qt.AltModifier, label: "Alt+Backtab" },
            { key: Qt.Key_Tab, mods: Qt.MetaModifier, label: "Meta+Tab" }
        ]
        for (const target of [transcriptFocus, copyCode, answerCopy, codeEdit]) {
            for (const c of combos) {
                host.seenKeys = []
                target.forceActiveFocus(Qt.TabFocusReason)
                waitForPolish(host)
                keyClick(c.key, c.mods)
                waitForPolish(host)
                const matched = host.seenKeys.filter(e => e.key === c.key)
                if (c.mods & Qt.MetaModifier) {
                    const ev = { key: c.key, modifiers: c.mods, accepted: false }
                    compare(tp.handleTranscriptTab(ev), false, c.label + " must return false")
                    compare(ev.accepted, false, c.label + " must not set accepted")
                } else {
                    compare(matched.length, 1,
                            c.label + " on " + target.objectName + " must propagate to parent")
                    compare(matched[0].accepted, false,
                            c.label + " on " + target.objectName + " must stay unaccepted")
                    verify(Window.window.activeFocusItem === target,
                           c.label + " must keep focus on " + target.objectName)
                }
            }
        }
    }

    function test_transcript_tab_from_code_edit_and_cached_button() {
        const host = createTemporaryObject(tabHostComponent, drawnPanel)
        verify(host !== null)
        const tp = host.panel
        const list = findByName(tp, "transcript")
        const blocks = [
            { ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trước",
              Message: 1, Ended: todayAt(14, 30), Millis: 2000, Status: "done", Rating: "" },
            { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "line1\nline2", Language: "python",
              Message: 2, Ended: todayAt(14, 31), Millis: 2000, Status: "done", Rating: "" }
        ]
        for (let i = 3; i <= 8; ++i) {
            blocks.push({ ID: i, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đáp " + i + "\nDòng hai",
                          Message: i, Ended: todayAt(14, 30 + i), Millis: 2000, Status: "done", Rating: "" })
        }
        tp.acceptPage({ State: "ready", Next: blocks.length + ":0", More: false, Delta: "", Blocks: blocks }, true)
        waitForPolish(host)
        wait(40)
        list.positionViewAtBeginning()
        list.forceLayout()
        waitForPolish(host)

        // Position block 2 (code block) at the top of the viewport so copyCode, codeEdit, and row2Copy all fit.
        list.positionViewAtIndex(1, ListView.Beginning)
        list.forceLayout()
        waitForPolish(host)
        const transcriptFocus = findByName(tp, "transcriptFocus")
        const copyCode = findByName(tp, "copyCode")
        const codeEdits = findAll(tp, n => n.objectName === "blockText" && n.readOnly === true && String(n.text).startsWith("line1"), [], [])
        const codeEdit = codeEdits.length > 0 ? codeEdits[0] : null
        const row2 = findAll(tp, n => n.objectName === "answerActions" && n.message === 2, [], [])[0]
        verify(copyCode !== null, "missing copyCode")
        verify(codeEdit !== null, "missing codeEdit")
        verify(row2 !== undefined, "missing row2")
        const row2Copy = findByName(row2, "answerCopy")
        const initialInView = tp.tabButtonsInView()
        verify(initialInView.indexOf(copyCode) >= 0, "copyCode must be in view initially")
        verify(initialInView.indexOf(row2Copy) >= 0, "row2Copy must be in view initially")

        // From codeEdit in view: Tab reaches row2Copy, Shift+Tab reaches copyCode.
        codeEdit.forceActiveFocus(Qt.MouseFocusReason)
        waitForPolish(host)
        keyClick(Qt.Key_Tab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === row2Copy,
               "Tab from codeEdit must focus code block's answerCopy, got " + Window.window.activeFocusItem)

        codeEdit.forceActiveFocus(Qt.MouseFocusReason)
        waitForPolish(host)
        keyClick(Qt.Key_Backtab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === copyCode,
               "Backtab from codeEdit must focus copyCode, got " + Window.window.activeFocusItem)

        codeEdit.forceActiveFocus(Qt.MouseFocusReason)
        waitForPolish(host)
        keyClick(Qt.Key_Tab, Qt.ShiftModifier)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === copyCode,
               "Shift+Tab from codeEdit must focus copyCode, got " + Window.window.activeFocusItem)

        // Scroll copyCode slightly above viewport while codeEdit and row2Copy stay in view.
        const copyCodeBottom = copyCode.mapToItem(list, 0, copyCode.height).y
        list.contentY = list.contentY + copyCodeBottom + 4
        list.forceLayout()
        waitForPolish(host)
        verify(copyCode.mapToItem(list, 0, copyCode.height).y <= 0, "copyCode must be above viewport")
        verify(row2Copy.mapToItem(list, 0, 0).y < list.height, "row2Copy must be in view")

        codeEdit.forceActiveFocus(Qt.MouseFocusReason)
        waitForPolish(host)
        keyClick(Qt.Key_Tab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === row2Copy,
               "Tab from codeEdit with copyCode scrolled out must reach row2Copy")

        codeEdit.forceActiveFocus(Qt.MouseFocusReason)
        waitForPolish(host)
        keyClick(Qt.Key_Backtab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === transcriptFocus,
               "Backtab from codeEdit with no earlier button in view must reach transcriptFocus")

        // Cached button scrolled just above viewport (still alive in cacheBuffer, still focused).
        list.positionViewAtBeginning()
        list.forceLayout()
        waitForPolish(host)
        const row1 = findAll(tp, n => n.objectName === "answerActions" && n.message === 1, [], [])[0]
        verify(row1 !== undefined)
        const row1Copy = findByName(row1, "answerCopy")
        row1Copy.forceActiveFocus(Qt.TabFocusReason)
        const row1Bottom = row1Copy.mapToItem(list, 0, row1Copy.height).y
        list.contentY = list.contentY + row1Bottom + 10
        list.forceLayout()
        waitForPolish(host)
        verify(row1Copy.activeFocus, "row1Copy must stay focused in cacheBuffer above viewport")
        verify(row1Copy.mapToItem(list, 0, row1Copy.height).y <= 0, "row1Copy must be scrolled above viewport")
        const inViewAfterTop = tp.tabButtonsInView()
        verify(inViewAfterTop.length > 0 && inViewAfterTop.indexOf(row1Copy) < 0)

        keyClick(Qt.Key_Tab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === inViewAfterTop[0],
               "Tab from cached button above view must focus first in-view button, got " + Window.window.activeFocusItem)

        row1Copy.forceActiveFocus(Qt.TabFocusReason)
        list.contentY = list.contentY + row1Copy.mapToItem(list, 0, row1Copy.height).y + 10
        list.forceLayout()
        waitForPolish(host)
        verify(row1Copy.activeFocus && row1Copy.mapToItem(list, 0, row1Copy.height).y <= 0)
        keyClick(Qt.Key_Backtab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === transcriptFocus,
               "Backtab from cached button above view must focus transcriptFocus")

        // Cached button scrolled just below viewport (still alive in cacheBuffer, still focused).
        list.positionViewAtIndex(3, ListView.Beginning)
        list.forceLayout()
        waitForPolish(host)
        const allVisibleNow = tp.tabButtonsInView()
        const bottomBtn = allVisibleNow[allVisibleNow.length - 1]
        bottomBtn.forceActiveFocus(Qt.TabFocusReason)
        const shiftUp = list.height - bottomBtn.mapToItem(list, 0, 0).y + 10
        list.contentY = Math.max(list.originY, list.contentY - shiftUp)
        list.forceLayout()
        waitForPolish(host)
        verify(bottomBtn.activeFocus, "bottomBtn must stay focused in cacheBuffer below viewport")
        verify(bottomBtn.mapToItem(list, 0, 0).y >= list.height, "bottomBtn must be scrolled below viewport")
        const inViewAfterBottom = tp.tabButtonsInView()
        verify(inViewAfterBottom.length > 0 && inViewAfterBottom.indexOf(bottomBtn) < 0)

        keyClick(Qt.Key_Backtab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === inViewAfterBottom[inViewAfterBottom.length - 1],
               "Backtab from cached button below view must focus last in-view button, got " + Window.window.activeFocusItem)

        bottomBtn.forceActiveFocus(Qt.TabFocusReason)
        list.contentY = Math.max(list.originY, list.contentY - (list.height - bottomBtn.mapToItem(list, 0, 0).y + 10))
        list.forceLayout()
        waitForPolish(host)
        verify(bottomBtn.activeFocus && bottomBtn.mapToItem(list, 0, 0).y >= list.height)
        keyClick(Qt.Key_Tab)
        waitForPolish(host)
        verify(Window.window.activeFocusItem === host.nextBtn,
               "Tab from cached button below view must leave to composer")
    }

    function test_glyph_shape_path_never_switches_fill_mode() {
        function snap(g) {
            const parts = g.data.filter(p => p && p.strokeWidth !== undefined)
            compare(parts.length, 2, "AiGlyph must have one line path and one fill path")
            compare(parts[0].pathElements.length, 1, "line path must have one PathSvg")
            compare(parts[1].pathElements.length, 1, "fill path must have one PathSvg")
            return [parts[0], parts[1], parts[0].pathElements[0], parts[1].pathElements[0], g.data.length]
        }
        function check(g, init, name, color, filled) {
            const cur = snap(g)
            compare(cur[4], init[4], name + ": no object added to AiGlyph")
            verify(cur[0] === init[0] && cur[1] === init[1], name + ": ShapePath objects reused")
            verify(cur[2] === init[2] && cur[3] === init[3], name + ": PathSvg objects reused")
            const line = cur[0], fill = cur[1]
            compare(String(line.fillColor), "#00000000", name + ": line path never fills")
            verify(line.strokeWidth > 0, name + ": line path keeps stroke")
            compare(String(line.strokeColor), String(color), name + ": line colour")
            compare(cur[2].path, g.paths[name], name + ": line shape")
            verify(fill.strokeWidth < 0, name + ": fill path never strokes")
            compare(String(fill.fillColor), String(color), name + ": fill colour")
            compare(cur[3].path, filled ? g.paths[name] : "", name + ": fill shape")
        }

        const wrapper = createTemporaryObject(glyphSwitchComponent, drawnPanel)
        verify(wrapper !== null)
        const g = wrapper.glyph
        const gInit = snap(g)
        const seq = [
            ["thumbUp", "#475569", false], ["thumbUpFilled", "#005cc5", true],
            ["thumbUp", "#475569", false], ["thumbDownFilled", "#005cc5", true],
            ["thumbDown", "#475569", false], ["copy", "#475569", false],
            ["stop", "#005cc5", true], ["check", "#15803d", false],
            ["spark", "#005cc5", true], ["more", "#141c2b", true],
            ["play", "#005cc5", true], ["history", "#475569", false]
        ]
        for (const [name, color, filled] of seq) {
            wrapper.iconName = name
            wrapper.iconColor = color
            check(g, gInit, name, color, filled)
        }

        setupPanel(366, 350, false)
        hostPanel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "Trả lời",
                       Message: 7, Ended: todayAt(14, 32), Millis: 3000, Status: "done", Rating: "" }]
        }, true)
        flush()
        const up = findByName(hostPanel, "answerUseful")
        const down = findByName(hostPanel, "answerNotUseful")
        const upG = glyphIn(up), downG = glyphIn(down)
        const upInit = snap(upG), downInit = snap(downG)
        const steps = [
            [null, "", false, false],
            [up, "up", true, false],
            [up, "", false, false],
            [down, "down", false, true],
            [up, "up", true, false],
            [up, "", false, false]
        ]
        for (const [btn, value, upFilled, downFilled] of steps) {
            if (btn) {
                mouseClick(btn)
                hostPanel.rateDone(7, true, value)
                waitForPolish(drawnPanel)
            }
            check(upG, upInit, upFilled ? "thumbUpFilled" : "thumbUp",
                  upFilled ? theme.accent : theme.secondary, upFilled)
            check(downG, downInit, downFilled ? "thumbDownFilled" : "thumbDown",
                  downFilled ? theme.accent : theme.secondary, downFilled)
        }
    }
}
