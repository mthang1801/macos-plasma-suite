import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import org.kde.kirigami as Kirigami
import org.kde.kcmutils as KCM

KCM.SimpleKCM {
    id: configRoot

    property int cfg_idleMode: 1
    property alias cfg_hoverToExpand: hoverExpandCheckBox.checked
    property alias cfg_hoverIntentMs: hoverDelaySpinBox.value
    property alias cfg_showPausedMedia: showPausedMediaCheckBox.checked
    property alias cfg_enableMediaModule: enableMediaCheckBox.checked
    property alias cfg_enableLiveActivityModule: enableLiveActivityCheckBox.checked
    property alias cfg_showLiveBanners: showLiveBannersCheckBox.checked
    property alias cfg_enablePrivacyModule: enablePrivacyCheckBox.checked
    property alias cfg_enableTimerModule: enableTimerCheckBox.checked
    property alias cfg_enableShelfModule: enableShelfCheckBox.checked
    property alias cfg_privacyPollSeconds: privacyPollSpinBox.value
    property alias cfg_defaultPomodoroMinutes: pomodoroMinsSpinBox.value
    property alias cfg_defaultBreakMinutes: breakMinsSpinBox.value
    property alias cfg_notifyOnTimerFinish: notifyFinishCheckBox.checked
    property alias cfg_persistShelf: persistShelfCheckBox.checked
    property alias cfg_enableContinuityBridge: enableContinuityCheckBox.checked
    property alias cfg_continuityLocalPort: continuityPortSpinBox.value
    property alias cfg_showContinuityBanners: showContinuityBannersCheckBox.checked

    Kirigami.FormLayout {
        anchors.left: parent.left
        anchors.right: parent.right

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Dynamic Island Behavior")
        }

        ComboBox {
            Kirigami.FormData.label: i18n("When idle:")
            model: [
                i18n("Auto-hide capsule completely"),
                i18n("Minimal obsidian capsule (Recommended)"),
                i18n("Compact status pill ('Island')")
            ]
            currentIndex: Math.max(0, Math.min(2, configRoot.cfg_idleMode))
            onActivated: function(index) {
                configRoot.cfg_idleMode = index;
            }
        }

        CheckBox {
            id: hoverExpandCheckBox
            Kirigami.FormData.label: i18n("Interaction:")
            text: i18n("Expand popup automatically after lingering hover")
        }

        SpinBox {
            id: hoverDelaySpinBox
            Kirigami.FormData.label: i18n("Hover delay:")
            enabled: hoverExpandCheckBox.checked
            from: 80
            to: 600
            stepSize: 20
            textFromValue: function(value) { return value + " ms"; }
        }

        CheckBox {
            id: showPausedMediaCheckBox
            Kirigami.FormData.label: i18n("Now Playing:")
            text: i18n("Keep compact capsule visible while media is paused")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Enabled Modules")
        }

        CheckBox {
            id: enableMediaCheckBox
            Kirigami.FormData.label: i18n("Modules:")
            text: i18n("Now Playing (MPRIS2 artwork, visualizer, seek, playback & volume)")
        }

        CheckBox {
            id: enableLiveActivityCheckBox
            text: i18n("Live Activities (Transfer progress, Bluetooth & Power)")
        }

        CheckBox {
            id: showLiveBannersCheckBox
            enabled: enableLiveActivityCheckBox.checked
            text: i18n("Pop brief live banner on charger or Bluetooth connect")
        }

        CheckBox {
            id: enablePrivacyCheckBox
            text: i18n("Privacy Live Badge (Mic, Camera, Screen Recording)")
        }

        CheckBox {
            id: enableTimerCheckBox
            text: i18n("Quick Timer & Pomodoro countdown")
        }

        CheckBox {
            id: enableShelfCheckBox
            text: i18n("File Drop Shelf (drag-and-drop temporary file holder)")
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Privacy, Timer & Shelf")
        }

        SpinBox {
            id: privacyPollSpinBox
            Kirigami.FormData.label: i18n("Privacy scan interval:")
            enabled: enablePrivacyCheckBox.checked
            from: 0
            to: 30
            stepSize: 1
            textFromValue: function(value) {
                return value === 0 ? i18n("Popup open only") : i18n("%1 s", value);
            }
        }

        SpinBox {
            id: pomodoroMinsSpinBox
            Kirigami.FormData.label: i18n("Default Focus timer:")
            enabled: enableTimerCheckBox.checked
            from: 1
            to: 120
            stepSize: 5
            textFromValue: function(value) { return i18n("%1 min", value); }
        }

        SpinBox {
            id: breakMinsSpinBox
            Kirigami.FormData.label: i18n("Default Break timer:")
            enabled: enableTimerCheckBox.checked
            from: 1
            to: 45
            stepSize: 1
            textFromValue: function(value) { return i18n("%1 min", value); }
        }

        CheckBox {
            id: notifyFinishCheckBox
            text: i18n("Send desktop notification when timer completes")
            enabled: enableTimerCheckBox.checked
        }

        CheckBox {
            id: persistShelfCheckBox
            Kirigami.FormData.label: i18n("File Shelf:")
            text: i18n("Remember staged Drop Shelf files across restarts")
            enabled: enableShelfCheckBox.checked
        }

        Kirigami.Separator {
            Kirigami.FormData.isSection: true
            Kirigami.FormData.label: i18n("Phone Continuity (iPhone ANCS & Android KDE Connect)")
        }

        CheckBox {
            id: enableContinuityCheckBox
            Kirigami.FormData.label: i18n("Continuity Bridge:")
            text: i18n("Sync iPhone (BLE ANCS) & Android (KDE Connect) notifications, calls, and clipboard")
        }

        CheckBox {
            id: showContinuityBannersCheckBox
            enabled: enableContinuityCheckBox.checked
            text: i18n("Show compact pill banners for incoming calls, OTP codes & clipboard")
        }

        SpinBox {
            id: continuityPortSpinBox
            Kirigami.FormData.label: i18n("Local bridge port:")
            enabled: enableContinuityCheckBox.checked
            from: 1024
            to: 65535
            stepSize: 1
        }
    }
}

