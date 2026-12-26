#!/usr/bin/env bash
# rehearse.sh [STEP...]: steps of the trial with no VM. The real step functions,
# driver, tab, helper and sandbox, the stand-in agy and a stand-in password
# store, inside bwrap with a HOME, a session bus and a network of its own: the
# host's desktop cannot be reached from there.
# Not real: plasmashell (a window of qmltestrunner stands for it), systemd (a
# stand-in of "systemctl"), D-Bus activation (the script starts the helper, so
# life.close-no-start would show nothing here), setup, KWallet.
# ISLAND_QMLTESTRUNNER names a qmltestrunner binary (Qt 6).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(realpath "$here/../../../../..")
default_steps=(life.answer-closed life.reopen life.stop life.attachments life.model life.disconnect life.kill-turn life.cli-died life.kill-export life.agy-replaced
    life.network life.home-5000 life.delete-chat numbers.first-answer rehearsal.quiet setup.qml-errors)

# ---- outside: build, then enter the sandbox ----
if [[ ${ISLAND_REHEARSAL:-} != inside ]]; then
    set -e
    runner=$(realpath -e "${ISLAND_QMLTESTRUNNER:?set it to a qmltestrunner binary}")
    stage=$(mktemp -d "${TMPDIR:-/var/tmp}/island-rehearse.XXXXXXXX")
    trap 'rm -r -- "$stage"' EXIT
    mkdir -p "$stage/qml/tab" "$stage/qml/driver" "$stage/repo/island-ai/ui" "$stage/bin"
    bash "$repo/island-ai/ui/copy.sh" "$stage/qml/tab"
    cp "$repo"/plasmoids/island/contents/ui/AiResize{Model,Handles}.qml "$stage/qml/tab/"
    cp "$here"/driver/contents/ui/{Driver,Notifications}.qml "$stage/qml/driver/"
    cp "$here/tst_Drive.qml" "$stage/qml/"
    cp "$repo/island-ai/ui/files.txt" "$stage/repo/island-ai/ui/"
    cp "$here"/{lib.sh,journal.awk,steps.list,steps-*.sh,rehearse.sh} "$stage/"
    cp -- "$runner" "$stage/runner"
    export GOWORK=off GOPROXY=off CGO_ENABLED=0
    build() { go -C "$repo/island-ai" build -p 4 -trimpath -buildvcs=false "$@"; }
    build -o "$stage/bin/island-ai" ./cmd/island-ai
    build -o "$stage/bin/agy" ./tests/agyvm/kde/installed
    build -ldflags '-X main.version=9.9.2' -o "$stage/bin/agy-new" ./tests/agyvm/kde/installed
    build -ldflags '-X main.version=9.9.3 -X main.flaw=noimage' -o "$stage/bin/agy-bad" ./tests/agyvm/kde/installed
    build -o "$stage/bin/trial" ./tests/agyvm/kde/installed/trial
    steps=("$@")
    ((${#steps[@]})) || steps=("${default_steps[@]}")
    # A network of its own: root in it sets up the stand-in host's address and
    # lets anybody take port 443. bwrap then runs without that power.
    ISLAND_UID=$(id -u) ISLAND_GID=$(id -g) ISLAND_STAGE=$stage
    export ISLAND_UID ISLAND_GID ISLAND_STAGE
    sandbox=
    terminate() {
        trap '' TERM INT HUP
        if [[ -n $sandbox ]]; then
            kill -TERM "$sandbox" 2>/dev/null || :
            wait "$sandbox" 2>/dev/null || :
        fi
        exit 143
    }
    trap terminate TERM INT HUP
    timeout -k 10 600 unshare --user --map-root-user --net /usr/bin/bash -c '
        ip link set lo up
        ip addr add 93.184.216.34/32 dev lo
        echo 0 >/proc/sys/net/ipv4/ip_unprivileged_port_start
        exec bwrap --unshare-user --uid "$ISLAND_UID" --gid "$ISLAND_GID" --unshare-pid --unshare-ipc --unshare-uts \
            --die-with-parent --new-session --clearenv \
            --ro-bind / / --dev /dev --proc /proc --tmpfs /home --tmpfs /run --tmpfs /tmp \
            --ro-bind "$ISLAND_STAGE" "$ISLAND_STAGE" \
            --setenv HOME /home/reh --setenv PATH /usr/bin --setenv LANG C.UTF-8 --dir /home/reh \
            --setenv ISLAND_REHEARSAL inside --setenv ISLAND_TRIAL_SANDBOX 1 --setenv ISLAND_STAGE "$ISLAND_STAGE" \
            /usr/bin/bash "$ISLAND_STAGE/rehearse.sh" "$@"' rehearse "${steps[@]}" &
    sandbox=$!
    wait "$sandbox"
    exit
fi

# ---- inside ----
[[ $HOME == /home/reh && ! -e /run/user ]] || { echo "not in the sandbox" >&2; exit 1; }
stage=$ISLAND_STAGE

export XDG_RUNTIME_DIR=/run/reh
mkdir -p "$XDG_RUNTIME_DIR" /run/bus
chmod 700 "$XDG_RUNTIME_DIR"
mkdir -p "$HOME"/{.local/bin,.local/state/island-ai,.local/share/macos-plasma-suite/bin,.local/share/systemd/user,bin,island-trial}
chmod 700 "$HOME/.local/state/island-ai"
install -m 755 "$stage/bin/agy" "$HOME/.local/bin/agy"
program=$HOME/.local/share/macos-plasma-suite/bin/island-ai
install -m 755 "$stage/bin/island-ai" "$program"
echo "$HOME/.local/bin/agy" >"$HOME/.local/state/island-ai/agy.path"
ln -s "$stage/repo" "$HOME/macos-plasma-suite"
: >"$HOME/.local/share/systemd/user/macos-island-ai.service"
helper_log_file=$HOME/helper.log runner_log=$HOME/runner.log
# setsid: as a service of systemd, the helper leads a process group of its own.
printf '#!/bin/sh\nexec setsid %s serve >>%s 2>&1\n' "$program" "$helper_log_file" >"$HOME/bin/start-helper"
chmod +x "$HOME/bin/start-helper"
# The bus can start nothing: the steps below start the helper themselves where
# D-Bus would.
printf '<busconfig><type>session</type><listen>unix:path=/run/bus/s</listen>
<policy context="default"><allow send_destination="*" eavesdrop="true"/><allow eavesdrop="true"/><allow own="*"/></policy></busconfig>\n' \
    >"$HOME/bus.conf"
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/bus/s
dbus-daemon --config-file="$HOME/bus.conf" --nofork >"$HOME/bus.log" 2>&1 &
sleep 0.5

trial=$stage/bin/trial
# Where /etc/resolv.conf leads, if that is below the sandbox's own /run.
resolv=$(readlink -m /etc/resolv.conf)
if [[ $resolv == /run/* ]]; then
    mkdir -p "${resolv%/*}"
    echo 'nameserver 127.0.0.1' >"$resolv"
    "$trial" dns 127.0.0.1:53 93.184.216.34 &
else
    echo "rehearsal: /etc/resolv.conf is not below /run; the network step will fail"
fi
"$trial" upstream 93.184.216.34:443 &
UPSTREAM_PID=$!
"$trial" fakestore &
"$trial" serve &
"$trial" notifyd &
sleep 0.5
"$trial" secret store || exit 1

# Stand-ins for the tools of systemd and the desktop that the steps call.
stub() { printf '#!/bin/bash\n%s\n' "$2" >"$HOME/bin/$1"; chmod +x "$HOME/bin/$1"; }
stub systemctl 'case "$*" in
    *"show -p MainPID"*) pgrep -o -f "bin/island-ai serve$" || echo 0 ;;
    *"show -p ControlGroup"*) echo /none ;;
    *" stop macos-island-ai"*) pkill -TERM -f "bin/island-ai serve$"; exit 0 ;;
    *" restart macos-island-ai"*)
        pkill -TERM -f "bin/island-ai serve$"
        while pgrep -f "bin/island-ai serve$" >/dev/null; do sleep 0.1; done
        "$HOME/bin/start-helper" </dev/null & ;;
    *"kill --signal=KILL"*) pkill -KILL -f "bin/island-ai serve$" ;;
    *unmask*) exit 0 ;;
    *plasma-plasmashell*) exit 0 ;; # there is no shell to lose
    *) exit 1 ;;
esac'
stub journalctl 'case "$*" in
    *macos-island-ai*) cat '"$helper_log_file"' ;;
    *plasma-plasmashell*) cat '"$runner_log"' ;;
    *) cat '"$helper_log_file $runner_log"' ;;
esac'
# "down": the stand-in host stops answering.
stub sudo 'case "$*" in
    *"ip addr del"*) kill -STOP '"$UPSTREAM_PID"' ;;
    *"ip addr replace"*) kill -CONT '"$UPSTREAM_PID"' ;;
    *) exit 1 ;;
esac'
for tool in spectacle kwriteconfig6 busctl; do stub "$tool" 'exit 1'; done
export PATH=$HOME/bin:$PATH

QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_QUICK_CONTROLS_STYLE=Basic QT_FORCE_STDERR_LOGGING=1 \
    "$stage/runner" -input "$stage/qml/tst_Drive.qml" >"$runner_log" 2>&1 &

export R=$stage CONSOLE=$HOME/console ART=/dev/null TRIAL=$trial AGY=$HOME/.local/bin/agy
# shellcheck source=/dev/null
for part in lib steps-life steps-desktop steps-setup steps-numbers; do . "$stage/$part.sh"; done
: >"$CONSOLE"
evidence() {
    echo "---- $1: the tab: $(ui state)"
    echo "---- helper:"; tail -n 12 "$helper_log_file" 2>/dev/null
    echo "---- shell:"; grep -vE '^(\*\*\*|Config:)' "$runner_log" | tail -n 8
    echo "---- steps:"; tail -n 15 "$T/session.log"
}
# No plasmashell, so no notification model: "Mở" comes from the stand-in server.
ui() {
    if [[ $1 == notify ]]; then
        dbus-send --session --print-reply --dest=org.freedesktop.Notifications /org/freedesktop/Notifications \
            org.freedesktop.Notifications.Open
    else
        "$TRIAL" ui "$@" 2>>"$T/session.log"
    fi
}
if ! wait_for 30 driver_there; then
    echo "rehearsal: no driver"
    cat "$runner_log"
    exit 1
fi
# In place of D-Bus activation: the helper is there before the tab is opened.
owned() {
    dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner \
        string:com.macosglass.IslandAI1 | grep -q 'boolean true'
}
open_tab() {
    owned || { "$HOME/bin/start-helper" </dev/null & wait_for 15 owned; } || return 1
    ui_soon open || return 1
    wait_for 20 state_is '.expanded and .tab and .shown'
}
# KWin and screenshots are guest-only. Exercise the settings and action here.
step_rehearsal_quiet() {
    ui_soon dnd on=1 && ui dnd-state | jq -e '.on' >/dev/null || { fail no-setting; return 1; }
    local ok=0
    closed_answer q-quiet && ok=1
    ui_quiet dnd on=0 && ((ok))
}
failed=0
for step in "$@"; do
    tidy >/dev/null 2>&1
    run_step "${step%%.*}" "${step#*.}"
    tail -n 1 "$CONSOLE"
    grep -q "^ISLAND_STEP $step PASS" "$CONSOLE" || failed=1
done
grep '^ISLAND_NOTE' "$CONSOLE"
grep -E 'command not found|unbound variable|syntax error' "$T/session.log" | sort -u
exit "$failed"
