import QtQuick

// The colour and size tables of the approved drawing, under the names of its
// CSS variables. Sizes are logical pixels of the panel.
QtObject {
    property bool dark: false
    property int panelWidth: 366
    readonly property bool wide: panelWidth >= 520

    readonly property color panel: dark ? "#161a22" : "#f5f7fa"
    readonly property color raised: dark ? "#212733" : "#ffffff"
    readonly property color bubble: dark ? "#1d3556" : "#e0ecff"
    readonly property color code: dark ? "#0f131a" : "#eaeff5"
    readonly property color hover: dark ? "#2a3140" : "#e9eef6"
    readonly property color warnTint: dark ? "#2c2418" : "#fdf3e6"
    readonly property color errTint: dark ? "#311d22" : "#fdecec"
    readonly property color hairline: dark ? "#303846" : "#d7dfe9"
    readonly property color outline: dark ? "#758398" : "#727f93"
    readonly property color text: dark ? "#f2f5fa" : "#141c2b"
    readonly property color secondary: dark ? "#b2bed0" : "#475569"
    // Never on code or hover.
    readonly property color disabled: dark ? "#8493a9" : "#647084"
    readonly property color accent: dark ? "#6bb4ff" : "#005cc5"
    readonly property color accentText: dark ? "#08182e" : "#ffffff"
    readonly property color selection: dark ? "#244e82" : "#b4d7ff"
    readonly property color warning: dark ? "#f5b245" : "#8c4600"
    readonly property color error: dark ? "#ff808b" : "#b41c2b"
    readonly property color success: dark ? "#5ad98a" : "#0f6b3b"
    // The tab button and the glass around the panel.
    readonly property color tabAI: "#005cc5"
    readonly property color tabInk: "#ffffff"
    readonly property color glass: dark ? "#101218" : "#dfe4ee"
    readonly property color glint: dark ? "#242527" : "#f1f5fb"
    readonly property color shade: dark ? "#131728" : "#c8d0e2"
    readonly property color tile: dark ? "#121419" : "#d9dfe9"
    readonly property color tileEdge: dark ? "#51545c" : "#b8bfcc"
    readonly property color tileInk: dark ? "#c4cbd5" : "#292e36"
    readonly property color grip: dark ? "#5b5d60" : "#b9bfc9"
    // Under menus and tooltips. The drawing mixes it from the light text
    // colour, in both themes.
    readonly property color shadow: "#26141c2b"

    readonly property int width: wide ? 600 : 366
    readonly property int height: wide ? 472 : 350
    readonly property int pad: wide ? 16 : 12
    readonly property int header: 32
    readonly property int gap: 8
    readonly property int control: wide ? 32 : 28
    readonly property int composer: wide ? 80 : 76
    readonly property int inset: wide ? 12 : 8
    readonly property int tools: wide ? 544 : 326
    readonly property int step: wide ? 8 : 4
    readonly property int modelWidth: wide ? 196 : 140
    readonly property int reviewWidth: wide ? 108 : 86
    readonly property int small: 12
    readonly property int icon: 16
    readonly property int bar: 28
    readonly property int gutter: 12
    readonly property int thumb: 6
    readonly property int over: 8
    readonly property int minimum: 32
    readonly property int file: wide ? 244 : 212
    readonly property int card: 56
    readonly property int target: 28
    readonly property int search: 32
    readonly property int item: 52
    readonly property int unit: 4
    readonly property int box: 20
    readonly property int shelf: wide ? 48 : 36
    readonly property int feedback: 48
    readonly property int group: wide ? 20 : 24
    readonly property int menu: wide ? 420 : 342
    readonly property int attachMenu: 208
    readonly property int reviewMenu: 144
    readonly property int settingsMenu: 176
    readonly property int tip: 28
    readonly property int mention: wide ? 384 : 342
    readonly property int round: 16
    readonly property int corner: 4
    readonly property int radius: 12
    readonly property int well: 10
    readonly property int button: 8
    readonly property int line: 1
    readonly property int focus: 2
    readonly property int tab: 30
    // Widest bubble, as a share of the column.
    readonly property real limit: 0.85

    readonly property string sansFamily: "Noto Sans"
    readonly property string fixedFamily: "Noto Sans Mono"
    readonly property int titleSize: 16
    readonly property int titleLine: 24
    readonly property int bodySize: 14
    readonly property int bodyLine: 21
    readonly property int labelSize: 13
    readonly property int labelLine: 20
    readonly property int metaSize: 12
    readonly property int metaLine: 18
    readonly property int editedLine: 16
    readonly property int monoSize: 13
    readonly property int monoLine: 20
}
