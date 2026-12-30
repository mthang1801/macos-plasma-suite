import QtQuick
import QtQuick.Shapes

// The icons of the approved drawing. Theme icons change shape with the size
// and the icon theme, and some keep their own colours.
Shape {
    id: glyph
    objectName: "aiGlyph"
    required property string name
    property color color
    // Stroke width in the 24 box of the drawing.
    property real weight: 1.8
    // The drawing's symbols, written with absolute commands. PathSvg takes no
    // transform, so the thumbs down carry turned coordinates.
    readonly property var paths: {
        const p = {
            archive: "M3 4H21V9H3ZM5 9V20H19V9M10 13H14",
            arrow: "M12 20V4M5 11L12 4L19 11",
            back: "M20 12H4M11 5L4 12L11 19",
            bolt: "M13 2L4 14H11L10 22L20 10H13Z",
            caret: "M5 9L12 16L19 9",
            check: "M4 12L9 17L20 6",
            checkboxOff: "M5 3H19Q21 3 21 5V19Q21 21 19 21H5Q3 21 3 19V5Q3 3 5 3Z",
            checkboxOn: "M5 3H19Q21 3 21 5V19Q21 21 19 21H5Q3 21 3 19V5Q3 3 5 3ZM7 12L10 15L17 8",
            close: "M6 6L18 18M6 18L18 6",
            copy: "M10 8H19Q21 8 21 10V20Q21 22 19 22H10Q8 22 8 20V10Q8 8 10 8ZM4 16H3V2H15V4",
            device: "M5 3H19V21H5ZM5 7H19M15 14A3 3 0 1 1 9 14A3 3 0 1 1 15 14Z",
            download: "M12 3V16M6 10L12 16L18 10M3 18V20H21V18",
            error: "M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12ZM12 7V13M12 16V16.4",
            file: "M5 2H14L19 7V22H5ZM14 2V8H19M9 12H15M9 16H14",
            folder: "M3 20V4H10L12 7H21V11H7L3 20ZM3 20H13M16 18H21M18.5 15.5V20.5",
            folderPlain: "M2 5H10L12 7H22V20H2ZM2 10H22",
            gear: "M10 2H14L14.6 4.6L16.6 5.5L19.1 4.4L21.3 8.2L19.3 10.1V13.9L21.3 15.8L19.1 19.6L16.6 18.5L14.6 19.4L14 22H10L9.4 19.4L7.4 18.5L4.9 19.6L2.7 15.8L4.7 13.9V10.1L2.7 8.2L4.9 4.4L7.4 5.5L9.4 4.6ZM15.5 12A3.5 3.5 0 1 1 8.5 12A3.5 3.5 0 1 1 15.5 12Z",
            history: "M3 5V10H8M3.5 10A9 9 0 1 1 4.5 17M12 7V12L15 14",
            image: "M5 3H19Q21 3 21 5V19Q21 21 19 21H5Q3 21 3 19V5Q3 3 5 3ZM3 17L9 11L16 18M14 16L18 12L21 15M17 8A1.5 1.5 0 1 1 14 8A1.5 1.5 0 1 1 17 8Z",
            info: "M22 12A10 10 0 1 1 2 12A10 10 0 1 1 22 12ZM12 11V17M12 7V7.4",
            lock: "M6 10H18Q20 10 20 12V19Q20 21 18 21H6Q4 21 4 19V12Q4 10 6 10ZM8 10V7A4 4 0 0 1 16 7V10M12 14V17",
            mic: "M8.5 6A3.5 3.5 0 1 1 15.5 6V12A3.5 3.5 0 1 1 8.5 12ZM5 11V12A7 7 0 0 0 19 12V11M12 19V22",
            more: "M5 11A1 1 0 1 1 5 13A1 1 0 0 1 5 11M12 11A1 1 0 1 1 12 13A1 1 0 0 1 12 11M19 11A1 1 0 1 1 19 13A1 1 0 0 1 19 11",
            pdf: "M5 10V2H14L19 7V10M14 2V8H19M3 21V13H5A2 2 0 0 1 5 17H3M10 13V21H11A3 3 0 0 0 14 18V16A3 3 0 0 0 11 13ZM17 21V13H21M17 17H20",
            pencil: "M4 15L16 3A2 2 0 0 1 19 3L21 5A2 2 0 0 1 21 8L9 20L3 21ZM14 5L19 10M4 15L9 20",
            pin: "M7 3H17L15 6V11L19 15V16H5V15L9 11V6ZM12 16V22",
            plus: "M5 12H19M12 5V19",
            search: "M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10ZM15 15L21 21",
            shield: "M4 6L12 3L20 6V11Q20 17 12 21Q4 17 4 11ZM2 12H7L10 7L14 17L17 12H22",
            spark: "M12 2C13.5 9 15 10.5 22 12C15 13.5 13.5 15 12 22C10.5 15 9 13.5 2 12C9 10.5 10.5 9 12 2Z",
            stop: "M7 5H17Q19 5 19 7V17Q19 19 17 19H7Q5 19 5 17V7Q5 5 7 5Z",
            thumbDown: "M21 14H17V3H21ZM17 14C14 16 13 19 13 22H12A3 3 0 0 1 9 19L10 15H5A2.5 2.5 0 0 1 2.6 11.8L4.6 4.8A2.5 2.5 0 0 1 7 3H17Z",
            thumbDownFilled: "M21 14H17V3H21ZM17 14C14 16 13 19 13 22H12A3 3 0 0 1 9 19L10 15H5A2.5 2.5 0 0 1 2.6 11.8L4.6 4.8A2.5 2.5 0 0 1 7 3H17Z",
            thumbUp: "M3 10H7V21H3ZM7 10C10 8 11 5 11 2H12A3 3 0 0 1 15 5L14 9H19A2.5 2.5 0 0 1 21.4 12.2L19.4 19.2A2.5 2.5 0 0 1 17 21H7Z",
            thumbUpFilled: "M3 10H7V21H3ZM7 10C10 8 11 5 11 2H12A3 3 0 0 1 15 5L14 9H19A2.5 2.5 0 0 1 21.4 12.2L19.4 19.2A2.5 2.5 0 0 1 17 21H7Z",
            timer: "M20 14A8 8 0 1 1 4 14A8 8 0 1 1 20 14ZM10 2H14M12 2V6M12 14L15 10M17 8L19 6",
            trash: "M3 6H21M9 6V3H15V6M6 6L7 21H17L18 6M10 10V17M14 10V17",
            unarchive: "M3 3H21V7H3ZM5 7V20H19V7M12 17V10M9 13L12 10L15 13",
            unpin: "M10 3H17L15 6V11M9 9V11L5 15V16H16M12 16V22M3 3L21 21",
            wand: "M3 18L15 6L18 9L6 21ZM12 9L15 12M6 3V7M4 5H8M20 13V17M18 15H22M20 2V4M19 3H21",
            warning: "M10.5 4Q12 1.5 13.5 4L21.5 18Q23 20.5 20 20.5H4Q1 20.5 2.5 18ZM12 9V13M12 16V16.4",
            // Not in the drawing.
            clip: "M9 14L17 6A2 2 0 0 1 20 9L10 19A4 4 0 0 1 4 13L14 3M8 15L16 7",
            play: "M8 5V19L19 12Z",
            // Desktop model families (distinct from Gemini's filled 4-point spark).
            modelClaude: "M12 3V21M4.2 7.5L19.8 16.5M19.8 7.5L4.2 16.5",
            modelOrchestrator: "M14.5 5.5A2.5 2.5 0 1 1 9.5 5.5A2.5 2.5 0 1 1 14.5 5.5ZM8 18A2.5 2.5 0 1 1 3 18A2.5 2.5 0 1 1 8 18ZM21 18A2.5 2.5 0 1 1 16 18A2.5 2.5 0 1 1 21 18ZM10.8 7.7L6.7 15.8M13.2 7.7L17.3 15.8M8 18H16",
            modelDefault: "M12 3L20 7.5V16.5L12 21L4 16.5V7.5ZM12 12L20 7.5M12 12V21M12 12L4 7.5",
            // Ascending reasoning-effort bars (1 to 4 M subpaths), plus neutral slider fallback.
            effort1: "M3 19V15",
            effort2: "M3 19V15M9 19V12",
            effort3: "M3 19V15M9 19V12M15 19V8",
            effort4: "M3 19V15M9 19V12M15 19V8M21 19V4",
            effortDefault: "M4 8H20M9 5V11M4 16H20M15 13V19"
        }
        p.doc = p.file
        p.find = p.search
        p.warn = p.warning
        return p
    }
    readonly property bool filled: ["spark", "more", "stop", "thumbUpFilled", "thumbDownFilled", "play"]
        .indexOf(name) >= 0
    width: 18
    height: width
    preferredRendererType: Shape.CurveRenderer
    Accessible.ignored: true

    ShapePath {
        scale: Qt.size(glyph.width / 24, glyph.width / 24)
        strokeColor: glyph.color
        strokeWidth: glyph.weight * glyph.width / 24
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap
        joinStyle: ShapePath.RoundJoin
        PathSvg { path: glyph.paths[glyph.name] }
    }

    // On its own: with fill and stroke in one path, Shape.CurveRenderer keeps
    // the old stroke colour when the fill goes away.
    ShapePath {
        scale: Qt.size(glyph.width / 24, glyph.width / 24)
        strokeWidth: -1
        fillColor: glyph.color
        PathSvg { path: glyph.filled ? glyph.paths[glyph.name] : "" }
    }
}
