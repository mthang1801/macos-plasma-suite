import QtQuick
import QtQuick.Layouts
import QtQuick.Templates as T
import QtTest

Item {
    id: scene
    width: 440; height: 600
    readonly property var chat: loader.item

    T.Control {
        id: host
        width: 300
        height: popupLayout.implicitHeight
        padding: 0
        property color bgColor: "#ffffff"
        background: Rectangle { color: host.bgColor }
        ColumnLayout {
            id: popupLayout
            width: parent.width
            Loader { id: loader; Layout.fillWidth: true }
        }
    }

    TestCase {
        name: "TrialGeometry"
        when: windowShown

        function isTextNode(n) { return n instanceof Text || n instanceof TextEdit }
        function findAll(node, pred, out, seen) {
            if (!node || !node.visible || seen.indexOf(node) !== -1) return out
            seen.push(node)
            if (pred(node)) out.push(node)
            if (node.contentItem) findAll(node.contentItem, pred, out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i)
                findAll(node.children[i], pred, out, seen)
            return out
        }
        function findTimers(node, out, seen) {
            if (!node || seen.indexOf(node) !== -1) return out
            seen.push(node)
            // Styled scroll bars own their fade timers (org.kde.desktop).
            if (node instanceof T.ScrollBar) return out
            if (node instanceof Timer) out.push(node)
            if (node.contentItem) findTimers(node.contentItem, out, seen)
            for (let i = 0; node.data && i < node.data.length; ++i) findTimers(node.data[i], out, seen)
            for (let i = 0; node.children && i < node.children.length; ++i) findTimers(node.children[i], out, seen)
            return out
        }
        function verifyNoTimers() {
            let ts = findTimers(chat, [], [])
            for (let i = 0; i < ts.length; ++i)
                if (ts[i].objectName === "tailLayout")
                    tryCompare(ts[i], "running", false, 500)
                else
                    verify(!ts[i].running, "Polling timer must not run when transportEnabled is false")
        }
        function textOf(node) {
            let parts = []
            if (node.text !== undefined) parts.push(String(node.text))
            if (node.Accessible && node.Accessible.name) parts.push(String(node.Accessible.name))
            let ts = findAll(node, isTextNode, [], [])
            for (let i = 0; i < ts.length; ++i)
                if (ts[i] !== node && ts[i].text !== undefined) parts.push(String(ts[i].text))
            return parts.join(" ").replace(/<[^>]+>/g, "")
        }
        function hasText(root, needle, icase) {
            let want = icase ? needle.toLowerCase() : needle
            return findAll(root, n => {
                let s = (isTextNode(n) && n.text !== undefined ? String(n.text) : "")
                    + " " + (n.Accessible && n.Accessible.name ? String(n.Accessible.name) : "")
                s = s.replace(/<[^>]+>/g, "")
                return (icase ? s.toLowerCase() : s).indexOf(want) !== -1
            }, [], []).length > 0
        }
        function box(item) {
            let p = item.mapToItem(chat, 0, 0)
            return { x: p.x, y: p.y, r: p.x + item.width, b: p.y + item.height, w: item.width, h: item.height }
        }
        function inside(a) { return a.w > 0 && a.h > 0 && a.x >= -0.1 && a.y >= -0.1 && a.r <= chat.width + 0.1 && a.b <= chat.height + 0.1 }
        function overlaps(a, b) { return a.x < b.r - 0.1 && a.r > b.x + 0.1 && a.y < b.b - 0.1 && a.b > b.y + 0.1 }
        function cleanup() { loader.setSource("") }
        function loadChat(availH) {
            loader.setSource("")
            loader.setSource("TrialChat.qml", { transportEnabled: false })
            tryVerify(() => loader.status === Loader.Ready || loader.status === Loader.Error)
            verify(loader.status === Loader.Ready && loader.item !== null, "TrialChat must load with transportEnabled=false")
            verify("transportEnabled" in chat && chat.transportEnabled === false, "TrialChat must expose transportEnabled")
            verify(typeof chat.acceptPage === "function", "TrialChat must expose acceptPage(page)")
            if ("availableHeight" in chat) chat.availableHeight = availH
            waitForPolish(popupLayout); wait(50)
            verifyNoTimers()
        }
        function findViews() {
            let lists = findAll(chat, n => n instanceof ListView && n.objectName === "transcript", [], [])
            compare(lists.length, 1, "Expected one visible transcript ListView")
            let views = findAll(chat, n => n instanceof T.ScrollView, [], [])
            let compV = null, compA = null
            for (let i = 0; i < views.length; ++i) {
                let areas = findAll(views[i], n => n instanceof T.TextArea && !n.readOnly, [], [])
                if (areas.length === 1) { compV = views[i]; compA = areas[0]; break }
            }
            verify(compV && compA, "Expected writable composer ScrollView/TextArea")
            return { list: lists[0], compV: compV, compA: compA }
        }
        function applyPalette(textCol, baseCol, hostBg) {
            host.bgColor = hostBg
            let groups = [host.palette, host.palette.active, host.palette.inactive]
            for (let i = 0; i < groups.length; ++i) {
                if (!groups[i]) continue
                groups[i].text = textCol; groups[i].windowText = textCol
                groups[i].base = baseCol; groups[i].window = baseCol
            }
        }
        function lin(c) { return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4) }
        function lum(c) { return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b) }
        function contrast(fg, bg) {
            let a = fg.a !== undefined ? fg.a : 1
            let eff = Qt.rgba(fg.r * a + bg.r * (1 - a), fg.g * a + bg.g * (1 - a), fg.b * a + bg.b * (1 - a), 1)
            let l1 = lum(eff), l2 = lum(bg)
            return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05)
        }

        // The list makes the last rows of its cache buffer a frame or more later,
        // and the height they give ends a wheel step that has not moved yet. For a
        // list at its beginning.
        function buffered(list) {
            const end = list.contentY + list.height + list.cacheBuffer
            for (let i = 0; i < list.count; ++i) {
                const item = list.itemAtIndex(i)
                if (!item)
                    return false
                if (item.y + item.height >= end)
                    break
            }
            return true
        }

        function test_low_screen_long_text_layout_data() {
            return [300, 368, 440].map(w => ({ tag: String(w), w: w }))
        }
        function test_low_screen_long_text_layout(data) {
            host.width = data.w; host.bgColor = "#ffffff"
            loadChat(260)
            const initialHeight = chat.height
            verify(initialHeight > 0 && initialHeight <= 260.1 && popupLayout.implicitHeight <= 260.1, "Initial chat must fit 260")
            let v = findViews()
            let send = findAll(chat, n => n.objectName === "aiSend", [], [])
            compare(send.length, 1); compare(send[0].Accessible.name, "Chưa thể gửi"); verify(inside(box(send[0])), "Send must be visible")

            let blocks = []
            for (let k = 1; k <= 24; ++k)
                blocks.push({ ID: k, Conversation: 1, Role: k % 2 ? "user" : "assistant", Kind: "text", Text: "History line " + k + " 1234567890abcdef12", Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 12, Next: "24:0", More: false, Blocks: blocks, Delta: "" })
            v.compA.text = "Prompt line 1234567890abcdef123\n".repeat(128)
            waitForPolish(popupLayout); wait(50)

            verify(Math.abs(chat.height - 260) <= 0.1 && popupLayout.implicitHeight <= 260.1, "Chat must stay 260 after long text")
            compare(chat.height, initialHeight, "Long content must not resize the popup")
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 13, Next: "24:4", More: false, Blocks: [], Delta: "Đang" })
            waitForPolish(popupLayout)
            compare(send[0].Accessible.name, "Dừng trả lời"); verify(send[0].visible); verifyNoTimers()

            compare(chat.width, data.w)
            let bf = box(send[0]), sh = box(v.list), sc = box(v.compV)
            verify(inside(bf) && inside(sh) && inside(sc), "Controls must stay inside chat")
            verify(!overlaps(sh, sc) && !overlaps(sh, bf) && !overlaps(sc, bf), "Controls must not overlap")

            verify(v.list.contentHeight > v.list.height, "Transcript must overflow")
            // Wait for ListView to polish and render at originY (topMargin is now 0, so contentY === minY with StopAtBounds).
            v.list.positionViewAtBeginning(); waitForPolish(popupLayout); waitForPolish(v.list); waitForRendering(v.list)
            tryVerify(() => buffered(v.list), 1000, "rows of the cache buffer")
            let y0 = v.list.originY
            mouseWheel(v.list, v.list.width / 2, v.list.height / 2, 0, -120)
            // Failed once in a suite run and never again: the message says what the list held.
            for (let i = 0; i < 10 && !(v.list.contentY > y0); ++i)
                wait(50)
            verify(v.list.contentY > y0, "Transcript must wheel scroll: y0=" + y0 + " y=" + v.list.contentY
                   + " originY=" + v.list.originY + " height=" + v.list.height + " content=" + v.list.contentHeight
                   + " moving=" + v.list.moving + " atYEnd=" + v.list.atYEnd)
            let f = v.compV.contentItem
            verify(f && f.contentHeight > f.height, "Composer must overflow")
            f.contentY = 0; mouseWheel(v.compV, v.compV.width / 2, v.compV.height / 2, 0, -120)
            tryVerify(() => f.contentY > 0, 500, "Composer must wheel scroll")

            chat.availableHeight = 500; waitForPolish(popupLayout); wait(50)
            verify(Math.abs(chat.height - 350) <= 0.1 && popupLayout.implicitHeight <= 350.1, "Chat height must cap at 350")
        }

        function test_agent_transcript_and_scroll() {
            host.width = 368; host.bgColor = "#ffffff"
            loadChat(350)
            let v = findViews()
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "1:10", More: false,
                Blocks: [{ ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Viết hàm mẫu", Language: "" }], Delta: "Đang tạo " })
            chat.acceptPage({ State: "streaming", Model: "gemini", Used: 1, Next: "1:24", More: false, Blocks: null, Delta: "mã nguồn..." })
            waitForPolish(popupLayout); wait(30); verifyNoTimers()
            verify(hasText(v.list, "Đang tạo") && hasText(v.list, "mã nguồn"), "Streaming preview delta must render")

            chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "4:0", More: false, Delta: "", Blocks: [
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "heading", Text: "Ví dụ <b>nhanh</b>", Language: "" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "text", Text: "In <font face=\"monospace\">ok</font>.", Language: "" },
                { ID: 2, Conversation: 1, Role: "assistant", Kind: "code", Text: "package main\nfunc main() {}", Language: "go" }
            ]})
            waitForPolish(popupLayout); wait(50)
            verify(!hasText(v.list, "Đang tạo") && !hasText(v.list, "mã nguồn"), "Preview delta must disappear on final")
            verify(!hasText(v.list, "Bạn") && findAll(v.list, n => n.objectName === "assistantLabel", [], []).length >= 1,
                "Expected no 'Bạn' label and visible assistantLabel")
            let bts = findAll(v.list, n => n.objectName === "blockText", [], [])
            verify(bts.length >= 4 && bts.every(isTextNode), "blockText delegates must be Text or TextEdit")
            let joined = bts.map(textOf).join("\n")
            verify(joined.indexOf("Ví dụ nhanh") !== -1 && joined.indexOf("In ok.") !== -1 && joined.indexOf("package main") !== -1, "Final blocks must render")
            verify(hasText(v.list, "go", true), "Code block must show language")
            let cp = findAll(v.list, n => n.objectName === "copyCode", [], [])
            compare(cp.length, 1, "Expected one visible copyCode button")
            verify(textOf(cp[0]).indexOf("Sao chép") !== -1, "copyCode must label Sao chép")

            let more = []
            for (let k = 3; k <= 18; ++k)
                more.push({ ID: k, Conversation: 1, Role: k % 2 ? "user" : "assistant", Kind: "text", Text: "Turn " + k + " overflow content line", Language: "" })
            chat.acceptPage({ State: "ready", Model: "gemini", Used: 9, Next: "20:0", More: false, Blocks: more, Delta: "" })
            waitForPolish(popupLayout); wait(50)
            verify(v.list.contentHeight > v.list.height + 60, "Transcript must overflow for scroll-up test")
            v.list.positionViewAtEnd(); waitForPolish(popupLayout)
            for (let s = 0; s < 6 && v.list.contentY > v.list.originY + 20; ++s)
                mouseWheel(v.list, v.list.width / 2, v.list.height / 2, 0, 240)
            tryVerify(() => !v.list.moving && !v.list.atYEnd, 1000, "Must scroll up away from bottom")
            let pinnedY = v.list.contentY
            compare(findAll(chat, n => n.objectName === "newMessages", [], []).length, 0, "Tin mới must stay hidden before new turn")

            chat.acceptPage({ State: "ready", Model: "gemini", Used: 10, Next: "21:0", More: false, Delta: "",
                Blocks: [{ ID: 19, Conversation: 1, Role: "assistant", Kind: "text", Text: "Phản hồi mới", Language: "" }] })
            waitForPolish(popupLayout); wait(50)
            verify(Math.abs(v.list.contentY - pinnedY) <= 4 && !v.list.atYEnd, "Scroll position must hold when scrolled up")
            let ind = findAll(chat, n => n.objectName === "newMessages", [], [])
            compare(ind.length, 1, "Expected visible newMessages indicator")
            verify(inside(box(ind[0])) && textOf(ind[0]).indexOf("Tin mới") !== -1, "Tin mới indicator must be visible")
            mouseClick(ind[0])
            tryVerify(() => v.list.atYEnd, 500, "Clicking Tin mới must jump to bottom")
            tryVerify(() => findAll(chat, n => n.objectName === "newMessages", [], []).length === 0, 500, "Tin mới must hide at bottom")
            verifyNoTimers()
        }

        function test_stream_tail_and_replay() {
            host.width = 300
            loadChat(260)
            const list = findViews().list
            const first = { State: "streaming", Next: "1:4",
                Blocks: [{ID: 1, Conversation: 1, Role: "user", Kind: "text", Text: "Start"}], Delta: "test" }
            chat.acceptPage(first)
            chat.acceptPage(first)
            tryCompare(list, "count", 1)
            verify(!hasText(list, "testtest"))
            for (let k = 1; k <= 8; ++k)
                chat.acceptPage({State: "streaming", Next: "1:" + (4096*k), Delta: "x".repeat(k === 1 ? 4092 : 4096)})
            waitForPolish(popupLayout)
            tryVerify(() => list.atYEnd, 800, "Tail must follow the long streaming footer")
            chat.acceptPage({State: "ready", Next: "2:0", Blocks: [
                {ID: 2, Conversation: 1, Role: "assistant", Kind: "plain", Text: "<b>literal</b>"}
            ]})
            tryCompare(list, "count", 2)
            tryVerify(() => findAll(list, n => isTextNode(n) && n.text === "<b>literal</b>"
                    && n.textFormat === Text.PlainText, [], []).length === 1)
            verifyNoTimers()
        }

        function test_code_copy_and_overflow() {
            host.width = 300
            loadChat(350)
            const v = findViews()
            const snippet = "const a = \"" + "x".repeat(120) + "\""
            chat.acceptPage({State: "ready", Next: "1:0", Blocks: [
                {ID: 1, Conversation: 1, Role: "assistant", Kind: "code", Language: "go", Text: snippet}
            ]})
            waitForPolish(popupLayout)
            tryVerify(() => findAll(v.list, n => n instanceof Flickable && n !== v.list
                && n.contentWidth > n.width, [], []).length > 0)
            const btn = findAll(v.list, n => n.objectName === "copyCode", [], [])[0]
            verify(btn && inside(box(btn)))
            wait(60)
            mouseClick(btn,btn.width/2,btn.height/2)
            tryCompare(btn, "text", "Đã sao chép", 350)
            v.compA.forceActiveFocus()
            v.compA.paste()
            tryCompare(v.compA, "text", snippet)
        }

        function test_text_contrast() {
            host.width = 300
            let cases = [
                { name: "white-on-white", text: "#ffffff", base: "#1e1e1e", bg: "#ffffff" },
                { name: "dark-on-dark", text: "#000000", base: "#ffffff", bg: "#111111" }
            ]
            for (let i = 0; i < cases.length; ++i) {
                let c = cases[i]
                applyPalette(c.text, c.base, c.bg)
                loadChat(260)
                let v = findViews()
                chat.acceptPage({ State: "ready", Model: "gemini", Used: 1, Next: "1:0", More: false, Delta: "",
                    Blocks: [{ ID: 1, Conversation: 1, Role: "assistant", Kind: "text", Text: "\u00A0".repeat(12), Language: "" }] })
                v.compA.text = " "; v.compA.focus = false; host.forceActiveFocus()
                waitForPolish(popupLayout); wait(50)

                let bt = findAll(v.list, n => n.objectName === "blockText" && isTextNode(n), [], [])
                verify(bt.length >= 1, c.name + " expected blockText delegate")
                let img = grabImage(scene); verify(img && img.width > 0 && img.height > 0, "grabImage failed")
                const scale = scene.Screen.devicePixelRatio

                let pv = v.list.mapToItem(host, 0, 0), pb = bt[0].mapToItem(host, 0, 0)
                let x1 = Math.max(pb.x, pv.x), y1 = Math.max(pb.y, pv.y)
                let x2 = Math.min(pb.x + bt[0].width, pv.x + v.list.width), y2 = Math.min(pb.y + bt[0].height, pv.y + v.list.height)
                verify(x2 - x1 > 4 && y2 - y1 > 4, c.name + " blockText must be visible")
                let delBg = img.pixel(Math.round((x1 + Math.min(20, (x2 - x1) / 2)) * scale), Math.round((y1 + y2) / 2 * scale))
                verify(contrast(bt[0].color, delBg) >= 4.5, c.name + " delegate contrast < 4.5")
                let lvY = pb.y > pv.y + v.list.height / 2 ? pv.y + 8 : pv.y + v.list.height - 8
                let lvBg = img.pixel(Math.round((pv.x + 20) * scale), Math.round(lvY * scale))
                let midY = Math.round((pv.y + v.list.height / 2) * scale)
                let frames = findAll(chat, n => n.objectName === "aiFrame", [], [])
                compare(frames.length, 1, c.name + " expected aiFrame")
                let pf = frames[0].mapToItem(host, 0, 0)
                let edge = img.pixel(Math.floor((pf.x + 0.5) * scale), midY)
                verify(Qt.colorEqual(edge, frames[0].color), c.name + " the panel has no outline")

                let compBoxes = findAll(chat, n => n.objectName === "aiComposer", [], [])
                compare(compBoxes.length, 1, c.name + " expected aiComposer")
                let pt = v.compA.mapToItem(host, 0, 0), pc = compBoxes[0].mapToItem(host, 0, 0)
                let cx1 = Math.max(pt.x, pc.x), cy1 = Math.max(pt.y, pc.y)
                let cx2 = Math.min(pt.x + v.compA.width, pc.x + compBoxes[0].width), cy2 = Math.min(pt.y + v.compA.height, pc.y + compBoxes[0].height)
                verify(cx2 - cx1 > 4 && cy2 - cy1 > 4, c.name + " prompt must be visible")
                let cpy = Math.round((cy1 + cy2) / 2 * scale), cbg = img.pixel(Math.round((cx1 + 20) * scale), cpy)
                verify(contrast(v.compA.color, cbg) >= 4.5, c.name + " prompt contrast < 4.5")
                verify(contrast(img.pixel(Math.floor((pc.x + 0.5) * scale), cpy), cbg) >= 3, c.name + " prompt border contrast < 3")
                verify(contrast(v.compA.placeholderTextColor, cbg) >= 4.5, "placeholder contrast < 4.5")
                verify(contrast(v.compA.selectedTextColor, v.compA.selectionColor) >= 4.5, "selection contrast < 4.5")
            }
        }
    }
}
