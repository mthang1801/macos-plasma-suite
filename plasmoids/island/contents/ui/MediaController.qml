import QtQuick
import org.kde.plasma.private.mpris as Mpris
import org.kde.plasma.plasma5support as Plasma5Support
import org.kde.taskmanager as TaskManager
import "shared/CommandSlots.js" as CommandSlots

Item {
    id: mediaCtrl

    visible: false

    property bool showPausedMedia: true
    property bool popupOpen: false
    property bool seeking: false
    property real displayPositionUs: 0
    property int tickCounter: 0

    property string trackUrl: ""
    property string trackHost: ""
    property string lastUrlProbeKey: ""
    property int urlReqSeq: 0
    property int latestUrlSeq: 0
    property var pendingUrlCmds: new Map()
    property var pendingRaiseFallback: null

    signal playerActivated()
    signal runCommandRequested(string cmd)

    // System Output Volume state (via PipeWire wpctl)
    property bool volumeAvailable: false
    property int volumePercent: 50
    property bool volumeMuted: false
    property int pendingVolume: -1
    property int volumeReqSeq: 0
    property int latestVolSeq: 0
    property var pendingVolCmds: new Map()

    readonly property string volumeIcon: {
        if (volumeMuted || volumePercent <= 0) {
            return "audio-volume-muted-symbolic";
        }
        if (volumePercent < 34) {
            return "audio-volume-low-symbolic";
        }
        if (volumePercent < 70) {
            return "audio-volume-medium-symbolic";
        }
        return "audio-volume-high-symbolic";
    }

    readonly property var player: mpris.currentPlayer
    readonly property bool hasPlayer: player !== null && player !== undefined
    readonly property bool isPlaying: hasPlayer && player.playbackStatus === Mpris.PlaybackStatus.Playing
    readonly property bool isPaused: hasPlayer && player.playbackStatus === Mpris.PlaybackStatus.Paused
    readonly property bool showInIsland: hasPlayer && (isPlaying || (showPausedMedia && isPaused))

    readonly property string trackTitle: {
        if (!hasPlayer) {
            return i18n("Not Playing");
        }
        const t = String(player.track || "").trim();
        return t.length > 0 ? t : playerDisplayName;
    }

    readonly property string playerIdentity: {
        if (!hasPlayer) {
            return i18n("Media Player");
        }
        const ident = String(player.identity || "").trim();
        return ident.length > 0 ? ident : i18n("Media Player");
    }

    readonly property string playerDesktopEntry: (hasPlayer && player.desktopEntry)
        ? String(player.desktopEntry).trim()
        : ""
    readonly property int playerInstancePid: (hasPlayer && Number(player.instancePid) > 0)
        ? Math.round(Number(player.instancePid))
        : 0
    readonly property int playerKdePid: (hasPlayer && Number(player.kdePid) > 0)
        ? Math.round(Number(player.kdePid))
        : 0
    readonly property string playerDisplayName: formatPlayerDisplayName(playerIdentity, playerDesktopEntry)
    readonly property bool hasWebTrackUrl: /^https?:\/\//i.test(trackUrl)
    readonly property bool canActivateApp: hasPlayer
        && (canRaise
            || playerDesktopEntry.length > 0
            || playerIdentity.length > 0
            || playerInstancePid > 0
            || playerKdePid > 0
            || hasWebTrackUrl)

    readonly property string artistSubtitle: {
        if (!hasPlayer) {
            return i18n("Start playback in any player");
        }
        const a = String(player.artist || "").trim();
        const al = String(player.album || "").trim();
        if (a.length > 0 && al.length > 0) {
            return a + " — " + al;
        }
        if (a.length > 0) {
            return a;
        }
        if (al.length > 0) {
            return al;
        }
        return playerDisplayName;
    }

    readonly property string artSource: (hasPlayer && player.artUrl) ? String(player.artUrl) : ""
    readonly property string playerIcon: {
        if (!hasPlayer) {
            return "multimedia-player-symbolic";
        }
        const ic = String(player.iconName || "").trim();
        return ic.length > 0 ? ic : "multimedia-player-symbolic";
    }

    readonly property bool canPlay: hasPlayer && player.canPlay === true
    readonly property bool canPause: hasPlayer && player.canPause === true
    readonly property bool canGoNext: hasPlayer && player.canGoNext === true
    readonly property bool canGoPrevious: hasPlayer && player.canGoPrevious === true
    readonly property bool canSeek: hasPlayer && player.canSeek === true
    readonly property bool canRaise: hasPlayer && player.canRaise === true
    readonly property int playerCount: mpris ? mpris.rowCount() : 0
    readonly property int currentPlayerIndex: mpris ? Number(mpris.currentIndex || 0) : 0

    readonly property double lengthUs: (hasPlayer && Number(player.length) > 0) ? Number(player.length) : 0
    readonly property real progressRatio: lengthUs > 0
        ? Math.max(0.0, Math.min(1.0, displayPositionUs / lengthUs))
        : 0.0
    readonly property string formattedPosition: formatMicroseconds(displayPositionUs)
    readonly property string formattedLength: formatMicroseconds(lengthUs)

    readonly property string urlProbePath: decodeURIComponent(
        Qt.resolvedUrl("../code/mpris_url_probe.py").toString().replace(/^file:\/\//, "")
    )

    Mpris.Mpris2Model {
        id: mpris
    }

    TaskManager.TasksModel {
        id: windowLookupModel
        sortMode: TaskManager.TasksModel.SortDisabled
        groupMode: TaskManager.TasksModel.GroupDisabled
        separateLaunchers: false
        filterByActivity: false
        filterByVirtualDesktop: false
        filterByScreen: false
    }

    function shellQuote(raw) {
        return "'" + String(raw || "").replace(/'/g, "'\\''") + "'";
    }

    function cleanRdnsSegment(token) {
        const s = String(token || "").trim();
        if (s.indexOf(".") === -1 || s.indexOf("://") !== -1 || s.indexOf("/") !== -1) {
            return s;
        }
        const parts = s.split(".").filter(function(p) { return p.length > 0; });
        if (parts.length < 2) {
            return s;
        }
        let idx = parts.length - 1;
        const tail = parts[idx].toLowerCase();
        if (idx > 1 && (tail === "client" || tail === "desktop" || tail === "app")) {
            idx -= 1;
        }
        const chosen = parts[idx].replace(/[-_]+/g, " ").trim();
        if (chosen.length === 0) {
            return s;
        }
        return chosen.replace(/\b([a-z])/g, function(_, ch) { return ch.toUpperCase(); });
    }

    function formatPlayerDisplayName(rawIdentity, rawDesktopEntry) {
        const cleanedRaw = String(rawIdentity || "").trim();
        const fallback = cleanRdnsSegment(rawDesktopEntry);
        const base = cleanedRaw.length > 0 ? cleanedRaw : fallback;
        if (base.length === 0) {
            return i18n("Media Player");
        }
        const words = base.split(/\s+/).map(cleanRdnsSegment);
        const deduped = [];
        for (let i = 0; i < words.length; ++i) {
            const w = words[i].trim();
            if (w.length === 0) {
                continue;
            }
            if (deduped.length > 0 && deduped[deduped.length - 1].toLowerCase() === w.toLowerCase()) {
                continue;
            }
            deduped.push(w);
        }
        return deduped.length > 0 ? deduped.join(" ") : base;
    }

    function normalizeAppId(raw) {
        let s = String(raw || "").trim().toLowerCase();
        if (s.length === 0) {
            return "";
        }
        if (s.indexOf("applications:") === 0) {
            s = s.slice("applications:".length);
        }
        const slashIdx = s.lastIndexOf("/");
        if (slashIdx >= 0) {
            s = s.slice(slashIdx + 1);
        }
        if (s.endsWith(".desktop")) {
            s = s.slice(0, -".desktop".length);
        }
        return s;
    }

    function appIdsMatch(candidate, target) {
        if (!candidate || !target) {
            return false;
        }
        return candidate === target
            || target.endsWith("." + candidate)
            || candidate.endsWith("." + target);
    }

    function extractIdentityTokens(rawIdentity, displayName) {
        const stopWords = {
            "mozilla": true, "media": true, "player": true,
            "desktop": true, "client": true, "org": true,
            "com": true, "net": true, "app": true,
            "gnu": true, "linux": true
        };
        const combined = (String(rawIdentity || "") + " " + String(displayName || "")).toLowerCase();
        const parts = combined.split(/[^a-z0-9]+/);
        const tokens = [];
        const seen = {};
        for (let i = 0; i < parts.length; ++i) {
            const tok = parts[i];
            if (tok.length >= 3 && !stopWords[tok] && !seen[tok]) {
                seen[tok] = true;
                tokens.push(tok);
            }
        }
        return tokens;
    }

    function findBestPlayerWindowRow() {
        if (!hasPlayer || !windowLookupModel || windowLookupModel.count <= 0) {
            return -1;
        }
        const normDesktop = normalizeAppId(playerDesktopEntry);
        const normIcon = normalizeAppId(playerIcon);
        const normRawIdentity = String(playerIdentity || "").trim().toLowerCase();
        const normDisplayName = String(playerDisplayName || "").trim().toLowerCase();
        const normTrack = String(trackTitle || "").trim().toLowerCase();
        const idTokens = extractIdentityTokens(playerIdentity, playerDisplayName);
        const iconValid = normIcon.length > 0
            && !normIcon.endsWith("-symbolic")
            && normIcon !== "multimedia-player";

        let bestRow = -1;
        let bestScore = 0;
        let bestTime = -1;

        for (let r = 0; r < windowLookupModel.count; ++r) {
            const idx = windowLookupModel.makeModelIndex(r);
            if (windowLookupModel.data(idx, TaskManager.AbstractTasksModel.IsWindow) !== true) {
                continue;
            }

            const rowPid = Number(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppPid) || 0);
            const rowAppId = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppId));
            const rowLauncher = normalizeAppId(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.LauncherUrlWithoutIcon));
            const rowAppName = String(windowLookupModel.data(idx, TaskManager.AbstractTasksModel.AppName) || "").trim().toLowerCase();
            const rowTitle = String(windowLookupModel.data(idx, Qt.DisplayRole) || "").trim().toLowerCase();

            let score = 0;
            if (rowPid > 0 && ((playerKdePid > 0 && rowPid === playerKdePid) || (playerInstancePid > 0 && rowPid === playerInstancePid))) {
                score += 120;
            }
            if (normDesktop.length > 0 && (appIdsMatch(rowAppId, normDesktop) || appIdsMatch(rowLauncher, normDesktop))) {
                score += 60;
            }
            if (iconValid && (appIdsMatch(rowAppId, normIcon) || appIdsMatch(rowLauncher, normIcon))) {
                score += 30;
            }

            let nameMatches = false;
            if (rowAppName.length > 0 && normDisplayName.length > 0
                    && (rowAppName.indexOf(normDisplayName) !== -1 || normDisplayName.indexOf(rowAppName) !== -1)) {
                nameMatches = true;
            } else {
                for (let t = 0; t < idTokens.length; ++t) {
                    const tok = idTokens[t];
                    if (appIdsMatch(rowAppId, tok)
                            || appIdsMatch(rowLauncher, tok)
                            || (rowAppName.length > 0 && rowAppName.indexOf(tok) !== -1)) {
                        nameMatches = true;
                        break;
                    }
                }
            }
            if (nameMatches) {
                score += 25;
            }

            if (normTrack.length >= 4
                    && normTrack !== normRawIdentity
                    && normTrack !== normDisplayName
                    && rowTitle.length > 0) {
                if (rowTitle.indexOf(normTrack) !== -1) {
                    score += 90;
                } else if (normTrack.length >= 16 && rowTitle.indexOf(normTrack.slice(0, 24)) !== -1) {
                    score += 65;
                }
            }

            if (score <= 0) {
                continue;
            }

            const ts = windowLookupModel.data(idx, TaskManager.AbstractTasksModel.LastActivated);
            const lastActivated = (ts instanceof Date) ? ts.getTime() : Number(ts || 0);
            if (score > bestScore || (score === bestScore && lastActivated > bestTime)) {
                bestScore = score;
                bestTime = lastActivated;
                bestRow = r;
            }
        }
        return bestRow;
    }

    function launchFallbackDesktopEntry(desktopEntry) {
        let cleaned = String(desktopEntry || "").trim();
        if (cleaned.endsWith(".desktop")) {
            cleaned = cleaned.slice(0, -".desktop".length);
        }
        const safe = cleaned.replace(/[^A-Za-z0-9._-]/g, "");
        if (safe.length === 0) {
            return;
        }
        const cmd = "sh -c 'if command -v gtk-launch >/dev/null 2>&1; then gtk-launch "
            + shellQuote(safe)
            + " >/dev/null 2>&1 & elif command -v kioclient >/dev/null 2>&1; then kioclient exec "
            + shellQuote("applications:" + safe + ".desktop")
            + " >/dev/null 2>&1 & fi'";
        runCommandRequested(cmd);
    }

    Timer {
        id: pendingRaiseRetryTimer
        interval: 350
        repeat: false
        onTriggered: {
            const fb = mediaCtrl.pendingRaiseFallback;
            mediaCtrl.pendingRaiseFallback = null;
            const row = mediaCtrl.findBestPlayerWindowRow();
            if (row >= 0) {
                windowLookupModel.requestActivate(windowLookupModel.makeModelIndex(row));
                return;
            }
            if (fb && fb.trackUrl && /^https?:\/\//i.test(fb.trackUrl)) {
                Qt.openUrlExternally(fb.trackUrl);
            } else if (fb && fb.desktopEntry) {
                mediaCtrl.launchFallbackDesktopEntry(fb.desktopEntry);
            }
        }
    }

    Plasma5Support.DataSource {
        id: urlProbeEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const seq = mediaCtrl.pendingUrlCmds.get(sourceName);
            if (seq !== undefined) {
                mediaCtrl.pendingUrlCmds.delete(sourceName);
            }
            disconnectSource(sourceName);
            if (seq === undefined || seq < mediaCtrl.latestUrlSeq) {
                return;
            }
            const stdoutStr = String(data.stdout || "").trim();
            if (stdoutStr.length === 0) {
                mediaCtrl.trackUrl = "";
                mediaCtrl.trackHost = "";
                return;
            }
            try {
                const parsed = JSON.parse(stdoutStr);
                mediaCtrl.trackUrl = String(parsed.url || "").trim();
                mediaCtrl.trackHost = String(parsed.host || "").trim();
            } catch (e) {
                mediaCtrl.trackUrl = "";
                mediaCtrl.trackHost = "";
            }
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function currentUrlProbeKey() {
        return [
            playerDesktopEntry,
            playerIdentity,
            String(playerInstancePid),
            String(playerKdePid),
            trackTitle
        ].join("\x1f");
    }

    function refreshTrackUrl(force) {
        if (!hasPlayer || urlProbePath.length === 0) {
            latestUrlSeq += 1;
            lastUrlProbeKey = "";
            trackUrl = "";
            trackHost = "";
            return;
        }
        const key = currentUrlProbeKey();
        if (!force && key.length > 0 && key === lastUrlProbeKey) {
            return;
        }
        lastUrlProbeKey = key;
        const seq = ++urlReqSeq;
        latestUrlSeq = seq;
        const base = "python3 "
            + shellQuote(urlProbePath) + " "
            + shellQuote(playerDesktopEntry) + " "
            + shellQuote(playerIdentity) + " "
            + String(playerInstancePid) + " "
            + String(playerKdePid) + " "
            + shellQuote(trackTitle);
        const cmd = CommandSlots.acquire(base, "islandUrl");
        pendingUrlCmds.set(cmd, seq);
        urlProbeEngine.connectSource(cmd);
    }

    function formatMicroseconds(us) {
        const totalSec = Math.max(0, Math.floor(Number(us || 0) / 1000000));
        const hours = Math.floor(totalSec / 3600);
        const mins = Math.floor((totalSec % 3600) / 60);
        const secs = totalSec % 60;
        const mm = hours > 0 ? ("0" + mins).slice(-2) : String(mins);
        const ss = ("0" + secs).slice(-2);
        return hours > 0 ? (hours + ":" + mm + ":" + ss) : (mm + ":" + ss);
    }

    function syncPositionFromPlayer(forceDbusRefresh) {
        if (!hasPlayer) {
            displayPositionUs = 0;
            return;
        }
        if (forceDbusRefresh && player && typeof player.updatePosition === "function") {
            player.updatePosition();
        }
        if (!seeking) {
            const pos = Number(player.position || 0);
            displayPositionUs = Math.max(0, lengthUs > 0 ? Math.min(lengthUs, pos) : pos);
        }
    }

    function playPause() {
        if (!hasPlayer) {
            return;
        }
        if (typeof player.PlayPause === "function") {
            player.PlayPause();
        }
    }

    function next() {
        if (hasPlayer && canGoNext && typeof player.Next === "function") {
            player.Next();
        }
    }

    function previous() {
        if (hasPlayer && canGoPrevious && typeof player.Previous === "function") {
            player.Previous();
        }
    }

    function activatePlayerApp() {
        if (!hasPlayer) {
            return false;
        }
        pendingRaiseRetryTimer.stop();
        pendingRaiseFallback = null;
        const bestRow = findBestPlayerWindowRow();

        // Release Island overlay & keyboard focus first so target app rises cleanly
        playerActivated();

        if (canRaise && typeof player.Raise === "function") {
            player.Raise();
        }

        if (bestRow >= 0) {
            windowLookupModel.requestActivate(windowLookupModel.makeModelIndex(bestRow));
            return true;
        }

        if (canRaise) {
            pendingRaiseFallback = {
                desktopEntry: playerDesktopEntry,
                trackUrl: hasWebTrackUrl ? trackUrl : ""
            };
            pendingRaiseRetryTimer.restart();
            return true;
        }

        if (hasWebTrackUrl) {
            Qt.openUrlExternally(trackUrl);
            return true;
        }

        if (playerDesktopEntry.length > 0) {
            launchFallbackDesktopEntry(playerDesktopEntry);
            return true;
        }
        return false;
    }

    function raisePlayer() {
        return activatePlayerApp();
    }

    function openTrackUrl() {
        if (!hasWebTrackUrl) {
            return false;
        }
        playerActivated();
        Qt.openUrlExternally(trackUrl);
        return true;
    }

    function seekToRatio(ratio) {
        if (!hasPlayer || !canSeek || lengthUs <= 0) {
            return;
        }
        const clamped = Math.max(0.0, Math.min(1.0, Number(ratio || 0)));
        const targetUs = Math.round(clamped * lengthUs);
        displayPositionUs = targetUs;
        player.position = targetUs;
    }

    function cyclePlayer(delta) {
        if (!mpris || playerCount <= 1) {
            return;
        }
        const nextIdx = (currentPlayerIndex + delta + playerCount) % playerCount;
        mpris.currentIndex = nextIdx;
        Qt.callLater(function() {
            syncPositionFromPlayer(true);
            if (popupOpen) {
                refreshTrackUrl();
            }
        });
    }

    Connections {
        target: mediaCtrl.player
        ignoreUnknownSignals: true

        function onPositionChanged() {
            if (!mediaCtrl.seeking && mediaCtrl.player) {
                const pos = Number(mediaCtrl.player.position || 0);
                mediaCtrl.displayPositionUs = Math.max(0, mediaCtrl.lengthUs > 0 ? Math.min(mediaCtrl.lengthUs, pos) : pos);
            }
        }
        function onTrackChanged() {
            mediaCtrl.lastUrlProbeKey = "";
            mediaCtrl.syncPositionFromPlayer(true);
            if (mediaCtrl.popupOpen) {
                mediaCtrl.refreshTrackUrl(true);
            }
        }
        function onPlaybackStatusChanged() {
            mediaCtrl.syncPositionFromPlayer(true);
        }
    }

    onPlayerChanged: {
        lastUrlProbeKey = "";
        trackUrl = "";
        trackHost = "";
        syncPositionFromPlayer(true);
        if (!hasPlayer) {
            latestUrlSeq += 1;
        } else if (popupOpen) {
            refreshTrackUrl(true);
        }
    }

    onPopupOpenChanged: {
        if (popupOpen) {
            tickCounter = 0;
            syncPositionFromPlayer(true);
            refreshVolume();
            refreshTrackUrl(false);
        }
    }

    Plasma5Support.DataSource {
        id: volumeEngine
        engine: "executable"
        connectedSources: []

        onNewData: function(sourceName, data) {
            const meta = mediaCtrl.pendingVolCmds.get(sourceName);
            if (meta) {
                mediaCtrl.pendingVolCmds.delete(sourceName);
            }
            disconnectSource(sourceName);
            if (!meta || meta.seq < mediaCtrl.latestVolSeq) {
                return;
            }
            const stdoutStr = String(data.stdout || "").trim();
            if (stdoutStr.length === 0) {
                return;
            }
            const m = stdoutStr.match(/Volume:\s*([0-9]+(?:\.[0-9]+)?)/);
            if (!m) {
                return;
            }
            const pct = Math.max(0, Math.min(100, Math.round(parseFloat(m[1]) * 100)));
            mediaCtrl.volumeAvailable = true;
            mediaCtrl.volumePercent = pct;
            mediaCtrl.volumeMuted = stdoutStr.indexOf("[MUTED]") !== -1;
        }

        onSourceRemoved: function(sourceName) {
            CommandSlots.release(sourceName);
        }
    }

    function runVolumeCmd(shellCmd) {
        const seq = ++volumeReqSeq;
        latestVolSeq = seq;
        const tagged = CommandSlots.acquire(shellCmd, "islandVol");
        pendingVolCmds.set(tagged, { seq: seq });
        volumeEngine.connectSource(tagged);
    }

    function refreshVolume() {
        runVolumeCmd("wpctl get-volume @DEFAULT_AUDIO_SINK@");
    }

    Timer {
        id: volumeThrottleTimer
        interval: 55
        repeat: false
        onTriggered: {
            if (mediaCtrl.pendingVolume >= 0) {
                const target = mediaCtrl.pendingVolume;
                mediaCtrl.pendingVolume = -1;
                mediaCtrl.runVolumeCmd("wpctl set-volume @DEFAULT_AUDIO_SINK@ " + target + "% && wpctl get-volume @DEFAULT_AUDIO_SINK@");
            }
        }
    }

    function setVolume(pct) {
        const clamped = Math.max(0, Math.min(100, Math.round(Number(pct || 0))));
        volumeAvailable = true;
        volumePercent = clamped;
        if (clamped > 0 && volumeMuted) {
            volumeMuted = false;
        }
        pendingVolume = clamped;
        if (!volumeThrottleTimer.running) {
            volumeThrottleTimer.restart();
        }
    }

    function adjustVolume(delta) {
        setVolume((volumeMuted && delta > 0 ? 0 : volumePercent) + Number(delta || 0));
    }

    function toggleMute() {
        volumeAvailable = true;
        volumeMuted = !volumeMuted;
        runVolumeCmd("wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle && wpctl get-volume @DEFAULT_AUDIO_SINK@");
    }

    Timer {
        id: volumePollTimer
        interval: 4000
        repeat: true
        running: mediaCtrl.popupOpen
        onTriggered: mediaCtrl.refreshVolume()
    }

    Component.onCompleted: refreshVolume()

    Timer {
        id: positionTickTimer
        interval: 1000
        repeat: true
        running: mediaCtrl.popupOpen && mediaCtrl.hasPlayer && mediaCtrl.isPlaying && !mediaCtrl.seeking && mediaCtrl.lengthUs > 0
        onTriggered: {
            mediaCtrl.tickCounter += 1;
            const rate = Math.max(0.5, Number((mediaCtrl.player ? mediaCtrl.player.rate : 1.0) || 1.0));
            const nextPos = mediaCtrl.displayPositionUs + (1000000 * rate);
            mediaCtrl.displayPositionUs = Math.min(mediaCtrl.lengthUs, nextPos);
            if (mediaCtrl.tickCounter % 5 === 0) {
                mediaCtrl.syncPositionFromPlayer(true);
            }
        }
    }
}

