import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.notificationmanager as NotificationManager
import "shared" as Glass

ColumnLayout {
    id: liveView

    required property var liveCtrl
    property var continuityCtrl: null
    property int glassIntensity: 1
    property int tintMode: 0

    spacing: 8

    // Section 0: Phone Continuity (iPhone BLE ANCS + Android KDE Connect + 2-Way Clipboard)
    Label {
        visible: Boolean(continuityCtrl && continuityCtrl.bridgeEnabled)
        text: i18n("Phone Continuity")
        font.pixelSize: 11
        font.weight: Font.DemiBold
        color: Glass.GlassTokens.textSecondary
        Layout.leftMargin: 2
    }

    // Compact offline card when Continuity daemon is not running
    Glass.GlassTile {
        visible: Boolean(continuityCtrl && continuityCtrl.bridgeEnabled && !continuityCtrl.daemonOnline)
        Layout.fillWidth: true
        implicitHeight: 46
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 10
            spacing: 8

            Kirigami.Icon {
                implicitWidth: 16
                implicitHeight: 16
                source: "smartphone-symbolic"
                fallback: "phone-symbolic"
                isMask: true
                color: Glass.GlassTokens.textMuted
                Layout.alignment: Qt.AlignVCenter
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: 0

                Label {
                    Layout.fillWidth: true
                    text: i18n("Phone Continuity · Daemon Offline")
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                    elide: Text.ElideRight
                }

                Label {
                    Layout.fillWidth: true
                    text: i18n("Run ./scripts/setup-continuity.sh --install")
                    font.pixelSize: 10
                    color: Glass.GlassTokens.textMuted
                    elide: Text.ElideRight
                }
            }

            Rectangle {
                implicitWidth: setupHintLbl.implicitWidth + 12
                implicitHeight: 22
                radius: 11
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.10)
                    : Qt.rgba(0.05, 0.08, 0.14, 0.08)

                Label {
                    id: setupHintLbl
                    anchors.centerIn: parent
                    text: i18n("Setup")
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                }

                MouseArea {
                    id: setupHintMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (continuityCtrl) {
                            continuityCtrl.startLongPoll();
                        }
                    }
                }

                ToolTip.visible: setupHintMouse.containsMouse
                ToolTip.text: i18n("Start macos-continuity.service via ./scripts/setup-continuity.sh --install, or click to retry connection")
            }
        }
    }

    // Main Continuity card when daemon is online
    Glass.GlassTile {
        visible: Boolean(continuityCtrl && continuityCtrl.bridgeEnabled && continuityCtrl.daemonOnline)
        Layout.fillWidth: true
        implicitHeight: continuityCol.implicitHeight + 20
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        ColumnLayout {
            id: continuityCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 8

            // Header: iPhone ANCS status + battery + QR Pair + BLE Advertise
            RowLayout {
                Layout.fillWidth: true
                spacing: 6

                Rectangle {
                    implicitWidth: 7
                    implicitHeight: 7
                    radius: 3.5
                    color: (continuityCtrl && continuityCtrl.iphoneConnected)
                        ? "#30D158"
                        : ((continuityCtrl && continuityCtrl.bleAdvertising) ? "#0A84FF" : Glass.GlassTokens.textMuted)
                    Layout.alignment: Qt.AlignVCenter
                }

                Kirigami.Icon {
                    implicitWidth: 15
                    implicitHeight: 15
                    source: "smartphone-symbolic"
                    fallback: "phone-symbolic"
                    isMask: true
                    color: (continuityCtrl && continuityCtrl.iphoneConnected)
                        ? "#30D158"
                        : Glass.GlassTokens.textPrimary
                    Layout.alignment: Qt.AlignVCenter
                }

                Label {
                    Layout.fillWidth: true
                    text: {
                        if (!continuityCtrl) return i18n("iPhone");
                        if (continuityCtrl.iphoneConnected) {
                            const nm = continuityCtrl.iphoneName.length > 0 ? continuityCtrl.iphoneName : i18n("iPhone");
                            return nm + (continuityCtrl.ancsReady ? i18n(" · ANCS") : "");
                        }
                        return continuityCtrl.bleAdvertising ? i18n("Waiting for iPhone (BLE)") : i18n("iPhone Not Connected");
                    }
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                    Layout.alignment: Qt.AlignVCenter
                }

                Rectangle {
                    visible: Boolean(continuityCtrl && continuityCtrl.iphoneConnected && continuityCtrl.iphoneBattery >= 0)
                    implicitWidth: ipBatLbl.implicitWidth + 10
                    implicitHeight: 18
                    radius: 9
                    color: (continuityCtrl && continuityCtrl.iphoneBattery <= 20)
                        ? Qt.rgba(1.0, 0.27, 0.23, 0.24)
                        : Qt.rgba(0.19, 0.82, 0.35, 0.22)
                    Layout.alignment: Qt.AlignVCenter

                    Label {
                        id: ipBatLbl
                        anchors.centerIn: parent
                        text: continuityCtrl ? (continuityCtrl.iphoneBattery + "%") : ""
                        font.pixelSize: 10
                        font.weight: Font.Bold
                        color: Glass.GlassTokens.textPrimary
                    }
                }

                Glass.GlassPill {
                    intensity: liveView.glassIntensity
                    horizontalPadding: 7
                    verticalPadding: 3
                    accessibleName: i18n("QR Pair")
                    onClicked: {
                        if (continuityCtrl) {
                            continuityCtrl.openSetupPage();
                        }
                    }

                    Kirigami.Icon {
                        implicitWidth: 11
                        implicitHeight: 11
                        source: "view-barcode-qr"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: i18n("QR Pair")
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                Glass.GlassPill {
                    intensity: liveView.glassIntensity
                    horizontalPadding: 6
                    verticalPadding: 3
                    active: Boolean(continuityCtrl && continuityCtrl.bleAdvertising)
                    accessibleName: i18n("Toggle BLE ANCS advertising")
                    onClicked: {
                        if (continuityCtrl) {
                            continuityCtrl.toggleBleAdvertising();
                        }
                    }

                    Kirigami.Icon {
                        implicitWidth: 11
                        implicitHeight: 11
                        source: "network-bluetooth-symbolic"
                        isMask: true
                        color: (continuityCtrl && continuityCtrl.bleAdvertising) ? "#FFFFFF" : Glass.GlassTokens.textSecondary
                    }
                }
            }

            // Row 2: Android / KDE Connect device status + battery + Find/Ring + Pair
            RowLayout {
                visible: Boolean(continuityCtrl && (continuityCtrl.kdeconnectAvailable || continuityCtrl.kdeconnectConnected || continuityCtrl.kdeconnectPairedCount > 0))
                Layout.fillWidth: true
                spacing: 6

                Rectangle {
                    implicitWidth: 7
                    implicitHeight: 7
                    radius: 3.5
                    color: (continuityCtrl && continuityCtrl.kdeconnectConnected)
                        ? "#30D158"
                        : Glass.GlassTokens.textMuted
                    Layout.alignment: Qt.AlignVCenter
                }

                Kirigami.Icon {
                    implicitWidth: 15
                    implicitHeight: 15
                    source: "smartphone-symbolic"
                    fallback: "phone-symbolic"
                    isMask: true
                    color: (continuityCtrl && continuityCtrl.kdeconnectConnected)
                        ? "#30D158"
                        : Glass.GlassTokens.textSecondary
                    Layout.alignment: Qt.AlignVCenter
                }

                Label {
                    Layout.fillWidth: true
                    text: {
                        if (!continuityCtrl) return i18n("Android · KDE Connect");
                        if (continuityCtrl.kdeconnectConnected) {
                            const nm = continuityCtrl.kdeconnectName.length > 0 ? continuityCtrl.kdeconnectName : i18n("Android");
                            return nm + i18n(" · KDE Connect");
                        }
                        return continuityCtrl.kdeconnectPairedCount > 0
                            ? i18n("Android · KDE Connect (Standby)")
                            : i18n("Android · KDE Connect");
                    }
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    color: (continuityCtrl && continuityCtrl.kdeconnectConnected)
                        ? Glass.GlassTokens.textPrimary
                        : Glass.GlassTokens.textSecondary
                    elide: Text.ElideRight
                    Layout.alignment: Qt.AlignVCenter
                }

                Rectangle {
                    visible: Boolean(continuityCtrl && continuityCtrl.kdeconnectConnected && continuityCtrl.kdeconnectBattery >= 0)
                    implicitWidth: kdcBatLbl.implicitWidth + 10
                    implicitHeight: 18
                    radius: 9
                    color: (continuityCtrl && continuityCtrl.kdeconnectBattery <= 20 && !continuityCtrl.kdeconnectCharging)
                        ? Qt.rgba(1.0, 0.27, 0.23, 0.24)
                        : Qt.rgba(0.19, 0.82, 0.35, 0.22)
                    Layout.alignment: Qt.AlignVCenter

                    Label {
                        id: kdcBatLbl
                        anchors.centerIn: parent
                        text: continuityCtrl
                            ? ((continuityCtrl.kdeconnectCharging ? "⚡" : "") + continuityCtrl.kdeconnectBattery + "%")
                            : ""
                        font.pixelSize: 10
                        font.weight: Font.Bold
                        color: Glass.GlassTokens.textPrimary
                    }
                }

                Glass.GlassPill {
                    visible: Boolean(continuityCtrl && continuityCtrl.kdeconnectConnected && continuityCtrl.kdeconnectHasFindMyPhone)
                    intensity: liveView.glassIntensity
                    horizontalPadding: 6
                    verticalPadding: 3
                    accessibleName: i18n("Ring Android phone")
                    onClicked: {
                        if (continuityCtrl) {
                            continuityCtrl.ringDevice(continuityCtrl.kdeconnectDeviceId);
                        }
                    }

                    Kirigami.Icon {
                        implicitWidth: 11
                        implicitHeight: 11
                        source: "preferences-desktop-notification-bell"
                        fallback: "notifications-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Label {
                        text: i18n("Ring")
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }

                Glass.GlassPill {
                    intensity: liveView.glassIntensity
                    horizontalPadding: 7
                    verticalPadding: 3
                    accessibleName: i18n("Open KDE Connect settings")
                    onClicked: {
                        if (continuityCtrl) {
                            continuityCtrl.openKdeConnectSettings();
                        }
                    }

                    Label {
                        text: (continuityCtrl && continuityCtrl.kdeconnectConnected) ? i18n("Manage") : i18n("Pair")
                        font.pixelSize: 10
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                        Layout.alignment: Qt.AlignVCenter
                    }
                }
            }

            // Incoming Call Banner (iPhone ANCS or Android KDE Connect)
            Rectangle {
                visible: Boolean(continuityCtrl && continuityCtrl.hasIncomingCall)
                Layout.fillWidth: true
                implicitHeight: callRow.implicitHeight + 14
                radius: 12
                color: Qt.rgba(0.19, 0.82, 0.35, 0.16)
                border.width: 1
                border.color: Qt.rgba(0.19, 0.82, 0.35, 0.55)

                RowLayout {
                    id: callRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 10
                    anchors.rightMargin: 8
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: "call-start-symbolic"
                        isMask: true
                        color: "#30D158"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0

                        Label {
                            Layout.fillWidth: true
                            text: (continuityCtrl && continuityCtrl.incomingCall)
                                ? String(continuityCtrl.incomingCall.caller || i18n("Incoming Call"))
                                : ""
                            font.pixelSize: 12
                            font.weight: Font.Bold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: (continuityCtrl && continuityCtrl.incomingCall)
                                ? String(continuityCtrl.incomingCall.subtitle || i18n("Phone Call"))
                                : ""
                            font.pixelSize: 10
                            color: Glass.GlassTokens.isDark ? "#30D158" : "#1B8A3A"
                            elide: Text.ElideRight
                        }
                    }

                    Glass.GlassTile {
                        visible: Boolean(continuityCtrl && continuityCtrl.incomingCall && continuityCtrl.incomingCall.hasPositive !== false)
                        shape: "pill"
                        implicitWidth: acceptLbl.implicitWidth + 16
                        implicitHeight: 24
                        intensity: liveView.glassIntensity
                        tintMode: liveView.tintMode
                        useCustomAccent: true
                        customAccentColor: "#30D158"
                        active: true
                        accessibleName: i18n("Accept call")
                        onClicked: {
                            if (continuityCtrl && continuityCtrl.incomingCall) {
                                continuityCtrl.acceptCall(continuityCtrl.incomingCall.uid);
                            }
                        }

                        Label {
                            id: acceptLbl
                            anchors.centerIn: parent
                            text: (continuityCtrl && continuityCtrl.incomingCall && continuityCtrl.incomingCall.positiveLabel)
                                ? String(continuityCtrl.incomingCall.positiveLabel)
                                : i18n("Accept")
                            font.pixelSize: 10
                            font.weight: Font.Bold
                            color: "#FFFFFF"
                        }
                    }

                    Glass.GlassTile {
                        visible: Boolean(continuityCtrl && continuityCtrl.incomingCall && continuityCtrl.incomingCall.hasNegative !== false)
                        shape: "pill"
                        implicitWidth: declineLbl.implicitWidth + 16
                        implicitHeight: 24
                        intensity: liveView.glassIntensity
                        tintMode: liveView.tintMode
                        useCustomAccent: true
                        customAccentColor: "#FF453A"
                        active: true
                        accessibleName: (continuityCtrl && continuityCtrl.incomingCall && continuityCtrl.incomingCall.source === "kdeconnect")
                            ? i18n("Mute call")
                            : i18n("Decline call")
                        onClicked: {
                            if (continuityCtrl && continuityCtrl.incomingCall) {
                                continuityCtrl.declineCall(continuityCtrl.incomingCall.uid);
                            }
                        }

                        Label {
                            id: declineLbl
                            anchors.centerIn: parent
                            text: (continuityCtrl && continuityCtrl.incomingCall && continuityCtrl.incomingCall.negativeLabel)
                                ? String(continuityCtrl.incomingCall.negativeLabel)
                                : i18n("Decline")
                            font.pixelSize: 10
                            font.weight: Font.Bold
                            color: "#FFFFFF"
                        }
                    }
                }
            }

            // 2-Way Universal Clipboard strip
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: clipRow.implicitHeight + 12
                radius: 10
                color: Glass.GlassTokens.isDark
                    ? Qt.rgba(1.0, 1.0, 1.0, 0.06)
                    : Qt.rgba(0.05, 0.08, 0.14, 0.05)
                border.width: 1
                border.color: Glass.GlassTokens.outerBorderColor(liveView.glassIntensity)

                RowLayout {
                    id: clipRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 6

                    Kirigami.Icon {
                        implicitWidth: 14
                        implicitHeight: 14
                        source: "edit-paste-symbolic"
                        isMask: true
                        color: "#64D2FF"
                        Layout.alignment: Qt.AlignVCenter
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 0

                        Label {
                            Layout.fillWidth: true
                            text: (continuityCtrl && continuityCtrl.latestClipboard)
                                ? String(continuityCtrl.latestClipboard.preview || "")
                                : ((continuityCtrl && continuityCtrl.kdeconnectConnected && continuityCtrl.kdeconnectClipboardAuto)
                                    ? i18n("Clipboard ready (Android auto-sync + iPhone)")
                                    : i18n("Clipboard ready (2-way sync)"))
                            font.pixelSize: 11
                            font.weight: Font.Medium
                            color: (continuityCtrl && continuityCtrl.latestClipboard)
                                ? Glass.GlassTokens.textPrimary
                                : Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }

                        Label {
                            visible: Boolean(continuityCtrl && continuityCtrl.latestClipboard)
                            Layout.fillWidth: true
                            text: (continuityCtrl && continuityCtrl.latestClipboard)
                                ? (continuityCtrl.latestClipboard.direction === "from_iphone"
                                    ? i18n("From %1 · Ready to Ctrl+V", continuityCtrl.latestClipboard.source || "Phone")
                                    : (continuityCtrl.kdeconnectConnected
                                        ? i18n("Staged for iPhone & pushed to %1", continuityCtrl.kdeconnectName || "Android")
                                        : i18n("Staged on KDE · Pull via iPhone Shortcut")))
                                : ""
                            font.pixelSize: 9
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }
                    }

                    Glass.GlassPill {
                        visible: Boolean(continuityCtrl && continuityCtrl.latestClipboard && continuityCtrl.latestClipboard.isUrl)
                        intensity: liveView.glassIntensity
                        horizontalPadding: 6
                        verticalPadding: 3
                        accessibleName: i18n("Open copied link")
                        onClicked: {
                            if (continuityCtrl && continuityCtrl.latestClipboard) {
                                Qt.openUrlExternally(String(continuityCtrl.latestClipboard.text || ""));
                            }
                        }

                        Kirigami.Icon {
                            implicitWidth: 11
                            implicitHeight: 11
                            source: "internet-web-browser-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.accentColor
                        }
                    }

                    Glass.GlassPill {
                        visible: Boolean(continuityCtrl && continuityCtrl.latestClipboard)
                        intensity: liveView.glassIntensity
                        horizontalPadding: 7
                        verticalPadding: 3
                        accessibleName: i18n("Copy to KDE clipboard")
                        onClicked: {
                            if (continuityCtrl && continuityCtrl.latestClipboard) {
                                continuityCtrl.copyText(continuityCtrl.latestClipboard.text);
                            }
                        }

                        Label {
                            text: i18n("Copy")
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Glass.GlassPill {
                        intensity: liveView.glassIntensity
                        horizontalPadding: 7
                        verticalPadding: 3
                        accessibleName: i18n("Stage current KDE clipboard for iPhone")
                        onClicked: {
                            if (continuityCtrl) {
                                continuityCtrl.pushKdeClipboard();
                            }
                        }

                        Label {
                            text: i18n("Send")
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.accentColor
                        }
                    }
                }
            }

            // Recent Phone Notifications (iPhone ANCS + Android KDE Connect)
            RowLayout {
                visible: Boolean(continuityCtrl && continuityCtrl.unreadCount > 0)
                Layout.fillWidth: true
                spacing: 6

                Label {
                    Layout.fillWidth: true
                    text: continuityCtrl
                        ? i18np("Phone Notifications (1)", "Phone Notifications (%1)", continuityCtrl.unreadCount)
                        : ""
                    font.pixelSize: 10
                    font.weight: Font.DemiBold
                    color: Glass.GlassTokens.textSecondary
                }

                Label {
                    text: i18n("Clear")
                    font.pixelSize: 10
                    font.weight: Font.Medium
                    color: clearMouse.containsMouse ? Glass.GlassTokens.textPrimary : Glass.GlassTokens.textMuted

                    MouseArea {
                        id: clearMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (continuityCtrl) {
                                continuityCtrl.clearNotifications();
                            }
                        }
                    }
                }
            }

            Flickable {
                id: phoneList
                visible: Boolean(continuityCtrl && continuityCtrl.unreadCount > 0)
                Layout.fillWidth: true
                Layout.preferredHeight: Math.min(notifCol.implicitHeight,
                    continuityCtrl && continuityCtrl.expandedAncsUid >= 0 ? 208 : 144)
                ScrollIndicator.vertical: ScrollIndicator {}
                contentWidth: width
                contentHeight: notifCol.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                ColumnLayout {
                    id: notifCol
                    width: parent.width
                    spacing: 5

                    Repeater {
                        model: (continuityCtrl && continuityCtrl.notifications) ? continuityCtrl.notifications : []

                        delegate: Rectangle {
                            id: notifDelegate
                            required property var modelData
                            property bool replyExpanded: false
                            readonly property bool isIPhone: modelData.source === "ancs"
                            readonly property bool detailsExpanded: isIPhone && continuityCtrl
                                && continuityCtrl.expandedAncsUid === modelData.uid

                            function revealDetails() {
                                if (!detailsExpanded || !visible) return;
                                notifCol.ensurePolished();
                                phoneList.contentY = Math.min(y, Math.max(0, phoneList.contentHeight - phoneList.height));
                            }
                            onDetailsExpandedChanged: if (detailsExpanded) Qt.callLater(revealDetails)
                            onVisibleChanged: if (visible && detailsExpanded) Qt.callLater(revealDetails)

                            Layout.fillWidth: true
                            implicitHeight: notifCardCol.implicitHeight + 12
                            radius: 10
                            color: Glass.GlassTokens.isDark
                                ? Qt.rgba(1.0, 1.0, 1.0, 0.05)
                                : Qt.rgba(0.05, 0.08, 0.14, 0.04)
                            border.width: 1
                            border.color: (modelData.otp && modelData.otp.length > 0)
                                ? Qt.rgba(0.19, 0.82, 0.35, 0.42)
                                : Glass.GlassTokens.outerBorderColor(liveView.glassIntensity)

                            MouseArea {
                                anchors.fill: parent
                                enabled: notifDelegate.isIPhone
                                cursorShape: Qt.PointingHandCursor
                                onClicked: continuityCtrl.expandedAncsUid = notifDelegate.detailsExpanded ? -1 : modelData.uid
                            }

                            ColumnLayout {
                                id: notifCardCol
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 8
                                anchors.rightMargin: 6
                                spacing: 6

                                RowLayout {
                                    id: notifRow
                                    Layout.fillWidth: true
                                    spacing: 7

                                    Kirigami.Icon {
                                        implicitWidth: 15
                                        implicitHeight: 15
                                        source: String(modelData.icon || "preferences-desktop-notification-symbolic")
                                        isMask: String(source).endsWith("-symbolic")
                                        color: (modelData.otp && modelData.otp.length > 0)
                                            ? "#30D158"
                                            : Glass.GlassTokens.accentColor
                                        Layout.alignment: Qt.AlignTop
                                        Layout.topMargin: 2
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 1

                                        Label {
                                            Layout.fillWidth: true
                                            text: {
                                                const base = String(modelData.appName || modelData.deviceName || "Phone")
                                                    + ((modelData.title && modelData.title !== modelData.appName) ? (" · " + modelData.title) : "");
                                                const showDev = Boolean(continuityCtrl && continuityCtrl.iphoneConnected && continuityCtrl.kdeconnectConnected && modelData.deviceName);
                                                return showDev ? (base + " [" + String(modelData.deviceName) + "]") : base;
                                            }
                                            font.pixelSize: 11
                                            font.weight: Font.DemiBold
                                            color: Glass.GlassTokens.textPrimary
                                            textFormat: Text.PlainText
                                            wrapMode: Text.Wrap
                                            maximumLineCount: notifDelegate.detailsExpanded ? undefined : 1
                                            elide: notifDelegate.detailsExpanded ? Text.ElideNone : Text.ElideRight
                                        }

                                        Label {
                                            visible: !notifDelegate.detailsExpanded && String(modelData.message || modelData.subtitle || "").length > 0
                                            Layout.fillWidth: true
                                            text: String(modelData.message || modelData.subtitle || "")
                                            textFormat: Text.PlainText
                                            font.pixelSize: 10
                                            color: Glass.GlassTokens.textSecondary
                                            wrapMode: Text.Wrap
                                            maximumLineCount: 2
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Glass.GlassTile {
                                        visible: Boolean(modelData.otp && String(modelData.otp).length > 0)
                                        shape: "pill"
                                        implicitWidth: otpCopyLbl.implicitWidth + 14
                                        implicitHeight: 22
                                        intensity: liveView.glassIntensity
                                        tintMode: liveView.tintMode
                                        useCustomAccent: true
                                        customAccentColor: "#30D158"
                                        active: true
                                        accessibleName: i18n("Copy OTP %1", modelData.otp)
                                        onClicked: {
                                            if (continuityCtrl) {
                                                continuityCtrl.copyText(modelData.otp);
                                            }
                                        }

                                        Label {
                                            id: otpCopyLbl
                                            anchors.centerIn: parent
                                            text: i18n("OTP %1", modelData.otp)
                                            font.pixelSize: 10
                                            font.weight: Font.Bold
                                            color: "#FFFFFF"
                                        }
                                    }

                                    Glass.GlassPill {
                                        visible: Boolean(modelData.replyId && String(modelData.replyId).length > 0)
                                        intensity: liveView.glassIntensity
                                        horizontalPadding: 6
                                        verticalPadding: 2
                                        active: notifDelegate.replyExpanded
                                        accessibleName: i18n("Quick reply")
                                        onClicked: {
                                            notifDelegate.replyExpanded = !notifDelegate.replyExpanded;
                                            if (notifDelegate.replyExpanded) {
                                                replyField.forceActiveFocus();
                                            }
                                        }

                                        Label {
                                            text: i18n("Reply")
                                            font.pixelSize: 10
                                            font.weight: Font.DemiBold
                                            color: notifDelegate.replyExpanded ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                                        }
                                    }

                                    Kirigami.Icon {
                                        visible: notifDelegate.isIPhone
                                        Layout.preferredWidth: 14
                                        Layout.preferredHeight: 14
                                        source: notifDelegate.detailsExpanded ? "go-up-symbolic" : "go-down-symbolic"
                                        isMask: true
                                        color: Glass.GlassTokens.textSecondary
                                    }

                                    Rectangle {
                                        visible: modelData.dismissable !== false
                                        implicitWidth: 18
                                        implicitHeight: 18
                                        radius: 9
                                        color: dismissMouse.containsMouse
                                            ? (Glass.GlassTokens.isDark ? Qt.rgba(1.0, 1.0, 1.0, 0.16) : Qt.rgba(0.05, 0.08, 0.14, 0.10))
                                            : "transparent"
                                        Layout.alignment: Qt.AlignTop

                                        Kirigami.Icon {
                                            anchors.centerIn: parent
                                            width: 11
                                            height: 11
                                            source: "window-close-symbolic"
                                            isMask: true
                                            color: Glass.GlassTokens.textMuted
                                        }

                                        MouseArea {
                                            id: dismissMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                if (continuityCtrl) {
                                                    continuityCtrl.dismissNotification(modelData.uid);
                                                }
                                            }
                                        }
                                    }
                                }

                                Label {
                                    visible: notifDelegate.detailsExpanded && text.length > 0
                                    Layout.fillWidth: true
                                    text: [modelData.subtitle, modelData.message]
                                        .filter((s, i, fields) => s && fields.indexOf(s) === i).join("\n")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 11
                                    color: Glass.GlassTokens.textPrimary
                                    wrapMode: Text.Wrap
                                }

                                Label {
                                    visible: notifDelegate.detailsExpanded
                                    Layout.fillWidth: true
                                    text: String(modelData.deviceName || "iPhone") + (modelData.timestamp
                                        ? " · " + new Date(modelData.timestamp * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat) : "")
                                    textFormat: Text.PlainText
                                    font.pixelSize: 10
                                    color: Glass.GlassTokens.textMuted
                                    elide: Text.ElideRight
                                }

                                // Inline Android quick reply row (when replyId is exposed by KDE Connect)
                                RowLayout {
                                    visible: notifDelegate.replyExpanded && Boolean(modelData.replyId && String(modelData.replyId).length > 0)
                                    Layout.fillWidth: true
                                    spacing: 6

                                    TextField {
                                        id: replyField
                                        Layout.fillWidth: true
                                        placeholderText: i18n("Reply to %1...", modelData.title || modelData.appName || "message")
                                        font.pixelSize: 11
                                        onAccepted: {
                                            if (continuityCtrl && text.trim().length > 0) {
                                                continuityCtrl.replyNotification(modelData.uid, modelData.deviceId, modelData.replyId, text);
                                                text = "";
                                                notifDelegate.replyExpanded = false;
                                            }
                                        }
                                    }

                                    Glass.GlassPill {
                                        intensity: liveView.glassIntensity
                                        horizontalPadding: 8
                                        verticalPadding: 3
                                        active: replyField.text.trim().length > 0
                                        accessibleName: i18n("Send reply")
                                        onClicked: {
                                            if (continuityCtrl && replyField.text.trim().length > 0) {
                                                continuityCtrl.replyNotification(modelData.uid, modelData.deviceId, modelData.replyId, replyField.text);
                                                replyField.text = "";
                                                notifDelegate.replyExpanded = false;
                                            }
                                        }

                                        Label {
                                            text: i18n("Send")
                                            font.pixelSize: 10
                                            font.weight: Font.DemiBold
                                            color: replyField.text.trim().length > 0 ? "#FFFFFF" : Glass.GlassTokens.textSecondary
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // Transient banner quick-dismiss strip when currently showing
    Glass.GlassTile {
        visible: Boolean(liveCtrl && liveCtrl.hasBanner)
        Layout.fillWidth: true
        implicitHeight: 38
        shape: "pill"
        active: true
        useCustomAccent: true
        customAccentColor: liveCtrl ? liveCtrl.bannerAccent : "#0A84FF"
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode
        onClicked: {
            if (liveCtrl) {
                liveCtrl.dismissBanner();
            }
        }

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 8

            Kirigami.Icon {
                implicitWidth: 16
                implicitHeight: 16
                source: liveCtrl ? liveCtrl.bannerIcon : "dialog-information-symbolic"
                isMask: true
                color: "#FFFFFF"
            }

            Label {
                Layout.fillWidth: true
                text: liveCtrl ? liveCtrl.bannerTitle : ""
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: "#FFFFFF"
                elide: Text.ElideRight
            }

            Label {
                visible: Boolean(liveCtrl && liveCtrl.bannerPercent >= 0)
                text: liveCtrl ? (liveCtrl.bannerPercent + "%") : ""
                font.pixelSize: 11
                font.weight: Font.Bold
                color: "#FFFFFF"
            }
        }
    }

    // Section 1: Active Transfers / Plasma Jobs
    Label {
        text: (liveCtrl && liveCtrl.hasActiveJobs)
            ? i18np("Active Transfer (1)", "Active Transfers (%1)", liveCtrl.activeJobsCount)
            : i18n("Transfers & Background Jobs")
        font.pixelSize: 11
        font.weight: Font.DemiBold
        color: Glass.GlassTokens.textSecondary
        Layout.leftMargin: 2
    }

    Glass.GlassTile {
        visible: !liveCtrl || !liveCtrl.hasActiveJobs
        Layout.fillWidth: true
        implicitHeight: 54
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 12
            anchors.rightMargin: 12
            spacing: 10

            Kirigami.Icon {
                implicitWidth: 20
                implicitHeight: 20
                source: "folder-sync-symbolic"
                isMask: true
                color: Glass.GlassTokens.textMuted
            }

            Label {
                Layout.fillWidth: true
                text: i18n("No active file transfers or background jobs")
                font.pixelSize: 12
                color: Glass.GlassTokens.textSecondary
                elide: Text.ElideRight
            }
        }
    }

    Repeater {
        model: liveCtrl ? liveCtrl.jobsModelRef : null

        delegate: Glass.GlassTile {
            id: jobCard

            required property int index
            required property var model

            readonly property bool isSuspended: model.jobState === NotificationManager.Notifications.JobStateSuspended
            readonly property int pct: Math.max(0, Math.min(100, Number(model.percentage || 0)))

            Layout.fillWidth: true
            implicitHeight: jobCol.implicitHeight + 18
            shape: "card"
            clickable: false
            intensity: liveView.glassIntensity
            tintMode: liveView.tintMode

            ColumnLayout {
                id: jobCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: 10
                spacing: 6

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: model.applicationIconName || model.iconName || "system-run-symbolic"
                        fallback: "system-run-symbolic"
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 1

                        Label {
                            Layout.fillWidth: true
                            text: String(model.summary || model.applicationName || i18n("Background Task"))
                            font.pixelSize: 12
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textPrimary
                            elide: Text.ElideRight
                        }

                        Label {
                            Layout.fillWidth: true
                            text: (model.applicationName ? (model.applicationName + " · ") : "")
                                + (jobCard.isSuspended ? i18n("Paused (%1%)", jobCard.pct) : (jobCard.pct + "%"))
                            font.pixelSize: 10
                            color: Glass.GlassTokens.textMuted
                            elide: Text.ElideRight
                        }
                    }

                    Glass.GlassPill {
                        visible: model.suspendable === true
                        intensity: liveView.glassIntensity
                        horizontalPadding: 6
                        verticalPadding: 3
                        accessibleName: jobCard.isSuspended ? i18n("Resume") : i18n("Pause")
                        onClicked: {
                            if (!liveView.liveCtrl) return;
                            if (jobCard.isSuspended) {
                                liveView.liveCtrl.resumeJobAt(jobCard.index);
                            } else {
                                liveView.liveCtrl.suspendJobAt(jobCard.index);
                            }
                        }

                        Kirigami.Icon {
                            implicitWidth: 13
                            implicitHeight: 13
                            source: jobCard.isSuspended ? "media-playback-start-symbolic" : "media-playback-pause-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Glass.GlassPill {
                        visible: model.killable === true
                        intensity: liveView.glassIntensity
                        horizontalPadding: 6
                        verticalPadding: 3
                        accessibleName: i18n("Cancel transfer")
                        onClicked: {
                            if (liveView.liveCtrl) {
                                liveView.liveCtrl.killJobAt(jobCard.index);
                            }
                        }

                        Kirigami.Icon {
                            implicitWidth: 13
                            implicitHeight: 13
                            source: "process-stop-symbolic"
                            isMask: true
                            color: Glass.GlassTokens.destructiveColor
                        }
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 5
                    radius: 2.5
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.14)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.12)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(0, Math.min(parent.width, parent.width * (jobCard.pct / 100.0)))
                        radius: 2.5
                        color: jobCard.isSuspended ? "#FF9F0A" : "#0A84FF"
                    }
                }
            }
        }
    }

    // Section 2: Power & Connected Bluetooth Devices
    Label {
        text: i18n("Power & Connected Devices")
        font.pixelSize: 11
        font.weight: Font.DemiBold
        color: Glass.GlassTokens.textSecondary
        Layout.leftMargin: 2
    }

    Glass.GlassTile {
        Layout.fillWidth: true
        implicitHeight: devicesCol.implicitHeight + 20
        shape: "card"
        clickable: false
        intensity: liveView.glassIntensity
        tintMode: liveView.tintMode

        ColumnLayout {
            id: devicesCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 10
            spacing: 8

            // System Battery row (when laptop/UPS battery exists)
            ColumnLayout {
                visible: Boolean(liveCtrl && liveCtrl.hasBattery)
                Layout.fillWidth: true
                spacing: 5

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: {
                            const pct = liveCtrl ? liveCtrl.batteryPercent : 100;
                            const step = Math.max(0, Math.min(100, Math.round(pct / 10) * 10));
                            const pad = ("00" + step).slice(-3);
                            return "battery-" + pad + ((liveCtrl && liveCtrl.batteryPluggedIn) ? "-charging" : "") + "-symbolic";
                        }
                        isMask: true
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : ((liveCtrl && liveCtrl.batteryPercent <= 15) ? "#FF453A" : Glass.GlassTokens.textPrimary)
                    }

                    Label {
                        Layout.fillWidth: true
                        text: (liveCtrl && liveCtrl.batteryPluggedIn) ? i18n("Power · Charging") : i18n("Battery Power")
                        font.pixelSize: 12
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                    }

                    Label {
                        text: liveCtrl ? (liveCtrl.batteryPercent + "%") : ""
                        font.pixelSize: 12
                        font.weight: Font.Bold
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : Glass.GlassTokens.textSecondary
                    }
                }

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: 5
                    radius: 2.5
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.14)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.12)

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(0, Math.min(parent.width, parent.width * ((liveCtrl ? liveCtrl.batteryPercent : 0) / 100.0)))
                        radius: 2.5
                        color: (liveCtrl && liveCtrl.batteryPluggedIn)
                            ? "#30D158"
                            : ((liveCtrl && liveCtrl.batteryPercent <= 15) ? "#FF453A" : "#64D2FF")
                    }
                }
            }

            Glass.GlassDivider {
                visible: Boolean(liveCtrl && liveCtrl.hasBattery)
                intensity: liveView.glassIntensity
            }

            // Connected Bluetooth Devices
            Repeater {
                model: (liveCtrl && liveCtrl.connectedDevices) ? liveCtrl.connectedDevices : []

                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 8

                    Kirigami.Icon {
                        implicitWidth: 18
                        implicitHeight: 18
                        source: modelData.icon || "bluetooth-active-symbolic"
                        fallback: "bluetooth-active-symbolic"
                    }

                    Label {
                        Layout.fillWidth: true
                        text: modelData.name || i18n("Bluetooth Device")
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        color: Glass.GlassTokens.textPrimary
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        visible: modelData.hasBattery === true
                        implicitWidth: btBatLbl.implicitWidth + 12
                        implicitHeight: 20
                        radius: 10
                        color: modelData.batteryPercent <= 20
                            ? Qt.rgba(1.0, 0.27, 0.23, 0.24)
                            : Qt.rgba(0.19, 0.82, 0.35, 0.22)
                        border.width: 1
                        border.color: modelData.batteryPercent <= 20
                            ? Qt.rgba(1.0, 0.45, 0.40, 0.5)
                            : Qt.rgba(0.35, 0.90, 0.50, 0.45)

                        Label {
                            id: btBatLbl
                            anchors.centerIn: parent
                            text: modelData.batteryPercent + "%"
                            font.pixelSize: 10
                            font.weight: Font.Bold
                            color: Glass.GlassTokens.textPrimary
                        }
                    }

                    Rectangle {
                        visible: modelData.hasBattery !== true
                        implicitWidth: connLbl.implicitWidth + 10
                        implicitHeight: 18
                        radius: 9
                        color: Qt.rgba(0.04, 0.52, 1.0, 0.20)

                        Label {
                            id: connLbl
                            anchors.centerIn: parent
                            text: i18n("Connected")
                            font.pixelSize: 10
                            font.weight: Font.DemiBold
                            color: Glass.GlassTokens.textSecondary
                        }
                    }
                }
            }

            RowLayout {
                visible: !liveCtrl || liveCtrl.connectedDeviceCount === 0
                Layout.fillWidth: true
                spacing: 8

                Kirigami.Icon {
                    implicitWidth: 16
                    implicitHeight: 16
                    source: "bluetooth-active-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textMuted
                }

                Label {
                    Layout.fillWidth: true
                    text: (liveCtrl && !liveCtrl.hasBattery)
                        ? i18n("AC Power · No Bluetooth devices connected")
                        : i18n("No Bluetooth devices connected")
                    font.pixelSize: 12
                    color: Glass.GlassTokens.textMuted
                    elide: Text.ElideRight
                }
            }
        }
    }
}
