import QtQuick
import "drawing.js" as Drawing

// Compares an item of the AI tab with one element of a measured state:
//
//     DrawingCheck { id: drawing; test: myTestCase; panel: itemThatIsTheApPanel }
//     drawing.matches(composer, "empty-light-366", "composer")
//
// The item has to be seen: visible, opaque, and cut off only if the drawing cuts
// it off. Geometry is what the panel shows, within 1 px; x and width within
// 3 px where the drawing says "byLabel", though never for an input.
// Colours, outline, text, font and number of lines: exactly, for what the item
// itself draws. A text or a glyph has an ink; a rectangle, or the background of
// a control, a surface; a control's label is its contentItem, or the one Text
// inside it. Parts inside an item are compared on their own.
QtObject {
    required property var test
    property Item panel

    // Rounding noise is not a difference.
    readonly property real slack: 1e-6

    function matches(item, state, name) {
        const found = differences(item, state, name)
        test.verify(found === "", found)
        return found === ""
    }

    // "" when the item is as drawn.
    function differences(item, state, name) {
        const head = state + " " + name + ": "
        const drawn = Drawing.states[state] && Drawing.states[state][name]
        if (!drawn)
            return head + "not in the drawing"
        if (!panel)
            return head + "no panel"
        if (!item)
            return head + "no item"

        // A Popup is not an item; its background, or else its own item, fills it.
        const popup = !item.mapToItem
        if (popup && !item.opened)
            return head + "popup not open"
        const box = popup ? item.background || item.contentItem.parent : item
        if (!box.visible)
            return head + "not visible"
        if (opacityOf(box) < 1 - slack)
            return head + "not opaque, opacity " + n(opacityOf(box))

        const found = []
        const differ = (what, expected, got) => found.push(what + " expected " + expected + ", got " + got)
        const off = (got, expected, by) => Math.abs(got - expected) > by + slack

        const glyph = item.paths !== undefined
        const input = item.placeholderText !== undefined
        const control = item.color === undefined && item.contentItem !== undefined
        let label = control ? item.contentItem : item
        if (!glyph && !isText(label) && drawn.text !== undefined) {
            const inside = textsIn(label)
            if (inside.length === 1)
                label = inside[0]
            else
                found.push("text: expected one Text inside, found " + inside.length)
        }
        const text = isText(label)
        const worded = text && drawn.text !== undefined

        const rect = box.mapToItem(panel, 0, 0, box.width, box.height)
        const loose = drawn.byLabel && !input ? 3 : 1
        if (off(rect.x, drawn.x, loose) || off(rect.y, drawn.y, 1)
                || off(rect.width, drawn.w, loose) || off(rect.height, drawn.h, 1))
            differ("box", place(drawn.x, drawn.y, drawn.w, drawn.h),
                   place(rect.x, rect.y, rect.width, rect.height))

        let over = outside(rect, Qt.rect(0, 0, panel.width, panel.height))
        // What clips around the panel is not the drawing's business.
        for (let a = box === panel ? null : box.parent; a && a !== panel; a = a.parent)
            if (a.clip)
                over = Math.max(over, outside(rect, a.mapToItem(panel, 0, 0, a.width, a.height)))
        if (drawn.clipped ? over <= 0.5 : over > 1 + slack)
            found.push(drawn.clipped ? "not cut off, the drawing cuts it off"
                                     : "cut off, the drawing shows all of it")

        if (worded && label !== box && (!label.visible || opacityOf(label) < 1 - slack))
            found.push("text not visible")

        const empty = input && label.text === ""
        if (glyph || text && (!control || drawn.text !== undefined)) {
            const ink = String(glyph ? item.color : empty ? label.placeholderTextColor : label.color)
            if (ink !== drawn.fg)
                differ("colour", drawn.fg, ink)
        }
        if (worded) {
            const rich = !empty && isRich(label)
            const shown = empty ? label.placeholderText : rich ? plainText(label) : label.text
            const wanted = rich ? collapsed(drawn.text) : drawn.text
            if (shown !== wanted)
                differ("text", JSON.stringify(wanted), JSON.stringify(shown))
            if (label.truncated && !drawn.elided && drawn.text.indexOf("…") < 0)
                found.push("text is cut off")
            if (!empty && label.lineCount !== undefined && label.lineCount !== (drawn.lines || 1))
                differ("lines", drawn.lines || 1, label.lineCount)
            const size = n(label.font.pixelSize * zoomOf(label))
            if (size !== n(drawn.size) || label.font.weight !== drawn.weight)
                differ("font", drawn.size + "px weight " + drawn.weight,
                       size + "px weight " + label.font.weight)
        }

        const surface = item.color !== undefined && !isText(item) && !glyph ? item : item.background
        let painted = !!surface && surface.color !== undefined
        if (painted && surface !== box) {
            if (!surface.visible || surface.opacity === 0)
                painted = false
            else if (surface.opacity < 1 - slack)
                found.push("background not opaque, opacity " + n(surface.opacity))
        }
        const zoom = painted ? zoomOf(surface) : 1
        const fill = painted && surface.color.a > 0 ? String(surface.color) : "none"
        // An untouched border reports 1 px black and draws nothing.
        const border = painted ? surface.border : undefined
        const ring = border && border.width > 0 && border.color.a > 0
            && !(border.width === 1 && String(border.color) === "#000000")
            ? n(border.width * zoom) + "px " + border.color : ""
        if (drawn.bg !== undefined) {
            if (fill !== drawn.bg)
                differ("background", drawn.bg, fill)
        } else if (fill !== "none" && fill !== drawn.under) {
            differ("background", "none", fill)
        }
        const outline = drawn.line ? drawn.lineWidth + "px " + drawn.line : ""
        if (ring !== outline)
            differ("outline", outline || "none", ring || "0px")
        if (drawn.radius !== undefined && (fill !== "none" || ring) && surface.radius !== undefined) {
            // No corner is rounder than half the shorter side.
            const seen = (radius, w, h) => Math.min(radius, w / 2, h / 2)
            const on = surface.mapToItem(panel, 0, 0, surface.width, surface.height)
            if (off(seen(surface.radius * zoom, on.width, on.height), seen(drawn.radius, drawn.w, drawn.h), 1))
                differ("radius", drawn.radius, surface.radius)
        }

        return found.length ? head + found.join("; ") : ""
    }

    function n(v) {
        return String(Math.round(v * 100) / 100)
    }

    function place(x, y, w, h) {
        return n(x) + "," + n(y) + " " + n(w) + "x" + n(h)
    }

    function opacityOf(item) {
        let opacity = 1
        for (let i = item; i; i = i.parent)
            opacity *= i.opacity
        return opacity
    }

    // Panel pixels in one pixel of the item.
    function zoomOf(item) {
        const a = item.mapToItem(panel, 0, 0), b = item.mapToItem(panel, 1, 0)
        return Math.hypot(b.x - a.x, b.y - a.y)
    }

    // How far a rectangle reaches out of another.
    function outside(rect, by) {
        return Math.max(by.x - rect.x, by.y - rect.y,
                        rect.x + rect.width - by.x - by.width, rect.y + rect.height - by.y - by.height)
    }

    function isText(item) {
        return !!item && item.text !== undefined && item.font !== undefined && item.color !== undefined
    }

    function textsIn(parent) {
        let found = []
        for (let i = 0; parent && i < parent.children.length; i++) {
            const child = parent.children[i]
            if (child.visible && child.opacity > 0)
                found = found.concat(isText(child) ? [child] : textsIn(child))
        }
        return found
    }

    function isRich(label) {
        const format = label.textFormat
        return format !== undefined && format !== Text.PlainText
            && (format !== Text.AutoText || /<\/?[a-z!][^>]*>/i.test(label.text))
    }

    function collapsed(text) {
        return text.replace(/\s+/g, " ").trim()
    }

    // What a rich label shows, without its markup.
    function plainText(label) {
        if (label.getText)
            return collapsed(label.getText(0, label.length))
        let text = label.text
        if (label.textFormat === Text.MarkdownText)
            text = text.replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
                       .replace(/^\s*(#+|[-*+]|\d+\.)\s+/gm, "")
                       .replace(/\*+|__|`+/g, "")
        const entities = { lt: "<", gt: ">", quot: "\"", "#39": "'", nbsp: " ", amp: "&" }
        return collapsed(text.replace(/<(br|\/p|\/li|\/div)\b[^>]*>/gi, " ")
                             .replace(/<\/?[a-z!][^>]*>/gi, "")
                             .replace(/&(lt|gt|quot|#39|nbsp|amp);/g, (_, name) => entities[name]))
    }
}
