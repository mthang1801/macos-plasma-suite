import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.layershell as LayerShell
import "shared" as Glass

Window {
    id: overlayWin

    required property var viCtrl
    property int glassIntensity: 1
    property int tintMode: 0
    property real popupOpacity: 0.56
    property bool showGlowBorder: true
    property bool useActiveScreen: true

    property bool dragging: false
    property bool hasSelection: false
    property real dragStartX: 0
    property real dragStartY: 0
    property real dragCurX: 0
    property real dragCurY: 0

    readonly property bool isSelecting: Boolean(viCtrl && viCtrl.phase === "selecting")
    readonly property bool isResultsVisible: Boolean(viCtrl && (viCtrl.phase === "analyzing" || viCtrl.phase === "results"))

    readonly property real selX: Math.max(0, Math.min(dragStartX, dragCurX))
    readonly property real selY: Math.max(0, Math.min(dragStartY, dragCurY))
    readonly property real selW: Math.max(0, Math.abs(dragCurX - dragStartX))
    readonly property real selH: Math.max(0, Math.abs(dragCurY - dragStartY))

    signal closed()

    visible: false
    color: "transparent"
    flags: Qt.FramelessWindowHint | Qt.NoDropShadowWindowHint

    LayerShell.Window.layer: LayerShell.Window.LayerOverlay
    LayerShell.Window.anchors: LayerShell.Window.AnchorTop
        | LayerShell.Window.AnchorBottom
        | LayerShell.Window.AnchorLeft
        | LayerShell.Window.AnchorRight
    LayerShell.Window.exclusionZone: -1
    LayerShell.Window.keyboardInteractivity: LayerShell.Window.KeyboardInteractivityOnDemand
    LayerShell.Window.activateOnShow: true
    LayerShell.Window.wantsToBeOnActiveScreen: overlayWin.useActiveScreen

    function openOverlay(targetScreen, preferActiveScreen) {
        const activeMode = (preferActiveScreen === true) || !targetScreen;
        overlayWin.useActiveScreen = activeMode;
        if (!activeMode && targetScreen) {
            overlayWin.screen = targetScreen;
            // Set full target geometry before first show so the 0x0 window centre does not land on the wrong screen.
            overlayWin.width = targetScreen.width;
            overlayWin.height = targetScreen.height;
            overlayWin.x = targetScreen.virtualX;
            overlayWin.y = targetScreen.virtualY;
        }
        dragging = false;
        hasSelection = false;
        overlayWin.visible = true;
        Qt.callLater(function() {
            if (!overlayWin.visible) {
                return;
            }
            overlayWin.requestActivate();
            keyboardScope.forceActiveFocus();
        });
    }

    function closeOverlay() {
        dragging = false;
        hasSelection = false;
        overlayWin.visible = false;
        if (viCtrl) {
            viCtrl.resetAll();
        }
        overlayWin.closed();
    }

    function commitRegionSelection() {
        if (selW < 14 || selH < 14 || !viCtrl) {
            hasSelection = false;
            return;
        }
        // Map selection box cleanly against frozen image painted rectangle
        const pw = frameImg.paintedWidth > 0 ? frameImg.paintedWidth : overlayWin.width;
        const ph = frameImg.paintedHeight > 0 ? frameImg.paintedHeight : overlayWin.height;
        const ox = (overlayWin.width - pw) * 0.5;
        const oy = (overlayWin.height - ph) * 0.5;
        const nx = Math.max(0, Math.min(1, (selX - ox) / pw));
        const ny = Math.max(0, Math.min(1, (selY - oy) / ph));
        const nw = Math.max(0.01, Math.min(1.0 - nx, selW / pw));
        const nh = Math.max(0.01, Math.min(1.0 - ny, selH / ph));
        viCtrl.analyzeRegionNorm(nx, ny, nw, nh);
    }

    Item {
        id: keyboardScope
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: {
            if (overlayWin.dragging) {
                overlayWin.dragging = false;
                overlayWin.hasSelection = false;
            } else {
                overlayWin.closeOverlay();
            }
        }

        // Frozen screen frame beneath selection overlay
        Image {
            id: frameImg
            anchors.fill: parent
            source: (viCtrl && viCtrl.framePath.length > 0) ? ("file://" + viCtrl.framePath) : ""
            cache: false
            fillMode: Image.PreserveAspectFit
        }

        // Selecting Dim Scrim (either full dim before drag, or 4 cutout rectangles leaving crop crystal-clear)
        Rectangle {
            visible: overlayWin.isSelecting && !overlayWin.hasSelection
            anchors.fill: parent
            color: Qt.rgba(0.02, 0.04, 0.08, 0.34)
        }

        // 4 Cutout Scrim Rectangles while selection box is active
        Item {
            visible: overlayWin.isSelecting && overlayWin.hasSelection
            anchors.fill: parent

            Rectangle {
                x: 0; y: 0; width: parent.width; height: overlayWin.selY
                color: Qt.rgba(0.02, 0.04, 0.08, 0.44)
            }
            Rectangle {
                x: 0; y: overlayWin.selY + overlayWin.selH; width: parent.width; height: Math.max(0, parent.height - (overlayWin.selY + overlayWin.selH))
                color: Qt.rgba(0.02, 0.04, 0.08, 0.44)
            }
            Rectangle {
                x: 0; y: overlayWin.selY; width: overlayWin.selX; height: overlayWin.selH
                color: Qt.rgba(0.02, 0.04, 0.08, 0.44)
            }
            Rectangle {
                x: overlayWin.selX + overlayWin.selW; y: overlayWin.selY; width: Math.max(0, parent.width - (overlayWin.selX + overlayWin.selW)); height: overlayWin.selH
                color: Qt.rgba(0.02, 0.04, 0.08, 0.44)
            }

            // Crisp Glass Selection Border & Corner Ticks
            Rectangle {
                x: overlayWin.selX
                y: overlayWin.selY
                width: overlayWin.selW
                height: overlayWin.selH
                color: "transparent"
                border.width: 2
                border.color: "#5AC8FA"
                radius: 4

                Rectangle { width: 10; height: 3; color: "#FFFFFF"; anchors.left: parent.left; anchors.top: parent.top }
                Rectangle { width: 3; height: 10; color: "#FFFFFF"; anchors.left: parent.left; anchors.top: parent.top }
                Rectangle { width: 10; height: 3; color: "#FFFFFF"; anchors.right: parent.right; anchors.top: parent.top }
                Rectangle { width: 3; height: 10; color: "#FFFFFF"; anchors.right: parent.right; anchors.top: parent.top }
                Rectangle { width: 10; height: 3; color: "#FFFFFF"; anchors.left: parent.left; anchors.bottom: parent.bottom }
                Rectangle { width: 3; height: 10; color: "#FFFFFF"; anchors.left: parent.left; anchors.bottom: parent.bottom }
                Rectangle { width: 10; height: 3; color: "#FFFFFF"; anchors.right: parent.right; anchors.bottom: parent.bottom }
                Rectangle { width: 3; height: 10; color: "#FFFFFF"; anchors.right: parent.right; anchors.bottom: parent.bottom }
            }

            // Live Pixel Size Badge
            Rectangle {
                x: Math.min(parent.width - width - 8, Math.max(8, overlayWin.selX))
                y: overlayWin.selY > 30 ? (overlayWin.selY - 26) : (overlayWin.selY + 8)
                implicitWidth: Math.round(dimLbl.implicitWidth + 14)
                implicitHeight: 20
                radius: 10
                color: Qt.rgba(0.05, 0.07, 0.11, 0.84)
                border.width: 1
                border.color: Qt.rgba(0.35, 0.78, 0.98, 0.55)

                Label {
                    id: dimLbl
                    anchors.centerIn: parent
                    text: Math.round(overlayWin.selW) + " × " + Math.round(overlayWin.selH)
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    color: "#FFFFFF"
                }
            }
        }

        // Apple Intelligence Iridescent Perimeter Edge Glow
        Rectangle {
            visible: overlayWin.showGlowBorder && overlayWin.isSelecting
            anchors.fill: parent
            anchors.margins: 2
            radius: 12
            color: "transparent"
            border.width: 3
            border.color: "#5AC8FA"
            opacity: 0.78

            SequentialAnimation on opacity {
                running: overlayWin.visible && overlayWin.isSelecting && overlayWin.showGlowBorder
                loops: Animation.Infinite
                NumberAnimation { from: 0.45; to: 0.92; duration: 950; easing.type: Easing.InOutSine }
                NumberAnimation { from: 0.92; to: 0.45; duration: 950; easing.type: Easing.InOutSine }
            }
        }

        // Selection MouseArea (handles drag-to-crop)
        MouseArea {
            visible: overlayWin.isSelecting
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton | Qt.RightButton
            cursorShape: Qt.CrossCursor

            onPressed: function(mouse) {
                if (mouse.button === Qt.RightButton) {
                    overlayWin.closeOverlay();
                    return;
                }
                overlayWin.dragging = true;
                overlayWin.hasSelection = true;
                overlayWin.dragStartX = mouse.x;
                overlayWin.dragStartY = mouse.y;
                overlayWin.dragCurX = mouse.x;
                overlayWin.dragCurY = mouse.y;
            }
            onPositionChanged: function(mouse) {
                if (overlayWin.dragging) {
                    overlayWin.dragCurX = Math.max(0, Math.min(width, mouse.x));
                    overlayWin.dragCurY = Math.max(0, Math.min(height, mouse.y));
                }
            }
            onReleased: function(mouse) {
                if (!overlayWin.dragging) {
                    return;
                }
                overlayWin.dragging = false;
                overlayWin.dragCurX = Math.max(0, Math.min(width, mouse.x));
                overlayWin.dragCurY = Math.max(0, Math.min(height, mouse.y));
                overlayWin.commitRegionSelection();
            }
        }

        // Top-Center Floating Liquid Glass Instruction & Mode Bar
        Glass.GlassSurface {
            visible: overlayWin.isSelecting && !overlayWin.dragging
            anchors.top: parent.top
            anchors.topMargin: 22
            anchors.horizontalCenter: parent.horizontalCenter
            implicitWidth: Math.round(modeBarRow.implicitWidth + 20)
            implicitHeight: 40
            radius: 20
            intensity: overlayWin.glassIntensity
            tintMode: overlayWin.tintMode
            fillOpacity: Math.max(0.54, overlayWin.popupOpacity)
            enablePointerSheen: false

            RowLayout {
                id: modeBarRow
                anchors.centerIn: parent
                spacing: 8

                Kirigami.Icon {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
                    source: "view-barcode-qr"
                    isMask: true
                    color: "#5AC8FA"
                }

                Label {
                    text: i18n("Drag region to scan text, QR, or Ask AI")
                    font.pixelSize: 12
                    font.weight: Font.Medium
                    color: Glass.GlassTokens.textPrimary
                }

                Rectangle {
                    implicitWidth: 1
                    implicitHeight: 18
                    color: Glass.GlassTokens.dividerColor(overlayWin.glassIntensity)
                }

                Rectangle {
                    implicitWidth: Math.round(fullLbl.implicitWidth + 14)
                    implicitHeight: 26
                    radius: 13
                    color: fullMouse.containsMouse
                        ? Glass.GlassTokens.pillActiveFill(overlayWin.glassIntensity)
                        : Glass.GlassTokens.pillHoverFill(overlayWin.glassIntensity)

                    Label {
                        id: fullLbl
                        anchors.centerIn: parent
                        text: i18n("Full Screen")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                    }

                    MouseArea {
                        id: fullMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (viCtrl) viCtrl.analyzeFullFrame()
                    }
                }

                Rectangle {
                    implicitWidth: Math.round(winLbl.implicitWidth + 14)
                    implicitHeight: 26
                    radius: 13
                    color: winMouse.containsMouse
                        ? Glass.GlassTokens.pillActiveFill(overlayWin.glassIntensity)
                        : Glass.GlassTokens.pillHoverFill(overlayWin.glassIntensity)

                    Label {
                        id: winLbl
                        anchors.centerIn: parent
                        text: i18n("Window")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                    }

                    MouseArea {
                        id: winMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            overlayWin.visible = false;
                            if (viCtrl) viCtrl.startCapture("window");
                        }
                    }
                }

                Rectangle {
                    implicitWidth: Math.round(cbLbl.implicitWidth + 14)
                    implicitHeight: 26
                    radius: 13
                    color: cbMouse.containsMouse
                        ? Glass.GlassTokens.pillActiveFill(overlayWin.glassIntensity)
                        : Glass.GlassTokens.pillHoverFill(overlayWin.glassIntensity)

                    Label {
                        id: cbLbl
                        anchors.centerIn: parent
                        text: i18n("Clipboard")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                    }

                    MouseArea {
                        id: cbMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: if (viCtrl) viCtrl.startCapture("clipboard")
                    }
                }

                Rectangle {
                    implicitWidth: 26
                    implicitHeight: 26
                    radius: 13
                    color: escMouse.containsMouse
                        ? Glass.GlassTokens.pillActiveFill(overlayWin.glassIntensity)
                        : Glass.GlassTokens.pillHoverFill(overlayWin.glassIntensity)

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 12
                        height: 12
                        source: "window-close-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textSecondary
                    }

                    MouseArea {
                        id: escMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: overlayWin.closeOverlay()
                    }
                }
            }
        }

        // Backdrop scrim & Floating Liquid Glass Result Sheet
        Item {
            visible: overlayWin.isResultsVisible
            anchors.fill: parent

            Rectangle {
                anchors.fill: parent
                color: Qt.rgba(0.02, 0.04, 0.08, 0.42)
            }

            MouseArea {
                anchors.fill: parent
                onClicked: overlayWin.closeOverlay()
            }

            VisualResultSheet {
                anchors.centerIn: parent
                width: Math.min(760, Math.max(600, parent.width - 48))
                height: Math.min(540, Math.max(380, parent.height - 96))

                viCtrl: overlayWin.viCtrl
                intensity: overlayWin.glassIntensity
                tintMode: overlayWin.tintMode
                fillOpacity: overlayWin.popupOpacity
                radius: 22

                MouseArea {
                    anchors.fill: parent
                    z: -1
                    onClicked: function(mouse) { mouse.accepted = true; }
                }

                onReselectRequested: {
                    overlayWin.hasSelection = false;
                    if (viCtrl) viCtrl.resetToSelect();
                }
                onNewCaptureRequested: {
                    overlayWin.visible = false;
                    if (viCtrl) viCtrl.startCapture("monitor");
                }
                onClipboardCaptureRequested: {
                    if (viCtrl) viCtrl.startCapture("clipboard");
                }
                onCloseRequested: overlayWin.closeOverlay()
            }
        }
    }
}
