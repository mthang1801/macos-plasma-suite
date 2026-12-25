import QtQuick
import QtQuick.Controls as C
import QtTest
import "drawing.js" as Drawing

// The measured drawing and what is compared with it.
TestCase {
    id: test
    name: "Drawing"
    width: 640
    height: 520
    visible: true
    when: windowShown

    AiTheme { id: theme }
    Component { id: glyphComponent; AiGlyph { width: 48; color: "#123456" } }
    // As wide as a tab of the Island.
    Component { id: pillComponent; AiTabPill { width: 58; height: 30 } }
    DrawingCheck { id: drawing; test: test; panel: panel }

    // Stands for the drawing's panel, away from the corner of the window.
    Item {
        id: panel
        x: 40
        y: 30
        width: 366
        height: 350

        Rectangle {
            id: composer
            x: 12; y: 262; width: 342; height: 76; radius: 16
            color: "#ffffff"
            border.width: 1
            border.color: "#727f93"
        }
        Item {
            x: 6; y: 5
            Text {
                id: noticeText
                x: 30; y: 50; width: 295.5; height: 18
                color: "#475569"
                text: "Chạy trong môi trường cách ly, không dùng công cụ."
                font.pixelSize: 12
                lineHeight: 18
                lineHeightMode: Text.FixedHeight
            }
        }
        C.AbstractButton {
            id: model
            x: 52; y: 302; width: 140; height: 28
            background: Rectangle { color: "#f5f7fa"; radius: 8 }
            contentItem: Text {
                text: "Hydrogen · Medium"
                color: "#141c2b"
                font.pixelSize: 12
                font.weight: Font.Medium
            }
        }
        C.AbstractButton {
            id: gear
            x: 326; y: 14; width: 28; height: 28
            background: Rectangle { color: "transparent"; radius: 8 }
            contentItem: Item {}
        }
        AiGlyph { id: noticeIcon; x: 12; y: 56; width: 16; name: "info"; color: "#475569" }
        C.Popup {
            id: popup
            x: 178; y: 46; width: 176; height: 76; padding: 0
            background: Rectangle { color: "#ffffff"; radius: 12; border.width: 1; border.color: "#727f93" }
        }
    }

    function box(state, name) {
        const s = Drawing.states[state]
        verify(s !== undefined, "no state " + state)
        verify(s[name] !== undefined, state + " has no " + name)
        return s[name]
    }

    function test_every_state_is_measured_in_both_themes_and_sizes() {
        const count = {}
        for (const key in Drawing.states) {
            const m = /^(.+)-(light|dark)-(366|600)$/.exec(key)
            verify(m !== null, key)
            verify(!m[1].startsWith("overview"), key)
            count[m[1]] = (count[m[1]] || 0) + 1
        }
        compare(Object.keys(Drawing.states).length, 184)
        compare(Object.keys(count).length, 46)
        for (const state in count)
            compare(count[state], 4, state)
    }

    function test_named_elements_are_present_data() {
        return [
            { tag: "empty", names: ["head", "title", "history", "new", "gear", "notice", "composer", "draft",
                                    "add", "model", "review", "mic", "send"] },
            { tag: "conversation", names: ["question0", "question1", "gemini0", "gemini1", "reply0", "code",
                                           "actions0", "actions1", "time0", "time1", "thumb"] },
            { tag: "attachments", names: ["attachments", "attachment0", "attachment1"] },
            { tag: "consent-first", names: ["dialog", "dialogAction0", "dialogAction1"] },
            { tag: "model-effort", names: ["menu", "menuRow0", "menuRow1", "effort0", "effort3"] },
            { tag: "row-menu", names: ["search", "group0", "group5", "row0", "row20", "rowMenu",
                                       "menuRow0", "menuRow4"] },
            { tag: "archived", names: ["shelf", "shelfAction0"] },
            { tag: "select-none", names: ["head", "close", "title", "selectAll", "body", "row0", "rowBox0",
                                          "shelf", "shelfAction0", "shelfAction1", "shelfAction2"] },
            { tag: "select-many", names: ["head", "close", "title", "selectAll", "body", "row2", "rowBox2",
                                          "shelf", "shelfAction0", "shelfAction1", "shelfAction2"] },
            { tag: "delete-many", names: ["head", "close", "title", "selectAll", "body", "row2", "rowBox2",
                                          "shelf", "shelfText", "shelfAction0", "shelfAction1"] },
            { tag: "zip-progress", names: ["shelf", "shelfIcon", "shelfText", "shelfAction0"] },
            { tag: "zip-done", names: ["shelf", "shelfIcon", "shelfText", "shelfMeta", "shelfAction0"] },
            { tag: "download-failed", names: ["shelf", "shelfIcon", "shelfText", "shelfAction0"] },
            { tag: "delete-all", names: ["search", "dialog", "dialogIcon", "dialogTitle", "dialogText",
                                         "dialogAction0", "dialogAction1"] },
            { tag: "waiting", names: ["strip", "stripAction0", "stripAction1"] }
        ]
    }
    function test_named_elements_are_present(d) {
        for (const theme of ["light", "dark"])
            for (const size of ["366", "600"])
                for (const name of d.names)
                    box(d.tag + "-" + theme + "-" + size, name)
    }

    function test_positions_are_relative_to_the_panel() {
        compare(box("empty-light-366", "composer").x, 12)
        compare(box("empty-light-366", "composer").w, 342)
        compare(box("empty-dark-600", "composer").x, 16)
        compare(box("empty-dark-600", "composer").w, 568)
        compare(box("empty-light-366", "head").y, 12)
        compare(box("empty-light-366", "head").h, 32)
    }

    function test_rows_cut_off_by_the_scroll_area_are_marked() {
        compare(box("history-light-366", "row0").clipped, undefined)
        compare(box("history-light-366", "row20").clipped, true)
        compare(box("history-older-light-366", "row0").clipped, true)
        verify(box("history-older-light-366", "row0").y < box("history-older-light-366", "search").y)
    }

    function test_menus_sit_4px_from_what_opened_them_data() {
        return [
            { tag: "model-effort", button: "model", menu: "menu", above: true },
            { tag: "review-menu", button: "review", menu: "menu", above: true },
            { tag: "attach-menu", button: "add", menu: "menu", above: true },
            { tag: "mention-results", button: "composer", menu: "menu", above: true },
            { tag: "settings-menu", button: "gear", menu: "menu", above: false },
            { tag: "history-menu", button: "more", menu: "menu", above: false },
            { tag: "row-menu", button: "rowMore2", menu: "rowMenu", above: true },
            { tag: "running-menu", button: "rowMore2", menu: "rowMenu", above: true },
            { tag: "pinned-menu", button: "rowMore0", menu: "rowMenu", above: false },
            { tag: "archive-menu", button: "rowMore0", menu: "rowMenu", above: false }
        ]
    }
    function test_menus_sit_4px_from_what_opened_them(d) {
        for (const size of ["366", "600"]) {
            const state = d.tag + "-light-" + size
            const b = box(state, d.button)
            const m = box(state, d.menu)
            const gap = d.above ? b.y - (m.y + m.h) : m.y - (b.y + b.h)
            fuzzyCompare(gap, 4, 0.5, state)
            const pad = size === "366" ? 12 : 16
            verify(m.x >= pad - 0.5 && m.x + m.w <= Number(size) - pad + 0.5,
                   state + " menu " + m.x + " + " + m.w)
        }
    }

    function test_tokens_hold_the_whole_table_of_the_drawing() {
        const colours = ["panel", "raised", "bubble", "code", "hover", "warnTint", "errTint", "hairline",
                         "outline", "text", "secondary", "disabled", "accent", "accentText", "selection",
                         "warning", "error", "success", "tabAI", "tabInk", "glass", "glint", "shade",
                         "tile", "tileEdge", "tileInk", "grip"]
        for (const theme of ["light", "dark"]) {
            for (const name of colours)
                verify(/^#[0-9a-f]{6}$/.test(Drawing.tokens[theme][name]), theme + " " + name)
            verify(/^#[0-9a-f]{8}$/.test(Drawing.tokens[theme].shadow), theme + " shadow")
        }
        compare(Drawing.tokens["366"].pad, 12)
        compare(Drawing.tokens["600"].pad, 16)
        compare(Drawing.tokens["366"].modelWidth, 140)
        compare(Drawing.tokens["600"].group, 20)
        compare(Drawing.tokens["366"].titleLine, 24)
        compare(Drawing.tokens["366"].limit, 0.85)
    }

    function test_icons_are_the_symbols_of_the_drawing() {
        compare(Object.keys(Drawing.icons).length, 39)
        compare(Drawing.icons.spark.filled, true)
        compare(Drawing.icons.history.filled, false)
        compare(Drawing.icons.thumbDown.turned, true)
        compare(Drawing.icons.thumbDownFilled.turned, true)
        compare(Drawing.icons.thumbDownFilled.filled, true)
        compare(Drawing.icons.thumbUp.turned, false)
        compare(Drawing.icons.thumbDown.d, Drawing.icons.thumbUp.d)
    }

    function test_theme_equals_drawing_tokens() {
        theme.dark = false; compare(String(theme.panel), "#f5f7fa"); compare(String(theme.accent), "#005cc5")
        theme.dark = true;  compare(String(theme.panel), "#161a22"); compare(String(theme.accent), "#6bb4ff")
        for (const dark of [false, true]) {
            theme.dark = dark
            const colours = Drawing.tokens[dark ? "dark" : "light"]
            for (const name in colours) {
                verify(theme[name] !== undefined, "AiTheme has no " + name)
                compare(String(theme[name]), colours[name], name + (dark ? " dark" : " light"))
            }
        }
        for (const width of [366, 600]) {
            theme.panelWidth = width
            const sizes = Drawing.tokens[String(width)]
            for (const name in sizes) {
                verify(theme[name] !== undefined, "AiTheme has no " + name)
                compare(theme[name], sizes[name], name + " at " + width)
            }
        }
    }

    function test_sizes_change_at_520() {
        theme.panelWidth = 519; compare(theme.control, 28); compare(theme.pad, 12); compare(theme.modelWidth, 140)
        compare(theme.wide, false)
        theme.panelWidth = 520; compare(theme.control, 32); compare(theme.pad, 16); compare(theme.modelWidth, 196)
        compare(theme.wide, true)
    }

    // Absolute commands, one per segment, H and V written as L. turned is the
    // half turn around the middle of the 24 box.
    function canonical(d, turned) {
        const tokens = d.match(/[a-zA-Z]|-?(?:\d+\.?\d*|\.\d+)/g)
        const counts = { M: 2, L: 2, H: 1, V: 1, C: 6, Q: 4, A: 7, Z: 0 }
        const out = []
        let i = 0, command = "", x = 0, y = 0, startX = 0, startY = 0
        const n = v => String(Math.round(v * 1000) / 1000)
        const point = (px, py) => turned ? n(24 - px) + " " + n(24 - py) : n(px) + " " + n(py)
        while (i < tokens.length) {
            if (/[a-zA-Z]/.test(tokens[i]))
                command = tokens[i++]
            else if (command === "M" || command === "m")
                command = command === "M" ? "L" : "l"
            const kind = command.toUpperCase(), relative = command !== kind
            verify(counts[kind] !== undefined, "unknown command " + command + " in " + d)
            const a = tokens.slice(i, i + counts[kind]).map(Number)
            compare(a.length, counts[kind], d)
            i += counts[kind]
            const bx = relative ? x : 0, by = relative ? y : 0
            if (kind === "Z") {
                out.push("Z"); x = startX; y = startY
            } else if (kind === "H") {
                x = bx + a[0]; out.push("L " + point(x, y))
            } else if (kind === "V") {
                y = by + a[0]; out.push("L " + point(x, y))
            } else if (kind === "A") {
                x = bx + a[5]; y = by + a[6]
                out.push("A " + a.slice(0, 5).join(" ") + " " + point(x, y))
            } else {
                const points = []
                for (let k = 0; k < a.length; k += 2)
                    points.push(point(bx + a[k], by + a[k + 1]))
                x = bx + a[a.length - 2]; y = by + a[a.length - 1]
                if (kind === "M") { startX = x; startY = y }
                out.push(kind + " " + points.join(" "))
            }
        }
        return out.join(" ")
    }

    function glyph(name, properties) {
        const item = createTemporaryObject(glyphComponent, test, Object.assign({ name: name }, properties || {}))
        verify(item !== null)
        return item
    }
    function shapePaths(item) {
        return item.data.filter(part => part.strokeWidth !== undefined)
    }

    function test_ai_tab_pill_data() {
        return [{ tag: "light", dark: false, shine: 0.56 }, { tag: "dark", dark: true, shine: 0.28 }]
    }
    function test_ai_tab_pill(d) {
        const pill = createTemporaryObject(pillComponent, test, { dark: d.dark })
        verify(pill !== null)
        const drawn = Drawing.tokens[d.tag]
        const face = findChild(pill, "aiTabPillFace")
        verify(Qt.colorEqual(face.color, drawn.tabAI), "fill " + face.color)
        compare(face.color.a, 1)
        compare(face.radius, 15)
        compare([face.width, face.height], [58, 30])
        const shine = findChild(pill, "aiTabPillShine")
        compare([shine.y, shine.height, shine.radius], [1, 30, 15])
        fuzzyCompare(shine.color.a, d.shine, 0.01)

        const word = findChild(pill, "aiTabPillText")
        compare(word.text, "AI")
        verify(Qt.colorEqual(word.color, drawn.tabInk))
        compare([word.font.pixelSize, word.font.weight, word.lineHeight], [12, Font.DemiBold, 18])
        const wand = findChild(pill, "aiGlyph")
        compare([wand.name, wand.width, wand.height], ["wand", 16, 16])
        verify(Qt.colorEqual(wand.color, drawn.tabInk))
        // Icon and word are centred together, 4 px apart.
        waitForRendering(pill)
        const at = wand.mapToItem(pill, 0, 0), end = word.mapToItem(pill, word.width, 0)
        fuzzyCompare(word.mapToItem(pill, 0, 0).x - at.x - 16, 4, 0.01)
        fuzzyCompare(at.x, 58 - end.x, 1)
    }

    function luminance(c) {
        const part = v => v <= 0.03928 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4)
        return 0.2126 * part(c.r) + 0.7152 * part(c.g) + 0.0722 * part(c.b)
    }
    function test_ai_tab_pill_shows_the_pointer_and_stays_readable() {
        const pill = createTemporaryObject(pillComponent, test)
        const word = findChild(pill, "aiTabPillText")
        compare(word.font.family, theme.sansFamily)
        waitForRendering(pill)
        const still = grabImage(pill).pixel(8, 15)
        verify(pill.hovered !== undefined, "the tab tells the pill about the pointer")
        pill.hovered = true
        waitForRendering(pill)
        const under = grabImage(pill).pixel(8, 15)
        verify(!Qt.colorEqual(under, still), "a tint under the pointer: " + under)
        const ratio = (luminance(Qt.color("#ffffff")) + 0.05) / (luminance(under) + 0.05)
        verify(ratio >= 4.5, "white text on " + under + " is " + ratio)
    }

    function test_every_icon_of_the_drawing_exists() {
        const paths = glyph("plus").paths
        for (const name of ["archive", "arrow", "back", "caret", "checkboxOff", "checkboxOn", "copy", "download",
                            "error", "gear", "history", "image", "info", "more", "pencil", "pin", "search", "spark",
                            "thumbDown", "thumbDownFilled", "thumbUp", "thumbUpFilled", "trash", "unarchive",
                            "unpin"])
            verify(typeof paths[name] === "string" && paths[name].length > 0, "AiGlyph must define " + name)
        for (const name in Drawing.icons)
            verify(typeof paths[name] === "string" && paths[name].length > 0, "AiGlyph must define " + name)
    }

    function test_icon_paths_are_those_of_the_drawing() {
        const paths = glyph("plus").paths
        for (const name in Drawing.icons) {
            const icon = Drawing.icons[name]
            verify(!/[a-y]/.test(paths[name]), name + " keeps to absolute commands: " + paths[name])
            compare(canonical(paths[name], false), canonical(icon.d, icon.turned), name)
        }
    }

    function test_thumbs_down_are_turned_by_half() {
        const paths = glyph("plus").paths
        for (const name of ["thumbDown", "thumbDownFilled"]) {
            const turned = canonical(paths[name], false)
            verify(turned.startsWith("M 21 14 L 17 14 L 17 3 L 21 3 Z M 17 14 C "), name + ": " + turned)
            verify(turned.endsWith("L 17 3 Z"), name + ": " + turned)
        }
    }

    function test_older_names_still_draw() {
        const paths = glyph("plus").paths
        compare(paths.doc, paths.file)
        compare(paths.find, paths.search)
        compare(paths.warn, paths.warning)
        compare(paths.clip, "M9 14L17 6A2 2 0 0 1 20 9L10 19A4 4 0 0 1 4 13L14 3M8 15L16 7")
        compare(paths.play, "M8 5V19L19 12Z")
    }

    // The drawing's folder has a plus and belongs to the entry that adds folders.
    function test_a_folder_that_is_there_has_no_plus() {
        const paths = glyph("plus").paths
        compare(paths.folderPlain, "M2 5H10L12 7H22V20H2ZM2 10H22")
        verify(paths.folderPlain !== paths.folder)
    }

    function test_icons_are_stroked_and_filled_as_drawn() {
        for (const name in Drawing.icons) {
            const item = glyph(name)
            const icon = Drawing.icons[name]
            const parts = shapePaths(item)
            compare(parts.length, 2, name)
            const line = parts[0], fill = parts[1]
            const expected = canonical(icon.d, icon.turned)
            compare(String(line.strokeColor), "#123456", name)
            compare(String(line.fillColor), "#00000000", name)
            fuzzyCompare(line.strokeWidth, Drawing.stroke.width * 2, 0.001, name)
            compare(line.capStyle, 0x20, name)  // round cap
            compare(line.joinStyle, 0x80, name) // round join
            compare(canonical(line.pathElements[0].path, false), expected, name + " line")
            verify(fill.strokeWidth < 0, name + " fill has no line")
            compare(String(fill.fillColor), "#123456", name + " fill colour")
            compare(fill.pathElements[0].path === "" ? "" : canonical(fill.pathElements[0].path, false),
                    icon.filled ? expected : "", name + " fill")
        }
        compare(shapePaths(glyph("warn"))[1].pathElements[0].path, "")
        const play = shapePaths(glyph("play"))
        compare(String(play[1].fillColor), "#123456")
        compare(play[1].pathElements[0].path, play[0].pathElements[0].path)
        // The pickers of the model and of the review mode draw theirs heavier.
        fuzzyCompare(shapePaths(glyph("caret", { weight: Drawing.stroke.chipWidth }))[0].strokeWidth,
                     Drawing.stroke.chipWidth * 2, 0.001)
    }

    function contrast(first, second) {
        const light = hex => {
            const part = i => {
                const c = parseInt(hex.substr(i, 2), 16) / 255
                return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * part(1) + 0.7152 * part(3) + 0.0722 * part(5)
        }
        const a = light(first), b = light(second)
        return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05)
    }

    function test_contrast_of_what_the_drawing_puts_together() {
        fuzzyCompare(contrast("#000000", "#ffffff"), 21, 0.01)
        for (const mode of ["light", "dark"]) {
            const colours = Drawing.tokens[mode]
            const token = hex => Object.keys(colours).find(name => colours[name] === hex) || hex
            for (const kind of ["text", "icon", "outline"]) {
                verify(Drawing.pairs[mode][kind].length > 0)
                for (const pair of Drawing.pairs[mode][kind]) {
                    const [first, second] = pair.split(" ")
                    const what = mode + " " + kind + ": " + token(first) + " on " + token(second)
                    const ratio = contrast(first, second)
                    verify(ratio >= (kind === "text" ? 4.5 : 3), what + " is " + ratio.toFixed(2))
                    verify(first !== colours.disabled || (second !== colours.code && second !== colours.hover), what)
                }
            }
        }
    }

    function differs(item, name, pattern, state) {
        const found = drawing.differences(item, state || "empty-light-366", name)
        verify(pattern.test(found), name + ": " + (found || "(no difference)"))
    }
    function same(item, name, state) {
        compare(drawing.differences(item, state || "empty-light-366", name), "")
    }

    function test_a_faithful_item_matches() {
        same(composer, "composer")
        same(noticeText, "noticeText")
        same(noticeIcon, "noticeIcon")
        same(model, "model")
        same(gear, "gear")
        popup.open()
        tryCompare(popup, "opened", true)
        same(popup, "menu", "settings-menu-light-366")
        popup.close()
        verify(drawing.matches(composer, "empty-light-366", "composer"))
    }

    function test_the_box_may_be_1px_off_but_not_2px() {
        composer.x = 13
        same(composer, "composer")
        composer.x = 14
        differs(composer, "composer",
                /empty-light-366 composer: box expected 12,262 342x76, got 14,262 342x76/)
        composer.x = 12
        composer.height = 78
        differs(composer, "composer", /box expected 12,262 342x76, got 12,262 342x78/)
        composer.height = 76
    }

    function test_colours_are_exact() {
        composer.color = "#fffffe"
        differs(composer, "composer", /background expected #ffffff, got #fffffe/)
        composer.color = "#ffffff"
        composer.border.color = "#727f94"
        differs(composer, "composer", /outline expected 1px #727f93, got 1px #727f94/)
        composer.border.color = "#727f93"
        composer.border.width = 0
        differs(composer, "composer", /outline expected 1px #727f93, got 0px/)
        composer.border.width = 1
        noticeText.color = "#141c2b"
        differs(noticeText, "noticeText", /colour expected #475569, got #141c2b/)
        noticeText.color = "#475569"
        noticeIcon.color = "#141c2b"
        differs(noticeIcon, "noticeIcon", /colour expected #475569, got #141c2b/)
        noticeIcon.color = "#475569"
        model.background.color = "#ffffff"
        differs(model, "model", /background expected #f5f7fa, got #ffffff/)
        model.background.color = "#f5f7fa"
        gear.background.color = "#f5f7fa"
        same(gear, "gear")   // the colour that shows through anyway
        gear.background.color = "#e9eef6"
        differs(gear, "gear", /background expected none, got #e9eef6/)
        gear.background.color = "transparent"
        gear.background.border.color = "#727f93"
        differs(gear, "gear", /outline expected none, got 1px #727f93/)
        gear.background.border.color = "#000000"
    }

    function test_corners_are_as_round_as_drawn() {
        composer.radius = 8
        differs(composer, "composer", /radius expected 16, got 8/)
        composer.radius = 16
        model.background.radius = 0
        differs(model, "model", /radius expected 8, got 0/)
        model.background.radius = 8
    }

    function test_text_width_may_be_3px_off_and_text_must_be_the_drawn_one() {
        noticeText.width = 298.3
        same(noticeText, "noticeText")
        noticeText.width = 299.6
        differs(noticeText, "noticeText", /box expected 36,55 295.52x18, got 36,55 299.6x18/)
        noticeText.width = 295.5
        noticeText.text = "Chạy trong môi trường cách ly."
        differs(noticeText, "noticeText", /text expected "Chạy .* công cụ.", got "Chạy trong môi trường cách ly."/)
        noticeText.text = "Chạy trong môi trường cách ly, không dùng công cụ."
        noticeText.font.pixelSize = 13
        differs(noticeText, "noticeText", /font expected 12px weight 400, got 13px weight 400/)
        noticeText.font.pixelSize = 12
    }

    function test_an_element_the_drawing_lacks_is_a_difference() {
        differs(composer, "shelf", /empty-light-366 shelf: not in the drawing/)
        differs(composer, "composer", /nowhere composer: not in the drawing/, "nowhere")
        differs(null, "composer", /empty-light-366 composer: no item/)
    }

    function test_matches_fails_the_test_that_calls_it() {
        composer.x = 14
        expectFailContinue("", "a 2 px shift must fail")
        drawing.matches(composer, "empty-light-366", "composer")
        composer.x = 12
        composer.color = "#000001"
        expectFailContinue("", "a wrong colour must fail")
        drawing.matches(composer, "empty-light-366", "composer")
        composer.color = "#ffffff"
    }

    // Made by name, so that the other tests run while there is no such component.
    function strip(state, properties) {
        const drawn = box(state, "strip")
        const component = Qt.createComponent("AiStrip.qml")
        compare(component.errorString(), "")
        return createTemporaryObject(component, panel,
            Object.assign({ theme: theme, x: drawn.x, y: drawn.y, width: drawn.w }, properties))
    }
    function partsOf(item, name, out) {
        if (item.objectName === name && item.visible)
            out.push(item)
        for (let i = 0; i < item.children.length; ++i)
            partsOf(item.children[i], name, out)
        return out
    }

    function test_strip_matches_drawing_data() {
        const rows = []
        for (const theme of ["light", "dark"]) {
            for (const [w, h] of [[366, 350], [600, 472]]) {
                for (const of of ["error", "ended", "elsewhere"])
                    rows.push({ tag: of + "-" + theme + "-" + w, of: of, w: w, h: h, dark: theme === "dark" })
            }
        }
        return rows
    }
    function test_strip_matches_drawing(d) {
        const state = d.tag
        const ran = []
        theme.dark = d.dark
        panel.width = d.w
        panel.height = d.h
        theme.panelWidth = d.w
        composer.visible = false
        const actions = []
        for (let i = 0; Drawing.states[state]["stripAction" + i]; ++i) {
            const drawn = box(state, "stripAction" + i)
            actions.push({ text: drawn.text, primary: d.of === "ended", danger: d.of === "elsewhere" && i === 1,
                           run: () => ran.push(i) })
        }
        const item = strip(state, { kind: { error: "error", ended: "warning", elsewhere: "info" }[d.of],
                                    text: box(state, "stripText").text, actions: actions })
        waitForRendering(item)
        const buttons = partsOf(item, "aiStripAction", [])
        compare(buttons.length, actions.length)
        // The drawing shows the error's action with the keys on it.
        if (d.of === "error") {
            Window.window.requestActivate()
            buttons[0].forceActiveFocus(Qt.TabFocusReason)
            waitForRendering(item)
        }
        same(item, "strip", state)
        const icons = partsOf(item, "aiStripIcon", [])
        compare(icons.length, d.of === "elsewhere" ? 0 : 1, "state is never shown by colour alone")
        if (icons.length) {
            same(icons[0], "stripIcon", state)
            compare(icons[0].name, d.of === "error" ? "error" : "warning")
        }
        same(partsOf(item, "aiStripText", [])[0], "stripText", state)
        buttons.forEach((button, i) => same(button, "stripAction" + i, state))
        buttons.forEach(button => mouseClick(button))
        compare(ran.join(), actions.map((a, i) => i).join())
    }


    function test_strip_without_actions_data() {
        return [{ tag: "null", actions: null }, { tag: "undefined", actions: undefined },
                { tag: "empty", actions: [] }]
    }
    function test_strip_without_actions(d) {
        failOnWarning(/TypeError|ReferenceError|Cannot read|Cannot assign|Unable to assign/)
        panel.width = 366
        panel.height = 350
        const component = Qt.createComponent("AiStrip.qml")
        const item = createTemporaryObject(component, panel, { theme: theme, width: 342, text: "Đã dừng." })
        for (const kind of ["info", "warning", "error"]) {
            item.kind = kind
            item.actions = d.actions
            waitForRendering(item)
            compare(partsOf(item, "aiStripAction", []).length, 0, kind)
            verify(item.height >= 36 && item.height < 120, kind + " " + item.height)
        }
    }

    ListModel { id: fiveFiles }
    function test_attachment_strip_with_no_width() {
        failOnWarning(/TypeError|ReferenceError|Cannot read|Cannot assign|Unable to assign/)
        fiveFiles.clear()
        for (let i = 0; i < 5; ++i)
            fiveFiles.append({ itemId: "f" + i, kind: "text", name: "tệp.txt", bytes: 1, seconds: 0, warn: "", thumb: "" })
        const item = createTemporaryObject(Qt.createComponent("AiAttachmentStrip.qml"), panel,
            { theme: theme, itemsModel: fiveFiles, width: 0 })
        for (const width of [0, 4, 8, 40]) {
            item.width = width
            verify(item.cardWidth >= 0, "cards " + item.cardWidth + " wide in " + width)
            compare(item.columns, 1)
        }
    }

    Component { id: itemComponent; Item {} }
    Component { id: rectComponent; Rectangle {} }
    Component { id: textComponent; Text { lineHeightMode: Text.FixedHeight } }
    Component { id: editComponent; TextEdit {} }
    Component { id: fieldComponent; C.TextField { padding: 0; background: null; color: "#141c2b" } }
    Component { id: areaComponent; C.TextArea { padding: 0; background: null; color: "#141c2b" } }
    Component { id: barePopup; C.Popup { x: 178; y: 46; width: 176; height: 76; padding: 0; background: null } }
    Component {
        id: rowButton
        C.AbstractButton {
            padding: 0
            background: Rectangle { color: "transparent"; radius: 8 }
            contentItem: Row { AiGlyph { width: 16; name: "history"; color: "#475569" } Text {} }
        }
    }
    Component {
        id: twoTexts
        C.AbstractButton {
            padding: 0
            background: Rectangle { color: "transparent"; radius: 8 }
            contentItem: Row { Text {} Text {} }
        }
    }
    Component { id: rowComponent; Row { AiGlyph { width: 16; name: "mic"; color: "#b41c2b" } Text {} } }

    // A failed test must not leave the shared items changed for the next one.
    function cleanup() {
        drawing.panel = panel
        panel.width = 366
        panel.height = 350
        theme.dark = false
        theme.panelWidth = 366
        composer.parent = panel
        composer.x = 12
        composer.width = 342
        composer.height = 76
        composer.radius = 16
        composer.scale = 1
        composer.opacity = 1
        composer.visible = true
        composer.color = "#ffffff"
        noticeText.parent.opacity = 1
        noticeText.parent.visible = true
        noticeText.width = 295.5
        noticeText.elide = Text.ElideNone
        model.background.opacity = 1
        model.background.visible = true
        gear.background.visible = true
        popup.close()
    }

    // A Text as the drawing has it, at the drawn place.
    function drawnText(drawn, properties) {
        const item = createTemporaryObject(textComponent, panel, Object.assign(
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h, color: drawn.fg, text: drawn.text },
            properties || {}))
        item.font.pixelSize = drawn.size
        item.font.weight = drawn.weight
        return item
    }
    function labelled(component, drawn) {
        const item = createTemporaryObject(component, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h })
        const row = item.contentItem || item
        const label = row.children[row.children.length - 1]
        label.text = drawn.text
        label.color = drawn.fg
        label.font.pixelSize = drawn.size
        label.font.weight = drawn.weight
        return item
    }

    function test_the_data_marks_what_sizes_itself_by_its_label() {
        for (const [state, name] of [["answer-copied-light-366", "history"], ["recording-light-366", "recordCancel"],
                                     ["recording-light-366", "recordState"], ["empty-light-366", "noticeText"]])
            compare(box(state, name).byLabel, true, state + " " + name)
        for (const [state, name] of [["empty-light-366", "composer"], ["answer-copied-light-366", "draft"],
                                     ["answer-copied-light-366", "model"], ["empty-light-366", "gear"], ["answer-not-useful-light-366", "history"],
                                     ["ended-light-366", "stripText"]])
            compare(box(state, name).byLabel, undefined, state + " " + name)
    }

    function test_the_data_has_the_record_icon() {
        compare(box("recording-light-366", "recordIcon").w, 16)
    }

    function test_a_background_repeated_from_the_parent_is_not_one_of_its_own() {
        const meta = box("attachments-light-366", "attachmentMeta1")
        compare(meta.bg, undefined)
        compare(meta.under, "#fdf3e6")
        same(drawnText(meta), "attachmentMeta1", "attachments-light-366")
    }

    // A popup floats over other content, so its colour is its own all the same.
    function test_a_popup_keeps_its_own_background() {
        compare(box("attach-menu-light-366", "menu").bg, "#ffffff")
    }

    function test_a_hidden_item_does_not_match() {
        composer.visible = false
        differs(composer, "composer", /composer: not visible/)
        composer.visible = true
        noticeText.parent.visible = false
        differs(noticeText, "noticeText", /noticeText: not visible/)
        noticeText.parent.visible = true
    }

    function test_a_see_through_item_does_not_match() {
        composer.opacity = 0
        differs(composer, "composer", /composer: not opaque, opacity 0$/)
        composer.opacity = 1
        noticeText.parent.opacity = 0.5
        differs(noticeText, "noticeText", /noticeText: not opaque, opacity 0.5$/)
        noticeText.parent.opacity = 1
    }

    function test_a_hidden_background_paints_nothing() {
        model.background.visible = false
        differs(model, "model", /background expected #f5f7fa, got none/)
        model.background.visible = true
        model.background.opacity = 0
        differs(model, "model", /background expected #f5f7fa, got none/)
        model.background.opacity = 0.5
        differs(model, "model", /background not opaque, opacity 0.5/)
        model.background.opacity = 1
        gear.background.visible = false
        same(gear, "gear")
        gear.background.visible = true
    }

    function test_a_popup_matches_only_while_it_is_open() {
        differs(popup, "menu", /menu: popup not open/, "settings-menu-light-366")
    }

    function test_a_popup_without_a_background_is_compared_too() {
        const bare = createTemporaryObject(barePopup, panel)
        bare.open()
        tryCompare(bare, "opened", true)
        differs(bare, "menu", /background expected #ffffff, got none/, "settings-menu-light-366")
        bare.close()
    }

    function test_without_a_panel_nothing_matches() {
        drawing.panel = null
        differs(composer, "composer", /composer: no panel/)
        drawing.panel = panel
    }

    function test_what_is_cut_off_must_be_cut_off_in_the_drawing() {
        const frame = createTemporaryObject(itemComponent, panel, { width: 366, height: 300 })
        composer.parent = frame
        same(composer, "composer")
        frame.clip = true
        differs(composer, "composer", /composer: cut off, the drawing shows all of it/)
        composer.parent = panel
        panel.height = 300
        differs(composer, "composer", /composer: cut off, the drawing shows all of it/)
    }

    function test_what_the_drawing_cuts_off_must_be_cut_off() {
        const drawn = box("delete-all-light-366", "row1")
        compare(drawn.clipped, true)
        panel.height = 520
        const row = createTemporaryObject(rectComponent, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h, radius: 8, color: drawn.bg })
        differs(row, "row1", /row1: not cut off, the drawing cuts it off/, "delete-all-light-366")
        const frame = createTemporaryObject(itemComponent, panel, { width: 366, height: 370, clip: true })
        row.parent = frame
        same(row, "row1", "delete-all-light-366")
    }

    function test_sizes_are_those_seen_in_the_panel() {
        composer.transformOrigin = Item.TopLeft
        composer.scale = 0.5
        differs(composer, "composer", /box expected 12,262 342x76, got 12,262 171x38/)
    }

    function test_a_scaled_item_that_looks_as_drawn_matches() {
        const zoomed = createTemporaryObject(itemComponent, panel, { scale: 2, transformOrigin: Item.TopLeft })
        const half = createTemporaryObject(rectComponent, zoomed,
            { x: 6, y: 131, width: 171, height: 38, radius: 8, color: "#ffffff" })
        half.border.width = 0.5
        half.border.color = "#727f93"
        same(half, "composer")
    }

    function test_rounding_noise_is_not_a_pixel() {
        composer.width = 343.0000000000001
        same(composer, "composer")
        composer.width = 342
    }

    function test_corners_of_small_things_are_compared_as_they_look() {
        const dot = box("recording-light-366", "meterBar0")
        const bar = createTemporaryObject(rectComponent, panel,
            { x: dot.x, y: dot.y, width: dot.w, height: dot.h, color: dot.bg })
        for (const radius of [4, 2]) {
            bar.radius = radius
            same(bar, "meterBar0", "recording-light-366")
        }
        bar.radius = 0
        differs(bar, "meterBar0", /radius expected 4, got 0/, "recording-light-366")
        const drawn = box("conversation-light-366", "thumb")
        panel.height = 520
        const thumb = createTemporaryObject(rectComponent, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h, color: drawn.bg, radius: drawn.w / 2 })
        same(thumb, "thumb", "conversation-light-366")
        thumb.radius = 1
        differs(thumb, "thumb", /radius expected 8, got 1/, "conversation-light-366")
    }

    function test_a_cut_off_text_is_not_the_drawn_text() {
        noticeText.elide = Text.ElideRight
        noticeText.width = 293
        verify(noticeText.truncated)
        differs(noticeText, "noticeText", /text is cut off/)
        noticeText.elide = Text.ElideNone
        noticeText.width = 295.5
    }

    function test_a_text_the_drawing_cuts_off_may_be_cut_off() {
        const drawn = box("opened-light-366", "titleText")
        compare(drawn.elided, true)
        const title = drawnText(drawn, { lineHeight: drawn.h, elide: Text.ElideRight })
        verify(title.truncated)
        same(title, "titleText", "opened-light-366")
    }

    readonly property string richRight: 'Chạy trong môi trường cách ly, không dùng <font color="#475569">công cụ</font>.'
    readonly property string richWrong: 'Chạy trong môi trường cách ly, không dùng <b>mạng</b>.'
    readonly property string markRight: "Chạy trong môi trường cách ly, không dùng **công cụ**."
    readonly property string markWrong: "Chạy trong môi trường cách ly, không dùng **mạng**."

    function richItems() {
        const drawn = box("empty-light-366", "noticeText")
        const text = drawnText(drawn, { lineHeight: 18 })
        const edit = createTemporaryObject(editComponent, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h, color: drawn.fg,
              textFormat: TextEdit.RichText, readOnly: true })
        edit.font.pixelSize = drawn.size
        return [[text, Text.StyledText], [text, Text.RichText], [text, Text.MarkdownText],
                [text, Text.AutoText], [edit, TextEdit.RichText]]
    }

    function test_rich_text_must_say_what_is_drawn() {
        const read = /text expected "Chạy .* công cụ.", got "Chạy trong môi trường cách ly, không dùng mạng."/
        for (const [item, format] of richItems()) {
            item.textFormat = format
            item.text = format === Text.MarkdownText ? markWrong : richWrong
            differs(item, "noticeText", read)
        }
    }

    function test_rich_text_is_read_without_its_markup() {
        for (const [item, format] of richItems().reverse()) {
            item.textFormat = format
            item.text = format === Text.MarkdownText ? markRight : richRight
            same(item, "noticeText")
        }
    }

    // The drawing's element is as wide as the room the text has; Qt wraps inside it.
    function test_a_wrapped_text_is_held_to_the_element_box() {
        panel.width = 600
        for (const [state, name, width] of [["ended-light-366", "stripText", 294],
                                            ["delete-all-light-600", "dialogText", 544],
                                            ["download-failed-light-366", "shelfText", 240]]) {
            const drawn = box(state, name)
            const item = drawnText(drawn, { width: width, height: 40, lineHeight: 20, wrapMode: Text.WordWrap })
            same(item, name, state)
            item.wrapMode = Text.NoWrap
            differs(item, name, /lines expected 2, got 1/, state)
            item.wrapMode = Text.WordWrap
            item.width = width - 3
            differs(item, name, /box expected/, state)
            item.visible = false
        }
    }

    // Tight width as Firefox broke it in two; on one line Qt fills the height too.
    function test_a_text_that_wraps_differently_is_noticed() {
        const drawn = box("ended-light-366", "stripText")
        const item = drawnText(drawn, { width: 276.37, height: 40, lineHeight: 20, wrapMode: Text.NoWrap })
        differs(item, "stripText", /lines expected 2, got 1/, "ended-light-366")
    }

    function test_an_input_is_held_to_1px() {
        const drawn = box("archive-light-366", "searchText")
        const input = createTemporaryObject(fieldComponent, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w + 2, height: drawn.h, text: drawn.text, color: drawn.fg })
        input.font.pixelSize = drawn.size
        input.font.weight = drawn.weight
        differs(input, "searchText", /box expected/, "archive-light-366")
    }

    function test_an_empty_input_shows_its_placeholder() {
        for (const [component, state, name] of [[fieldComponent, "archive-light-366", "searchText"],
                                                [areaComponent, "answer-copied-light-366", "draft"]]) {
            const drawn = box(state, name)
            const input = createTemporaryObject(component, panel,
                { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h,
                  placeholderText: drawn.text, placeholderTextColor: drawn.fg })
            input.font.pixelSize = drawn.size
            input.font.weight = drawn.weight
            same(input, name, state)
            input.placeholderText = "Khác"
            differs(input, name, /text expected .*, got "Khác"/, state)
            input.placeholderText = drawn.text
            input.placeholderTextColor = "#141c2b"
            differs(input, name, /colour expected #475569, got #141c2b/, state)
            input.placeholderTextColor = drawn.fg
            input.width = drawn.w + 2
            differs(input, name, /box expected/, state)
            input.visible = false
        }
    }

    function test_the_label_of_a_control_may_sit_in_a_layout() {
        for (const [component, state, name] of [[rowButton, "answer-copied-light-366", "history"],
                                                [rowComponent, "recording-light-366", "recordState"]]) {
            const item = labelled(component, box(state, name))
            const row = item.contentItem || item
            const label = row.children[1]
            same(item, name, state)
            label.text = "Khác"
            differs(item, name, /text expected .*, got "Khác"/, state)
            label.text = box(state, name).text
            label.color = "#000001"
            differs(item, name, /colour expected #[0-9a-f]{6}, got #000001/, state)
            label.color = box(state, name).fg
            label.font.pixelSize = 11
            differs(item, name, /font expected 13px weight [56]00, got 11px/, state)
            label.font.pixelSize = 13
            label.visible = false
            differs(item, name, /text: expected one Text inside, found 0/, state)
            label.visible = true
            const second = createTemporaryObject(textComponent, row, { text: "hai" })
            differs(item, name, /text: expected one Text inside, found 2/, state)
            second.visible = false
            item.visible = false
        }
    }

    function test_a_width_from_a_label_may_be_3px_off() {
        const drawn = box("answer-copied-light-366", "history")
        const item = labelled(rowButton, drawn)
        item.x = drawn.x - 2.03
        item.width = drawn.w + 1.23
        same(item, "history", "answer-copied-light-366")
        item.x = drawn.x - 3.5
        differs(item, "history", /box expected/, "answer-copied-light-366")
        item.x = drawn.x
        item.width = drawn.w + 3.5
        differs(item, "history", /box expected/, "answer-copied-light-366")
        item.width = drawn.w
        item.y = drawn.y + 2
        differs(item, "history", /box expected/, "answer-copied-light-366")
        item.y = drawn.y
        item.height = drawn.h + 2
        differs(item, "history", /box expected/, "answer-copied-light-366")
    }

    // The helper looks for one Text in a container's layout, so a container with a
    // second text has none of its own: each is an entry under its own name.
    function test_no_text_entry_holds_a_different_one() {
        const found = {}
        for (const state in Drawing.states) {
            const entries = Drawing.states[state]
            const view = entries.viewport || entries.body
            for (const outer in entries) {
                const a = entries[outer]
                if (a.text === undefined)
                    continue
                for (const inner in entries) {
                    const b = entries[inner]
                    if (b.text === undefined || b.text === a.text)
                        continue
                    let left = a.x, top = a.y, right = a.x + a.w, bottom = a.y + a.h
                    // What is scrolled out of sight holds nothing that is seen.
                    if (a.clipped && !b.clipped && view) {
                        left = Math.max(left, view.x)
                        top = Math.max(top, view.y)
                        right = Math.min(right, view.x + view.w)
                        bottom = Math.min(bottom, view.y + view.h)
                    }
                    if (b.x >= left - 1 && b.y >= top - 1 && b.x + b.w <= right + 1 && b.y + b.h <= bottom + 1)
                        found[state.replace(/-(light|dark)-(366|600)$/, "") + ": " + outer + " holds " + inner] = true
                }
            }
        }
        compare(Object.keys(found).join("; "), "")
    }

    function test_a_container_with_two_texts_matches_and_so_does_each() {
        const cases = [
            ["mention-results-light-366", "menuRow0", [["menuRowText0", "Báo cáo tháng 12.pdf"], ["location0", "Dự án"]]],
            ["stopped-light-366", "gemini0", [["geminiText0", "Gemini"], ["status", "Đã dừng."]]],
            ["running-menu-light-366", "rowMeta2", [["rowMetaText2", "Hydrogen ·"], ["rowLive2", "Đang trả lời…"]]]]
        const containers = []
        for (const [state, container, texts] of cases) {
            const outer = box(state, container)
            const item = createTemporaryObject(twoTexts, panel,
                { x: outer.x, y: outer.y, width: outer.w, height: outer.h })
            if (outer.bg)
                item.background.color = outer.bg
            texts.forEach(([name, text], i) => item.contentItem.children[i].text = text)
            containers.push(drawing.differences(item, state, container))
            item.visible = false
        }
        compare(containers.filter(found => found).join("\n"), "")
        for (const [state, container, texts] of cases) {
            for (const [name, text] of texts) {
                const drawn = box(state, name)
                compare(drawn.text, text)
                const label = drawnText(drawn, { lineHeight: drawn.h })
                same(label, name, state)
                label.visible = false
            }
        }
        verify(box("settings-menu-light-366", "menuRow0").text !== undefined, "a row with one text keeps it")
    }

    function test_a_container_of_a_cut_off_title_may_be_cut_off() {
        const drawn = box("opened-light-366", "title")
        const row = createTemporaryObject(rowComponent, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h, spacing: 4 })
        const label = row.children[1]
        label.text = drawn.text
        label.color = drawn.fg
        label.font.pixelSize = drawn.size
        label.font.weight = drawn.weight
        label.width = box("opened-light-366", "titleText").w
        label.lineHeightMode = Text.FixedHeight
        label.lineHeight = drawn.h
        label.elide = Text.ElideRight
        verify(label.truncated)
        same(row, "title", "opened-light-366")
        compare(drawn.elided, true)
    }

    function test_what_clips_around_the_panel_does_not_cut_the_panel() {
        const drawn = box("empty-light-366", "panel")
        const frame = createTemporaryObject(itemComponent, test, { width: 100, height: 100, clip: true })
        const own = createTemporaryObject(rectComponent, frame,
            { width: drawn.w, height: drawn.h, radius: drawn.radius, color: drawn.bg })
        drawing.panel = own
        same(own, "panel")
    }

    function test_an_input_gets_no_3px_where_a_label_would() {
        const state = "mention-results-light-366"
        const drawn = box(state, "location0")
        compare(drawn.byLabel, true)
        const input = createTemporaryObject(fieldComponent, panel,
            { x: drawn.x + 0.9, y: drawn.y, width: drawn.w, height: drawn.h, text: drawn.text, color: drawn.fg })
        input.font.pixelSize = drawn.size
        input.font.weight = drawn.weight
        same(input, "location0", state)
        input.x = drawn.x + 2.5
        differs(input, "location0", /box expected/, state)
    }

    function test_a_control_without_a_content_item_has_no_text() {
        const drawn = box("answer-copied-light-366", "history")
        const item = createTemporaryObject(rowButton, panel,
            { x: drawn.x, y: drawn.y, width: drawn.w, height: drawn.h })
        item.contentItem = null
        differs(item, "history", /text: expected one Text inside, found 0/, "answer-copied-light-366")
    }

    // The field fills what the icon and the clear button leave of the search box.
    function test_the_search_text_has_the_room_of_a_field() {
        for (const [state, typed] of [["archive-light-366", false], ["history-search-light-366", true]]) {
            const search = box(state, "search"), drawn = box(state, "searchText")
            const clear = Drawing.states[state].searchClear
            compare(!!clear, typed)
            const end = clear ? clear.x - 8 : search.x + search.w - 8
            const input = createTemporaryObject(fieldComponent, panel,
                { x: drawn.x, y: drawn.y, width: end - drawn.x, height: drawn.h })
            input.font.pixelSize = drawn.size
            input.font.weight = drawn.weight
            if (typed) {
                input.text = drawn.text
                input.color = drawn.fg
            } else {
                input.placeholderText = drawn.text
                input.placeholderTextColor = drawn.fg
            }
            same(input, "searchText", state)
            input.visible = false
        }
    }
}
