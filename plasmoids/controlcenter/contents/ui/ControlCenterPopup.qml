import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import QtQuick.Window
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.private.sessions as Sessions
import org.kde.notificationmanager as NotificationManager
import org.kde.plasma.networkmanagement as PlasmaNM
import org.kde.bluezqt as BluezQt
import org.kde.plasma.private.brightnesscontrolplugin as BrightnessControl
import org.kde.plasma.private.batterymonitor as BatteryMonitor
import org.kde.plasma.private.battery as Battery
import "shared" as Glass
import "ControlGridModel.js" as GridModel

Glass.GlassSurface {
    id: popupRoot

    required property var servicesCtrl
    required property var audioCtrl
    property bool sandboxMode: false
    property bool attachWindowGlass: false
    property int backdropMode: 0 // 0 = Floating Bubbles, 1 = Frosted Blur Sheet
    property int glassTintMode: 0
    property real tileOpacity: 0.32
    property real sheetOpacity: 0.14
    property int glassIntensity: 1
    property int popupWidth: 352
    property bool alwaysShowServicesPill: true
    property bool showNowPlaying: true
    property bool showDisplaySlider: true
    property bool showSoundSlider: true
    property bool showGlassSlider: true
    property int suiteGlassLevel: 30
    property int pendingGlassLevel: 30
    property int pendingGlassTint: -1
    property string controlsJson: ""
    property string sandboxNotice: ""

    property string activeView: "main" // "main" | "services" | "audio"
    property bool editMode: false

    property Item dialogBgItem: null
    property Item dialogGlassBackdrop: null
    readonly property bool popupHookAttached: dialogBgItem !== null && dialogGlassBackdrop !== null
    readonly property var hostWindow: popupRoot.Window.window

    readonly property int outerPad: 12
    readonly property int gridGap: 10
    readonly property int resolvedWidth: Math.max(316, Math.min(420, popupWidth))
    readonly property int innerWidth: resolvedWidth - (outerPad * 2)
    readonly property int colWidth: Math.floor((innerWidth - (gridGap * 3)) / 4)
    readonly property int pillWidth: (colWidth * 2) + gridGap
    readonly property int pillHeight: 56
    readonly property int circleSize: Math.min(62, colWidth)
    readonly property int heroCardHeight: (pillHeight * 2) + gridGap

    // Parsed customizable controls & packed 4-column rows
    readonly property var gridControls: GridModel.parseControls(controlsJson)
    readonly property var packedRows: GridModel.packIntoRows(gridControls, 4)
    readonly property var addonControls: GridModel.availableAddons(gridControls)

    // Native Focus / Do Not Disturb status
    readonly property bool dndActive: {
        const dt = notifSettings.notificationsInhibitedUntil;
        const untilActive = dt !== undefined
            && dt !== null
            && typeof dt.getTime === "function"
            && !isNaN(dt.getTime())
            && dt.getTime() > Date.now();
        return untilActive || notifSettings.notificationsInhibitedByApplication === true;
    }

    // Native Wi-Fi status
    readonly property bool wifiAvailable: nmDevices.wirelessDeviceAvailable === true
    readonly property bool wifiOn: wifiAvailable
        && nmEnabled.wirelessEnabled === true
        && nmEnabled.networkingEnabled === true
    readonly property string wifiSubtitle: {
        if (!wifiAvailable) {
            return i18n("Unavailable");
        }
        if (!wifiOn) {
            return i18n("Off");
        }
        const raw = String(nmStatus.activeConnections || "").trim();
        if (raw.length === 0) {
            return i18n("Not Connected");
        }
        const firstLine = raw.split("\n")[0].trim();
        return firstLine
            .replace(/^(?:Wi-Fi|Wireless)\s*:\s*/i, "")
            .replace(/^Connected to\s+/i, "");
    }

    // Native Bluetooth status
    readonly property bool btAvailable: BluezQt.Manager.usableAdapter !== null
        || BluezQt.Manager.adapters.length > 0
    readonly property bool btOn: BluezQt.Manager.bluetoothOperational === true
    readonly property int btConnectedCount: BluezQt.Manager.connectedDevices
        ? BluezQt.Manager.connectedDevices.length
        : 0
    readonly property string btSubtitle: {
        if (!btAvailable) {
            return i18n("Unavailable");
        }
        if (!btOn) {
            return i18n("Off");
        }
        if (btConnectedCount > 0) {
            return i18n("%1 Connected", btConnectedCount);
        }
        return i18n("On");
    }

    // Multi-display Brightness tracking & optimistic local cache
    property var displayEntries: ({})
    property var displayOrder: []
    property string manualDisplayName: ""
    property string pendingBrightnessDisplay: ""
    property int pendingBrightnessRaw: -1
    property double lastUserBrightnessMs: 0

    readonly property int displayCount: displayOrder.length
    readonly property string primaryDisplayName: resolvePreferredDisplayName()
    readonly property var activeDisplayEntry: primaryDisplayName.length > 0 ? displayEntries[primaryDisplayName] : null
    readonly property int activeDisplayIndex: Math.max(0, displayOrder.indexOf(primaryDisplayName))
    readonly property string primaryDisplayLabel: activeDisplayEntry
        ? (activeDisplayEntry.label || i18n("Display"))
        : i18n("Display")
    readonly property int primaryBrightness: activeDisplayEntry ? activeDisplayEntry.brightness : 100
    readonly property int primaryMaxBrightness: (activeDisplayEntry && activeDisplayEntry.maxBrightness > 0)
        ? activeDisplayEntry.maxBrightness
        : 100
    readonly property bool activeDisplayIsInternal: activeDisplayEntry ? activeDisplayEntry.isInternal === true : true
    readonly property int displayPercent: primaryMaxBrightness > 0
        ? Math.max(0, Math.min(100, Math.round((primaryBrightness * 100) / primaryMaxBrightness)))
        : 100

    // Night Light, Keep Awake, Power Profile, Battery
    readonly property bool nightLightOn: servicesCtrl ? servicesCtrl.nightLightEnabled : false
    readonly property bool keepAwakeOn: powerInhibition.isManuallyInhibited === true
    readonly property bool micMuted: audioCtrl ? audioCtrl.micMuted : false
    readonly property string activePowerProfile: String(powerProfiles.activeProfile || "balanced")
    readonly property bool hasBattery: batteryModel.hasBatteries === true
    readonly property int batteryPercent: Math.max(0, Math.min(100, Number(batteryModel.percent || 0)))
    readonly property bool batteryPluggedIn: batteryModel.pluggedIn === true

    signal closeRequested()
    signal runCommandRequested(string command)
    signal appearanceToggleRequested()
    signal controlsJsonUpdated(string nextJson)
    signal suiteGlassUpdated(int level, int tintMode, bool commitToSuite)

    intensity: glassIntensity
    fillOpacity: sheetOpacity
    tintMode: glassTintMode
    radius: 22
    showChrome: !attachWindowGlass && backdropMode === 1
    enablePointerSheen: false

    implicitWidth: resolvedWidth
    implicitHeight: Math.min(720, mainFlick.implicitHeight + (outerPad * 2))

    // === Native KDE Plasma 6 Backends ===
    NotificationManager.Settings {
        id: notifSettings
        live: true
    }

    PlasmaNM.Handler {
        id: nmHandler
    }
    PlasmaNM.EnabledConnections {
        id: nmEnabled
    }
    PlasmaNM.AvailableDevices {
        id: nmDevices
    }
    PlasmaNM.NetworkStatus {
        id: nmStatus
    }
    PlasmaNM.ConnectionIcon {
        id: nmIcon
    }

    BrightnessControl.ScreenBrightnessControl {
        id: screenBrightness
        isSilent: true
    }

    // Track all displays reliably instead of letting rows race over a single property
    Item {
        visible: false
        Repeater {
            model: screenBrightness.displays
            delegate: Item {
                required property int index
                required property string displayName
                required property string label
                required property int brightness
                required property int maxBrightness
                required property bool isInternal

                function syncDisplay(fromBrightness) {
                    popupRoot.upsertDisplay(
                        index,
                        displayName,
                        label,
                        brightness,
                        maxBrightness,
                        isInternal,
                        fromBrightness === true
                    );
                }
                Component.onCompleted: syncDisplay(false)
                Component.onDestruction: popupRoot.removeDisplay(displayName)
                onBrightnessChanged: function() { syncDisplay(true); }
                onMaxBrightnessChanged: function() { syncDisplay(false); }
                onLabelChanged: function() { syncDisplay(false); }
                onDisplayNameChanged: function() { syncDisplay(false); }
                onIsInternalChanged: function() { syncDisplay(false); }
            }
        }
    }

    BatteryMonitor.InhibitionControl {
        id: powerInhibition
    }
    BatteryMonitor.PowerProfilesControl {
        id: powerProfiles
    }
    Battery.BatteryControlModel {
        id: batteryModel
    }
    Sessions.SessionManagement {
        id: sessionMgmt
    }

    // === Popup Backdrop Mode Bindings ===
    // Mode 0 uses PlasmaCore.Dialog.NoBackground on tahoeDialog; Mode 1 keeps dialogBgItem visible for KWin blur mask while hiding opaque SVG
    Binding {
        target: popupRoot.dialogBgItem
        property: "opacity"
        value: 0
        when: popupRoot.popupHookAttached && popupRoot.attachWindowGlass && popupRoot.backdropMode === 1
        restoreMode: Binding.RestoreBindingOrValue
    }

    Component {
        id: dialogGlassComponent

        Glass.GlassSurface {
            anchors.fill: popupRoot.dialogBgItem
            z: -100
            radius: 22
            intensity: popupRoot.glassIntensity
            fillOpacity: popupRoot.sheetOpacity
            tintMode: popupRoot.glassTintMode
            enablePointerSheen: false
            visible: popupRoot.dialogBgItem !== null
                && popupRoot.attachWindowGlass
                && popupRoot.backdropMode === 1
                && popupRoot.visible
        }
    }

    function findDialogBackground(item, depth) {
        if (!item || depth > 3) {
            return null;
        }
        const kids = item.children;
        if (!kids) {
            return null;
        }
        for (let i = 0; i < kids.length; ++i) {
            const child = kids[i];
            if (child && child.imagePath !== undefined) {
                const pathStr = String(child.imagePath);
                if (pathStr.indexOf("widgets/background") !== -1
                        || pathStr.indexOf("dialogs/background") !== -1) {
                    return child;
                }
            }
        }
        for (let i = 0; i < kids.length; ++i) {
            const nested = findDialogBackground(kids[i], depth + 1);
            if (nested) {
                return nested;
            }
        }
        return null;
    }

    function detachDialogGlass() {
        if (dialogGlassBackdrop) {
            dialogGlassBackdrop.destroy();
            dialogGlassBackdrop = null;
        }
        dialogBgItem = null;
    }

    function tryAttachDialogGlass() {
        if (!attachWindowGlass || !visible || !hostWindow || !hostWindow.contentItem) {
            return;
        }
        if (popupHookAttached) {
            return;
        }
        const bg = findDialogBackground(hostWindow.contentItem, 0);
        if (bg && bg.parent) {
            dialogBgItem = bg;
            dialogGlassBackdrop = dialogGlassComponent.createObject(bg.parent);
        }
    }

    onVisibleChanged: {
        if (visible) {
            Qt.callLater(tryAttachDialogGlass);
        } else {
            brightnessCommitTimer.stop();
            flushPendingBrightness();
            activeView = "main";
            editMode = false;
            sandboxNotice = "";
        }
    }
    onHostWindowChanged: Qt.callLater(tryAttachDialogGlass)
    onBackdropModeChanged: Qt.callLater(tryAttachDialogGlass)
    onAttachWindowGlassChanged: {
        if (!attachWindowGlass) {
            detachDialogGlass();
        } else {
            Qt.callLater(tryAttachDialogGlass);
        }
    }
    Component.onCompleted: Qt.callLater(tryAttachDialogGlass)
    Component.onDestruction: detachDialogGlass()

    // === Control Actions & Edit Mutations ===
    function toggleDnd() {
        if (dndActive) {
            // Q_PROPERTY RESET accessor in QML is triggered by assigning undefined
            notifSettings.notificationsInhibitedUntil = undefined;
            if (notifSettings.notificationsInhibitedByApplication) {
                notifSettings.revokeApplicationInhibitions();
            }
        } else {
            const until = new Date();
            until.setFullYear(until.getFullYear() + 1);
            notifSettings.notificationsInhibitedUntil = until;
        }
        notifSettings.save();
    }

    function toggleWifi() {
        if (wifiAvailable) {
            nmHandler.enableWireless(!wifiOn);
        }
    }

    function toggleBluetooth() {
        if (!btAvailable) {
            return;
        }
        const nextOn = !btOn;
        BluezQt.Manager.bluetoothBlocked = !nextOn;
        if (BluezQt.Manager.usableAdapter) {
            BluezQt.Manager.usableAdapter.powered = nextOn;
        }
    }

    function toggleKeepAwake() {
        if (keepAwakeOn) {
            powerInhibition.uninhibit();
        } else {
            powerInhibition.inhibit(i18n("macOS Control Center Keep Awake"));
        }
        if (servicesCtrl) {
            refreshSoonTimer.restart();
        }
    }

    function cyclePowerProfile() {
        if (!powerProfiles.isPowerProfileDaemonInstalled || !powerProfiles.profiles || powerProfiles.profiles.length === 0) {
            return;
        }
        const list = powerProfiles.profiles;
        let idx = -1;
        for (let i = 0; i < list.length; ++i) {
            if (list[i] === powerProfiles.activeProfile) {
                idx = i;
                break;
            }
        }
        const nextProfile = list[(idx + 1) % list.length];
        powerProfiles.setProfile(nextProfile);
    }

    function resolvePreferredDisplayName() {
        const manual = popupRoot.manualDisplayName;
        const map = popupRoot.displayEntries;
        const order = popupRoot.displayOrder;
        if (manual.length > 0 && map[manual]) {
            return manual;
        }
        if (!order || order.length === 0) {
            return "";
        }
        const winScreen = popupRoot.hostWindow ? popupRoot.hostWindow.screen : null;
        if (winScreen) {
            const sName = String(winScreen.name || "");
            const sModel = String(winScreen.model || "").trim().toLowerCase();
            const sMfr = String(winScreen.manufacturer || "").trim().toLowerCase();
            if (/^(eDP|LVDS|DSI)/i.test(sName)) {
                for (let i = 0; i < order.length; ++i) {
                    const e = map[order[i]];
                    if (e && e.isInternal === true) {
                        return order[i];
                    }
                }
            } else {
                if (sModel.length >= 3) {
                    for (let i = 0; i < order.length; ++i) {
                        const e = map[order[i]];
                        if (e && !e.isInternal && String(e.label || "").toLowerCase().indexOf(sModel) !== -1) {
                            return order[i];
                        }
                    }
                }
                if (sMfr.length >= 3) {
                    for (let i = 0; i < order.length; ++i) {
                        const e = map[order[i]];
                        if (e && !e.isInternal && String(e.label || "").toLowerCase().indexOf(sMfr) !== -1) {
                            return order[i];
                        }
                    }
                }
                for (let i = 0; i < order.length; ++i) {
                    const e = map[order[i]];
                    if (e && !e.isInternal) {
                        return order[i];
                    }
                }
            }
        }
        for (let i = 0; i < order.length; ++i) {
            const e = map[order[i]];
            if (e && e.isInternal === true) {
                return order[i];
            }
        }
        return order[0];
    }

    function upsertDisplay(orderIdx, name, dispLabel, brightVal, maxVal, internalFlag, fromBrightnessSignal) {
        if (!name || String(name).length === 0) {
            return;
        }
        const key = String(name);
        const nextMap = Object.assign({}, displayEntries);
        const existing = nextMap[key];
        let resolvedBright = Number(brightVal);
        if (!fromBrightnessSignal && existing
                && (Date.now() - lastUserBrightnessMs < 400)
                && key === pendingBrightnessDisplay) {
            resolvedBright = existing.brightness;
        }
        nextMap[key] = {
            displayName: key,
            label: String(dispLabel || ""),
            brightness: resolvedBright,
            maxBrightness: Number(maxVal) > 0 ? Number(maxVal) : 100,
            isInternal: internalFlag === true,
            order: Number(orderIdx)
        };
        displayOrder = Object.keys(nextMap).sort(function(a, b) {
            return nextMap[a].order - nextMap[b].order;
        });
        displayEntries = nextMap;
    }

    function removeDisplay(name) {
        if (!name) {
            return;
        }
        const key = String(name);
        if (!displayEntries || !displayEntries[key]) {
            return;
        }
        const nextMap = Object.assign({}, displayEntries);
        delete nextMap[key];
        displayOrder = Object.keys(nextMap).sort(function(a, b) {
            return nextMap[a].order - nextMap[b].order;
        });
        displayEntries = nextMap;
        if (manualDisplayName === key) {
            manualDisplayName = "";
        }
    }

    function cycleActiveDisplay() {
        if (displayOrder.length <= 1) {
            return;
        }
        flushPendingBrightness();
        const idx = displayOrder.indexOf(primaryDisplayName);
        manualDisplayName = displayOrder[(idx + 1) % displayOrder.length];
    }

    function flushPendingBrightness() {
        if (pendingBrightnessDisplay.length === 0 || pendingBrightnessRaw < 0) {
            return;
        }
        const target = pendingBrightnessDisplay;
        const raw = pendingBrightnessRaw;
        pendingBrightnessDisplay = "";
        pendingBrightnessRaw = -1;
        if (screenBrightness.isBrightnessAvailable) {
            screenBrightness.setBrightness(target, raw);
        }
    }

    function setDisplayPercent(pct, immediate) {
        if (primaryDisplayName.length === 0 || primaryMaxBrightness <= 0) {
            return;
        }
        const minPct = activeDisplayIsInternal ? 5 : 0;
        const clamped = Math.max(minPct, Math.min(100, Number(pct)));
        const raw = Math.round((clamped / 100.0) * primaryMaxBrightness);

        // ScreenBrightnessControl ignores self-originated D-Bus echoes, so update our local cache optimistically
        const nextMap = Object.assign({}, displayEntries);
        if (nextMap[primaryDisplayName]) {
            const updated = Object.assign({}, nextMap[primaryDisplayName]);
            updated.brightness = raw;
            nextMap[primaryDisplayName] = updated;
            displayEntries = nextMap;
        }

        pendingBrightnessDisplay = primaryDisplayName;
        pendingBrightnessRaw = raw;
        lastUserBrightnessMs = Date.now();
        if (immediate === true) {
            brightnessCommitTimer.stop();
            flushPendingBrightness();
        } else if (!brightnessCommitTimer.running) {
            brightnessCommitTimer.restart();
        }
    }

    Timer {
        id: brightnessCommitTimer
        interval: 60
        repeat: false
        onTriggered: popupRoot.flushPendingBrightness()
    }

    Timer {
        id: glassSyncDebounceTimer
        interval: 140
        repeat: false
        onTriggered: {
            popupRoot.suiteGlassUpdated(popupRoot.pendingGlassLevel, popupRoot.pendingGlassTint, true);
        }
    }

    function isEntryActive(entry) {
        if (!entry) {
            return false;
        }
        switch (entry.id) {
        case "bluetooth": return btOn;
        case "appearance": return Glass.GlassTokens.isDark;
        case "nightlight": return nightLightOn;
        case "keepawake": return keepAwakeOn;
        case "micmute": return micMuted;
        case "powerprofile": return activePowerProfile === "performance" || activePowerProfile === "power-saver";
        case "battery": return batteryPluggedIn;
        default: return false;
        }
    }

    function isEntryEnabled(entry) {
        if (!entry) {
            return false;
        }
        switch (entry.id) {
        case "bluetooth": return btAvailable;
        case "nightlight": return servicesCtrl ? servicesCtrl.nightLightAvailable : true;
        case "micmute": return audioCtrl ? audioCtrl.micAvailable : true;
        case "powerprofile": return powerProfiles.isPowerProfileDaemonInstalled === true;
        case "lock": return sessionMgmt.canLock || sandboxMode;
        default: return true;
        }
    }

    function resolveEntryIcon(entry) {
        if (!entry) {
            return "applications-system-symbolic";
        }
        switch (entry.id) {
        case "appearance":
            return Glass.GlassTokens.isDark ? "weather-clear-night-symbolic" : "weather-clear-symbolic";
        case "micmute":
            return micMuted ? "microphone-sensitivity-muted-symbolic" : "microphone-sensitivity-high-symbolic";
        case "battery": {
            const step = Math.max(0, Math.min(100, Math.round(batteryPercent / 10) * 10));
            const padded = ("00" + step).slice(-3);
            return "battery-" + padded + (batteryPluggedIn ? "-charging" : "") + "-symbolic";
        }
        case "powerprofile":
            if (activePowerProfile === "power-saver") return "battery-profile-powersave-symbolic";
            if (activePowerProfile === "performance") return "battery-profile-performance-symbolic";
            return "speedometer-symbolic";
        default:
            return String(entry.icon || "applications-system-symbolic");
        }
    }

    function resolveEntryTitle(entry) {
        if (!entry) {
            return "";
        }
        if (entry.id === "battery" && hasBattery && entry.size !== "pill") {
            return batteryPercent + "%";
        }
        if (entry.id === "powerprofile") {
            if (activePowerProfile === "power-saver") return i18n("Low Power");
            if (activePowerProfile === "performance") return i18n("High Power");
            return i18n("Balanced");
        }
        return String(entry.label || "");
    }

    function resolveEntrySubtitle(entry) {
        if (!entry) {
            return "";
        }
        switch (entry.id) {
        case "bluetooth": return btSubtitle;
        case "appearance": return Glass.GlassTokens.isDark ? i18n("Dark") : i18n("Light");
        case "overview": return i18n("Mission Control");
        case "nightlight": return nightLightOn ? i18n("On") : i18n("Off");
        case "keepawake": return keepAwakeOn ? i18n("Active") : i18n("Off");
        case "micmute": return micMuted ? i18n("Muted") : i18n("Live");
        case "battery": return hasBattery ? (batteryPercent + "%") : i18n("AC Power");
        default: return "";
        }
    }

    function triggerGridEntry(entry) {
        if (!entry) {
            return;
        }
        if (entry.kind === "custom") {
            if (entry.command && entry.command.length > 0) {
                runCommandRequested(entry.command);
                closeRequested();
            }
            return;
        }
        switch (entry.id) {
        case "bluetooth":
            toggleBluetooth();
            break;
        case "appearance":
            appearanceToggleRequested();
            break;
        case "overview":
            closeRequested();
            runCommandRequested("sh -c 'exec \"$(command -v qdbus-qt6 || command -v qdbus6 || command -v qdbus)\" org.kde.kglobalaccel /component/kwin invokeShortcut Overview'");
            break;
        case "nightlight":
            if (audioCtrl) {
                audioCtrl.toggleNightLight();
                refreshSoonTimer.restart();
            }
            break;
        case "keepawake":
            toggleKeepAwake();
            break;
        case "micmute":
            if (audioCtrl) {
                audioCtrl.toggleMicMute();
                refreshSoonTimer.restart();
            }
            break;
        case "powerprofile":
            cyclePowerProfile();
            break;
        case "screenshot":
            closeRequested();
            runCommandRequested("spectacle");
            break;
        case "calculator":
            closeRequested();
            runCommandRequested("kcalc");
            break;
        case "settings":
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("");
            break;
        case "lock":
            if (sandboxMode) {
                sandboxNotice = i18n("Sandbox dry-run: blocked 'Lock Screen'");
            } else {
                closeRequested();
                sessionMgmt.lock();
            }
            break;
        case "battery":
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_powerdevilprofilesconfig");
            break;
        }
    }

    function openEntrySettings(entry) {
        if (!entry) {
            return;
        }
        if (entry.id === "bluetooth") {
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_bluetooth");
        } else if (entry.id === "appearance") {
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_colors");
        } else if (entry.id === "nightlight") {
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_nightlight");
        } else if (entry.id === "overview") {
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_kwinvirtualdesktops");
        } else if (entry.id === "micmute") {
            activeView = "audio";
        } else if (entry.id === "powerprofile" || entry.id === "battery") {
            closeRequested();
            KCM.KCMLauncher.openSystemSettings("kcm_powerdevilprofilesconfig");
        }
    }

    function saveUpdatedList(nextList) {
        controlsJsonUpdated(GridModel.serializeControls(nextList));
    }

    function moveEntry(idx, delta) {
        const list = gridControls.slice();
        const target = idx + delta;
        if (idx < 0 || idx >= list.length || target < 0 || target >= list.length) {
            return;
        }
        const tmp = list[idx];
        list[idx] = list[target];
        list[target] = tmp;
        saveUpdatedList(list);
    }

    function removeEntry(idx) {
        const list = gridControls.slice();
        if (idx < 0 || idx >= list.length) {
            return;
        }
        list.splice(idx, 1);
        saveUpdatedList(list);
    }

    function toggleEntrySize(idx) {
        const list = gridControls.slice();
        if (idx < 0 || idx >= list.length) {
            return;
        }
        const cur = list[idx];
        cur.size = (cur.size === "pill") ? "circle" : "pill";
        saveUpdatedList(list);
    }

    function addBuiltinEntry(addon) {
        const list = gridControls.slice();
        list.push(GridModel.cloneEntry(addon));
        saveUpdatedList(list);
    }

    function addCustomEntry(label, iconName, command, sizeMode) {
        const list = gridControls.slice();
        list.push({
            id: "custom_" + Date.now(),
            kind: "custom",
            label: label,
            icon: iconName,
            command: command,
            size: sizeMode === "pill" ? "pill" : "circle"
        });
        saveUpdatedList(list);
    }

    function resetDefaultControls() {
        controlsJsonUpdated("");
    }

    Timer {
        id: refreshSoonTimer
        interval: 280
        repeat: false
        onTriggered: {
            if (popupRoot.servicesCtrl) {
                popupRoot.servicesCtrl.refreshNow();
            }
        }
    }

    // === Scrollable Main Body ===
    Flickable {
        id: mainFlick
        anchors.fill: parent
        anchors.margins: popupRoot.outerPad
        implicitHeight: bodyCol.implicitHeight
        contentWidth: width
        contentHeight: bodyCol.implicitHeight
        clip: bodyCol.implicitHeight > 696
        boundsBehavior: Flickable.StopAtBounds

        ScrollBar.vertical: ScrollBar {
            policy: ScrollBar.AsNeeded
        }

        ColumnLayout {
            id: bodyCol
            width: mainFlick.width
            spacing: popupRoot.gridGap

            // Sandbox banner (if triggered)
            Glass.GlassTile {
                visible: popupRoot.sandboxNotice.length > 0
                shape: "pill"
                clickable: true
                customAccentColor: "#FF9F0A"
                useCustomAccent: true
                active: true
                Layout.fillWidth: true
                implicitHeight: 28
                onClicked: popupRoot.sandboxNotice = ""

                Label {
                    anchors.centerIn: parent
                    text: popupRoot.sandboxNotice
                    font.pixelSize: 11
                    font.weight: Font.Medium
                    color: "#ffffff"
                }
            }

            // === View 2: System Services Privacy Drawer ===
            SystemServicesSheet {
                visible: popupRoot.activeView === "services"
                servicesCtrl: popupRoot.servicesCtrl
                micMuted: popupRoot.micMuted
                keepAwakeActive: popupRoot.keepAwakeOn
                glassIntensity: popupRoot.glassIntensity
                tileOpacity: popupRoot.tileOpacity
                tintMode: popupRoot.glassTintMode
                onBackRequested: popupRoot.activeView = "main"
                onMuteMicRequested: {
                    if (popupRoot.audioCtrl) {
                        popupRoot.audioCtrl.toggleMicMute();
                        refreshSoonTimer.restart();
                    }
                }
                onReleaseKeepAwakeRequested: popupRoot.toggleKeepAwake()
                onOpenKcmRequested: function(kcmName) {
                    popupRoot.closeRequested();
                    KCM.KCMLauncher.openSystemSettings(kcmName);
                }
            }

            // === View 3: Sound Output Switcher ===
            AudioOutputsSheet {
                visible: popupRoot.activeView === "audio"
                audioCtrl: popupRoot.audioCtrl
                glassIntensity: popupRoot.glassIntensity
                tileOpacity: popupRoot.tileOpacity
                tintMode: popupRoot.glassTintMode
                onBackRequested: popupRoot.activeView = "main"
                onOpenSoundSettingsRequested: {
                    popupRoot.closeRequested();
                    KCM.KCMLauncher.openSystemSettings("kcm_pulseaudio");
                }
            }

            // === View 1: Main macOS 26 Tahoe Control Center ===
            ColumnLayout {
                visible: popupRoot.activeView === "main"
                Layout.fillWidth: true
                spacing: popupRoot.gridGap

                // Top floating System Services pill (centered, like macOS 26 Tahoe screenshot)
                Item {
                    visible: popupRoot.alwaysShowServicesPill
                        || (popupRoot.servicesCtrl && popupRoot.servicesCtrl.activeCount > 0)
                    Layout.fillWidth: true
                    implicitHeight: servicesPill.implicitHeight

                    Glass.GlassTile {
                        id: servicesPill
                        anchors.horizontalCenter: parent.horizontalCenter
                        shape: "pill"
                        active: popupRoot.servicesCtrl ? popupRoot.servicesCtrl.activeCount > 0 : false
                        intensity: popupRoot.glassIntensity
                        fillOpacity: popupRoot.tileOpacity
                        tintMode: popupRoot.glassTintMode
                        implicitWidth: Math.min(popupRoot.innerWidth, servicesPillRow.implicitWidth + 24)
                        implicitHeight: 28
                        accessibleName: i18n("System Services")
                        onClicked: {
                            if (popupRoot.servicesCtrl) {
                                popupRoot.servicesCtrl.refreshNow();
                            }
                            popupRoot.activeView = "services";
                        }

                        RowLayout {
                            id: servicesPillRow
                            anchors.centerIn: parent
                            spacing: 6

                            Rectangle {
                                visible: popupRoot.servicesCtrl && popupRoot.servicesCtrl.dotCategory !== "none"
                                implicitWidth: 8
                                implicitHeight: 8
                                radius: 4
                                color: popupRoot.servicesCtrl ? popupRoot.servicesCtrl.dotColor : "#0A84FF"
                                border.width: 1
                                border.color: Qt.rgba(1, 1, 1, 0.7)
                            }

                            Kirigami.Icon {
                                visible: !popupRoot.servicesCtrl || popupRoot.servicesCtrl.dotCategory === "none"
                                implicitWidth: 13
                                implicitHeight: 13
                                source: "mark-location-symbolic"
                                isMask: true
                                color: (popupRoot.servicesCtrl && popupRoot.servicesCtrl.activeCount > 0)
                                    ? "#ffffff"
                                    : Glass.GlassTokens.textPrimary
                            }

                            Label {
                                text: popupRoot.servicesCtrl
                                    ? popupRoot.servicesCtrl.pillLabel
                                    : i18n("System Services")
                                font.pixelSize: 12
                                font.weight: Font.DemiBold
                                color: (popupRoot.servicesCtrl && popupRoot.servicesCtrl.activeCount > 0)
                                    ? "#ffffff"
                                    : Glass.GlassTokens.textPrimary
                                elide: Text.ElideRight
                                Layout.maximumWidth: popupRoot.innerWidth - 52
                            }
                        }
                    }
                }

                // Hero Row 1-2: Focus + Wi-Fi (2x1 stacked left) + Now Playing (2x2 right)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: popupRoot.gridGap

                    ColumnLayout {
                        Layout.preferredWidth: popupRoot.showNowPlaying ? popupRoot.pillWidth : popupRoot.innerWidth
                        Layout.fillWidth: !popupRoot.showNowPlaying
                        spacing: popupRoot.gridGap

                        // Hero 1: Focus / Do Not Disturb
                        Glass.GlassTile {
                            shape: "pill"
                            active: popupRoot.dndActive
                            intensity: popupRoot.glassIntensity
                            fillOpacity: popupRoot.tileOpacity
                            tintMode: popupRoot.glassTintMode
                            Layout.fillWidth: true
                            implicitHeight: popupRoot.pillHeight
                            accessibleName: i18n("Focus")
                            onClicked: popupRoot.toggleDnd()
                            onSecondaryClicked: {
                                popupRoot.closeRequested();
                                KCM.KCMLauncher.openSystemSettings("kcm_notifications");
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 12
                                spacing: 10

                                Rectangle {
                                    implicitWidth: 36
                                    implicitHeight: 36
                                    radius: 18
                                    color: popupRoot.dndActive
                                        ? Qt.rgba(1, 1, 1, 0.24)
                                        : (Glass.GlassTokens.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(0, 0, 0, 0.08))

                                    Kirigami.Icon {
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        source: "notifications-disabled-symbolic"
                                        isMask: true
                                        color: popupRoot.dndActive ? "#ffffff" : Glass.GlassTokens.textPrimary
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Label {
                                        Layout.fillWidth: true
                                        text: i18n("Focus")
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                        color: popupRoot.dndActive ? "#ffffff" : Glass.GlassTokens.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: popupRoot.dndActive ? i18n("Do Not Disturb") : i18n("Off")
                                        font.pixelSize: 11
                                        color: popupRoot.dndActive ? Qt.rgba(1, 1, 1, 0.85) : Glass.GlassTokens.textMuted
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }

                        // Hero 2: Wi-Fi
                        Glass.GlassTile {
                            shape: "pill"
                            active: popupRoot.wifiOn
                            enabled: popupRoot.wifiAvailable
                            intensity: popupRoot.glassIntensity
                            fillOpacity: popupRoot.tileOpacity
                            tintMode: popupRoot.glassTintMode
                            Layout.fillWidth: true
                            implicitHeight: popupRoot.pillHeight
                            accessibleName: i18n("Wi-Fi")
                            onClicked: popupRoot.toggleWifi()
                            onSecondaryClicked: {
                                popupRoot.closeRequested();
                                KCM.KCMLauncher.openSystemSettings("kcm_networkmanagement");
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 10
                                anchors.rightMargin: 12
                                spacing: 10

                                Rectangle {
                                    implicitWidth: 36
                                    implicitHeight: 36
                                    radius: 18
                                    color: popupRoot.wifiOn
                                        ? Qt.rgba(1, 1, 1, 0.24)
                                        : (Glass.GlassTokens.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(0, 0, 0, 0.08))

                                    Kirigami.Icon {
                                        anchors.centerIn: parent
                                        width: 18
                                        height: 18
                                        source: popupRoot.wifiOn
                                            ? (nmIcon.connectionIcon || "network-wireless-symbolic")
                                            : "network-wireless-offline-symbolic"
                                        isMask: true
                                        color: popupRoot.wifiOn ? "#ffffff" : Glass.GlassTokens.textPrimary
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 1

                                    Label {
                                        Layout.fillWidth: true
                                        text: i18n("Wi-Fi")
                                        font.pixelSize: 12
                                        font.weight: Font.DemiBold
                                        color: popupRoot.wifiOn ? "#ffffff" : Glass.GlassTokens.textPrimary
                                        elide: Text.ElideRight
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        text: popupRoot.wifiSubtitle
                                        font.pixelSize: 11
                                        color: popupRoot.wifiOn ? Qt.rgba(1, 1, 1, 0.85) : Glass.GlassTokens.textMuted
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    // 2x2 Now Playing Media Card
                    NowPlayingCard {
                        visible: popupRoot.showNowPlaying
                        intensity: popupRoot.glassIntensity
                        fillOpacity: popupRoot.tileOpacity
                        tintMode: popupRoot.glassTintMode
                        Layout.preferredWidth: popupRoot.pillWidth
                        Layout.fillWidth: true
                        implicitHeight: popupRoot.heroCardHeight
                        onActivated: popupRoot.closeRequested()
                    }
                }

                // Row 3: Display Brightness Capsule Slider
                Glass.GlassSlider {
                    visible: popupRoot.showDisplaySlider
                    Layout.fillWidth: true
                    title: !screenBrightness.isBrightnessAvailable
                        ? i18n("Display (Fixed Brightness)")
                        : (popupRoot.displayCount > 1
                            ? (popupRoot.primaryDisplayLabel + "  ⇄ (" + (popupRoot.activeDisplayIndex + 1) + "/" + popupRoot.displayCount + ")")
                            : popupRoot.primaryDisplayLabel)
                    titleClickable: screenBrightness.isBrightnessAvailable && popupRoot.displayCount > 1
                    titleTooltip: i18n("Click to switch display (%1 of %2)", popupRoot.activeDisplayIndex + 1, popupRoot.displayCount)
                    sliderEnabled: screenBrightness.isBrightnessAvailable && popupRoot.primaryDisplayName.length > 0
                    value: popupRoot.displayPercent
                    from: popupRoot.activeDisplayIsInternal ? 5 : 0
                    to: 100
                    stepSize: 1
                    leftIcon: "brightness-low-symbolic"
                    rightIcon: "brightness-high-symbolic"
                    accessoryIcon: "redshift-status-on-symbolic"
                    accessoryActive: popupRoot.nightLightOn
                    accessoryTooltip: i18n("Toggle Night Light")
                    intensity: popupRoot.glassIntensity
                    fillOpacity: popupRoot.tileOpacity
                    tintMode: popupRoot.glassTintMode
                    onTitleClicked: popupRoot.cycleActiveDisplay()
                    onMoved: function(newVal) { popupRoot.setDisplayPercent(newVal, false); }
                    onInteractionFinished: function(finalVal) { popupRoot.setDisplayPercent(finalVal, true); }
                    onAccessoryClicked: {
                        if (popupRoot.audioCtrl) {
                            popupRoot.audioCtrl.toggleNightLight();
                            refreshSoonTimer.restart();
                        }
                    }
                }

                // Row 4: Sound Volume Capsule Slider + Audio Output Picker
                Glass.GlassSlider {
                    visible: popupRoot.showSoundSlider
                    Layout.fillWidth: true
                    title: (popupRoot.audioCtrl && popupRoot.audioCtrl.muted)
                        ? i18n("Sound (Muted)")
                        : (popupRoot.audioCtrl && popupRoot.audioCtrl.defaultSinkLabel.length > 0
                            ? popupRoot.audioCtrl.defaultSinkLabel
                            : i18n("Sound"))
                    sliderEnabled: popupRoot.audioCtrl ? popupRoot.audioCtrl.available : false
                    value: (popupRoot.audioCtrl && !popupRoot.audioCtrl.muted)
                        ? popupRoot.audioCtrl.volume
                        : 0
                    from: 0
                    to: 100
                    stepSize: 1
                    leftIcon: (popupRoot.audioCtrl && popupRoot.audioCtrl.muted)
                        ? "audio-volume-muted-symbolic"
                        : "audio-volume-low-symbolic"
                    rightIcon: "audio-volume-high-symbolic"
                    accessoryIcon: "audio-speakers-symbolic"
                    accessoryActive: popupRoot.activeView === "audio"
                    accessoryTooltip: i18n("Select Sound Output")
                    intensity: popupRoot.glassIntensity
                    fillOpacity: popupRoot.tileOpacity
                    tintMode: popupRoot.glassTintMode
                    onMoved: function(newVal) {
                        if (popupRoot.audioCtrl) {
                            popupRoot.audioCtrl.setVolume(newVal);
                        }
                    }
                    onLeftIconClicked: {
                        if (popupRoot.audioCtrl) {
                            popupRoot.audioCtrl.toggleMute();
                        }
                    }
                    onAccessoryClicked: {
                        if (popupRoot.audioCtrl) {
                            popupRoot.audioCtrl.refresh();
                        }
                        popupRoot.activeView = "audio";
                    }
                }

                // Row 4b: macOS 27 Suite-Wide Liquid Glass Appearance Slider
                Glass.GlassSlider {
                    visible: popupRoot.showGlassSlider
                    Layout.fillWidth: true
                    title: {
                        const lvl = popupRoot.suiteGlassLevel;
                        const tierLabel = lvl < 35 ? i18n("Clear") : (lvl < 75 ? i18n("Balanced") : i18n("Frosted"));
                        const tintNames = [i18n("Auto"), i18n("Clear"), i18n("Dark"), i18n("Light")];
                        const tintLabel = tintNames[Math.max(0, Math.min(3, popupRoot.glassTintMode))];
                        return i18n("Liquid Glass · %1 (%2%) · %3", tierLabel, lvl, tintLabel);
                    }
                    titleClickable: true
                    titleTooltip: i18n("Click to cycle Glass tint across all 4 macOS widgets")
                    sliderEnabled: true
                    value: popupRoot.suiteGlassLevel
                    from: 0
                    to: 100
                    stepSize: 1
                    leftIcon: "view-preview-symbolic"
                    rightIcon: "blur-symbolic"
                    accessoryIcon: "color-management-symbolic"
                    accessoryActive: popupRoot.glassTintMode !== 0
                    accessoryTooltip: i18n("Cycle Tint: Auto / Clear / Dark / Light")
                    intensity: popupRoot.glassIntensity
                    fillOpacity: popupRoot.tileOpacity
                    tintMode: popupRoot.glassTintMode
                    onTitleClicked: {
                        const nextTint = (popupRoot.glassTintMode + 1) % 4;
                        popupRoot.suiteGlassUpdated(popupRoot.suiteGlassLevel, nextTint, true);
                    }
                    onAccessoryClicked: {
                        const nextTint = (popupRoot.glassTintMode + 1) % 4;
                        popupRoot.suiteGlassUpdated(popupRoot.suiteGlassLevel, nextTint, true);
                    }
                    onMoved: function(newVal) {
                        const v = Math.round(newVal);
                        popupRoot.pendingGlassLevel = v;
                        popupRoot.pendingGlassTint = popupRoot.glassTintMode;
                        popupRoot.suiteGlassUpdated(v, -1, false);
                        glassSyncDebounceTimer.restart();
                    }
                    onInteractionFinished: function(finalVal) {
                        glassSyncDebounceTimer.stop();
                        popupRoot.suiteGlassUpdated(Math.round(finalVal), popupRoot.glassTintMode, true);
                    }
                }

                // Rows 5+: Customizable 4-column Tahoe Circle & Pill Grid
                Column {
                    Layout.fillWidth: true
                    spacing: popupRoot.gridGap

                    Repeater {
                        model: popupRoot.packedRows

                        Row {
                            required property var modelData
                            width: popupRoot.innerWidth
                            spacing: popupRoot.gridGap

                            Repeater {
                                model: modelData

                                Item {
                                    id: tileSlot
                                    required property var modelData
                                    readonly property var entry: modelData.entry
                                    readonly property int entryIndex: modelData.index
                                    readonly property bool isPill: entry.size === "pill"

                                    width: isPill ? popupRoot.pillWidth : popupRoot.colWidth
                                    height: isPill ? popupRoot.pillHeight : popupRoot.circleSize

                                    Glass.GlassTile {
                                        id: controlTile
                                        anchors.centerIn: parent
                                        width: tileSlot.isPill ? parent.width : popupRoot.circleSize
                                        height: tileSlot.isPill ? popupRoot.pillHeight : popupRoot.circleSize
                                        shape: tileSlot.isPill ? "pill" : "circle"
                                        active: popupRoot.isEntryActive(tileSlot.entry)
                                        enabled: popupRoot.isEntryEnabled(tileSlot.entry)
                                        intensity: popupRoot.glassIntensity
                                        fillOpacity: popupRoot.tileOpacity
                                        tintMode: popupRoot.glassTintMode
                                        accessibleName: popupRoot.resolveEntryTitle(tileSlot.entry)
                                        onClicked: {
                                            if (!popupRoot.editMode) {
                                                popupRoot.triggerGridEntry(tileSlot.entry);
                                            }
                                        }
                                        onSecondaryClicked: {
                                            if (!popupRoot.editMode) {
                                                popupRoot.openEntrySettings(tileSlot.entry);
                                            }
                                        }

                                        ToolTip.visible: !popupRoot.editMode && hovered && !tileSlot.isPill
                                        ToolTip.text: popupRoot.resolveEntryTitle(tileSlot.entry)
                                            + (popupRoot.resolveEntrySubtitle(tileSlot.entry).length > 0
                                                ? (" · " + popupRoot.resolveEntrySubtitle(tileSlot.entry))
                                                : "")

                                        // Pill 2x1 layout (Icon + Label + Subtitle)
                                        RowLayout {
                                            visible: tileSlot.isPill
                                            anchors.fill: parent
                                            anchors.leftMargin: 10
                                            anchors.rightMargin: 12
                                            spacing: 10

                                            Rectangle {
                                                implicitWidth: 34
                                                implicitHeight: 34
                                                radius: 17
                                                color: controlTile.active
                                                    ? Qt.rgba(1, 1, 1, 0.24)
                                                    : (Glass.GlassTokens.isDark ? Qt.rgba(1, 1, 1, 0.14) : Qt.rgba(0, 0, 0, 0.08))

                                                Kirigami.Icon {
                                                    anchors.centerIn: parent
                                                    width: 17
                                                    height: 17
                                                    source: popupRoot.resolveEntryIcon(tileSlot.entry)
                                                    isMask: popupRoot.resolveEntryIcon(tileSlot.entry).endsWith("-symbolic")
                                                    color: controlTile.active ? "#ffffff" : Glass.GlassTokens.textPrimary
                                                }
                                            }

                                            ColumnLayout {
                                                Layout.fillWidth: true
                                                spacing: 1

                                                Label {
                                                    Layout.fillWidth: true
                                                    text: String(tileSlot.entry.label || "")
                                                    font.pixelSize: 12
                                                    font.weight: Font.DemiBold
                                                    color: controlTile.active ? "#ffffff" : Glass.GlassTokens.textPrimary
                                                    elide: Text.ElideRight
                                                }

                                                Label {
                                                    visible: popupRoot.resolveEntrySubtitle(tileSlot.entry).length > 0
                                                    Layout.fillWidth: true
                                                    text: popupRoot.resolveEntrySubtitle(tileSlot.entry)
                                                    font.pixelSize: 10
                                                    color: controlTile.active ? Qt.rgba(1, 1, 1, 0.85) : Glass.GlassTokens.textMuted
                                                    elide: Text.ElideRight
                                                }
                                            }
                                        }

                                        // Circle 1x1 layout (Centered icon + optional compact status label)
                                        Column {
                                            visible: !tileSlot.isPill
                                            anchors.centerIn: parent
                                            spacing: 2

                                            Kirigami.Icon {
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                width: 22
                                                height: 22
                                                source: popupRoot.resolveEntryIcon(tileSlot.entry)
                                                isMask: popupRoot.resolveEntryIcon(tileSlot.entry).endsWith("-symbolic")
                                                color: controlTile.active ? "#ffffff" : Glass.GlassTokens.textPrimary
                                            }

                                            Label {
                                                visible: tileSlot.entry.id === "battery" && popupRoot.hasBattery && !popupRoot.editMode
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                text: popupRoot.batteryPercent + "%"
                                                font.pixelSize: 10
                                                font.weight: Font.DemiBold
                                                color: controlTile.active ? "#ffffff" : Glass.GlassTokens.textSecondary
                                            }
                                        }

                                        // Inline Edit Controls overlay buttons
                                        Item {
                                            visible: popupRoot.editMode
                                            anchors.fill: parent

                                            // Remove '-' button top-left
                                            Rectangle {
                                                width: 18
                                                height: 18
                                                radius: 9
                                                x: 2
                                                y: 2
                                                color: "#FF453A"
                                                border.width: 1
                                                border.color: Qt.rgba(1, 1, 1, 0.6)

                                                Label {
                                                    anchors.centerIn: parent
                                                    text: "−"
                                                    font.pixelSize: 12
                                                    font.weight: Font.Bold
                                                    color: "#ffffff"
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: popupRoot.removeEntry(tileSlot.entryIndex)
                                                }
                                            }

                                            // Size toggle badge top-right
                                            Rectangle {
                                                width: 26
                                                height: 16
                                                radius: 8
                                                anchors.right: parent.right
                                                anchors.top: parent.top
                                                anchors.margins: 2
                                                color: Qt.rgba(0.05, 0.08, 0.14, 0.72)
                                                border.width: 1
                                                border.color: Qt.rgba(1, 1, 1, 0.35)

                                                Label {
                                                    anchors.centerIn: parent
                                                    text: tileSlot.isPill ? "1×1" : "2×1"
                                                    font.pixelSize: 9
                                                    font.weight: Font.Bold
                                                    color: "#ffffff"
                                                }

                                                MouseArea {
                                                    anchors.fill: parent
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: popupRoot.toggleEntrySize(tileSlot.entryIndex)
                                                }
                                            }

                                            // Reorder '<' and '>' at bottom
                                            Row {
                                                anchors.bottom: parent.bottom
                                                anchors.horizontalCenter: parent.horizontalCenter
                                                anchors.bottomMargin: 2
                                                spacing: 4

                                                Rectangle {
                                                    visible: tileSlot.entryIndex > 0
                                                    width: 18
                                                    height: 16
                                                    radius: 8
                                                    color: Qt.rgba(0.05, 0.08, 0.14, 0.72)
                                                    Label {
                                                        anchors.centerIn: parent
                                                        text: "‹"
                                                        font.pixelSize: 12
                                                        color: "#ffffff"
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: popupRoot.moveEntry(tileSlot.entryIndex, -1)
                                                    }
                                                }

                                                Rectangle {
                                                    visible: tileSlot.entryIndex < popupRoot.gridControls.length - 1
                                                    width: 18
                                                    height: 16
                                                    radius: 8
                                                    color: Qt.rgba(0.05, 0.08, 0.14, 0.72)
                                                    Label {
                                                        anchors.centerIn: parent
                                                        text: "›"
                                                        font.pixelSize: 12
                                                        color: "#ffffff"
                                                    }
                                                    MouseArea {
                                                        anchors.fill: parent
                                                        cursorShape: Qt.PointingHandCursor
                                                        onClicked: popupRoot.moveEntry(tileSlot.entryIndex, 1)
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

                // Inline Edit Controls Drawer
                EditControlsBar {
                    visible: popupRoot.editMode
                    availableAddons: popupRoot.addonControls
                    intensity: popupRoot.glassIntensity
                    fillOpacity: popupRoot.tileOpacity
                    tintMode: popupRoot.glassTintMode
                    onAddBuiltinRequested: function(addon) { popupRoot.addBuiltinEntry(addon); }
                    onAddCustomRequested: function(lbl, ico, cmd, sz) {
                        popupRoot.addCustomEntry(lbl, ico, cmd, sz);
                    }
                    onResetDefaultsRequested: popupRoot.resetDefaultControls()
                }

                // Bottom centered "Edit Controls" pill (matches Tahoe screenshot)
                Item {
                    Layout.fillWidth: true
                    implicitHeight: editBtn.implicitHeight

                    Glass.GlassTile {
                        id: editBtn
                        anchors.horizontalCenter: parent.horizontalCenter
                        shape: "pill"
                        active: popupRoot.editMode
                        intensity: popupRoot.glassIntensity
                        fillOpacity: popupRoot.tileOpacity
                        tintMode: popupRoot.glassTintMode
                        implicitWidth: editLbl.implicitWidth + 28
                        implicitHeight: 28
                        accessibleName: i18n("Edit Controls")
                        onClicked: popupRoot.editMode = !popupRoot.editMode

                        Label {
                            id: editLbl
                            anchors.centerIn: parent
                            text: popupRoot.editMode ? i18n("Done") : i18n("Edit Controls")
                            font.pixelSize: 12
                            font.weight: Font.Medium
                            color: popupRoot.editMode ? "#ffffff" : Glass.GlassTokens.textPrimary
                        }
                    }
                }
            }
        }
    }
}

