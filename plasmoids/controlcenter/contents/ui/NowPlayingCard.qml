import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.mpris as Mpris
import org.kde.taskmanager as TaskManager
import "shared" as Glass

Glass.GlassTile {
    id: cardRoot

    signal activated()

    property alias mprisModel: mpris
    readonly property var player: mpris.currentPlayer
    readonly property bool hasPlayer: player !== null && player !== undefined
    readonly property bool isPlaying: hasPlayer && player.playbackStatus === Mpris.PlaybackStatus.Playing
    readonly property string artSource: (hasPlayer && player.artUrl) ? String(player.artUrl) : ""
    readonly property string playerIcon: (hasPlayer && player.iconName) ? String(player.iconName) : "multimedia-player-symbolic"
    readonly property string playerDesktopEntry: (hasPlayer && player.desktopEntry) ? String(player.desktopEntry).trim() : ""
    readonly property string rawPlayerIdentity: (hasPlayer && player.identity) ? String(player.identity).trim() : ""
    readonly property int playerInstancePid: (hasPlayer && Number(player.instancePid) > 0) ? Math.round(Number(player.instancePid)) : 0
    readonly property int playerKdePid: (hasPlayer && Number(player.kdePid) > 0) ? Math.round(Number(player.kdePid)) : 0
    readonly property string playerDisplayName: formatPlayerDisplayName(rawPlayerIdentity, playerDesktopEntry)
    readonly property bool canActivateApp: hasPlayer
        && (player.canRaise === true
            || playerDesktopEntry.length > 0
            || rawPlayerIdentity.length > 0
            || playerInstancePid > 0
            || playerKdePid > 0)

    readonly property string trackLabel: {
        if (!hasPlayer) {
            return i18n("Not Playing");
        }
        const t = String(player.track || "").trim();
        return t.length > 0 ? t : playerDisplayName;
    }
    readonly property string artistLabel: {
        if (!hasPlayer) {
            return i18n("No active media");
        }
        const a = String(player.artist || "").trim();
        if (a.length > 0) {
            return a;
        }
        const al = String(player.album || "").trim();
        return al.length > 0 ? al : playerDisplayName;
    }

    shape: "card"
    clickable: false
    active: false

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
        const normRawIdentity = rawPlayerIdentity.toLowerCase();
        const normDisplayName = playerDisplayName.toLowerCase();
        const normTrack = String(trackLabel || "").trim().toLowerCase();
        const idTokens = extractIdentityTokens(rawPlayerIdentity, playerDisplayName);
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

    function activatePlayerApp() {
        if (!hasPlayer) {
            return;
        }
        const bestRow = findBestPlayerWindowRow();
        activated();
        if (player.canRaise === true && typeof player.Raise === "function") {
            player.Raise();
        }
        if (bestRow >= 0) {
            windowLookupModel.requestActivate(windowLookupModel.makeModelIndex(bestRow));
        }
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 12
        spacing: 6

        // Top row: artwork + raise-player click area
        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: 36

            RowLayout {
                anchors.fill: parent
                spacing: 8

                Rectangle {
                    implicitWidth: 36
                    implicitHeight: 36
                    radius: 8
                    clip: true
                    scale: topRowMouse.pressed ? 0.96 : 1.0
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.12)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.10)
                    border.width: 1
                    border.color: (topRowMouse.containsMouse || metaMouse.containsMouse)
                        ? Glass.GlassTokens.accentColor
                        : Glass.GlassTokens.specularBottomColor(cardRoot.intensity)

                    Behavior on scale {
                        NumberAnimation { duration: 90 }
                    }

                    Image {
                        id: coverImg
                        anchors.fill: parent
                        source: cardRoot.artSource
                        fillMode: Image.PreserveAspectCrop
                        visible: cardRoot.artSource.length > 0 && status === Image.Ready
                        asynchronous: true
                    }

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 20
                        height: 20
                        visible: !coverImg.visible
                        source: cardRoot.playerIcon
                        isMask: cardRoot.playerIcon.endsWith("-symbolic")
                        color: Glass.GlassTokens.textSecondary
                    }
                }

                Item {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                }

                // Small playing indicator dot / player badge
                Rectangle {
                    visible: cardRoot.isPlaying
                    implicitWidth: 8
                    implicitHeight: 8
                    radius: 4
                    color: "#0A84FF"
                    Layout.alignment: Qt.AlignTop | Qt.AlignRight
                }
            }

            MouseArea {
                id: topRowMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: cardRoot.canActivateApp
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: cardRoot.activatePlayerApp()
            }
        }

        // Middle: track & artist/player (clickable to focus player window)
        Item {
            Layout.fillWidth: true
            Layout.fillHeight: true

            ColumnLayout {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: 1

                Label {
                    Layout.fillWidth: true
                    text: cardRoot.trackLabel
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                    font.underline: metaMouse.containsMouse
                    color: metaMouse.containsMouse
                        ? Glass.GlassTokens.accentColor
                        : Glass.GlassTokens.textPrimary
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }

                Label {
                    Layout.fillWidth: true
                    text: cardRoot.artistLabel
                    font.pixelSize: 11
                    color: metaMouse.containsMouse
                        ? Glass.GlassTokens.textSecondary
                        : Glass.GlassTokens.textMuted
                    elide: Text.ElideRight
                    maximumLineCount: 1
                }
            }

            MouseArea {
                id: metaMouse
                anchors.fill: parent
                hoverEnabled: true
                enabled: cardRoot.canActivateApp
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: cardRoot.activatePlayerApp()
            }
        }

        // Bottom transport controls
        RowLayout {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignHCenter
            spacing: 8

            Item {
                implicitWidth: 32
                implicitHeight: 28
                enabled: cardRoot.hasPlayer && cardRoot.player.canGoPrevious === true
                opacity: enabled ? 1.0 : 0.35

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: prevHover.hovered ? Glass.GlassTokens.pillHoverFill(cardRoot.intensity) : "transparent"
                }

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: "media-skip-backward-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                HoverHandler { id: prevHover }
                MouseArea {
                    anchors.fill: parent
                    enabled: parent.enabled
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (cardRoot.hasPlayer) {
                            cardRoot.player.Previous();
                        }
                    }
                }
            }

            Item {
                implicitWidth: 36
                implicitHeight: 28
                enabled: cardRoot.hasPlayer && (cardRoot.isPlaying ? cardRoot.player.canPause === true : cardRoot.player.canPlay === true)
                opacity: enabled ? 1.0 : 0.35

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: playHover.hovered ? Glass.GlassTokens.pillHoverFill(cardRoot.intensity) : "transparent"
                }

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 19
                    height: 19
                    source: cardRoot.isPlaying ? "media-playback-pause-symbolic" : "media-playback-start-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                HoverHandler { id: playHover }
                MouseArea {
                    anchors.fill: parent
                    enabled: parent.enabled
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (cardRoot.hasPlayer) {
                            cardRoot.player.PlayPause();
                        }
                    }
                }
            }

            Item {
                implicitWidth: 32
                implicitHeight: 28
                enabled: cardRoot.hasPlayer && cardRoot.player.canGoNext === true
                opacity: enabled ? 1.0 : 0.35

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: nextHover.hovered ? Glass.GlassTokens.pillHoverFill(cardRoot.intensity) : "transparent"
                }

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    source: "media-skip-forward-symbolic"
                    isMask: true
                    color: Glass.GlassTokens.textPrimary
                }

                HoverHandler { id: nextHover }
                MouseArea {
                    anchors.fill: parent
                    enabled: parent.enabled
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (cardRoot.hasPlayer) {
                            cardRoot.player.Next();
                        }
                    }
                }
            }
        }
    }
}

