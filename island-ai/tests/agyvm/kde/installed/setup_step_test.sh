#!/usr/bin/env bash
# What two steps of the setup group demand, with stand-ins: setup.toggle against
# systemd's start limit (and a setup that does or does not clear it), and
# setup.text-console against a login that works or does not.
# setup_step_test.sh [STEPS-SETUP.SH]
# shellcheck disable=SC2034,SC2317  # read and called by the sourced step
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
DATA=/nowhere UI=/nowhere/ui STATE=/nowhere/state
# shellcheck source=steps-setup.sh
. "${1:-$here/steps-setup.sh}"
work=$(mktemp -d "${TMPDIR:-/var/tmp}/island-setup-step.XXXXXXXX")
trap 'rm -r -- "$work"' EXIT
T=$work SETUP_OUT=$work/setup.out SHELL_UNIT=plasma-plasmashell.service USER=nobody STEP_START=0 SETUP=/bin/false

fail() { WHY=$1; return 1; }
note() { :; }
said() { grep -qF -- "$1" "$SETUP_OUT"; }
shell_back() { [[ $shell == up ]]; }
ensure_on() { :; }
setup_on() { :; }
has_tab() { [[ $tab == on ]]; }
helper_processes() { :; }
activatable() { [[ $tab == on ]]; }
failed=0
expect() { # name, step, expected why or "-"
    local code=0
    WHY=- N=-
    "$2" >/dev/null 2>&1 || code=1
    [[ $WHY == "$3" && $code == $([[ $3 == - ]] && echo 0 || echo 1) ]] ||
        { echo "setup_step_test: $1: exit $code why=$WHY n=$N, expected why=$3"; failed=1; }
}

# ---- systemd's start limit: burst starts within a minute, the next is refused ----

start_counted() {
    if ((window < 0 || SECONDS - window >= 60)); then
        window=$SECONDS count=1
    elif ((count < limit_burst)); then
        count=$((count + 1))
    else
        shell=down
        return 1
    fi
    shell=up started=$((started + 1))
}
systemctl() {
    case "$*" in
        *StartLimitBurst*) echo "$limit_burst" ;;
        *StartLimitIntervalUSec*) echo "$limit_interval" ;;
        *reset-failed*) window=-1 count=0 ;;
        *" restart "*)
            SECONDS=$((SECONDS + ${took[0]:-3}))
            took=("${took[@]:1}")
            start_counted
            ;;
        *" start "*) start_counted ;;
        *" stop "*) shell=down ;;
    esac
}
journalctl() {
    local i
    for ((i = 0; i < started; i++)); do echo "Started plasma-plasmashell.service"; done
}
# The command's own part that matters here: what offer_restart does.
remove_ai() {
    tab=off
    echo "Restarting Plasma..." >"$SETUP_OUT"
    [[ $script == old ]] || systemctl --user reset-failed "$SHELL_UNIT"
    systemctl --user restart "$SHELL_UNIT" && return
    printf 'That failed.\nRestart Plasma to load it:\n' >>"$SETUP_OUT"
}

toggle() { # name, script, expected why, how long each restart takes...
    script=$2 tab=on shell=up window=$SECONDS count=1 started=0
    took=("${@:4}")
    expect "$1" step_setup_toggle "$3"
}
limit_burst=3 limit_interval=1min
toggle "the script clears the count" new -
toggle "the script does not" old plasma-restart-refused
toggle "one plain restart hangs, new" new - 3 45 3
toggle "one plain restart hangs, old" old plasma-restart-refused 3 45 3
toggle "a slow machine" old too-slow-to-prove 45 45 45 45 45 45 45 45 45 45
toggle "the command's restart takes a minute" old too-slow-to-prove 3 3 3 60
limit_burst=5 limit_interval=10s
toggle "another limit" new start-limit:5:10s
limit_burst=3 limit_interval=1min

# ---- the text console ----

sudo() {
    [[ $1 == systemctl ]] || return 0
    [[ $login == works ]] || return 1
    echo "XDG_RUNTIME_DIR=/run/user/1000" >"$T/console.login"
    [[ -n $ends ]] || return 1
    ((ends)) || tab=off
    echo "$said_words" >"$T/console.out"
    echo "$ends" >"$T/console.status"
    return $((ends != 0))
}
plasma() { shell=up; }
console() { # name, expected why, login, exit of the command, its words
    login=$3 ends=$4 said_words=$5 tab=on shell=up started=0 window=-1
    echo stale >"$T/console.status"
    echo stale >"$T/console.login"
    expect "$1" step_setup_text_console "$2"
}
console "removed from the console" - works 0 "Island AI is switched off."
console "no login" no-login broken "" ""
console "the command fails" remove-exit works 1 "Island AI: something"
console "the command does not end" no-end works "" ""

# ---- the boot after the power cut: what is handed to the journal check ----

ISLAND=$work/island XDG_RUNTIME_DIR=$work/run
mkdir -p "$ISLAND" "$XDG_RUNTIME_DIR"
marked_incomplete() { [[ $marked == yes ]]; }
driver_there() { [[ $panel == island ]]; }
nap() { :; }
picture() { : >"$1"; }
ship() { :; }
systemctl() {
    [[ $* == *MainPID*plasma-plasmashell.service* ]] && echo "$shell_pid"
}
# The repair: what was handed over is read when it starts.
handed() { cat "$XDG_RUNTIME_DIR/trial-absent" 2>/dev/null || echo none; }
remove_ai() {
    handed >"$work/at-repair"
    echo stopped-here >"$SETUP_OUT"
    return 1
}
ensure_on() {
    handed >"$work/at-repair"
    return 1
}
mkdir -p "$work/pictures"
tidy() { :; }
after_cut() { # name, step, in the panel, metadata.json there, shell's PID, expected hand-over
    panel=$3 shell_pid=$5 marked=yes
    rm -f -- "$XDG_RUNTIME_DIR/trial-absent" "$ISLAND/metadata.json" "$work/at-repair"
    [[ $4 != there ]] || echo '{}' >"$ISLAND/metadata.json"
    : >"$work/sum.before-cut"
    "$2" >/dev/null 2>&1
    [[ $(cat "$work/at-repair" 2>/dev/null) == "$6" ]] ||
        { echo "setup_step_test: $1: at the repair '$(cat "$work/at-repair" 2>/dev/null)', expected '$6'"; failed=1; }
}
for step in step_broken_power_off power_cut_replaced; do
    after_cut "$step: no package" "$step" none gone 1676 1676
    after_cut "$step: the package is there" "$step" none there 1676 none
    after_cut "$step: no shell" "$step" none gone 0 none
done
after_cut "an Island in the panel" step_broken_power_off island gone 1676 none

((failed)) || echo "setup_step_test: ok"
exit "$failed"
