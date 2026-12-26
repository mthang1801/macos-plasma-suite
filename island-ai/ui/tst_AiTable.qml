import QtQuick
import QtQuick.Controls as C
import QtQuick.Templates as T
import QtTest

TestCase {
    id: tc
    name: "AiTable"
    width: 680
    height: 600
    visible: true
    when: windowShown

    AiTheme { id: theme }

    Item {
        id: frame
        x: 16
        y: 16
        width: 366
        height: 400

        Loader {
            id: panelLoader
            x: 12
            y: 12
            width: 342
            height: 376
        }
    }

    readonly property var panel: panelLoader.item

    function initTestCase() {
        const comp = Qt.createComponent("AgentPanel.qml")
        verify(comp.status === Component.Ready, "AgentPanel compile error: " + comp.errorString())
        panelLoader.setSource("AgentPanel.qml", { theme: theme })
        tryVerify(() => panelLoader.status === Loader.Ready, 2000)
    }

    function setupPanel(w, h, dark) {
        theme.dark = Boolean(dark)
        theme.panelWidth = w
        const pad = w >= 520 ? 16 : 12
        frame.width = w
        frame.height = h
        panelLoader.x = pad
        panelLoader.y = pad
        panelLoader.width = w - pad * 2
        panelLoader.height = h - pad * 2
        panel.visible = true
        panel.notice = ""
        panel.errorNotice = ""
        panel.clearAll()
        mouseMove(frame, 0, 0)
        waitForPolish(frame)
        wait(20)
    }

    function flush() {
        waitForPolish(frame)
        wait(40)
    }

    function cleanup() {
        panel.clearAll()
        mouseMove(frame, 0, 0)
    }

    function findAll(root, pred, out, seen, includeHidden) {
        if (!root || (!includeHidden && !root.visible) || seen.indexOf(root) >= 0)
            return out
        seen.push(root)
        if (pred(root))
            out.push(root)
        if (root.contentItem)
            findAll(root.contentItem, pred, out, seen, includeHidden)
        if (root.headerItem)
            findAll(root.headerItem, pred, out, seen, includeHidden)
        if (root.footerItem)
            findAll(root.footerItem, pred, out, seen, includeHidden)
        if (root.item)
            findAll(root.item, pred, out, seen, includeHidden)
        for (let i = 0; root.children && i < root.children.length; ++i)
            findAll(root.children[i], pred, out, seen, includeHidden)
        for (let i = 0; root.data && i < root.data.length; ++i)
            findAll(root.data[i], pred, out, seen, includeHidden)
        return out
    }

    function findByName(root, name) {
        const list = findAll(root, n => n.objectName === name, [], [], false)
        return list.length > 0 ? list[0] : null
    }

    function findAllByName(root, name, includeHidden) {
        return findAll(root, n => n.objectName === name, [], [], Boolean(includeHidden))
    }

    function findTimers(root) {
        return findAll(root, n => n instanceof Timer && !(n.parent instanceof T.ScrollBar), [], [], true)
    }

    function lin(c) {
        return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
    }

    function lum(c) {
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    function contrast(fg, bg) {
        const a = fg.a !== undefined ? fg.a : 1
        const eff = Qt.rgba(fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a), 1)
        const l1 = lum(eff)
        const l2 = lum(bg)
        return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)
    }

    function plainOf(edit) {
        return edit.getText(0, edit.length)
    }

    function cellTexts(container) {
        return findAll(container, n => n instanceof TextEdit && n.objectName === "tableCellText", [], [], true)
    }

    function nowMs() {
        return new Date(2026, 11, 26, 14, 30, 0, 0).getTime()
    }

    function test_vietnamese_styled_table_rendering_palettes_and_widths_data() {
        return [
            { tag: "366-dark", w: 366, h: 420, dark: true },
            { tag: "366-light", w: 366, h: 420, dark: false },
            { tag: "600-dark", w: 600, h: 480, dark: true },
            { tag: "600-light", w: 600, h: 480, dark: false }
        ]
    }

    function test_vietnamese_styled_table_rendering_palettes_and_widths(d) {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(d.w, d.h, d.dark)

        const md = [
            "| **Thành phần** | *Vai trò* | Điểm |",
            "| :--- | :---: | ---: |",
            "| **Bộ đệm** và *lịch sử* | `a | b` cùng **đậm *nghiêng*** | 95 |",
            "| Đường ống \\| an toàn | ***Cực nhanh*** | |",
            "| Tiếng Việt: ăâđêôơư ệồử | `cmd --flag` | 100 |"
        ].join("\n")

        panel.acceptPage({
            State: "ready",
            Next: "1:0",
            More: false,
            Delta: "",
            Blocks: [{
                ID: 1, Conversation: 1, Role: "assistant", Kind: "table",
                Text: md, Language: "",
                Message: 1, Ended: nowMs(), Millis: 2400, Status: "done", Rating: ""
            }]
        }, true)
        flush()

        // Valid Markdown table must render as styled tableBlock, not a raw "bảng" codeBlock.
        const tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1, d.tag + ": expected one rendered tableBlock")
        compare(findAllByName(panel, "codeBlock").length, 0, d.tag + ": valid table must not render as raw codeBlock")
        compare(findAllByName(panel, "codeLang").length, 0, d.tag + ": valid table must not show raw 'bảng' code bar")
        compare(findTimers(tables[0]).length, 0, d.tag + ": tableBlock must not own any Timer")
        compare(findAllByName(tables[0], "aiGlyph", true).length, 0, d.tag + ": tableBlock must not instantiate AiGlyph")

        // Prominent tinted header (semibold) and distinct alternating rows with strong contrast.
        const header = findByName(tables[0], "tableHeader")
        verify(header !== null, d.tag + ": missing tableHeader")
        verify(!Qt.colorEqual(header.color, theme.raised), d.tag + ": header tint must differ from raised surface")
        verify(!Qt.colorEqual(header.color, theme.panel), d.tag + ": header tint must differ from panel background")

        const headerEdits = cellTexts(header)
        compare(headerEdits.length, 3, d.tag + ": expected 3 header cells")
        compare(plainOf(headerEdits[0]), "Thành phần")
        compare(plainOf(headerEdits[1]), "Vai trò")
        compare(plainOf(headerEdits[2]), "Điểm")
        for (let i = 0; i < headerEdits.length; ++i) {
            compare(headerEdits[i].font.family, theme.sansFamily)
            compare(headerEdits[i].font.weight, Font.DemiBold)
            verify(contrast(headerEdits[i].color, header.color) >= 4.5,
                d.tag + ": header cell contrast >= 4.5")
        }
        compare(headerEdits[0].horizontalAlignment, TextEdit.AlignLeft)
        compare(headerEdits[1].horizontalAlignment, TextEdit.AlignHCenter)
        compare(headerEdits[2].horizontalAlignment, TextEdit.AlignRight)

        const rows = findAllByName(tables[0], "tableRow")
        compare(rows.length, 3, d.tag + ": expected 3 body rows")
        verify(!Qt.colorEqual(rows[0].color, rows[1].color), d.tag + ": alternating rows should contrast subtly")
        verify(contrast(theme.text, rows[0].color) >= 4.5, d.tag + ": body row 0 contrast >= 4.5")
        verify(contrast(theme.text, rows[1].color) >= 4.5, d.tag + ": body row 1 contrast >= 4.5")

        const r0 = cellTexts(rows[0])
        const r1 = cellTexts(rows[1])
        const r2 = cellTexts(rows[2])
        compare(r0.length, 3)
        compare(r1.length, 3)
        compare(r2.length, 3)

        // Check alignment on body cells too.
        compare(r0[0].horizontalAlignment, TextEdit.AlignLeft)
        compare(r0[1].horizontalAlignment, TextEdit.AlignHCenter)
        compare(r0[2].horizontalAlignment, TextEdit.AlignRight)

        // Check rendered plain texts (markers stripped, escaped pipe & backtick pipe preserved, empty cell empty).
        compare(plainOf(r0[0]), "Bộ đệm và lịch sử")
        compare(plainOf(r0[1]), "a | b cùng đậm nghiêng")
        compare(plainOf(r0[2]), "95")
        compare(plainOf(r1[0]), "Đường ống | an toàn")
        compare(plainOf(r1[1]), "Cực nhanh")
        compare(plainOf(r1[2]), "")
        compare(plainOf(r2[0]), "Tiếng Việt: ăâđêôơư ệồử")
        compare(plainOf(r2[1]), "cmd --flag")
        compare(plainOf(r2[2]), "100")

        // Formatting applied via safe subset on formatted cells, plain text on unformatted cells.
        compare(r0[0].textFormat, TextEdit.RichText)
        verify(r0[0].sourceMarkup.indexOf("<b>Bộ đệm</b>") >= 0 && r0[0].sourceMarkup.indexOf("<i>lịch sử</i>") >= 0)
        verify(r0[0].text.indexOf("font-weight:700") >= 0 && r0[0].text.indexOf("font-style:italic") >= 0)
        compare(r0[1].textFormat, TextEdit.RichText)
        verify(r0[1].sourceMarkup.indexOf("<font face=\"monospace\">a | b</font>") >= 0)
        verify(r0[1].sourceMarkup.indexOf("<b>đậm <i>nghiêng</i></b>") >= 0)
        compare(r0[2].textFormat, TextEdit.PlainText)
        compare(r1[1].textFormat, TextEdit.RichText)
        verify(r1[1].sourceMarkup.indexOf("<b><i>Cực nhanh</i></b>") >= 0)
        compare(r2[0].textFormat, TextEdit.PlainText)
        compare(r2[1].textFormat, TextEdit.RichText)
        verify(r2[1].sourceMarkup.indexOf("<font face=\"monospace\">cmd --flag</font>") >= 0)
        verify(r2[1].text.indexOf("monospace") >= 0)

        // Verify alignment actually positions glyphs right / center (including RichText styled cells).
        verify(headerEdits[2].positionToRectangle(headerEdits[2].length).x >= headerEdits[2].width - 2.5,
            d.tag + ": right-aligned header must sit at right edge")
        verify(r0[2].positionToRectangle(0).x > 4, d.tag + ": right-aligned body cell must shift right")
        verify(r0[2].positionToRectangle(r0[2].length).x >= r0[2].width - 2.5,
            d.tag + ": right-aligned body cell must sit at right edge")
        const h1Left = headerEdits[1].positionToRectangle(0).x
        const h1Right = headerEdits[1].positionToRectangle(headerEdits[1].length).x
        fuzzyCompare((h1Left + h1Right) / 2, headerEdits[1].width / 2, 2.5,
            d.tag + ": center-aligned rich header must center horizontally")

        // No raw separator or emphasis markers leaked into visible text.
        const allEdits = cellTexts(tables[0])
        for (let i = 0; i < allEdits.length; ++i) {
            const visible = plainOf(allEdits[i])
            verify(visible.indexOf(":---") === -1, "separator row must not appear")
            verify(visible.indexOf("**") === -1, "raw ** must not remain in " + visible)
            verify(visible.indexOf("`") === -1, "raw backtick must not remain in " + visible)
        }

        // Assistant header and answer actions stay intact and once per answer.
        compare(findAllByName(panel, "assistantLabel").length, 1)
        compare(findAllByName(panel, "answerActions").length, 1)
        const actions = findByName(panel, "answerActions")
        verify(actions.mapToItem(panel, 0, 0).y >= tables[0].mapToItem(panel, 0, tables[0].height).y,
            d.tag + ": answerActions must sit below tableBlock")

        // Raw model body preserved for counts/copies/history/cursor.
        compare(panel.blockCount, 1)
        compare(panel.countText("| :--- | :---: | ---: |"), 1)
    }

    function test_optional_outer_pipes_and_ragged_rows() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(600, 460, true)

        const md = [
            "Khóa | Ghi chú | Giá trị",
            ":--- | :---: | ---:",
            "2 * 3 * 4 | | 24",
            "Ít cột | chỉ hai",
            "Nhiều cột | giữa | ba | giữ nguyên"
        ].join("\n")

        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "table", Text: md, Language: "" }]
        }, true)
        flush()

        const table = findByName(panel, "tableBlock")
        verify(table !== null, "table without outer pipes must render styled")
        const headerEdits = cellTexts(findByName(table, "tableHeader"))
        // Expanded to 4 cols so extra cell in row 2 is never dropped.
        compare(headerEdits.length, 4)
        compare(plainOf(headerEdits[0]), "Khóa")
        compare(plainOf(headerEdits[1]), "Ghi chú")
        compare(plainOf(headerEdits[2]), "Giá trị")
        compare(plainOf(headerEdits[3]), "")

        const rows = findAllByName(table, "tableRow")
        compare(rows.length, 3)
        const r0 = cellTexts(rows[0])
        compare(plainOf(r0[0]), "2 * 3 * 4")
        compare(r0[0].textFormat, TextEdit.PlainText, "spaced asterisks must stay literal plain text")
        compare(plainOf(r0[1]), "")
        compare(plainOf(r0[2]), "24")
        const r1 = cellTexts(rows[1])
        compare(plainOf(r1[0]), "Ít cột")
        compare(plainOf(r1[1]), "chỉ hai")
        compare(plainOf(r1[2]), "")
        const r2 = cellTexts(rows[2])
        compare(plainOf(r2[3]), "giữ nguyên")
    }

    function test_hostile_html_and_pathological_sizes() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(600, 480, true)

        const hostile = [
            "| Payload | Kết quả |",
            "| :--- | :--- |",
            "| <script>alert(1)</script> | **<img src=\"https://evil.invalid/x.png\" onerror=\"x()\">** |",
            "| <a href=\"https://evil.invalid\">nhấn</a> | [liên kết](https://evil.invalid) |",
            "| `<iframe src=\"x\">` & 1 < 2 | <style>body{display:none}</style> |",
            "| " + "*".repeat(120) + " | " + "`".repeat(80) + " |"
        ].join("\n")

        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "table", Text: hostile, Language: "" }]
        }, true)
        flush()

        const table = findByName(panel, "tableBlock")
        verify(table !== null, "hostile text inside valid table must render safely as tableBlock")
        const rows = findAllByName(table, "tableRow")
        compare(rows.length, 4)

        const r0 = cellTexts(rows[0])
        const r1 = cellTexts(rows[1])
        const r2 = cellTexts(rows[2])
        const r3 = cellTexts(rows[3])
        compare(plainOf(r0[0]), "<script>alert(1)</script>")
        compare(plainOf(r0[1]), "<img src=\"https://evil.invalid/x.png\" onerror=\"x()\">")
        compare(plainOf(r1[0]), "<a href=\"https://evil.invalid\">nhấn</a>")
        compare(plainOf(r1[1]), "[liên kết](https://evil.invalid)")
        compare(plainOf(r2[0]), "<iframe src=\"x\"> & 1 < 2")
        compare(plainOf(r2[1]), "<style>body{display:none}</style>")
        compare(plainOf(r3[0]), "*".repeat(120))
        compare(plainOf(r3[1]), "`".repeat(80))

        // Verify no Image item was instantiated and no unsafe tag exists in sourceMarkup or rendered body HTML.
        compare(findAll(table, n => n instanceof Image, [], [], true).length, 0)
        const allEdits = cellTexts(table)
        const safeStrip = s => s.replace(/<\/?(?:b|i)>|<font face="monospace">|<\/font>/g, "")
        for (let i = 0; i < allEdits.length; ++i) {
            if (allEdits[i].textFormat !== TextEdit.PlainText) {
                verify(!safeStrip(allEdits[i].sourceMarkup).includes("<"),
                    "unescaped HTML tag in sourceMarkup: " + allEdits[i].sourceMarkup)
                const bodyStart = allEdits[i].text.indexOf("<body")
                const bodyHtml = bodyStart >= 0 ? allEdits[i].text.slice(bodyStart).toLowerCase() : allEdits[i].text.toLowerCase()
                for (const bad of ["<script", "<img", "<a ", "</a>", "<iframe", "<style"])
                    verify(bodyHtml.indexOf(bad) === -1, "unsafe HTML " + bad + " in rendered body: " + bodyHtml)
                const tags = bodyHtml.match(/<[^>]+>/g) || []
                for (let t = 0; t < tags.length; ++t) {
                    verify(tags[t].indexOf("onerror") === -1 && tags[t].indexOf("href=") === -1 && tags[t].indexOf("src=") === -1,
                        "unsafe attribute in rendered HTML tag: " + tags[t])
                }
            }
        }

        // Pathological row count (> 200) falls back cleanly to raw selectable TextEdit without dropping data.
        const manyLines = ["| C1 | C2 |", "| --- | --- |"]
        for (let i = 1; i <= 220; ++i)
            manyLines.push("| hàng " + i + " | giá trị " + i + " |")
        const hugeRows = manyLines.join("\n")
        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: hugeRows, Language: "" }]
        }, true)
        flush()
        compare(findAllByName(panel, "tableBlock").length, 0, "oversized row table must fall back to raw view")
        const rawEdit = findByName(panel, "blockText")
        verify(rawEdit instanceof TextEdit && rawEdit.readOnly && rawEdit.selectByMouse)
        verify(rawEdit.text.indexOf("hàng 1") >= 0 && rawEdit.text.indexOf("hàng 220") >= 0,
            "raw fallback must not drop data")

        // Pathological column count (> 32) falls back cleanly without dropping data.
        const cols = []
        const seps = []
        const vals = []
        for (let c = 1; c <= 36; ++c) {
            cols.push("C" + c)
            seps.push("---")
            vals.push("V" + c)
        }
        const wideCols = "| " + cols.join(" | ") + " |\n| " + seps.join(" | ") + " |\n| " + vals.join(" | ") + " |"
        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 3, Conversation: 1, Role: "assistant", Kind: "table", Text: wideCols, Language: "" }]
        }, true)
        flush()
        compare(findAllByName(panel, "tableBlock").length, 0, "oversized col table must fall back to raw view")
        const rawColsEdit = findByName(panel, "blockText")
        verify(rawColsEdit instanceof TextEdit && rawColsEdit.text.indexOf("V36") >= 0)
    }

    function test_small_fits_wide_scrolls_and_resize_clamps() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(366, 420, true)

        // 1. Small table fits at 366 without horizontal scrollbar.
        const smallMd = [
            "| Mục | Giá trị |",
            "| :--- | ---: |",
            "| Bộ nhớ | 12 MB |",
            "| Trạng thái | Sẵn sàng |"
        ].join("\n")
        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "table", Text: smallMd, Language: "" }]
        }, true)
        flush()

        let table = findByName(panel, "tableBlock")
        verify(table !== null)
        let flick = findByName(table, "tableFlick")
        verify(flick !== null)
        verify(flick.contentWidth <= flick.width + 0.5,
            "small table must fit without horizontal scrolling: cw=" + flick.contentWidth + " w=" + flick.width)
        let hbar = findAllByName(table, "tableHScrollBar", true)[0]
        verify(hbar !== undefined && hbar instanceof T.ScrollBar && hbar.orientation === Qt.Horizontal)
        compare(hbar.policy, C.ScrollBar.AsNeeded)
        compare(hbar.visible, false, "small table must hide horizontal scrollbar")

        // 2. Wide 5-column Vietnamese table overflows at 366, scrolls as a unit incl header, reaches last col.
        const wideMd = [
            "| Thành phần hệ thống | Chế độ hoạt động | Bộ nhớ ước tính | Ghi chú kiểm thử | Cột cuối cùng |",
            "| :--- | :--- | ---: | :--- | ---: |",
            "| **Trình kết xuất bảng** | Tối ưu từng khung hình | 2,4 MB | Hỗ trợ đầy đủ tiếng Việt | CUỐI_1 |",
            "| **Thanh cuộn ngang** | Chỉ hiện khi tràn chiều rộng | 0,8 MB | Không che hàng dữ liệu cuối | CUỐI_2 |"
        ].join("\n")
        const overflowBlocks = []
        for (let i = 1; i <= 8; ++i)
            overflowBlocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Đoạn mở đầu số " + i, Language: "" })
        overflowBlocks.push({
            ID: 9, Conversation: 1, Role: "assistant", Kind: "table", Text: wideMd, Language: "",
            Message: 9, Ended: nowMs(), Millis: 1800, Status: "done", Rating: ""
        })
        panel.acceptPage({ State: "ready", Next: overflowBlocks.length + ":0", More: false, Delta: "", Blocks: overflowBlocks }, true)
        flush()

        const transcript = findByName(panel, "transcript")
        verify(transcript.contentHeight > transcript.height + 20, "transcript must overflow vertically")
        table = findByName(panel, "tableBlock")
        verify(table !== null)
        flick = findByName(table, "tableFlick")
        const content = findByName(table, "tableContent")
        const header = findByName(table, "tableHeader")
        const rows = findAllByName(table, "tableRow")
        hbar = findAllByName(table, "tableHScrollBar", true)[0]
        verify(flick && content && header && hbar && rows.length === 2)

        verify(flick.contentWidth > flick.width + 40,
            "wide table must overflow at 366: cw=" + flick.contentWidth + " w=" + flick.width)
        compare(hbar.visible, true, "wide table must show horizontal scrollbar")
        verify(hbar.size < 1, "scrollbar size must be < 1 when overflowing")
        verify(flick.height >= content.height + hbar.height - 0.5,
            "scrollbar must have reserved non-overlapping space: flickH=" + flick.height + " need>=" + (content.height + hbar.height))
        const lastRowBottom = rows[rows.length - 1].mapToItem(flick, 0, rows[rows.length - 1].height).y
        const hbarTop = hbar.mapToItem(flick, 0, 0).y
        verify(hbarTop >= lastRowBottom - 0.5,
            "scrollbar must not overlap last row: hbarTop=" + hbarTop + " lastRowBottom=" + lastRowBottom)

        // Ordinary vertical wheel scrolls transcript and leaves table contentX at 0.
        const yBefore = transcript.contentY
        mouseWheel(flick, flick.width / 2, flick.height / 2, 0, 120)
        wait(40)
        verify(transcript.contentY < yBefore - 1, "ordinary vertical wheel must scroll transcript")
        fuzzyCompare(flick.contentX, 0, 0.5, "ordinary vertical wheel must not move table horizontally")

        // Scroll back to end so table is fully in view, then test horizontal wheel and Shift+wheel.
        panel.scrollToLatest()
        flush()
        const yAtEnd = transcript.contentY
        mouseWheel(flick, flick.width / 2, flick.height / 2, -120, 0)
        wait(20)
        verify(flick.contentX > 0, "horizontal trackpad/wheel must scroll wide table right")
        const afterHWheel = flick.contentX
        mouseWheel(flick, flick.width / 2, flick.height / 2, 0, -120, Qt.NoButton, Qt.ShiftModifier)
        wait(20)
        verify(flick.contentX > afterHWheel, "Shift+wheel must scroll wide table further right")
        fuzzyCompare(transcript.contentY, yAtEnd, 1, "horizontal/Shift+wheel must not scroll transcript vertically")

        // Dragging the horizontal scrollbar thumb scrolls the wide table right all the way to the end.
        flick.contentX = 0
        flush()
        const thumbStartX = Math.max(8, Math.min(hbar.width * hbar.size * 0.5, hbar.width - 12))
        const barY = hbar.height / 2
        mousePress(hbar, thumbStartX, barY)
        mouseMove(hbar, hbar.width - 4, barY)
        mouseRelease(hbar, hbar.width - 4, barY)
        flush()
        const maxX = flick.contentWidth - flick.width
        verify(flick.contentX > maxX * 0.7,
            "dragging horizontal scrollbar thumb must scroll near the end: cx=" + flick.contentX + " maxX=" + maxX)

        // Header and body scroll together as a unit, and scrolling to end reaches the last column cleanly.
        flick.contentX = maxX
        flush()
        const headerEdits = cellTexts(header)
        const lastHeader = headerEdits[headerEdits.length - 1]
        const lastBody = cellTexts(rows[1])[headerEdits.length - 1]
        compare(plainOf(lastHeader), "Cột cuối cùng")
        compare(plainOf(lastBody), "CUỐI_2")
        const lhRect = lastHeader.mapToItem(flick, 0, 0, lastHeader.width, lastHeader.height)
        const lbRect = lastBody.mapToItem(flick, 0, 0, lastBody.width, lastBody.height)
        verify(lhRect.x >= -0.5 && lhRect.x + lhRect.width <= flick.width + 0.5,
            "last header cell must be reachable inside viewport: x=" + lhRect.x + " r=" + (lhRect.x + lhRect.width) + " w=" + flick.width)
        verify(lbRect.x >= -0.5 && lbRect.x + lbRect.width <= flick.width + 0.5,
            "last body cell must be reachable inside viewport: x=" + lbRect.x + " r=" + (lbRect.x + lbRect.width) + " w=" + flick.width)
        // Header and body last columns stay vertically aligned with each other.
        fuzzyCompare(lhRect.x, lbRect.x, 1, "header and body must scroll together in alignment")

        // Resizing panel wider (366 -> 600) clamps contentX cleanly within new bounds.
        theme.panelWidth = 600
        frame.width = 600
        panelLoader.x = 16
        panelLoader.width = 600 - 32
        flush()
        const newMaxX = Math.max(0, flick.contentWidth - flick.width)
        verify(flick.contentX >= 0 && flick.contentX <= newMaxX + 0.5,
            "resize must clamp contentX: cx=" + flick.contentX + " maxX=" + newMaxX)

        // 3. A 4-column table that overflows at 366 and fits at 600 clamps contentX back to 0 and hides scrollbar.
        setupPanel(366, 420, false)
        const fourCol = [
            "| Thành phần | Vai trò chính | Trạng thái | Ghi chú |",
            "| :--- | :--- | :---: | :--- |",
            "| **Bảng** | Hiển thị lưới rõ ràng | Tốt | Cuộn khi hẹp |",
            "| **Thanh cuộn** | Hiện đúng lúc | Sẵn sàng | Tự ẩn khi rộng |"
        ].join("\n")
        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 20, Conversation: 1, Role: "assistant", Kind: "table", Text: fourCol, Language: "" }]
        }, true)
        flush()
        const t4 = findByName(panel, "tableBlock")
        const f4 = findByName(t4, "tableFlick")
        const hb4 = findAllByName(t4, "tableHScrollBar", true)[0]
        verify(f4.contentWidth > f4.width + 1, "4-col Vietnamese table overflows at 366")
        compare(hb4.visible, true)
        f4.contentX = f4.contentWidth - f4.width
        verify(f4.contentX > 10)
        theme.panelWidth = 600
        frame.width = 600
        panelLoader.x = 16
        panelLoader.width = 600 - 32
        flush()
        verify(f4.contentWidth <= f4.width + 0.5, "4-col table fits at 600 without horizontal scroll")
        compare(hb4.visible, false, "scrollbar must hide after resize makes table fit")
        fuzzyCompare(f4.contentX, 0, 0.5, "contentX must clamp to 0 when resized wider to fit")
    }

    function test_selection_and_hold_pauses_follow_tail() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(366, 350, true)

        const blocks = []
        for (let i = 1; i <= 6; ++i)
            blocks.push({ ID: i, Conversation: 1, Role: i % 2 ? "user" : "assistant", Kind: "text", Text: "Tin mở đầu " + i, Language: "" })
        blocks.push({
            ID: 7, Conversation: 1, Role: "assistant", Kind: "table",
            Text: "| Mục | Chi tiết |\n| :--- | :--- |\n| **Quan trọng** | Nội dung chọn thử |\n| Thứ hai | Dòng tiếp theo |",
            Language: ""
        })
        panel.acceptPage({ State: "ready", Next: "7:0", More: false, Delta: "", Blocks: blocks }, true)
        flush()
        const transcript = findByName(panel, "transcript")
        tryVerify(() => transcript.atYEnd && panel.followTail, 500)

        const table = findByName(panel, "tableBlock")
        verify(table !== null)
        const rows = findAllByName(table, "tableRow")
        const cell0 = cellTexts(rows[0])[0]
        const cell1 = cellTexts(rows[0])[1]
        const heldY = transcript.contentY

        // Double-click selection in styled cell selects stripped text and pauses followTail.
        mouseDoubleClickSequence(cell0, 12, cell0.height / 2)
        wait(30)
        verify(cell0.selectedText.length > 0, "expected selection inside styled table cell")
        verify(cell0.selectedText.indexOf("**") === -1, "selected text must not contain raw ** markers")
        compare(panel.followTail, false, "active table cell selection must pause followTail")

        // Streaming new messages must not jump while reading/selecting in table.
        panel.acceptPage({
            State: "streaming", Next: "7:200", More: false,
            Delta: "Dòng đang truyền tới rất dài.\n".repeat(8), Blocks: []
        }, false)
        flush()
        fuzzyCompare(transcript.contentY, heldY, 1, "streaming must not jump while table selection holds")
        compare(panel.hasNewMessages, true)

        // Clicking another cell clears prior selection cleanly.
        mouseClick(cell1, 8, cell1.height / 2)
        wait(30)
        compare(cell0.selectionStart, cell0.selectionEnd, "clicking another cell must clear prior cell selection")

        // Selecting and clearing while still at end resumes followTail.
        panel.scrollToLatest()
        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 8, Conversation: 1, Role: "assistant", Kind: "table",
                Text: "| Cột | Giá trị |\n| --- | --- |\n| **Chọn** | Xong |", Language: "" }]
        }, true)
        flush()
        tryVerify(() => panel.followTail, 500)
        const freshCell = cellTexts(findAllByName(findByName(panel, "tableBlock"), "tableRow")[0])[0]
        mouseDoubleClickSequence(freshCell, 10, freshCell.height / 2)
        wait(30)
        compare(panel.followTail, false)
        mouseClick(freshCell, 4, freshCell.height / 2)
        wait(30)
        compare(panel.followTail, true, "releasing selection at end must resume followTail")
    }

    function test_fallback_multiple_tables_and_other_blocks_unaffected() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(600, 560, false)

        const t1 = "| A | B |\n|---|---|\n| 1 | 2 |"
        const t2 = "| C | D |\n|---|---|\n| 3 | 4 |"
        const invalid = "a | b\n1 | 2"
        const mismatch = "| X | Y |\n|---|\n| 1 | 2 |"

        // Two independent tables in the SAME answer, plus code, diff, prose, and a separate answer with invalid table.
        panel.acceptPage({
            State: "ready", Next: "6:0", More: false, Delta: "",
            Blocks: [
                { ID: 10, Conversation: 1, Role: "assistant", Kind: "table", Text: t1, Language: "" },
                { ID: 10, Conversation: 1, Role: "assistant", Kind: "table", Text: t2, Language: "" },
                { ID: 10, Conversation: 1, Role: "assistant", Kind: "code", Text: "fmt.Println(1)", Language: "go" },
                { ID: 10, Conversation: 1, Role: "assistant", Kind: "diff", Text: "+added", Language: "diff",
                  Message: 10, Ended: nowMs(), Millis: 1200, Status: "done", Rating: "" },
                { ID: 11, Conversation: 1, Role: "assistant", Kind: "table", Text: invalid, Language: "" },
                { ID: 12, Conversation: 1, Role: "assistant", Kind: "table", Text: mismatch, Language: "",
                  Message: 12, Ended: nowMs(), Millis: 900, Status: "done", Rating: "" }
            ]
        }, true)
        flush()

        const list = findByName(panel, "transcript")
        list.positionViewAtBeginning()
        flush()

        // Answer 10 has TWO separate styled tables, NOT joined, and ONE Gemini header!
        const tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 2, "two independent tables in same answer must stay separate")
        compare(plainOf(cellTexts(findByName(tables[0], "tableHeader"))[0]), "A")
        compare(plainOf(cellTexts(findByName(tables[1], "tableHeader"))[0]), "C")

        // Code & diff blocks stay completely unaffected with their copy buttons.
        compare(findAllByName(panel, "copyCode").length, 1)
        compare(findAllByName(panel, "copyDiff").length, 1)

        // Scroll to end to check fallback invalid tables and answer actions.
        panel.scrollToLatest()
        flush()
        const invalidNode = findAll(panel, n => n.objectName === "blockText" && String(n.text) === invalid, [], [], false)[0]
        const mismatchNode = findAll(panel, n => n.objectName === "blockText" && String(n.text) === mismatch, [], [], false)[0]
        verify(invalidNode instanceof TextEdit && invalidNode.readOnly && invalidNode.selectByMouse,
            "invalid table 'a | b\\n1 | 2' must stay selectable raw TextEdit")
        verify(mismatchNode instanceof TextEdit && mismatchNode.readOnly && mismatchNode.selectByMouse,
            "mismatched separator table must fall back to selectable raw TextEdit")
        compare(panel.blockCount, 6)
    }

    function test_broker_split_long_table_and_following_prose() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(600, 560, true)

        // Build a > 4096 byte Vietnamese table and split it mid-line like panel.go splitUTF8(4096).
        const lines = ["| STT | **Tên mục** | Mô tả chi tiết |", "| ---: | :--- | :--- |"]
        for (let i = 1; i <= 55; ++i)
            lines.push("| " + i + " | **Mục số " + i + "** | Dữ liệu tiếng Việt *dài* cho hàng " + i + " giúp vượt ngưỡng 4096 byte |")
        const fullTable = lines.join("\n")
        verify(fullTable.length > 4200, "fixture must exceed 4096 bytes")
        // Cut deliberately in the middle of a row line (not on '\n').
        let cut = 3900
        while (fullTable.charAt(cut) === "\n" || fullTable.charAt(cut - 1) === "\n")
            cut++
        const chunk0 = fullTable.slice(0, cut)
        const chunk1 = fullTable.slice(cut)

        // Case A: split table followed by prose block that carries final actions.
        panel.acceptPage({
            State: "ready", Next: "3:0", More: false, Delta: "",
            Blocks: [
                { ID: 20, Conversation: 1, Role: "assistant", Kind: "table", Text: chunk0, Language: "" },
                { ID: 20, Conversation: 1, Role: "assistant", Kind: "table", Text: chunk1, Language: "" },
                { ID: 20, Conversation: 1, Role: "assistant", Kind: "text", Text: "Đoạn văn theo sau bảng dài.", Language: "",
                  Message: 20, Ended: nowMs(), Millis: 3100, Status: "done", Rating: "" }
            ]
        }, true)
        flush()

        // Row count and raw text preserved, yet rendered as ONE unified styled table + intact following prose.
        compare(panel.blockCount, 3, "blockModel row count must stay 1-to-1 with broker blocks")
        compare(panel.countText("Mục số 55"), 1)
        const tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1, "broker-split table must render as one unified tableBlock")
        compare(findAllByName(panel, "codeBlock").length, 0, "split continuation must not render as raw codeBlock")
        const rows = findAllByName(tables[0], "tableRow")
        compare(rows.length, 55, "all 55 rows must survive mid-line chunk split intact")
        compare(plainOf(cellTexts(rows[54])[1]), "Mục số 55")

        panel.scrollToLatest()
        flush()
        const prose = findAll(panel, n => n.objectName === "blockText" && String(n.text) === "Đoạn văn theo sau bảng dài.", [], [], false)
        compare(prose.length, 1, "following prose after split table must never be lost")
        compare(findAllByName(panel, "answerActions").length, 1, "actions must render once for answer")

        // Case B: split table is itself the final block carrying Status/Message on the LAST chunk.
        panel.acceptPage({
            State: "ready", Next: "2:0", More: false, Delta: "",
            Blocks: [
                { ID: 21, Conversation: 1, Role: "assistant", Kind: "table", Text: chunk0, Language: "" },
                { ID: 21, Conversation: 1, Role: "assistant", Kind: "table", Text: chunk1, Language: "",
                  Message: 21, Ended: nowMs(), Millis: 2500, Status: "done", Rating: "" }
            ]
        }, true)
        flush()
        panel.scrollToLatest()
        flush()
        const list = findByName(panel, "transcript")
        tryVerify(() => list.atYEnd, 500)
        compare(panel.blockCount, 2, "split final table keeps 2 broker blocks")
        compare(findAllByName(panel, "tableBlock").length, 1, "split final table must render one visible tableBlock")
        compare(findAllByName(panel, "answerActions").length, 1, "merged tail chunk must render one visible answerActions")
        const bActions = findByName(panel, "answerActions")
        verify(bActions.mapToItem(list, 0, 0).y < list.height, "merged tail answerActions must be in view at end")
        list.positionViewAtBeginning()
        flush()
        compare(findAllByName(panel, "assistantLabel").length, 1, "split final table must render one visible assistant header")
        const bHeader = findByName(panel, "tableHeader")
        verify(bHeader !== null && bHeader.mapToItem(list, 0, 0).y >= 0 && bHeader.mapToItem(list, 0, 0).y < list.height,
            "split final table header must be visible at beginning")
        compare(plainOf(cellTexts(bHeader)[0]), "STT")
        // Case C: oversized split table (> 32 KiB) falls back cleanly to raw selectable blocks without dropping data.
        const hugeBlocks = []
        const bigRow = "| hàng | nội dung rất dài để kiểm tra giới hạn an toàn cho bảng chia khối |\n"
        const bigHeader = "| Cột A | Cột B |\n| :--- | :--- |\n"
        const rawHuge = bigHeader + bigRow.repeat(520) + "| cuối | DÒNG_CUỐI_CÙNG |"
        verify(rawHuge.length > 34000)
        for (let pos = 0; pos < rawHuge.length; pos += 4096) {
            hugeBlocks.push({
                ID: 22, Conversation: 1, Role: "assistant", Kind: "table",
                Text: rawHuge.slice(pos, pos + 4096), Language: ""
            })
        }
        panel.acceptPage({ State: "ready", Next: hugeBlocks.length + ":0", More: false, Delta: "", Blocks: hugeBlocks }, true)
        flush()
        compare(panel.blockCount, hugeBlocks.length, "oversized split table preserves exact row count")
        compare(findAllByName(panel, "tableBlock").length, 0, "oversized split table must fall back to raw blocks")
        compare(panel.countText("DÒNG_CUỐI_CÙNG"), 1, "oversized split table must never drop data")
        panel.scrollToLatest()
        flush()
        const lastRaw = findAll(panel, n => n.objectName === "blockText" && String(n.text).indexOf("DÒNG_CUỐI_CÙNG") >= 0, [], [], false)
        verify(lastRaw.length === 1 && lastRaw[0] instanceof TextEdit && lastRaw[0].readOnly && lastRaw[0].selectByMouse)
    }

    function test_live_streaming_tail_table_and_split_continuation() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(366, 420, true)

        // 1. Live Tail arrives with header + separator first (exact markdown_stream.go behavior).
        panel.acceptPage({
            State: "streaming", Next: "1:1", More: false,
            Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "So sánh nhanh", Language: "" }],
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: "| Tiêu chí | Kết quả |\n| :--- | :--- |" }
            ] }
        }, true)
        flush()

        compare(panel.blockCount, 2)
        let tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1, "live header+separator table in Tail must render styled immediately")
        compare(findAllByName(tables[0], "tableRow").length, 0)
        compare(findByName(panel, "assistantStatus").text, "Đang trả lời…")
        compare(findAllByName(panel, "answerActions").length, 0)
        const hHeaderOnly = tables[0].height

        // 2. Tail.Append adds body rows incrementally.
        panel.acceptPage({
            State: "streaming", Next: "1:2", More: false,
            Tail: { Keep: 1, Append: "\n| **Tốc độ** | *Nhanh* |" }
        }, false)
        flush()
        tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1)
        compare(findAllByName(tables[0], "tableRow").length, 1)
        compare(plainOf(cellTexts(findAllByName(tables[0], "tableRow")[0])[0]), "Tốc độ")
        verify(tables[0].height > hHeaderOnly, "table height must grow as live rows stream in")

        // 3. Continuation chunk splits into committed chunk 0 + live Tail chunk 1, then Tail.Append grows chunk 1.
        panel.acceptPage({
            State: "streaming", Next: "2:3", More: false,
            Blocks: [{ ID: 2, Conversation: 1, Role: "assistant", Kind: "table",
                Text: "| Tiêu chí | Kết quả |\n| :--- | :--- |\n| **Tốc độ** | *Nha" }],
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: "nh* |\n| **Bộ nhớ** | `ít` |" }
            ] }
        }, false)
        flush()
        compare(panel.blockCount, 3)
        tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1, "committed + live Tail split chunks must render as one table")
        compare(findAllByName(tables[0], "tableRow").length, 2)
        compare(plainOf(cellTexts(findAllByName(tables[0], "tableRow")[0])[1]), "Nhanh")
        compare(plainOf(cellTexts(findAllByName(tables[0], "tableRow")[1])[1]), "ít")

        panel.acceptPage({
            State: "streaming", Next: "2:4", More: false,
            Tail: { Keep: 1, Append: "\n| **An toàn** | Cao |" }
        }, false)
        flush()
        tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1)
        compare(findAllByName(tables[0], "tableRow").length, 3)
        compare(plainOf(cellTexts(findAllByName(tables[0], "tableRow")[2])[0]), "An toàn")

        // 4. Finalization commits final block and shows actions once.
        panel.acceptPage({
            State: "ready", Next: "3:0", More: false,
            Blocks: [{
                ID: 2, Conversation: 1, Role: "assistant", Kind: "table",
                Text: "nh* |\n| **Bộ nhớ** | `ít` |\n| **An toàn** | Cao |",
                Message: 2, Ended: nowMs(), Millis: 1500, Status: "done", Rating: ""
            }]
        }, false)
        flush()
        compare(panel.blockCount, 3)
        tables = findAllByName(panel, "tableBlock")
        compare(tables.length, 1)
        compare(findAllByName(tables[0], "tableRow").length, 3)
        compare(findAllByName(panel, "assistantStatus").length, 0, "live status must clear when done")
        compare(findAllByName(panel, "answerActions").length, 1, "finished table answer must show actions once")
    }

    function test_tail_replace_angle_bracket_cells_never_use_raw_plain_text() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        setupPanel(600, 480, true)

        const safeStrip = s => s.replace(/<\/?(?:b|i)>|<font face="monospace">|<\/font>/g, "")
        function verifyEscapedAngleCell(edit, expectedPlain, expectStyled, label) {
            compare(plainOf(edit), expectedPlain, label + ": visible text must stay literal")
            compare(edit.textFormat, TextEdit.RichText,
                label + ": angle-bracket cell must reach switchable TextEdit as escaped RichText, never raw PlainText")
            verify(edit.sourceMarkup.length > 0 && edit.sourceMarkup.indexOf("&lt;") >= 0,
                label + ": angle-bracket cell must use escaped sourceMarkup")
            verify(!safeStrip(edit.sourceMarkup).includes("<"),
                label + ": untrusted '<' found in sourceMarkup: " + edit.sourceMarkup)
            if (!expectStyled)
                verify(edit.sourceMarkup.indexOf("<") === -1,
                    label + ": unstyled angle-bracket cell must not contain raw HTML tags in sourceMarkup: " + edit.sourceMarkup)
            const bodyStart = edit.text.indexOf("<body")
            const bodyHtml = bodyStart >= 0 ? edit.text.slice(bodyStart).toLowerCase() : edit.text.toLowerCase()
            verify(bodyHtml.indexOf("&lt;") >= 0, label + ": rendered HTML must keep '<' escaped")
            for (const bad of ["<b>", "</b>", "<i>", "</i>", "<u>", "</u>", "<script", "<img", "<iframe", "<style"])
                verify(bodyHtml.indexOf(bad) === -1, label + ": imported tag " + bad + " in rendered body: " + bodyHtml)
            if (!expectStyled) {
                verify(bodyHtml.indexOf("font-weight:700") === -1, label + ": literal <b> must not render bold")
                verify(bodyHtml.indexOf("font-style:italic") === -1, label + ": literal <i> must not render italic")
                verify(bodyHtml.indexOf("text-decoration: underline") === -1, label + ": literal <u> must not render underline")
            }
        }

        const literalHeader = "<b>Tiêu đề</b> &amp; 1 < 2"
        const literalBody0 = "<i>Nội dung</i> &lt;tag&gt; &amp; a < b"
        const literalBody1 = "<u>Gạch</u>  hai cách"
        const mdLiteral = [
            "| " + literalHeader + " | Cột thường |",
            "| :--- | :--- |",
            "| " + literalBody0 + " | Giá trị thường |",
            "| " + literalBody1 + " | **Nhấn** <x> |"
        ].join("\n")

        const mdFormatted = [
            "| **Tiêu đề đậm** | *Cột nghiêng* |",
            "| :--- | :--- |",
            "| **Nội dung đậm** và *nghiêng* | `mã < 3` |",
            "| **<span>An toàn</span>** | **42** |"
        ].join("\n")

        const mdLiteralBack = [
            "| " + literalHeader + " | Cột &amp; thường |",
            "| :--- | :--- |",
            "| " + literalBody0 + " | Giá trị thường |",
            "| " + literalBody1 + " | 42 |"
        ].join("\n")

        // Step 1: live Tail starts with literal <b>/<i>/<u> & entity markup in header and body.
        panel.acceptPage({
            State: "streaming", Next: "1:1", More: false,
            Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Kiểm tra an toàn bảng", Language: "" }],
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: mdLiteral }
            ] }
        }, true)
        flush()

        const table = findByName(panel, "tableBlock")
        verify(table !== null, "expected styled tableBlock")
        const header = findByName(table, "tableHeader")
        const rows = findAllByName(table, "tableRow")
        compare(rows.length, 2)
        const hEdits = cellTexts(header)
        const r0 = cellTexts(rows[0])
        const r1 = cellTexts(rows[1])
        compare(hEdits.length, 2)
        compare(r0.length, 2)
        compare(r1.length, 2)
        const h0 = hEdits[0], h1 = hEdits[1]
        const b00 = r0[0], b01 = r0[1], b10 = r1[0], b11 = r1[1]

        // Angle-bracket cells must already be routed via escaped RichText; ordinary plain cells stay PlainText.
        verifyEscapedAngleCell(h0, literalHeader, false, "step1 header0")
        verifyEscapedAngleCell(b00, literalBody0, false, "step1 body00")
        verify(plainOf(b10) === literalBody1 || plainOf(b10) === "<u>Gạch</u> \u00a0hai cách",
            "step1 body10: whitespace around literal tag must be retained, got: " + JSON.stringify(plainOf(b10)))
        verifyEscapedAngleCell(b10, plainOf(b10), false, "step1 body10")
        verifyEscapedAngleCell(b11, "Nhấn <x>", true, "step1 body11")
        verify(b11.sourceMarkup.indexOf("<b>Nhấn</b> &lt;x&gt;") >= 0, "step1 body11 safe bold + escaped <x>")
        compare(h1.textFormat, TextEdit.PlainText, "ordinary header cell without '<' stays PlainText")
        compare(h1.sourceMarkup, "")
        compare(plainOf(h1), "Cột thường")
        compare(b01.textFormat, TextEdit.PlainText, "ordinary body cell without '<' stays PlainText")
        compare(b01.sourceMarkup, "")
        compare(plainOf(b01), "Giá trị thường")

        // Watch every reused cell across Tail.Keep=0 transitions:
        // - PlainText must never receive untrusted '<' cell text (only Qt's empty doc stub may appear mid-flip).
        // - RichText must never interpret literal <b>/<i>/<u> markup or decode literal &amp; entities.
        const transitionViolations = []
        const watched = [
            { name: "h0", edit: h0 }, { name: "h1", edit: h1 },
            { name: "b00", edit: b00 }, { name: "b01", edit: b01 },
            { name: "b10", edit: b10 }, { name: "b11", edit: b11 }
        ]
        for (let i = 0; i < watched.length; ++i) {
            const entry = watched[i]
            const isEmptyQtStub = s => s.indexOf("<!DOCTYPE HTML") === 0 && s.indexOf("-qt-paragraph-type:empty") >= 0
            const checkState = function() {
                const t = entry.edit.text
                const p = plainOf(entry.edit)
                if (entry.edit.textFormat === TextEdit.PlainText) {
                    if (t.indexOf("<") >= 0 && !isEmptyQtStub(t))
                        transitionViolations.push(entry.name + " PlainText had '<': " + t)
                } else if (entry.edit.textFormat === TextEdit.RichText) {
                    const bIdx = t.indexOf("<body")
                    const bHtml = bIdx >= 0 ? t.slice(bIdx).toLowerCase() : t.toLowerCase()
                    if (p.indexOf("<") >= 0 && !isEmptyQtStub(p) && bHtml.indexOf("&lt;") === -1)
                        transitionViolations.push(entry.name + " RichText had unescaped '<': " + bHtml)
                    if (bHtml.indexOf("tiêu đề") >= 0 && bHtml.indexOf("tiêu đề đậm") === -1 && bHtml.indexOf("font-weight:700") >= 0)
                        transitionViolations.push(entry.name + " RichText interpreted literal <b>: " + bHtml)
                    if (bHtml.indexOf("nội dung") >= 0 && bHtml.indexOf("nội dung đậm") === -1 && bHtml.indexOf("font-style:italic") >= 0)
                        transitionViolations.push(entry.name + " RichText interpreted literal <i>: " + bHtml)
                    if (bHtml.indexOf("gạch") >= 0 && bHtml.indexOf("text-decoration: underline") >= 0)
                        transitionViolations.push(entry.name + " RichText interpreted literal <u>: " + bHtml)
                }
            }
            entry.edit.textChanged.connect(checkState)
            entry.edit.textFormatChanged.connect(checkState)
        }

        // Step 2: Tail.Keep=0 replaces same-shape table with formatted bold/italic/code cells.
        panel.acceptPage({
            State: "streaming", Next: "1:2", More: false,
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: mdFormatted }
            ] }
        }, false)
        flush()

        // Same cell TextEdit instances are reused in place for the same-shape table.
        compare(cellTexts(header)[0], h0, "step2 must reuse header0 TextEdit")
        compare(cellTexts(header)[1], h1, "step2 must reuse header1 TextEdit")
        compare(cellTexts(rows[0])[0], b00, "step2 must reuse body00 TextEdit")
        compare(cellTexts(rows[0])[1], b01, "step2 must reuse body01 TextEdit")
        compare(cellTexts(rows[1])[0], b10, "step2 must reuse body10 TextEdit")
        compare(cellTexts(rows[1])[1], b11, "step2 must reuse body11 TextEdit")

        compare(h0.textFormat, TextEdit.RichText)
        compare(plainOf(h0), "Tiêu đề đậm")
        verify(h0.sourceMarkup === "<b>Tiêu đề đậm</b>" && h0.text.indexOf("font-weight:700") >= 0)
        compare(h1.textFormat, TextEdit.RichText)
        compare(plainOf(h1), "Cột nghiêng")
        verify(h1.sourceMarkup === "<i>Cột nghiêng</i>" && h1.text.indexOf("font-style:italic") >= 0)
        compare(b00.textFormat, TextEdit.RichText)
        compare(plainOf(b00), "Nội dung đậm và nghiêng")
        verify(b00.sourceMarkup.indexOf("<b>Nội dung đậm</b>") >= 0 && b00.sourceMarkup.indexOf("<i>nghiêng</i>") >= 0)
        verifyEscapedAngleCell(b01, "mã < 3", true, "step2 body01")
        verify(b01.sourceMarkup === "<font face=\"monospace\">mã &lt; 3</font>" && b01.text.indexOf("monospace") >= 0)
        verifyEscapedAngleCell(b10, "<span>An toàn</span>", true, "step2 body10")
        verify(b10.sourceMarkup === "<b>&lt;span&gt;An toàn&lt;/span&gt;</b>" && b10.text.indexOf("font-weight:700") >= 0)
        compare(b11.textFormat, TextEdit.RichText)
        compare(plainOf(b11), "42")
        verify(b11.sourceMarkup === "<b>42</b>")

        // Step 3: Tail.Keep=0 transitions same-shape table back from bold/italic/code to literal markup & entities.
        panel.acceptPage({
            State: "streaming", Next: "1:3", More: false,
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "table", Text: mdLiteralBack }
            ] }
        }, false)
        flush()

        compare(cellTexts(header)[0], h0, "step3 must reuse header0 TextEdit")
        compare(cellTexts(rows[0])[0], b00, "step3 must reuse body00 TextEdit")
        verifyEscapedAngleCell(h0, literalHeader, false, "step3 header0")
        verifyEscapedAngleCell(b00, literalBody0, false, "step3 body00")
        verify(plainOf(b10) === literalBody1 || plainOf(b10) === "<u>Gạch</u> \u00a0hai cách",
            "step3 body10: whitespace around literal tag must be retained, got: " + JSON.stringify(plainOf(b10)))
        verifyEscapedAngleCell(b10, plainOf(b10), false, "step3 body10")

        // Entity-only and ordinary cells returning from RichText to PlainText stay literal without HTML leakage.
        compare(h1.textFormat, TextEdit.PlainText)
        compare(h1.sourceMarkup, "")
        compare(plainOf(h1), "Cột &amp; thường")
        compare(b01.textFormat, TextEdit.PlainText)
        compare(b01.sourceMarkup, "")
        compare(plainOf(b01), "Giá trị thường")
        compare(b11.textFormat, TextEdit.PlainText)
        compare(b11.sourceMarkup, "")
        compare(plainOf(b11), "42")

        // Zero unsafe intermediate states across all transitions, and no Image items created.
        compare(transitionViolations.length, 0, "unsafe transition state observed: " + transitionViolations.join("; "))
        compare(findAll(table, n => n instanceof Image, [], [], true).length, 0)

        // Selection in both header and body yields exact literal markup and entity text.
        h0.selectAll()
        compare(h0.selectedText, literalHeader, "header selection must return literal markup and entity text")
        h0.deselect()
        b00.selectAll()
        compare(b00.selectedText, literalBody0, "body selection must return literal markup and entity text")
        b00.deselect()
    }
}
