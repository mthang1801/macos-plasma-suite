import QtQuick
import QtQuick.Layouts

// Loads TrialChat asynchronously so clicking the AI tab paints a lightweight
// themed status surface immediately instead of blocking the Island UI thread.
Loader {
    id: loader

    // Match TrialChat.qml's height contract so the Island does not jump when ready.
    property real availableHeight: Screen.desktopAvailableHeight > 0
        ? Math.max(0, Screen.desktopAvailableHeight - 150) : 350
    readonly property real placeholderHeight: Math.min(350, Math.max(0, availableHeight))
    property bool dark: loader.palette.window.hslLightness < 0.5
    readonly property bool loadingState: active && status === Loader.Loading
    readonly property bool errorState: active && status === Loader.Error
    readonly property bool showingPlaceholder: loadingState || errorState
    readonly property bool visibleStatus: showingPlaceholder && visible
    readonly property string loadingText: "Đang mở AI…"
    readonly property string errorText: "Không mở được Island AI. Hãy thử mở lại thẻ AI."
    readonly property string statusText: errorState ? errorText : loadingText
    readonly property alias theme: aiTheme

    asynchronous: true
    source: "TrialChat.qml"
    clip: true
    // Loader's C++ implicitHeight is read-only (0 until item is Ready); drive
    // ColumnLayout sizing with Layout.preferredHeight while the placeholder shows.
    Layout.preferredHeight: status === Loader.Ready && item ? -1
        : (showingPlaceholder ? placeholderHeight : 0)

    function announceStatus() {
        if (!visibleStatus || !Window.window || !Window.window.visible)
            return
        if (typeof statusLabel.Accessible.announce === "function")
            statusLabel.Accessible.announce(
                statusText,
                errorState ? Accessible.Assertive : Accessible.Polite
            )
    }

    onVisibleStatusChanged: if (visibleStatus) announceStatus()
    onErrorStateChanged: if (errorState && visibleStatus) announceStatus()

    AiTheme {
        id: aiTheme
        dark: loader.dark
        panelWidth: loader.width
    }

    Rectangle {
        id: placeholder
        objectName: "aiLoadingPlaceholder"
        anchors.fill: parent
        z: 1
        visible: loader.showingPlaceholder
        radius: aiTheme.round
        color: aiTheme.panel
        border.width: 0

        Text {
            id: statusLabel
            objectName: "aiLoadingText"
            anchors.centerIn: parent
            width: Math.max(0, parent.width - 2 * aiTheme.pad)
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            text: loader.statusText
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            font.family: aiTheme.sansFamily
            font.pixelSize: aiTheme.bodySize
            font.weight: Font.Medium
            lineHeightMode: Text.FixedHeight
            lineHeight: aiTheme.bodyLine
            color: loader.errorState ? aiTheme.error : aiTheme.secondary
            Accessible.role: loader.errorState ? Accessible.AlertMessage : Accessible.StaticText
            Accessible.name: text
        }
    }
}
