import QtQuick
import org.kde.plasma.private.mpris as Mpris

Item {
    id: mediaCtrl

    visible: false

    property bool showPausedMedia: true
    property bool popupOpen: false
    property bool seeking: false
    property real displayPositionUs: 0
    property int tickCounter: 0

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
        return t.length > 0 ? t : playerIdentity;
    }

    readonly property string playerIdentity: {
        if (!hasPlayer) {
            return i18n("Media Player");
        }
        const ident = String(player.identity || "").trim();
        return ident.length > 0 ? ident : i18n("Media Player");
    }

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
        return playerIdentity;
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

    Mpris.Mpris2Model {
        id: mpris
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
        if (forceDbusRefresh && typeof player.updatePosition === "function") {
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

    function raisePlayer() {
        if (hasPlayer && canRaise && typeof player.Raise === "function") {
            player.Raise();
        }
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
        Qt.callLater(function() { syncPositionFromPlayer(true); });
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
            mediaCtrl.syncPositionFromPlayer(true);
        }
        function onPlaybackStatusChanged() {
            mediaCtrl.syncPositionFromPlayer(true);
        }
    }

    onPlayerChanged: syncPositionFromPlayer(true)

    onPopupOpenChanged: {
        if (popupOpen) {
            tickCounter = 0;
            syncPositionFromPlayer(true);
        }
    }

    Timer {
        id: positionTickTimer
        interval: 1000
        repeat: true
        running: mediaCtrl.popupOpen && mediaCtrl.hasPlayer && mediaCtrl.isPlaying && !mediaCtrl.seeking && mediaCtrl.lengthUs > 0
        onTriggered: {
            mediaCtrl.tickCounter += 1;
            const rate = Math.max(0.5, Number(mediaCtrl.player.rate || 1.0));
            const nextPos = mediaCtrl.displayPositionUs + (1000000 * rate);
            mediaCtrl.displayPositionUs = Math.min(mediaCtrl.lengthUs, nextPos);
            if (mediaCtrl.tickCounter % 5 === 0) {
                mediaCtrl.syncPositionFromPlayer(true);
            }
        }
    }
}

