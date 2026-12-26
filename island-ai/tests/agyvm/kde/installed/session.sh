#!/usr/bin/env bash
# The trial of the installed product, in the guest, as its user: prepares what a
# user would have, then runs the steps of one group. Started by the unit that
# pre-pivot.sh writes; refuses to run anywhere else.
set -o pipefail
[[ $EUID == 1000 && $0 == /run/island/session.sh && $(systemd-detect-virt --vm) == kvm ]] || exit 1
grep -qw island.installed=1 /proc/cmdline || exit 1

R=/run/island
# GROUP, STAGE and STEPS, written by run.sh.
# shellcheck source=/dev/null
. "$R/config"
for part in lib steps-life steps-desktop steps-setup steps-numbers; do
    # shellcheck source=/dev/null
    . "$R/$part.sh"
done
if [[ -z ${GROUP:-} || -z ${STAGE:-} ]]; then
    emit "ISLAND_NOTE prepare: no config from run.sh; nothing is run"
    emit ISLAND_END
    sudo systemctl poweroff
    exit 1
fi
mkdir -p "$T"
log "stage $STAGE of group $GROUP: ${STEPS:-all steps}"

# A full run of the guest is within this; the host has its own limit.
trap 'finish' EXIT
finish() {
    save_journal || note "journal missing"
    ship .
    emit ISLAND_END
    sync
    sudo systemctl poweroff
}

export PATH=$HOME/.local/bin:/run/island-tools/go/bin:$PATH
export GOTOOLCHAIN=local GOWORK=off GOPROXY=off GOFLAGS=-p=2 CGO_ENABLED=0
export WALLET=none PREPARE_FAILED=

# What went wrong is said and kept, and the rest is still prepared and run: the
# steps that need what failed then fail by themselves.
prepare_note() {
    emit "ISLAND_NOTE prepare: $1"
    evidence "prepare-${1%%:*}"
}

user_unit() { # name, command...
    systemd-run --user --quiet --collect --unit="$1" -- "${@:2}"
}

bus_has() { busctl --user status "$1" >/dev/null 2>&1; }
shell_answers() { busctl --user --timeout=5 call org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell evaluateScript s 'print(1)' >/dev/null 2>&1; }

open_wallet() {
    kwriteconfig6 --file kwalletrc --group Wallet --key 'First Use' false
    for _ in 1 2 3; do
        if "$TRIAL" secret init >>"$T/session.log" 2>&1; then
            WALLET=kwallet
            break
        fi
        nap 3
    done
    if [[ $WALLET != kwallet ]]; then
        return 1
    fi
    "$TRIAL" secret store >>"$T/session.log" 2>&1 && "$AGY" login --status | grep -qx 'signed in'
}

prepare() {
    mkdir -p "$HOME/go/pkg" "$HOME/.cache" "$HOME/.local/bin"
    rm -rf -- "$HOME/.cache/go-build" # a power cut may have left half a file
    [[ ! -d $HOME/go/pkg/mod ]] || { chmod -R u+w "$HOME/go/pkg/mod" && rm -rf -- "$HOME/go/pkg/mod"; }
    cp -r /run/island-tools/gomod "$HOME/go/pkg/mod"
    cp -r /run/island-tools/gocache "$HOME/.cache/go-build"
    chmod -R u+w "$HOME/go" "$HOME/.cache/go-build"
    [[ -d $REPO ]] || cp -r "$R/repo" "$REPO"
    [[ -x $AGY ]] || install -m 755 "$R/bin/agy" "$AGY"
    # Without it setup cannot build: the install step says so, and runs nothing.
    command -v go >/dev/null || { PREPARE_FAILED=no-go; prepare_note no-go; }

    # No lock, dark screen or sleep in the middle of a step.
    kwriteconfig6 --file kscreenlockerrc --group Daemon --key Autolock false
    kwriteconfig6 --file kscreenlockerrc --group Daemon --key LockOnResume false
    busctl --user call org.freedesktop.ScreenSaver /ScreenSaver org.kde.screensaver configure >/dev/null 2>&1
    kwriteconfig6 --file powerdevilrc --group AC --group Display --key TurnOffDisplayWhenIdle false
    kwriteconfig6 --file powerdevilrc --group AC --group Display --key DimDisplayWhenIdle false
    kwriteconfig6 --file powerdevilrc --group AC --group SuspendAndShutdown --key AutoSuspendAction 0
    systemctl --user try-restart plasma-powerdevil.service

    systemctl --user import-environment PATH
    user_unit island-trial-serve "$TRIAL" serve
    wait_for 15 bus_has com.macosglass.IslandTrial || prepare_note no-controller
    # A microphone with nothing to hear.
    user_unit island-trial-mic pw-loopback --channels 1 --capture-props 'media.class=Audio/Sink node.name=island_in' \
        --playback-props 'media.class=Audio/Source node.name=island_mic'
    wait_for 60 shell_answers || prepare_note no-plasmashell
    # The Live image greets with a window of its own, which takes keys and memory.
    pkill -f '^/usr/bin/plasma-welcome'
    open_wallet || { prepare_note "no-sign-in-item:$WALLET"; return 1; }

    if [[ $STAGE != 1 && ! -f $T/prepared ]]; then
        prepare_note missing-first-boot
        return 1
    fi
    if [[ $STAGE == 1 ]]; then
        "$REPO/scripts/install.sh" island >>"$T/session.log" 2>&1 || prepare_note install-sh
        kpackagetool6 --type Plasma/Applet -i "$R/driver" >>"$T/session.log" 2>&1 || prepare_note driver
        if [[ $GROUP == setup || $GROUP == broken ]]; then
            snapshot "$T/before"
        fi
        shell_script 'const p = new Panel("org.kde.panel"); p.location = "top"; p.height = 36;
            p.addWidget("org.kde.plasma.panelspacer"); p.addWidget("com.macosglass.island");
            p.addWidget("com.macosglass.islandtrial"); p.addWidget("org.kde.plasma.panelspacer");' >/dev/null ||
            prepare_note no-panel
        nap 5
        touch "$T/prepared"
        sync
    fi
    # The driver alone: after a power cut there may be no Island, which a step judges.
    wait_for 60 ui_quiet state || prepare_note no-driver
    emit "ISLAND_NOTE prepare: plasma $(rpm -q --qf '%{VERSION}' plasma-workspace 2>/dev/null), wallet $WALLET, screens $(shell_script 'print(screenCount)' | tr -dc 0-9)"
}

# Words of STEPS are names of steps.
# shellcheck disable=SC2086
main() {
    prepare || return 1
    run_group "$GROUP" "$STAGE" $STEPS
    if [[ $GROUP == broken ]]; then
        local asked=" ${STEPS:-power-off power-off-replaced} "
        case $STAGE in
        1) [[ $asked != *" power-off "* && $asked != *" power-off-replaced "* ]] || power_cut ;;
        2) [[ $asked != *" power-off-replaced "* ]] || power_cut_replaced ;;
        esac
    fi
}
main
