import QtQuick
import QtQuick.Shapes

// The icons of the approved drawing. Theme icons change shape with the size
// and the icon theme, and some keep their own colours.
Shape {
    id: glyph
    objectName: "aiGlyph"
    required property string name
    property color color
    readonly property var paths: ({
        check: "M4 12L9 17L20 6",
        clip: "M9 14L17 6A2 2 0 0 1 20 9L10 19A4 4 0 0 1 4 13L14 3M8 15L16 7",
        close: "M6 6L18 18M6 18L18 6",
        doc: "M5 2H14L19 7V22H5ZM14 2V8H19M9 12H15M9 16H14",
        find: "M3 10A7 7 0 0 1 17 10A7 7 0 0 1 3 10ZM16 16L21 21",
        folder: "M2 5H10L12 7H22V20H2ZM2 10H22",
        mic: "M12 2A3 3 0 0 1 15 5V12A3 3 0 0 1 9 12V5A3 3 0 0 1 12 2ZM5 11A7 7 0 0 0 19 11M12 18V22M9 22H15",
        lock: "M7 10L17 10A3 3 0 0 1 20 13L20 19A3 3 0 0 1 17 22L7 22A3 3 0 0 1 4 19L4 13A3 3 0 0 1 7 10ZM8 10V6A4 4 0 0 1 16 6V10M12 15V17",
        pdf: "M5 2H14L19 7V10M14 2V8H19M3 20V13H5A2 2 0 0 1 5 17H3M10 13V20H11A3 3 0 0 0 14 17V16A3 3 0 0 0 11 13ZM17 20V13H21M17 16.5H20",
        play: "M8 5V19L19 12Z",
        plus: "M4 12H20M12 4V20",
        stop: "M6 5H18A1 1 0 0 1 19 6V18A1 1 0 0 1 18 19H6A1 1 0 0 1 5 18V6A1 1 0 0 1 6 5Z",
        warn: "M11 4Q12 2 13 4L22 20H2ZM12 10V14M12 17V17.2"
    })
    width: 18
    height: width
    preferredRendererType: Shape.CurveRenderer
    Accessible.ignored: true

    ShapePath {
        scale: Qt.size(glyph.width / 24, glyph.width / 24)
        strokeColor: glyph.name === "stop" ? "transparent" : glyph.color
        strokeWidth: (glyph.name === "check" ? 2.5 : (glyph.name === "warn" ? 2 : 1.7)) * glyph.width / 24
        fillColor: glyph.name === "play" || glyph.name === "stop" ? glyph.color : "transparent"
        capStyle: ShapePath.RoundCap
        joinStyle: ShapePath.RoundJoin
        PathSvg { path: glyph.paths[glyph.name] }
    }
}
