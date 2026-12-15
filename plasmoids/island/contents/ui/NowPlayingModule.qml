import QtQuick
import QtQuick.Layouts
import QtQuick.Controls
import org.kde.kirigami as Kirigami
import "shared" as Glass

ColumnLayout {
    id: mediaView

    required property var mediaCtrl
    property int glassIntensity: 1
    property int tintMode: 0

    spacing: 10

    component InlineVolumeBar: Rectangle {
        id: volRoot
        required property var ctrl
        property int intensity: 1

        readonly property real fillRatio: {
            if (!ctrl) return 0.5;
            if (ctrl.volumeMuted) return 0.0;
            return Math.max(0.0, Math.min(1.0, Number(ctrl.volumePercent || 0) / 100.0));
        }

        implicitHeight: 28
        radius: 14
        color: Glass.GlassTokens.isDark
            ? Qt.rgba(1.0, 1.0, 1.0, 0.07)
            : Qt.rgba(0.05, 0.08, 0.14, 0.06)
        border.width: 1
        border.color: Glass.GlassTokens.outerBorderColor(volRoot.intensity)

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 10
            spacing: 8

            Item {
                implicitWidth: 20
                implicitHeight: 20
                Layout.alignment: Qt.AlignVCenter

                Kirigami.Icon {
                    anchors.centerIn: parent
                    width: 14
                    height: 14
                    source: volRoot.ctrl ? volRoot.ctrl.volumeIcon : "audio-volume-medium-symbolic"
                    isMask: true
                    color: (volRoot.ctrl && volRoot.ctrl.volumeMuted)
                        ? Glass.GlassTokens.textMuted
                        : Glass.GlassTokens.textPrimary
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (volRoot.ctrl) {
                            volRoot.ctrl.toggleMute();
                        }
                    }
                }
            }

            Item {
                id: volTrack
                Layout.fillWidth: true
                implicitHeight: 18
                Layout.alignment: Qt.AlignVCenter

                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: volMouse.containsMouse || volMouse.pressed ? 6 : 4
                    radius: height / 2
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.14)

                    Behavior on height {
                        NumberAnimation { duration: 100 }
                    }

                    Rectangle {
                        anchors.left: parent.left
                        anchors.top: parent.top
                        anchors.bottom: parent.bottom
                        width: Math.max(0, Math.min(parent.width, parent.width * volRoot.fillRatio))
                        radius: height / 2
                        color: (volRoot.ctrl && volRoot.ctrl.volumeMuted)
                            ? Glass.GlassTokens.textMuted
                            : Glass.GlassTokens.accentColor
                    }
                }

                Rectangle {
                    visible: volMouse.containsMouse || volMouse.pressed
                    width: 12
                    height: 12
                    radius: 6
                    y: (parent.height - height) / 2
                    x: Math.max(0, Math.min(parent.width - width, (parent.width * volRoot.fillRatio) - (width / 2)))
                    color: "#FFFFFF"
                    border.width: 1
                    border.color: Qt.rgba(0, 0, 0, 0.25)
                }

                MouseArea {
                    id: volMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor

                    function applyX(px) {
                        if (!volRoot.ctrl || volTrack.width <= 0) {
                            return;
                        }
                        const ratio = Math.max(0.0, Math.min(1.0, px / volTrack.width));
                        volRoot.ctrl.setVolume(Math.round(ratio * 100));
                    }

                    onPressed: function(mouse) { applyX(mouse.x); }
                    onPositionChanged: function(mouse) {
                        if (pressed) {
                            applyX(mouse.x);
                        }
                    }
                    onWheel: function(wheel) {
                        if (volRoot.ctrl) {
                            volRoot.ctrl.adjustVolume(wheel.angleDelta.y > 0 ? 5 : -5);
                        }
                        wheel.accepted = true;
                    }
                }
            }

            Label {
                Layout.preferredWidth: 36
                Layout.minimumWidth: 32
                horizontalAlignment: Text.AlignRight
                text: {
                    if (!volRoot.ctrl) return "50%";
                    if (volRoot.ctrl.volumeMuted) return i18n("Muted");
                    return volRoot.ctrl.volumePercent + "%";
                }
                font.pixelSize: 10
                font.weight: Font.DemiBold
                color: (volRoot.ctrl && volRoot.ctrl.volumeMuted)
                    ? Glass.GlassTokens.textMuted
                    : Glass.GlassTokens.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }
        }
    }

    // Empty state when no player is registered on MPRIS2
    Glass.GlassTile {
        visible: !mediaCtrl || !mediaCtrl.hasPlayer
        Layout.fillWidth: true
        implicitHeight: 112
        shape: "card"
        clickable: false
        intensity: mediaView.glassIntensity
        tintMode: mediaView.tintMode

        ColumnLayout {
            anchors.centerIn: parent
            spacing: 6

            Kirigami.Icon {
                implicitWidth: 28
                implicitHeight: 28
                source: "multimedia-player-symbolic"
                isMask: true
                color: Glass.GlassTokens.textMuted
                Layout.alignment: Qt.AlignHCenter
            }

            Label {
                text: i18n("Nothing Playing")
                font.pixelSize: 13
                font.weight: Font.DemiBold
                color: Glass.GlassTokens.textPrimary
                Layout.alignment: Qt.AlignHCenter
            }

            Label {
                text: i18n("Open Music, Spotify, browser media, or VLC")
                font.pixelSize: 11
                color: Glass.GlassTokens.textMuted
                Layout.alignment: Qt.AlignHCenter
            }
        }
    }

    InlineVolumeBar {
        visible: !mediaCtrl || !mediaCtrl.hasPlayer
        Layout.fillWidth: true
        ctrl: mediaView.mediaCtrl
        intensity: mediaView.glassIntensity
    }

    // Active Player Card
    Glass.GlassTile {
        visible: Boolean(mediaCtrl && mediaCtrl.hasPlayer)
        Layout.fillWidth: true
        implicitHeight: playerCol.implicitHeight + 24
        shape: "card"
        clickable: false
        intensity: mediaView.glassIntensity
        tintMode: mediaView.tintMode

        ColumnLayout {
            id: playerCol
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: 12
            spacing: 10

            // Top Row: Album Art + Track Metadata + Player Switcher
            RowLayout {
                Layout.fillWidth: true
                spacing: 12

                Rectangle {
                    implicitWidth: 58
                    implicitHeight: 58
                    radius: 12
                    clip: true
                    color: Glass.GlassTokens.isDark
                        ? Qt.rgba(1.0, 1.0, 1.0, 0.10)
                        : Qt.rgba(0.05, 0.08, 0.14, 0.08)
                    border.width: 1
                    border.color: Glass.GlassTokens.specularBottomColor(mediaView.glassIntensity)
                    Layout.alignment: Qt.AlignVCenter

                    Image {
                        id: albumImg
                        anchors.fill: parent
                        source: mediaCtrl ? mediaCtrl.artSource : ""
                        fillMode: Image.PreserveAspectCrop
                        visible: source.length > 0 && status === Image.Ready
                        asynchronous: true
                    }

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 26
                        height: 26
                        visible: !albumImg.visible
                        source: mediaCtrl ? mediaCtrl.playerIcon : "multimedia-player-symbolic"
                        isMask: String(source).endsWith("-symbolic")
                        color: Glass.GlassTokens.textSecondary
                    }

                    MouseArea {
                        anchors.fill: parent
                        enabled: Boolean(mediaCtrl && mediaCtrl.canRaise)
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                        onClicked: {
                            if (mediaCtrl) {
                                mediaCtrl.raisePlayer();
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6

                        Rectangle {
                            implicitWidth: playerNameLbl.implicitWidth + 12
                            implicitHeight: 18
                            radius: 9
                            color: Glass.GlassTokens.isDark
                                ? Qt.rgba(1.0, 1.0, 1.0, 0.10)
                                : Qt.rgba(0.05, 0.08, 0.14, 0.08)

                            Label {
                                id: playerNameLbl
                                anchors.centerIn: parent
                                text: mediaCtrl ? mediaCtrl.playerIdentity : ""
                                font.pixelSize: 10
                                font.weight: Font.DemiBold
                                color: Glass.GlassTokens.textSecondary
                            }
                        }

                        Item { Layout.fillWidth: true }

                        Row {
                            visible: Boolean(mediaCtrl && mediaCtrl.playerCount > 1)
                            spacing: 2

                            ToolButton {
                                implicitWidth: 20
                                implicitHeight: 20
                                icon.name: "go-previous-symbolic"
                                flat: true
                                onClicked: mediaCtrl.cyclePlayer(-1)
                            }

                            ToolButton {
                                implicitWidth: 20
                                implicitHeight: 20
                                icon.name: "go-next-symbolic"
                                flat: true
                                onClicked: mediaCtrl.cyclePlayer(1)
                            }
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        text: mediaCtrl ? mediaCtrl.trackTitle : ""
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        color: Glass.GlassTokens.textPrimary
                        elide: Text.ElideRight
                        maximumLineCount: 1
                    }

                    Label {
                        Layout.fillWidth: true
                        text: mediaCtrl ? mediaCtrl.artistSubtitle : ""
                        font.pixelSize: 11
                        color: Glass.GlassTokens.textMuted
                        elide: Text.ElideRight
                        maximumLineCount: 1
                    }
                }
            }

            // Progress / Seek Bar
            ColumnLayout {
                visible: Boolean(mediaCtrl && mediaCtrl.lengthUs > 0)
                Layout.fillWidth: true
                spacing: 4

                Item {
                    id: seekBar
                    Layout.fillWidth: true
                    implicitHeight: 16
                    enabled: Boolean(mediaCtrl && mediaCtrl.canSeek && mediaCtrl.lengthUs > 0)

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                        anchors.right: parent.right
                        height: seekMouse.containsMouse || seekMouse.pressed ? 6 : 4
                        radius: height / 2
                        color: Glass.GlassTokens.isDark
                            ? Qt.rgba(1.0, 1.0, 1.0, 0.16)
                            : Qt.rgba(0.05, 0.08, 0.14, 0.14)

                        Behavior on height {
                            NumberAnimation { duration: 100 }
                        }

                        Rectangle {
                            anchors.left: parent.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            width: Math.max(0, Math.min(parent.width, parent.width * (mediaCtrl ? mediaCtrl.progressRatio : 0)))
                            radius: height / 2
                            color: Glass.GlassTokens.accentColor
                        }
                    }

                    MouseArea {
                        id: seekMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: parent.enabled
                        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor

                        function scrub(px) {
                            if (!mediaCtrl || seekBar.width <= 0) {
                                return;
                            }
                            const r = Math.max(0.0, Math.min(1.0, px / seekBar.width));
                            mediaCtrl.displayPositionUs = Math.round(r * mediaCtrl.lengthUs);
                        }

                        onPressed: function(mouse) {
                            mediaCtrl.seeking = true;
                            scrub(mouse.x);
                        }
                        onPositionChanged: function(mouse) {
                            if (pressed) {
                                scrub(mouse.x);
                            }
                        }
                        onReleased: function(mouse) {
                            const r = seekBar.width > 0 ? Math.max(0.0, Math.min(1.0, mouse.x / seekBar.width)) : 0;
                            mediaCtrl.seeking = false;
                            mediaCtrl.seekToRatio(r);
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true

                    Label {
                        text: mediaCtrl ? mediaCtrl.formattedPosition : "0:00"
                        font.pixelSize: 10
                        color: Glass.GlassTokens.textMuted
                    }

                    Item { Layout.fillWidth: true }

                    Label {
                        text: mediaCtrl ? mediaCtrl.formattedLength : "0:00"
                        font.pixelSize: 10
                        color: Glass.GlassTokens.textMuted
                    }
                }
            }

            // Transport Controls
            RowLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignHCenter
                spacing: 14

                Glass.GlassTile {
                    implicitWidth: 38
                    implicitHeight: 34
                    shape: "pill"
                    intensity: mediaView.glassIntensity
                    tintMode: mediaView.tintMode
                    enabled: Boolean(mediaCtrl && mediaCtrl.canGoPrevious)
                    accessibleName: i18n("Previous track")
                    onClicked: mediaCtrl.previous()

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 16
                        height: 16
                        source: "media-skip-backward-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }
                }

                Glass.GlassTile {
                    implicitWidth: 46
                    implicitHeight: 38
                    shape: "pill"
                    active: Boolean(mediaCtrl && mediaCtrl.isPlaying)
                    intensity: mediaView.glassIntensity
                    tintMode: mediaView.tintMode
                    enabled: Boolean(mediaCtrl && (mediaCtrl.isPlaying ? mediaCtrl.canPause : mediaCtrl.canPlay))
                    accessibleName: (mediaCtrl && mediaCtrl.isPlaying) ? i18n("Pause") : i18n("Play")
                    onClicked: mediaCtrl.playPause()

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 20
                        height: 20
                        source: (mediaCtrl && mediaCtrl.isPlaying)
                            ? "media-playback-pause-symbolic"
                            : "media-playback-start-symbolic"
                        isMask: true
                        color: (mediaCtrl && mediaCtrl.isPlaying) ? "#FFFFFF" : Glass.GlassTokens.textPrimary
                    }
                }

                Glass.GlassTile {
                    implicitWidth: 38
                    implicitHeight: 34
                    shape: "pill"
                    intensity: mediaView.glassIntensity
                    tintMode: mediaView.tintMode
                    enabled: Boolean(mediaCtrl && mediaCtrl.canGoNext)
                    accessibleName: i18n("Next track")
                    onClicked: mediaCtrl.next()

                    Kirigami.Icon {
                        anchors.centerIn: parent
                        width: 16
                        height: 16
                        source: "media-skip-forward-symbolic"
                        isMask: true
                        color: Glass.GlassTokens.textPrimary
                    }
                }
            }

            InlineVolumeBar {
                Layout.fillWidth: true
                ctrl: mediaView.mediaCtrl
                intensity: mediaView.glassIntensity
            }
        }
    }
}

