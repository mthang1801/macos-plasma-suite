import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import org.kde.plasma.private.mpris as Mpris
import "shared" as Glass

Glass.GlassTile {
    id: cardRoot

    property alias mprisModel: mpris
    readonly property var player: mpris.currentPlayer
    readonly property bool hasPlayer: player !== null && player !== undefined
    readonly property bool isPlaying: hasPlayer && player.playbackStatus === Mpris.PlaybackStatus.Playing
    readonly property string artSource: (hasPlayer && player.artUrl) ? String(player.artUrl) : ""
    readonly property string playerIcon: (hasPlayer && player.iconName) ? String(player.iconName) : "multimedia-player-symbolic"
    readonly property string trackLabel: {
        if (!hasPlayer) {
            return i18n("Not Playing");
        }
        const t = String(player.track || "").trim();
        return t.length > 0 ? t : String(player.identity || i18n("Media Player"));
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
        return al.length > 0 ? al : String(player.identity || "");
    }

    shape: "card"
    clickable: false
    active: false

    Mpris.Mpris2Model {
        id: mpris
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
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.12)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.10)
                    border.width: 1
                    border.color: Glass.GlassTokens.specularBottomColor(cardRoot.intensity)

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
                anchors.fill: parent
                enabled: cardRoot.hasPlayer && cardRoot.player.canRaise === true
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: {
                    if (cardRoot.hasPlayer && cardRoot.player.canRaise) {
                        cardRoot.player.Raise();
                    }
                }
            }
        }

        // Middle: track & artist/player
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 1

            Label {
                Layout.fillWidth: true
                text: cardRoot.trackLabel
                font.pixelSize: 12
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
                elide: Text.ElideRight
                maximumLineCount: 1
            }

            Label {
                Layout.fillWidth: true
                text: cardRoot.artistLabel
                font.pixelSize: 11
                color: Glass.GlassTokens.textMuted
                elide: Text.ElideRight
                maximumLineCount: 1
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

