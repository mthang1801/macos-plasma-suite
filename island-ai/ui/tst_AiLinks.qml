import QtQuick
import QtTest

TestCase {
    id: tc
    name: "AiLinks"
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
        height: 440

        Loader {
            id: panelLoader
            x: 12
            y: 12
            width: 342
            height: 416
        }
    }

    readonly property var panel: panelLoader.item

    function initTestCase() {
        const comp = Qt.createComponent("AgentPanel.qml")
        verify(comp.status === Component.Ready, "AgentPanel compile error: " + comp.errorString())
        panelLoader.setSource("AgentPanel.qml", { theme: theme })
        tryVerify(() => panelLoader.status === Loader.Ready, 2000)
    }

    function setupPanel(w, h, dark, opened) {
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
        // Inject spy before rendering so automatic opens are caught and real launch is impossible.
        if (opened && typeof panel.openUrl === "function")
            panel.openUrl = function(url) { opened.push(String(url)) }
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
        if (panel)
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

    function findBlockTexts() {
        return findAll(panel, n => n.objectName === "blockText", [], [], false)
    }

    function findLinkPoint(textItem, expectedHref) {
        if (!textItem || typeof textItem.linkAt !== "function")
            return null
        for (let y = 4; y < textItem.height; y += 4) {
            let runStart = -1
            let runEnd = -1
            for (let x = 2; x < textItem.width; x += 3) {
                if (textItem.linkAt(x, y) === expectedHref) {
                    if (runStart < 0)
                        runStart = x
                    runEnd = x
                } else if (runStart >= 0) {
                    break
                }
            }
            if (runStart >= 0)
                return { x: Math.round((runStart + runEnd) / 2), y: y }
        }
        return null
    }

    function findNonLinkPoint(textItem) {
        if (!textItem || typeof textItem.linkAt !== "function")
            return { x: 4, y: 6 }
        for (let y = 4; y < textItem.height; y += 5) {
            for (let x = 2; x < textItem.width; x += 4) {
                if (textItem.linkAt(x, y) === "")
                    return { x: x, y: y }
            }
        }
        return null
    }

    function hasAnyLinkAt(textItem) {
        if (!textItem || typeof textItem.linkAt !== "function")
            return false
        for (let y = 3; y < textItem.height; y += 5) {
            for (let x = 2; x < textItem.width; x += 5) {
                if (textItem.linkAt(x, y) !== "")
                    return true
            }
        }
        return false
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

    function test_four_long_source_links_render_click_and_hover_data() {
        return [
            { tag: "366-dark", w: 366, h: 440, dark: true },
            { tag: "366-light", w: 366, h: 440, dark: false },
            { tag: "600-dark", w: 600, h: 440, dark: true }
        ]
    }

    function test_four_long_source_links_render_click_and_hover(d) {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        const opened = []
        setupPanel(d.w, d.h, d.dark, opened)

        const url0 = "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZIYQFMUD6w1Mq9aZrPQV6vCzMIXClWn-2NXKufz3k7dkoCOrbwpQ1iOGW7xxlY_Lwwnl3Cwzk7SQBhJBM-0sH4SujfVxV8elKPCGZAFfBooXx7U3PSdmJNv0F2llbLblQAGE1y9XzkN74awXmbmTb4N5ZF8f4xpA1NmQURo_YXvldDpTL-I7rO"
        const url1 = "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZIYQEJjhSoIiUmxE8aSj_Dd6Iq-kTql4A58ZAlQjpRWX9G-fcYWztObkAO_d8yOOimTkflnvSrVXkh_2Z-DtUFESSDEYixfchMrF4ZihwRGZmi-jUmWQJg9HrdjjDBkdxhGZd_OJtvGN2LRhPVVgWwcsb-BCj-8CAf5M5yYA=="
        const url2 = "https://example.org/path"
        const url3Escaped = "https://example.org/forecast?lang=vi&amp;t=3"
        const url3Decoded = "https://example.org/forecast?lang=vi&t=3"

        const raw = "Nguồn: [AccuWeather](" + url0 + "), [NCHMF](" + url1 + "), [Met Office](" + url2 + "), [Dự Báo Thời Tiết](" + url3Escaped + ")."

        panel.acceptPage({
            State: "ready", Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: raw, Language: "" }]
        }, true)
        flush()

        // Rendering must never open any URL automatically.
        compare(opened.length, 0, d.tag + ": rendering must not trigger openUrl")

        const nodes = findBlockTexts()
        compare(nodes.length, 1, d.tag + ": expected one visible prose blockText")
        const node = nodes[0]
        verify(node instanceof Text && !(node instanceof TextEdit), d.tag + ": prose must render as Text")
        compare(node.textFormat, Text.StyledText, d.tag + ": prose must use Text.StyledText")

        // Compact display with synthetic numeric anchors only; never put untrusted URLs into markup.
        const expectedMarkup = "Nguồn: <a href=\"0\">AccuWeather</a>, <a href=\"1\">NCHMF</a>, <a href=\"2\">Met Office</a>, <a href=\"3\">Dự Báo Thời Tiết</a>."
        compare(node.text, expectedMarkup, d.tag + ": expected compact linked labels with numeric anchors")
        verify(node.text.indexOf("vertexaisearch.cloud.google.com") === -1, d.tag + ": untrusted URL must never enter markup")
        verify(node.text.indexOf("example.org") === -1, d.tag + ": destination URL must never enter markup")
        verify(node.text.indexOf("https://") === -1, d.tag + ": scheme must never enter markup")

        // Accent color, distinguishable from body text, and legible contrast.
        verify(Qt.colorEqual(node.linkColor, theme.accent), d.tag + ": linkColor must use theme.accent")
        verify(!Qt.colorEqual(node.linkColor, node.color), d.tag + ": linkColor must differ from prose text color")
        verify(contrast(node.linkColor, theme.panel) >= 4.5, d.tag + ": link accent contrast must be >= 4.5")
        verify(node.implicitHeight <= theme.bodyLine * 3 + 2,
            d.tag + ": compact labels must fit within <=3 lines, got h=" + node.implicitHeight)

        // Original model must remain untouched for countText/copy/export.
        compare(panel.countText("AUZIYQFMUD6w1Mq9aZrPQV6vCzMIXClWn"), 1, d.tag + ": original URL must stay in blockModel")
        compare(panel.countText("lang=vi&amp;t=3"), 1, d.tag + ": original escaped query must stay in blockModel")

        // Spy must be present before any click so tests can never launch externally.
        verify(typeof panel.openUrl === "function", d.tag + ": AgentPanel must expose injectable openUrl spy")
        panel.openUrl = function(url) { opened.push(String(url)) }

        const pt0 = findLinkPoint(node, "0")
        const pt1 = findLinkPoint(node, "1")
        const pt2 = findLinkPoint(node, "2")
        const pt3 = findLinkPoint(node, "3")
        verify(pt0 !== null, d.tag + ": anchor 0 (AccuWeather) must be hit-testable")
        verify(pt1 !== null, d.tag + ": anchor 1 (NCHMF) must be hit-testable")
        verify(pt2 !== null, d.tag + ": anchor 2 (Met Office) must be hit-testable")
        verify(pt3 !== null, d.tag + ": anchor 3 (Dự Báo Thời Tiết) must be hit-testable")

        // Hover shows hand cursor and never opens externally.
        mouseMove(node, pt0.x, pt0.y)
        wait(20)
        compare(node.hoveredLink, "0", d.tag + ": hovering AccuWeather should report hoveredLink 0")
        const hoverHandlers = findAll(node, n => n.objectName === "linkHover", [], [], true)
        verify(hoverHandlers.length === 1 && hoverHandlers[0].cursorShape === Qt.PointingHandCursor,
            d.tag + ": hovering a link should show PointingHandCursor")
        compare(opened.length, 0, d.tag + ": hovering must never open URL")

        // Click rendered AccuWeather label -> opens original URL0 exactly once.
        mouseClick(node, pt0.x, pt0.y)
        wait(20)
        compare(opened.length, 1, d.tag + ": clicking AccuWeather must open once")
        compare(opened[0], url0, d.tag + ": AccuWeather click must open exact original redirect URL")

        // Click rendered NCHMF label (underscores, hyphens, base64 ==) -> opens URL1 once.
        mouseClick(node, pt1.x, pt1.y)
        wait(20)
        compare(opened.length, 2, d.tag + ": clicking NCHMF must open once")
        compare(opened[1], url1, d.tag + ": NCHMF click must preserve base64 == and underscores")

        // Click rendered Vietnamese label -> opens decoded query URL once.
        mouseClick(node, pt3.x, pt3.y)
        wait(20)
        compare(opened.length, 3, d.tag + ": clicking Dự Báo Thời Tiết must open once")
        compare(opened[2], url3Decoded, d.tag + ": query &amp; must decode once to &")

        // Clicking plain prefix ("Nguồn:") opens nothing.
        const plainPt = findNonLinkPoint(node)
        verify(plainPt !== null)
        mouseClick(node, plainPt.x, plainPt.y)
        wait(20)
        compare(opened.length, 3, d.tag + ": clicking non-link text must not open anything")
    }

    function test_second_link_mapping_query_variants_kinds_and_history() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        const opened = []
        setupPanel(600, 540, true, opened)

        const blocks = [
            {
                ID: 1, Conversation: 1, Role: "assistant", Kind: "heading",
                Text: "Tổng hợp [Nguồn Chính](https://example.org/head?a=1&amp;b=2)", Language: ""
            },
            {
                ID: 1, Conversation: 1, Role: "assistant", Kind: "list",
                Text: "<b>Xem</b> [Wiki Hà Nội](https://en.wikipedia.org/wiki/Hanoi_(disambiguation)) và [Báo cáo](https://example.org/r?p=1&amp;amp;q=a%20b)", Language: ""
            },
            {
                ID: 1, Conversation: 1, Role: "assistant", Kind: "text",
                Text: "[Một](https://example.org/one)[Hai](http://localhost:8080/two?k=v&amp;x=9)<br>[<i>Nghiêng</i>](https://example.org:8443/a_b-c%C3%AA==)", Language: ""
            }
        ]

        panel.acceptPage({ State: "ready", Next: "3:0", More: false, Delta: "", Blocks: blocks }, true)
        flush()
        compare(opened.length, 0, "no automatic open on multi-block render")
        verify(typeof panel.openUrl === "function", "AgentPanel must expose injectable openUrl spy")
        panel.openUrl = function(url) { opened.push(String(url)) }

        const nodes = findBlockTexts()
        compare(nodes.length, 3, "expected heading, list, and text blocks")

        // Heading block.
        compare(nodes[0].text, "Tổng hợp <a href=\"0\">Nguồn Chính</a>")
        const hPt = findLinkPoint(nodes[0], "0")
        verify(hPt !== null, "heading link must be clickable")
        mouseClick(nodes[0], hPt.x, hPt.y)
        wait(20)
        compare(opened.length, 1)
        compare(opened[0], "https://example.org/head?a=1&b=2")

        // List block: balanced parens + second link with &amp;amp; decoded ONCE + percent %20 + preserved <b>.
        compare(nodes[1].text, "<b>Xem</b> <a href=\"0\">Wiki Hà Nội</a> và <a href=\"1\">Báo cáo</a>")
        const listPt0 = findLinkPoint(nodes[1], "0")
        const listPt1 = findLinkPoint(nodes[1], "1")
        verify(listPt0 !== null && listPt1 !== null, "both list links must be hit-testable")
        mouseClick(nodes[1], listPt0.x, listPt0.y)
        wait(20)
        compare(opened[1], "https://en.wikipedia.org/wiki/Hanoi_(disambiguation)")
        mouseClick(nodes[1], listPt1.x, listPt1.y)
        wait(20)
        compare(opened[2], "https://example.org/r?p=1&amp;q=a%20b", "&amp; must decode once, not recursively")

        // Adjacent links, http://localhost:port, <br>, and italic inside label.
        compare(nodes[2].text, "<a href=\"0\">Một</a><a href=\"1\">Hai</a><br><a href=\"2\"><i>Nghiêng</i></a>")
        const adjPt0 = findLinkPoint(nodes[2], "0")
        const adjPt1 = findLinkPoint(nodes[2], "1")
        const adjPt2 = findLinkPoint(nodes[2], "2")
        verify(adjPt0 !== null && adjPt1 !== null && adjPt2 !== null, "adjacent and <br>-separated links must hit-test")
        mouseClick(nodes[2], adjPt1.x, adjPt1.y)
        wait(20)
        compare(opened[3], "http://localhost:8080/two?k=v&x=9")
        mouseClick(nodes[2], adjPt2.x, adjPt2.y)
        wait(20)
        compare(opened[4], "https://example.org:8443/a_b-c%C3%AA==")

        // History replay (Reset: true) re-renders cleanly and maps to history URLs.
        panel.acceptPage({
            State: "ready", Reset: true, Next: "1:0", More: false, Delta: "",
            Blocks: [{
                ID: 9, Conversation: 2, Role: "assistant", Kind: "text",
                Text: "Lịch sử: [Lưu trữ](https://example.org/history?page=2&amp;ok=1).", Language: ""
            }]
        }, true)
        flush()
        compare(opened.length, 5, "history replay must not open URLs automatically")
        const histNodes = findBlockTexts()
        compare(histNodes.length, 1)
        compare(histNodes[0].text, "Lịch sử: <a href=\"0\">Lưu trữ</a>.")
        const histPt = findLinkPoint(histNodes[0], "0")
        verify(histPt !== null)
        mouseClick(histNodes[0], histPt.x, histPt.y)
        wait(20)
        compare(opened.length, 6)
        compare(opened[5], "https://example.org/history?page=2&ok=1")
    }

    function test_streaming_incomplete_then_complete_and_replacement() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        const opened = []
        setupPanel(366, 420, true, opened)

        // 1. Live streaming Tail starts with an incomplete Markdown link.
        const partial = "Nguồn: [AccuWeather](https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZI"
        panel.acceptPage({
            State: "streaming", Next: "1:1", More: false,
            Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Thời tiết?", Language: "" }],
            Tail: { Keep: 0, Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: partial }
            ] }
        }, true)
        flush()

        compare(opened.length, 0, "incomplete live link must never open")
        let nodes = findBlockTexts()
        compare(nodes.length, 2)
        let liveNode = nodes[1]
        compare(liveNode.text, partial, "incomplete link must stay readable and untransformed")
        compare(hasAnyLinkAt(liveNode), false, "incomplete link must be inert")

        verify(typeof panel.openUrl === "function", "AgentPanel must expose injectable openUrl spy")
        panel.openUrl = function(url) { opened.push(String(url)) }
        mouseClick(liveNode, 40, 8)
        wait(20)
        compare(opened.length, 0, "clicking incomplete link must not open")

        // 2. Tail.Append completes the link live in place.
        panel.acceptPage({
            State: "streaming", Next: "1:2", More: false,
            Tail: { Keep: 1, Append: "YQ_live-99==)." }
        }, false)
        flush()
        compare(opened.length, 0, "completing link during stream must not auto-open")
        nodes = findBlockTexts()
        liveNode = nodes[1]
        compare(liveNode.text, "Nguồn: <a href=\"0\">AccuWeather</a>.")
        const livePt = findLinkPoint(liveNode, "0")
        verify(livePt !== null, "completed streamed link must be clickable")
        mouseClick(liveNode, livePt.x, livePt.y)
        wait(20)
        compare(opened.length, 1)
        compare(opened[0], "https://vertexaisearch.cloud.google.com/grounding-api-redirect/AUZIYQ_live-99==")

        // 3. Committed replacement updates both display text and per-Text URL map (no stale URL).
        panel.acceptPage({
            State: "ready", Next: "2:0", More: false, Delta: "",
            Blocks: [{
                ID: 2, Conversation: 1, Role: "assistant", Kind: "text",
                Text: "Nguồn mới: [NCHMF](https://example.org/final?s=1&amp;r=2).",
                Message: 2, Ended: 1700000000000, Millis: 500, Status: "done"
            }]
        }, false)
        flush()
        compare(opened.length, 1, "replacement must not auto-open")
        nodes = findBlockTexts()
        const finalNode = nodes[1]
        compare(finalNode.text, "Nguồn mới: <a href=\"0\">NCHMF</a>.")
        const repPt = findLinkPoint(finalNode, "0")
        verify(repPt !== null)
        mouseClick(finalNode, repPt.x, repPt.y)
        wait(20)
        compare(opened.length, 2)
        compare(opened[1], "https://example.org/final?s=1&r=2", "replacement must map anchor 0 to new URL")

        // 4. Replacing with link-free prose clears anchors completely.
        panel.acceptPage({
            State: "ready", Reset: true, Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 3, Conversation: 2, Role: "assistant", Kind: "text", Text: "Không có liên kết.", Language: "" }]
        }, true)
        flush()
        nodes = findBlockTexts()
        compare(nodes.length, 1)
        compare(nodes[0].text, "Không có liên kết.")
        compare(hasAnyLinkAt(nodes[0]), false)
        mouseClick(nodes[0], 20, 8)
        wait(20)
        compare(opened.length, 2)
    }

    function test_unsafe_malformed_escaped_images_code_and_raw_html_inert() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        const opened = []
        setupPanel(600, 540, true, opened)

        const cases = [
            { name: "javascript", text: "[JS](javascript:alert(1))", styled: true },
            { name: "data", text: "[Data](data:text/html,hi)", styled: true },
            { name: "file", text: "[File](file:///etc/passwd)", styled: true },
            { name: "mailto", text: "[Mail](mailto:a@example.org)", styled: true },
            { name: "ftp", text: "[FTP](ftp://example.org/a)", styled: true },
            { name: "empty-host", text: "[Empty](https:///path)", styled: true },
            { name: "scheme-only", text: "[None](https://)", styled: true },
            { name: "proto-rel", text: "[Rel](//example.org/a)", styled: true },
            { name: "no-slashes", text: "[Bad](http:example.org/a)", styled: true },
            { name: "single-host", text: "[Host](https://notadomain/a)", styled: true },
            { name: "bad-hyphen-host", text: "[Hyphen](https://-bad.org/a)", styled: true },
            { name: "bad-port", text: "[Port](https://example.org:99999/a)", styled: true },
            { name: "userinfo", text: "[User](https://user:pass@example.org/a)", styled: true },
            { name: "space", text: "[Space](https://example.org/a b)", styled: true },
            { name: "tab", text: "[Tab](https://example.org/a\tb)", styled: true },
            { name: "control", text: "[Ctrl](https://example.org/a\u0007b)", styled: true },
            { name: "raw-dquote", text: "[Quote](https://example.org/a\"b)", styled: true },
            { name: "escaped-dquote", text: "[GoQuote](https://example.org/a&#34;b)", styled: true },
            { name: "escaped-squote", text: "[GoSQuote](https://example.org/a&#39;b)", styled: true },
            { name: "title-attr", text: "[Title](https://example.org/a &#34;tip&#34;)", styled: true },
            { name: "escaped-markup", text: "[Tag](https://example.org/a&lt;b&gt;)", styled: true },
            { name: "backslash", text: "[Slash](https://example.org\\evil)", styled: true },
            { name: "bad-percent", text: "[Pct](https://example.org/%ZZ)", styled: true },
            { name: "unbalanced-paren", text: "[Paren](https://example.org/a(b)", styled: true },
            { name: "empty-label", text: "[](https://example.org/empty)", styled: true },
            { name: "blank-label", text: "[   ](https://example.org/blank)", styled: true },
            { name: "image", text: "![Logo](https://example.org/logo.png)", styled: true },
            { name: "linked-image", text: "[![Logo](https://example.org/a.png)](https://example.org/b)", styled: true },
            { name: "escaped-open", text: "\\[AccuWeather](https://example.org/esc)", styled: true },
            { name: "escaped-close", text: "[AccuWeather\\](https://example.org/esc)", styled: true },
            { name: "escaped-paren", text: "[AccuWeather]\\(https://example.org/esc)", styled: true },
            { name: "inline-code", text: "<font face=\"monospace\">[InCode](https://example.org/code)</font>", styled: true },
            { name: "escaped-raw-html", text: "&lt;a href=&#34;https://example.org/raw&#34;&gt;Raw&lt;/a&gt;", styled: true },
            { name: "raw-html-anchor", text: "<a href=\"https://example.org/raw\">Raw</a>", styled: false },
            { name: "raw-html-img", text: "<img src=\"https://example.org/x.png\">[Good](https://example.org/ok)", styled: false },
            { name: "cross-tag", text: "<b>đầu [giữa</b>](https://example.org/cross)", styled: true }
        ]

        verify(typeof panel.openUrl === "function", "AgentPanel must expose injectable openUrl spy")
        panel.openUrl = function(url) { opened.push(String(url)) }

        for (let i = 0; i < cases.length; ++i) {
            const c = cases[i]
            panel.acceptPage({
                State: "ready", Reset: true, Next: "1:0", More: false, Delta: "",
                Blocks: [{ ID: i + 1, Conversation: 1, Role: "assistant", Kind: "text", Text: c.text, Language: "" }]
            }, true)
            flush()
            const nodes = findBlockTexts()
            compare(nodes.length, 1, c.name + ": expected one blockText")
            compare(nodes[0].textFormat, c.styled ? Text.StyledText : Text.PlainText, c.name + ": unexpected textFormat")
            compare(nodes[0].text, c.text, c.name + ": unsafe/unsupported syntax must remain unmodified")
            compare(hasAnyLinkAt(nodes[0]), false, c.name + ": must have zero clickable links")
            compare(findAll(panel, n => n instanceof Image, [], [], true).length, 0, c.name + ": no Image may be created")
            mouseClick(nodes[0], Math.min(24, Math.max(2, nodes[0].width / 2)), 8)
            wait(10)
            compare(opened.length, 0, c.name + ": clicking must not open anything")
        }

        // Mixed paragraph: unsafe & inline-code links stay literal/inert while safe link works.
        const mixed = "[Bad](javascript:alert(1)), <font face=\"monospace\">[Code](https://example.org/c)</font>, và [Good](https://example.org/ok)."
        panel.acceptPage({
            State: "ready", Reset: true, Next: "1:0", More: false, Delta: "",
            Blocks: [{ ID: 99, Conversation: 1, Role: "assistant", Kind: "text", Text: mixed, Language: "" }]
        }, true)
        flush()
        const mNode = findBlockTexts()[0]
        compare(mNode.text, "[Bad](javascript:alert(1)), <font face=\"monospace\">[Code](https://example.org/c)</font>, và <a href=\"0\">Good</a>.")
        const goodPt = findLinkPoint(mNode, "0")
        verify(goodPt !== null, "safe link after rejected/code links must be clickable")
        mouseClick(mNode, goodPt.x, goodPt.y)
        wait(20)
        compare(opened.length, 1)
        compare(opened[0], "https://example.org/ok")
    }

    function test_user_code_table_plain_untouched_and_scrolling_preserved() {
        failOnWarning(/Binding loop|TypeError|ReferenceError|QQmlVMEMetaObject|Cannot read|Cannot assign/)
        const opened = []
        setupPanel(600, 420, false, opened)

        const sample = "[AccuWeather](https://example.org/nope)"
        const tableMd = "| Nguồn | Link |\n| :--- | :--- |\n| A | " + sample + " |"

        panel.acceptPage({
            State: "ready", Next: "5:0", More: false, Delta: "",
            Blocks: [
                { ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: sample, Language: "" },
                { ID: 2, Conversation: 1, Role: "notice", Kind: "text", Text: sample, Language: "" },
                { ID: 3, Conversation: 1, Role: "assistant", Kind: "code", Text: sample, Language: "md" },
                { ID: 4, Conversation: 1, Role: "assistant", Kind: "plain", Text: sample, Language: "" },
                { ID: 5, Conversation: 1, Role: "assistant", Kind: "table", Text: tableMd, Language: "" }
            ]
        }, true)
        flush()
        compare(opened.length, 0, "non-eligible blocks must never auto-open")
        verify(typeof panel.openUrl === "function", "AgentPanel must expose injectable openUrl spy")
        panel.openUrl = function(url) { opened.push(String(url)) }

        const list = findByName(panel, "transcript")
        list.positionViewAtBeginning()
        flush()
        const topTexts = findBlockTexts()
        verify(topTexts.length >= 3, "expected user, notice, and code blocks visible")
        for (let i = 0; i < topTexts.length; ++i) {
            compare(topTexts[i].text, sample, "user/notice/code/plain must stay untransformed")
            if (topTexts[i] instanceof Text)
                compare(hasAnyLinkAt(topTexts[i]), false, "non-eligible Text must stay inert")
            mouseClick(topTexts[i], 16, 8)
            wait(10)
        }
        compare(opened.length, 0, "clicking user/notice/code/plain must not open URL")

        // Table must remain rendered by AiTableBlock with literal link text (not transformed).
        list.positionViewAtEnd()
        flush()
        const table = findByName(panel, "tableBlock")
        verify(table !== null, "table must keep AiTableBlock rendering")
        const cellEdits = findAll(table, n => n instanceof TextEdit && n.objectName === "tableCellText", [], [], true)
        verify(cellEdits.some(c => c.getText(0, c.length) === sample), "table cell must preserve literal link text")
        compare(opened.length, 0)

        // Wheel scrolling over linked prose must scroll the transcript and never open links.
        const scrollBlocks = []
        for (let k = 1; k <= 16; ++k) {
            scrollBlocks.push({
                ID: k, Conversation: 2, Role: "assistant", Kind: "text",
                Text: "Dòng " + k + ": [Nguồn " + k + "](https://example.org/scroll/" + k + ") kiểm tra cuộn.", Language: ""
            })
        }
        panel.acceptPage({ State: "ready", Reset: true, Next: scrollBlocks.length + ":0", More: false, Delta: "", Blocks: scrollBlocks }, true)
        flush()
        verify(list.contentHeight > list.height + 40, "scroll fixture must overflow")
        panel.scrollToLatest()
        flush()
        const yBefore = list.contentY
        const visibleLinks = findBlockTexts()
        const targetText = visibleLinks[visibleLinks.length - 1]
        const pt = findLinkPoint(targetText, "0")
        verify(pt !== null, "visible scroll row should have a rendered link")
        mouseWheel(targetText, pt.x, pt.y, 0, 240)
        wait(40)
        verify(list.contentY < yBefore - 1, "wheel over linked prose must still scroll transcript")
        compare(opened.length, 0, "scrolling over linked prose must never open URL")
    }
}
