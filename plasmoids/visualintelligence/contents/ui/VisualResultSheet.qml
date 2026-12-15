import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

Glass.GlassSurface {
    id: sheetRoot

    required property var viCtrl
    property int activeTab: 0 // 0 = OCR Text, 1 = Ask AI
    property bool showCaptureButtons: true
    property bool showCloseButton: true

    signal reselectRequested()
    signal newCaptureRequested()
    signal clipboardCaptureRequested()
    signal closeRequested()

    readonly property bool isAnalyzing: Boolean(viCtrl && viCtrl.phase === "analyzing")
    readonly property var qrList: (viCtrl && Array.isArray(viCtrl.qrCodes)) ? viCtrl.qrCodes : []
    readonly property var entityList: (viCtrl && Array.isArray(viCtrl.entities)) ? viCtrl.entities : []
    readonly property var langList: (viCtrl && Array.isArray(viCtrl.availableLangs) && viCtrl.availableLangs.length > 0)
        ? viCtrl.availableLangs
        : ["eng"]

    function iconForEntity(kind) {
        const k = String(kind || "");
        if (k === "url") return "internet-web-browser-symbolic";
        if (k === "email") return "mail-message-symbolic";
        if (k === "phone") return "call-start-symbolic";
        if (k === "path") return "folder-symbolic";
        return "edit-copy-symbolic";
    }

    function iconForQr(kind) {
        const k = String(kind || "");
        if (k === "wifi") return "network-wireless-symbolic";
        if (k === "url") return "internet-web-browser-symbolic";
        if (k === "email") return "mail-message-symbolic";
        if (k === "phone") return "call-start-symbolic";
        return "view-barcode-qr";
    }

    enablePointerSheen: false

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        spacing: 9

        // === Top Header Bar ===
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Rectangle {
                implicitWidth: 28
                implicitHeight: 28
                radius: 9
                color: Qt.rgba(0.04, 0.52, 1.0, 0.22)
                border.width: 1
                border.color: Qt.rgba(0.35, 0.78, 0.98, 0.45)

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: "view-barcode-qr"
                    isMask: true
                    color: "#5AC8FA"
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                Label {
                    Layout.fillWidth: true
                    text: i18n("Visual Intelligence")
                    font.pixelSize: 14
                    font.weight: Font.Bold
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: {
                        if (sheetRoot.isAnalyzing) return i18n("Scanning region with local OCR & QR engine…");
                        if (viCtrl && viCtrl.ocrBackend.length > 0) {
                            return i18n("%1 · %2 · %3×%4", viCtrl.ocrBackend, viCtrl.activeOcrLang, viCtrl.cropWidth, viCtrl.cropHeight);
                        }
                        return i18n("Select a region or capture clipboard to scan");
                    }
                    font.pixelSize: 11
                    color: Glass.GlassTokens.textMuted
                    elide: Text.ElideRight
                }
            }

            // Re-select current frame
            Rectangle {
                visible: Boolean(sheetRoot.showCaptureButtons && viCtrl && viCtrl.framePath.length > 0)
                implicitWidth: Math.round(reselRow.implicitWidth + 16)
                implicitHeight: 26
                radius: 13
                color: reselMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                RowLayout {
                    id: reselRow
                    anchors.centerIn: parent
                    spacing: 5

                    Kirigami.Icon {
                        Layout.preferredWidth: 13
                        Layout.preferredHeight: 13
                        source: "view-refresh-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }

                    Label {
                        text: i18n("Re-select")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                    }
                }

                MouseArea {
                    id: reselMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: sheetRoot.reselectRequested()
                }
            }

            // New Screen Capture
            Rectangle {
                visible: sheetRoot.showCaptureButtons
                implicitWidth: Math.round(capRow.implicitWidth + 16)
                implicitHeight: 26
                radius: 13
                color: capMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                RowLayout {
                    id: capRow
                    anchors.centerIn: parent
                    spacing: 5

                    Kirigami.Icon {
                        Layout.preferredWidth: 13
                        Layout.preferredHeight: 13
                        source: "camera-photo-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }

                    Label {
                        text: i18n("Capture")
                        font.pixelSize: 11
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                    }
                }

                MouseArea {
                    id: capMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: sheetRoot.newCaptureRequested()
                }
            }

            // Clipboard scan shortcut
            Rectangle {
                visible: sheetRoot.showCaptureButtons
                implicitWidth: 26
                implicitHeight: 26
                radius: 13
                color: clipMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 13
                    height: 13
                    source: "edit-paste-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                MouseArea {
                    id: clipMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: sheetRoot.clipboardCaptureRequested()
                }
            }

            // Close button
            Rectangle {
                visible: sheetRoot.showCloseButton
                implicitWidth: 26
                implicitHeight: 26
                radius: 13
                color: closeMouse.containsMouse
                    ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 12
                    height: 12
                    source: "window-close-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textSecondary
                }

                MouseArea {
                    id: closeMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: sheetRoot.closeRequested()
                }
            }
        }

        // === Main Two-Column Content Area ===
        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 12

            // --- Left Column: Crop Preview + Actions + QR + Entities ---
            ScrollView {
                Layout.preferredWidth: 216
                Layout.fillHeight: true
                contentWidth: availableWidth
                clip: true

                ColumnLayout {
                    width: parent.width - 4
                    spacing: 10

                    // Cropped Image Preview Card
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 146
                        radius: 14
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(0.0, 0.0, 0.0, 0.34)
                            : Qt.rgba(0.04, 0.07, 0.12, 0.08)
                        border.width: 1
                        border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)
                        clip: true

                        Image {
                            anchors.fill: parent
                            anchors.margins: 6
                            source: (viCtrl && viCtrl.cropPath.length > 0) ? ("file://" + viCtrl.cropPath) : ""
                            cache: false
                            asynchronous: true
                            fillMode: Image.PreserveAspectFit
                        }

                        Label {
                            anchors.centerIn: parent
                            visible: !viCtrl || viCtrl.cropPath.length === 0
                            text: i18n("No Capture Loaded")
                            font.pixelSize: 11
                            color: Glass.GlassTokens.textMuted
                        }
                    }

                    // Copy Image / Save Crop buttons
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        visible: Boolean(viCtrl && viCtrl.cropPath.length > 0)

                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 28
                            radius: 10
                            color: copyImgMouse.containsMouse
                                ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                                : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                            border.width: 1
                            border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                            RowLayout {
                                anchors.centerIn: parent
                                spacing: 5

                                Kirigami.Icon {
                                    Layout.preferredWidth: 13
                                    Layout.preferredHeight: 13
                                    source: "edit-copy-symbolic"
                                    isMask: true
                                    color: Glass.GlassTokens.textPrimary
                                }

                                Label {
                                    text: i18n("Copy Image")
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: Glass.GlassTokens.textPrimary
                                }
                            }

                            MouseArea {
                                id: copyImgMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (viCtrl) viCtrl.copyImage()
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 28
                            radius: 10
                            color: saveImgMouse.containsMouse
                                ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                                : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                            border.width: 1
                            border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                            RowLayout {
                                anchors.centerIn: parent
                                spacing: 5

                                Kirigami.Icon {
                                    Layout.preferredWidth: 13
                                    Layout.preferredHeight: 13
                                    source: "document-save-symbolic"
                                    isMask: true
                                    color: Glass.GlassTokens.textPrimary
                                }

                                Label {
                                    text: i18n("Save PNG")
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: Glass.GlassTokens.textPrimary
                                }
                            }

                            MouseArea {
                                id: saveImgMouse
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (viCtrl) viCtrl.saveCrop()
                            }
                        }
                    }

                    // QR / Barcodes Detected Section
                    ColumnLayout {
                        visible: sheetRoot.qrList.length > 0
                        Layout.fillWidth: true
                        spacing: 6

                        Label {
                            Layout.fillWidth: true
                            text: i18n("QR Codes Detected (%1)", sheetRoot.qrList.length)
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: "#30D158"
                        }

                        Repeater {
                            model: sheetRoot.qrList

                            Rectangle {
                                id: qrCard
                                required property var modelData
                                readonly property string qrKind: String(modelData.kind || "text")

                                Layout.fillWidth: true
                                implicitHeight: Math.round(qrInner.implicitHeight + 16)
                                radius: 12
                                color: Qt.rgba(0.19, 0.82, 0.35, 0.14)
                                border.width: 1
                                border.color: Qt.rgba(0.19, 0.82, 0.35, 0.38)

                                ColumnLayout {
                                    id: qrInner
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 5

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6

                                        Kirigami.Icon {
                                            Layout.preferredWidth: 15
                                            Layout.preferredHeight: 15
                                            source: sheetRoot.iconForQr(qrCard.qrKind)
                                            isMask: true
                                            color: "#30D158"
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: String(qrCard.modelData.title || qrCard.modelData.raw || "")
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                            color: Glass.GlassTokens.textPrimary
                                            wrapMode: Text.WordWrap
                                            maximumLineCount: 2
                                            elide: Text.ElideRight
                                        }
                                    }

                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 6

                                        Rectangle {
                                            visible: qrCard.qrKind === "url"
                                            implicitWidth: Math.round(qrOpenLbl.implicitWidth + 14)
                                            implicitHeight: 22
                                            radius: 11
                                            color: Glass.GlassTokens.accentColor

                                            Label {
                                                id: qrOpenLbl
                                                anchors.centerIn: parent
                                                text: i18n("Open Link")
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                                color: "#FFFFFF"
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: if (viCtrl) viCtrl.openUrl(qrCard.modelData.raw)
                                            }
                                        }

                                        Rectangle {
                                            implicitWidth: Math.round(qrCopyLbl.implicitWidth + 14)
                                            implicitHeight: 22
                                            radius: 11
                                            color: Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                                            border.width: 1
                                            border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                                            Label {
                                                id: qrCopyLbl
                                                anchors.centerIn: parent
                                                text: qrCard.qrKind === "url"
                                                    ? i18n("Copy Link")
                                                    : String(qrCard.modelData.actionLabel || i18n("Copy"))
                                                font.pixelSize: 10
                                                font.weight: Font.Medium
                                                color: Glass.GlassTokens.textPrimary
                                            }

                                            MouseArea {
                                                anchors.fill: parent
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: if (viCtrl) viCtrl.copyQrAction(qrCard.modelData)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Smart Entities Section
                    ColumnLayout {
                        visible: sheetRoot.entityList.length > 0
                        Layout.fillWidth: true
                        spacing: 6

                        Label {
                            Layout.fillWidth: true
                            text: i18n("Detected Entities")
                            font.pixelSize: 11
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textSecondary
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6

                            Repeater {
                                model: sheetRoot.entityList

                                Rectangle {
                                    id: entChip
                                    required property var modelData
                                    readonly property string kind: String(modelData.kind || "text")
                                    readonly property string val: String(modelData.value || "")

                                    implicitWidth: Math.min(216, Math.round(entRow.implicitWidth + 14))
                                    implicitHeight: 24
                                    radius: 12
                                    color: entMouse.containsMouse
                                        ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                                        : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                                    border.width: 1
                                    border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                                    RowLayout {
                                        id: entRow
                                        anchors.fill: parent
                                        anchors.leftMargin: 7
                                        anchors.rightMargin: 7
                                        spacing: 5

                                        Rectangle {
                                            visible: entChip.kind === "color"
                                            Layout.preferredWidth: 11
                                            Layout.preferredHeight: 11
                                            radius: 6
                                            color: entChip.kind === "color" ? entChip.val : "transparent"
                                            border.width: 1
                                            border.color: Glass.GlassTokens.specularTopColor(sheetRoot.intensity)
                                        }

                                        Kirigami.Icon {
                                            visible: entChip.kind !== "color"
                                            Layout.preferredWidth: 12
                                            Layout.preferredHeight: 12
                                            source: sheetRoot.iconForEntity(entChip.kind)
                                            isMask: true
                                            color: entChip.kind === "url" ? "#5AC8FA" : Glass.GlassTokens.textSecondary
                                        }

                                        Label {
                                            Layout.fillWidth: true
                                            text: entChip.val
                                            font.pixelSize: 10
                                            font.weight: Font.Medium
                                            color: Glass.GlassTokens.textPrimary
                                            elide: Text.ElideMiddle
                                        }
                                    }

                                    MouseArea {
                                        id: entMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (!viCtrl) return;
                                            if (entChip.kind === "url") {
                                                viCtrl.openUrl(entChip.val);
                                            } else {
                                                viCtrl.copyText(entChip.val);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // --- Right Column: Segmented Tabs (Text OCR | Ask AI) ---
            ColumnLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 8

                // Segmented Liquid Glass Control
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Rectangle {
                        implicitWidth: Math.round(tabRow.implicitWidth + 8)
                        implicitHeight: 30
                        radius: 15
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(1.0, 1.0, 1.0, 0.08)
                            : Qt.rgba(0.05, 0.08, 0.14, 0.08)
                        border.width: 1
                        border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                        Row {
                            id: tabRow
                            anchors.centerIn: parent
                            spacing: 4

                            Repeater {
                                model: [
                                    { label: i18n("Text (OCR)"), icon: "edit-find-symbolic" },
                                    { label: i18n("Ask AI"), icon: "view-barcode-qr" }
                                ]

                                Rectangle {
                                    required property int index
                                    required property var modelData
                                    readonly property bool selected: sheetRoot.activeTab === index

                                    width: Math.round(tItemRow.implicitWidth + 14)
                                    height: 24
                                    radius: 12
                                    color: selected
                                        ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                                        : "transparent"

                                    RowLayout {
                                        id: tItemRow
                                        anchors.centerIn: parent
                                        spacing: 5

                                        Kirigami.Icon {
                                            Layout.preferredWidth: 12
                                            Layout.preferredHeight: 12
                                            source: modelData.icon
                                            isMask: true
                                            color: selected ? Glass.GlassTokens.textPrimary : Glass.GlassTokens.textMuted
                                        }

                                        Label {
                                            text: modelData.label
                                            font.pixelSize: 11
                                            font.weight: selected ? Font.DemiBold : Font.Medium
                                            color: selected ? Glass.GlassTokens.textPrimary : Glass.GlassTokens.textSecondary
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: sheetRoot.activeTab = index
                                    }
                                }
                            }
                        }
                    }

                    Item {
                        Layout.fillWidth: true
                    }

                    // Quick Copy All OCR Text button (on OCR tab)
                    Rectangle {
                        visible: Boolean(sheetRoot.activeTab === 0 && viCtrl && viCtrl.ocrText.trim().length > 0)
                        implicitWidth: Math.round(copyAllRow.implicitWidth + 14)
                        implicitHeight: 28
                        radius: 14
                        color: Glass.GlassTokens.accentColor

                        RowLayout {
                            id: copyAllRow
                            anchors.centerIn: parent
                            spacing: 5

                            Kirigami.Icon {
                                Layout.preferredWidth: 12
                                Layout.preferredHeight: 12
                                source: "edit-copy-symbolic"
                                isMask: true
                                color: "#FFFFFF"
                            }

                            Label {
                                text: i18n("Copy Text")
                                font.pixelSize: 11
                                font.weight: Font.DemiBold
                                color: "#FFFFFF"
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: if (viCtrl) viCtrl.copyText(viCtrl.ocrText)
                        }
                    }
                }

                // === TAB 0: OCR Text View ===
                ColumnLayout {
                    visible: sheetRoot.activeTab === 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 6

                    // Language Switcher Chips (when > 1 traineddata language available)
                    Flow {
                        visible: sheetRoot.langList.length > 1
                        Layout.fillWidth: true
                        spacing: 5

                        Repeater {
                            model: sheetRoot.langList

                            Rectangle {
                                required property var modelData
                                readonly property bool isCur: Boolean(viCtrl && viCtrl.activeOcrLang.indexOf(String(modelData)) !== -1)

                                implicitWidth: Math.round(lngTxt.implicitWidth + 14)
                                implicitHeight: 20
                                radius: 10
                                color: isCur
                                    ? Glass.GlassTokens.accentColor
                                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)

                                Label {
                                    id: lngTxt
                                    anchors.centerIn: parent
                                    text: String(modelData).toUpperCase()
                                    font.pixelSize: 10
                                    font.weight: Font.DemiBold
                                    color: isCur ? "#FFFFFF" : Glass.GlassTokens.textSecondary
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (viCtrl) viCtrl.reRunOcr(String(modelData))
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 14
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(0.0, 0.0, 0.0, 0.28)
                            : Qt.rgba(1.0, 1.0, 1.0, 0.35)
                        border.width: 1
                        border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)
                        clip: true

                        ScrollView {
                            anchors.fill: parent
                            anchors.margins: 8

                            TextArea {
                                text: {
                                    if (sheetRoot.isAnalyzing) return i18n("Extracting text from region…");
                                    if (viCtrl && viCtrl.ocrText.trim().length > 0) return viCtrl.ocrText;
                                    return i18n("No readable text detected in this region.");
                                }
                                readOnly: true
                                selectByMouse: true
                                wrapMode: TextEdit.Wrap
                                font.pixelSize: 12
                                color: (viCtrl && viCtrl.ocrText.trim().length > 0 && !sheetRoot.isAnalyzing)
                                    ? Glass.GlassTokens.textPrimary
                                    : Glass.GlassTokens.textMuted
                                background: null
                                padding: 4
                            }
                        }
                    }
                }

                // === TAB 1: Ask AI View ===
                ColumnLayout {
                    visible: sheetRoot.activeTab === 1
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 8

                    Flow {
                        Layout.fillWidth: true
                        spacing: 6

                        Repeater {
                            model: [
                                { label: i18n("Explain"), prompt: "Explain what is shown in this screen region clearly." },
                                { label: i18n("Translate → VI"), prompt: "Translate all text in this image accurately into natural Vietnamese." },
                                { label: i18n("Summarize"), prompt: "Summarize the key points from this image in concise bullet points." },
                                { label: i18n("Extract Code"), prompt: "Extract and format any source code, commands, or errors shown cleanly." }
                            ]

                            Rectangle {
                                required property var modelData
                                implicitWidth: Math.round(chipTxt.implicitWidth + 14)
                                implicitHeight: 24
                                radius: 12
                                color: chipMouse.containsMouse
                                    ? Glass.GlassTokens.pillActiveFill(sheetRoot.intensity)
                                    : Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                                border.width: 1
                                border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                                Label {
                                    id: chipTxt
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    font.pixelSize: 11
                                    font.weight: Font.Medium
                                    color: Glass.GlassTokens.textPrimary
                                }

                                MouseArea {
                                    id: chipMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        aiPromptField.text = modelData.prompt;
                                        if (viCtrl) viCtrl.askAi(modelData.prompt);
                                    }
                                }
                            }
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        TextField {
                            id: aiPromptField
                            Layout.fillWidth: true
                            placeholderText: i18n("Ask Visual AI about this region…")
                            font.pixelSize: 12
                            onAccepted: {
                                if (viCtrl && text.trim().length > 0) {
                                    viCtrl.askAi(text);
                                }
                            }
                        }

                        Rectangle {
                            implicitWidth: Math.round(askBtnLbl.implicitWidth + 20)
                            implicitHeight: 30
                            radius: 10
                            color: Glass.GlassTokens.accentColor
                            opacity: (viCtrl && viCtrl.aiLoading) ? 0.55 : 1.0

                            Label {
                                id: askBtnLbl
                                anchors.centerIn: parent
                                text: (viCtrl && viCtrl.aiLoading) ? i18n("Thinking…") : i18n("Ask")
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: "#FFFFFF"
                            }

                            MouseArea {
                                anchors.fill: parent
                                enabled: !viCtrl || !viCtrl.aiLoading
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (viCtrl) {
                                        viCtrl.askAi(aiPromptField.text);
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        radius: 14
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(0.0, 0.0, 0.0, 0.28)
                            : Qt.rgba(1.0, 1.0, 1.0, 0.35)
                        border.width: 1
                        border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)
                        clip: true

                        ScrollView {
                            anchors.fill: parent
                            anchors.margins: 8

                            TextArea {
                                text: {
                                    if (viCtrl && viCtrl.aiLoading) return i18n("Analyzing capture with Vision AI…");
                                    if (viCtrl && viCtrl.aiAnswer.length > 0) return viCtrl.aiAnswer;
                                    return i18n("Pick a quick action or enter a question above. Images are only sent when you explicitly click Ask.");
                                }
                                readOnly: true
                                selectByMouse: true
                                wrapMode: TextEdit.Wrap
                                font.pixelSize: 12
                                color: (viCtrl && viCtrl.aiAnswer.length > 0 && !viCtrl.aiLoading)
                                    ? Glass.GlassTokens.textPrimary
                                    : Glass.GlassTokens.textMuted
                                background: null
                                padding: 4
                            }
                        }
                    }

                    RowLayout {
                        visible: Boolean(viCtrl && viCtrl.aiAnswer.length > 0 && !viCtrl.aiLoading)
                        Layout.fillWidth: true

                        Label {
                            Layout.fillWidth: true
                            text: (viCtrl && viCtrl.aiProviderUsed.length > 0 && viCtrl.aiProviderUsed !== "error")
                                ? i18n("Provider: %1", viCtrl.aiProviderUsed)
                                : ""
                            font.pixelSize: 10
                            color: Glass.GlassTokens.textMuted
                        }

                        Rectangle {
                            implicitWidth: Math.round(copyAiLbl.implicitWidth + 14)
                            implicitHeight: 22
                            radius: 11
                            color: Glass.GlassTokens.pillHoverFill(sheetRoot.intensity)
                            border.width: 1
                            border.color: Glass.GlassTokens.outerBorderColor(sheetRoot.intensity)

                            Label {
                                id: copyAiLbl
                                anchors.centerIn: parent
                                text: i18n("Copy Answer")
                                font.pixelSize: 10
                                font.weight: Font.Medium
                                color: Glass.GlassTokens.textPrimary
                            }

                            MouseArea {
                                anchors.fill: parent
                                cursorShape: Qt.PointingHandCursor
                                onClicked: if (viCtrl) viCtrl.copyText(viCtrl.aiAnswer)
                            }
                        }
                    }
                }
            }
        }

        // === Status Toast Banner ===
        Rectangle {
            visible: Boolean(viCtrl && viCtrl.statusToast.length > 0)
            Layout.alignment: Qt.AlignHCenter
            implicitWidth: Math.round(toastLbl.implicitWidth + 24)
            implicitHeight: 26
            radius: 13
            color: Glass.GlassTokens.isDark
                ? Qt.rgba(0.10, 0.12, 0.16, 0.88)
                : Qt.rgba(0.96, 0.98, 1.0, 0.92)
            border.width: 1
            border.color: Glass.GlassTokens.specularTopColor(sheetRoot.intensity)

            Label {
                id: toastLbl
                anchors.centerIn: parent
                text: viCtrl ? viCtrl.statusToast : ""
                font.pixelSize: 11
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
            }
        }
    }
}
