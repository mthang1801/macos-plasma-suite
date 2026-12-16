import QtQuick

Item {
    id: contCtrl

    visible: false

    property bool bridgeEnabled: true
    property bool showBanners: true
    property int localPort: 18765

    property bool daemonOnline: false
    property int rev: 0

    property bool iphoneConnected: false
    property string iphoneName: ""
    property string iphoneAddress: ""
    property int iphoneBattery: -1
    property bool ancsReady: false
    property bool bleAdvertising: false
    property string lastError: ""

    property bool kdeconnectAvailable: false
    property bool kdeconnectConnected: false
    property string kdeconnectName: ""
    property string kdeconnectDeviceId: ""
    property int kdeconnectBattery: -1
    property bool kdeconnectCharging: false
    property bool kdeconnectClipboardAuto: false
    property bool kdeconnectHasFindMyPhone: false
    property int kdeconnectPairedCount: 0
    property var kdeconnectDevices: []

    readonly property bool anyPhoneConnected: iphoneConnected || kdeconnectConnected

    property string lanUrl: ""
    property string setupUrl: ""
    property string localSetupUrl: ""

    property var incomingCall: null
    readonly property bool hasIncomingCall: bridgeEnabled && incomingCall !== null && incomingCall !== undefined

    property var notifications: []
    // ANCS UIDs are unsigned 32-bit values. Polls replace the entire delegate list.
    property double expandedAncsUid: -1
    onNotificationsChanged: {
        if (expandedAncsUid >= 0 && !notifications.some(n => n.source === "ancs" && n.uid === expandedAncsUid)) {
            expandedAncsUid = -1;
        }
    }
    property int unreadCount: 0
    property var clipboardHistory: []
    property var latestClipboard: null

    property var activeBanner: null
    property int lastBannerIdSeen: 0

    readonly property bool hasBanner: bridgeEnabled && showBanners && activeBanner !== null && activeBanner !== undefined
    readonly property string bannerKind: hasBanner ? String(activeBanner.kind || "") : ""
    readonly property string bannerIcon: hasBanner ? String(activeBanner.icon || "smartphone-symbolic") : "smartphone-symbolic"
    readonly property string bannerTitle: hasBanner ? String(activeBanner.title || "") : ""
    readonly property string bannerSubtitle: hasBanner ? String(activeBanner.subtitle || "") : ""
    readonly property string bannerAccent: hasBanner ? String(activeBanner.accent || "#0A84FF") : "#0A84FF"
    readonly property string bannerOtp: hasBanner ? String(activeBanner.otp || "") : ""
    readonly property double bannerUid: hasBanner ? Number(activeBanner.uid || 0) : 0

    property int backoffMs: 5000
    property var _activeXhr: null
    property bool _shuttingDown: false

    readonly property string baseUrl: "http://127.0.0.1:" + Math.max(1024, Math.min(65535, localPort))

    Timer {
        id: reconnectTimer
        interval: contCtrl.backoffMs
        repeat: false
        onTriggered: {
            if (!contCtrl._shuttingDown && contCtrl.bridgeEnabled) {
                contCtrl.startLongPoll();
            }
        }
    }

    Timer {
        id: pollWatchdogTimer
        interval: 26000
        repeat: false
        onTriggered: {
            if (contCtrl._activeXhr) {
                try {
                    contCtrl._activeXhr.abort();
                } catch (e) {}
                contCtrl._activeXhr = null;
            }
            if (!contCtrl._shuttingDown && contCtrl.bridgeEnabled) {
                contCtrl.startLongPoll();
            }
        }
    }

    Timer {
        id: bannerHideTimer
        interval: 5500
        repeat: false
        onTriggered: {
            if (contCtrl.activeBanner && contCtrl.activeBanner.kind !== "call") {
                contCtrl.activeBanner = null;
            }
        }
    }

    function applyStatePayload(data) {
        if (!data || typeof data !== "object") {
            return;
        }
        daemonOnline = true;
        backoffMs = 5000;
        if (typeof data.rev === "number") {
            rev = data.rev;
        }

        const iph = data.iphone || {};
        iphoneConnected = iph.connected === true;
        iphoneName = String(iph.name || "");
        iphoneAddress = String(iph.address || "");
        iphoneBattery = (typeof iph.battery === "number") ? Math.round(iph.battery) : -1;
        ancsReady = iph.ancsReady === true;
        bleAdvertising = iph.bleAdvertising === true;
        lastError = String(iph.lastError || "");

        const kdc = data.kdeconnect || {};
        kdeconnectAvailable = kdc.available === true;
        kdeconnectConnected = kdc.connected === true;
        kdeconnectName = String(kdc.name || "");
        kdeconnectDeviceId = String(kdc.deviceId || "");
        kdeconnectBattery = (typeof kdc.battery === "number") ? Math.round(kdc.battery) : -1;
        kdeconnectCharging = kdc.charging === true;
        kdeconnectClipboardAuto = kdc.clipboardAutoSync === true;
        kdeconnectHasFindMyPhone = kdc.hasFindMyPhone === true;
        kdeconnectPairedCount = Number(kdc.pairedCount || 0);
        kdeconnectDevices = Array.isArray(kdc.devices) ? kdc.devices : [];

        const st = data.setup || {};
        lanUrl = String(st.lanUrl || "");
        setupUrl = String(st.setupUrl || "");
        localSetupUrl = String(st.localSetupUrl || (baseUrl + "/setup"));

        incomingCall = data.incomingCall ? data.incomingCall : null;
        notifications = Array.isArray(data.notifications) ? data.notifications : [];
        unreadCount = notifications.length;
        clipboardHistory = Array.isArray(data.clipboard) ? data.clipboard : [];
        latestClipboard = data.latestClipboard ? data.latestClipboard : null;

        const b = data.lastBanner;
        if (b && typeof b === "object") {
            const bid = Number(b.id || 0);
            const ageSec = (Date.now() / 1000.0) - Number(b.timestamp || 0);
            if (bid > lastBannerIdSeen && ageSec < 12.0) {
                lastBannerIdSeen = bid;
                if (showBanners && b.kind !== "call") {
                    activeBanner = b;
                    bannerHideTimer.restart();
                }
            }
        } else if (activeBanner) {
            activeBanner = null;
            bannerHideTimer.stop();
        }
    }

    function resetOffline() {
        const wasOnline = daemonOnline;
        daemonOnline = false;
        iphoneConnected = false;
        ancsReady = false;
        bleAdvertising = false;
        kdeconnectAvailable = false;
        kdeconnectConnected = false;
        kdeconnectName = "";
        kdeconnectDeviceId = "";
        kdeconnectBattery = -1;
        kdeconnectCharging = false;
        kdeconnectClipboardAuto = false;
        kdeconnectHasFindMyPhone = false;
        kdeconnectPairedCount = 0;
        kdeconnectDevices = [];
        incomingCall = null;
        notifications = [];
        unreadCount = 0;
        clipboardHistory = [];
        latestClipboard = null;
        if (wasOnline) {
            activeBanner = null;
            bannerHideTimer.stop();
        }
        rev = 0;
    }

    function abortActivePoll() {
        pollWatchdogTimer.stop();
        reconnectTimer.stop();
        if (_activeXhr) {
            const old = _activeXhr;
            _activeXhr = null;
            try {
                old.abort();
            } catch (e) {}
        }
    }

    function startLongPoll() {
        if (_shuttingDown || !bridgeEnabled) {
            return;
        }
        if (_activeXhr) {
            return;
        }

        const xhr = new XMLHttpRequest();
        _activeXhr = xhr;
        const url = daemonOnline
            ? (baseUrl + "/local/events?since=" + rev + "&timeout=20")
            : (baseUrl + "/local/state");

        pollWatchdogTimer.restart();
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) {
                return;
            }
            if (_activeXhr !== xhr) {
                return;
            }
            _activeXhr = null;
            pollWatchdogTimer.stop();
            if (_shuttingDown || !bridgeEnabled) {
                return;
            }

            if (xhr.status === 200) {
                try {
                    const parsed = JSON.parse(xhr.responseText);
                    applyStatePayload(parsed);
                    Qt.callLater(contCtrl.startLongPoll);
                    return;
                } catch (e) {}
            }

            resetOffline();
            backoffMs = Math.min(30000, daemonOnline ? 5000 : (backoffMs < 15000 ? 15000 : 30000));
            reconnectTimer.interval = backoffMs;
            reconnectTimer.restart();
        };

        try {
            xhr.open("GET", url, true);
            xhr.send();
        } catch (e) {
            _activeXhr = null;
            pollWatchdogTimer.stop();
            resetOffline();
            reconnectTimer.interval = backoffMs;
            reconnectTimer.restart();
        }
    }

    function postAction(payload) {
        if (!bridgeEnabled) {
            return;
        }
        const xhr = new XMLHttpRequest();
        try {
            xhr.open("POST", baseUrl + "/local/action", true);
            xhr.setRequestHeader("Content-Type", "application/json");
            xhr.send(JSON.stringify(payload || {}));
        } catch (e) {}
    }

    function acceptCall(uid) {
        postAction({ action: "accept_call", uid: Number(uid || (incomingCall ? incomingCall.uid : 0)) });
        incomingCall = null;
    }

    function declineCall(uid) {
        postAction({ action: "decline_call", uid: Number(uid || (incomingCall ? incomingCall.uid : 0)) });
        incomingCall = null;
    }

    function dismissNotification(uid) {
        const target = Number(uid || 0);
        postAction({ action: "dismiss_notification", uid: target });
        notifications = notifications.filter(function(item) { return Number(item.uid) !== target; });
        unreadCount = notifications.length;
    }

    function clearNotifications() {
        postAction({ action: "clear_notifications" });
        notifications = [];
        unreadCount = 0;
        incomingCall = null;
    }

    function copyText(text) {
        const clean = String(text || "");
        if (clean.length === 0) {
            return;
        }
        postAction({ action: "copy_text", text: clean });
    }

    function pushKdeClipboard() {
        postAction({ action: "push_kde_clipboard" });
    }

    function replyNotification(uid, deviceId, replyId, message) {
        const clean = String(message || "").trim();
        if (clean.length === 0) {
            return;
        }
        postAction({
            action: "reply_notification",
            uid: Number(uid || 0),
            deviceId: String(deviceId || ""),
            replyId: String(replyId || ""),
            message: clean
        });
    }

    function ringDevice(deviceId) {
        postAction({ action: "ring_device", deviceId: String(deviceId || kdeconnectDeviceId || "") });
    }

    function openKdeConnectSettings() {
        postAction({ action: "open_kdeconnect" });
    }

    function toggleBleAdvertising() {
        postAction({ action: "toggle_ble_adv" });
    }

    function dismissBanner() {
        bannerHideTimer.stop();
        activeBanner = null;
        postAction({ action: "dismiss_banner" });
    }

    function openSetupPage() {
        const target = localSetupUrl.length > 0 ? localSetupUrl : (baseUrl + "/setup");
        Qt.openUrlExternally(target);
    }

    onBridgeEnabledChanged: {
        abortActivePoll();
        if (bridgeEnabled) {
            backoffMs = 5000;
            startLongPoll();
        } else {
            resetOffline();
        }
    }

    onLocalPortChanged: {
        if (bridgeEnabled) {
            abortActivePoll();
            backoffMs = 5000;
            resetOffline();
            startLongPoll();
        }
    }

    Component.onCompleted: {
        if (bridgeEnabled) {
            startLongPoll();
        }
    }

    Component.onDestruction: {
        _shuttingDown = true;
        abortActivePoll();
    }
}

